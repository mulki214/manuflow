"""Supplier eligibility and backwards-compatible master updates.

Product.supplier_code remains the single primary-supplier pointer; the association
table is the authority for active memberships. Removing a membership deactivates
it, so existing documents can retain their original supplier.
"""

from fastapi import HTTPException
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.models import Corporation, Product, ProductSupplier, ProductSupplierChange, ProductSupplySource


def supplier_filter(supplier_code):
    return (
        select(ProductSupplier.product_code)
        .where(
            ProductSupplier.product_code == Product.code,
            ProductSupplier.supplier_code == supplier_code,
            ProductSupplier.is_active.is_(True),
        )
        .exists()
    )


def resolve_supplier_selection(
    current_codes: list[str],
    current_primary: str | None,
    changes: dict,
    supply_source: ProductSupplySource,
) -> tuple[list[str], str | None]:
    if supply_source == ProductSupplySource.manufactured_internally:
        return [], None
    codes = list(changes.get("supplier_codes", current_codes))
    primary = changes.get("supplier_code", current_primary)
    # A legacy client changes only the primary; it must not erase secondary suppliers.
    if "supplier_codes" not in changes and primary and primary not in codes:
        codes.append(primary)
    if len(codes) != len(set(codes)):
        raise ValueError("A supplier can only be selected once")
    if not codes or not primary:
        raise ValueError("Supplier is required for external products; select a primary supplier")
    if primary not in codes:
        raise ValueError("Primary supplier must be one of the selected suppliers")
    return codes, primary


async def supplier_options(db: AsyncSession, product_codes: list[str]) -> dict[str, list[dict]]:
    result = {code: [] for code in product_codes}
    rows = await db.execute(
        select(ProductSupplier, Corporation.name, Product.supplier_code, Corporation.is_supplier)
        .join(Corporation, Corporation.code == ProductSupplier.supplier_code)
        .join(Product, Product.code == ProductSupplier.product_code)
        .where(ProductSupplier.product_code.in_(product_codes))
        .order_by(ProductSupplier.supplier_code)
    )
    for link, name, primary, is_supplier in rows.all():
        result[link.product_code].append(
            {
                "supplier_code": link.supplier_code,
                "supplier_name": name,
                "is_active": link.is_active and is_supplier,
                "is_primary": primary == link.supplier_code,
            }
        )
    return result


async def supplier_allowed(db: AsyncSession, product_code: str, supplier_code: str) -> bool:
    return bool(
        await db.scalar(
            select(ProductSupplier.product_code)
            .join(Corporation, Corporation.code == ProductSupplier.supplier_code)
            .where(
                ProductSupplier.product_code == product_code,
                ProductSupplier.supplier_code == supplier_code,
                ProductSupplier.is_active.is_(True),
                Corporation.is_supplier.is_(True),
            )
        )
    )


async def update_product_suppliers(db: AsyncSession, product: Product, changes: dict, actor_id: str) -> None:
    links = list((await db.scalars(select(ProductSupplier).where(ProductSupplier.product_code == product.code))).all())
    active = [link.supplier_code for link in links if link.is_active]
    before = {"supplier_codes": sorted(active), "supplier_code": product.supplier_code}
    try:
        codes, primary = resolve_supplier_selection(
            active,
            product.supplier_code,
            changes,
            changes.get("supply_source", product.supply_source),
        )
    except (ValueError, TypeError) as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    for code in codes:
        supplier = await db.get(Corporation, code)
        if not supplier or not supplier.is_supplier:
            raise HTTPException(status_code=422, detail=f"Supplier {code} is not valid")
    by_code = {link.supplier_code: link for link in links}
    for link in links:
        link.is_active = link.supplier_code in codes
    for code in codes:
        if code not in by_code:
            db.add(ProductSupplier(product_code=product.code, supplier_code=code, is_active=True))
    product.supplier_code = primary
    after = {"supplier_codes": sorted(codes), "supplier_code": primary}
    if before != after:
        db.add(
            ProductSupplierChange(
                product_code=product.code, changed_by=actor_id, before_snapshot=before, after_snapshot=after
            )
        )
