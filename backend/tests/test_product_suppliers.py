from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import pytest
from fastapi import HTTPException
from pydantic import ValidationError
from sqlalchemy import select
from sqlalchemy.dialects import postgresql

from app.models import Product, ProductSupplier, ProductSupplierChange, ProductSupplySource
from app.product_supplier_services import resolve_supplier_selection, supplier_filter, update_product_suppliers
from app.schemas import ProductCreate, ProductUpdate

EXTERNAL = ProductSupplySource.external_supplier


def test_legacy_primary_change_preserves_secondary_suppliers():
    assert resolve_supplier_selection(["A", "B"], "A", {"supplier_code": "C"}, EXTERNAL) == (["A", "B", "C"], "C")
    assert resolve_supplier_selection(["A", "B"], "A", {}, EXTERNAL) == (["A", "B"], "A")


@pytest.mark.parametrize("changes", [
    {"supplier_codes": []},
    {"supplier_codes": ["B"]},  # primary A was removed without selecting a replacement
    {"supplier_codes": ["A", "A"]},
    {"supplier_code": None},
])
def test_invalid_supplier_replacement_is_rejected(changes):
    with pytest.raises(ValueError):
        resolve_supplier_selection(["A", "B"], "A", changes, EXTERNAL)


def test_internal_supply_deactivates_memberships():
    assert resolve_supplier_selection(["A", "B"], "A", {}, ProductSupplySource.manufactured_internally) == ([], None)


def test_product_create_supports_old_and_new_contracts():
    fields = dict(customer_code="C", supplier_code="A", part_name="Part", part_no="P1", gross_weight=1, nett_weight=1)
    assert ProductCreate(**fields).supplier_codes == ["A"]
    assert ProductCreate(**fields, supplier_codes=["A", "B"]).supplier_codes == ["A", "B"]
    with pytest.raises(ValidationError):
        ProductCreate(**fields, supplier_codes=["B"])
    with pytest.raises(ValidationError):
        ProductUpdate(supplier_codes=None)
    with pytest.raises(ValidationError):
        ProductUpdate(supplier_codes=["x" * 16])
    assert ProductUpdate(part_name="New name").model_dump(exclude_unset=True) == {"part_name": "New name"}


@pytest.mark.asyncio
async def test_supplier_update_soft_deactivates_and_records_audit():
    a = ProductSupplier(product_code="P", supplier_code="A", is_active=True)
    b = ProductSupplier(product_code="P", supplier_code="B", is_active=True)
    product = SimpleNamespace(code="P", supplier_code="A", supply_source=EXTERNAL)
    db = SimpleNamespace(scalars=AsyncMock(return_value=SimpleNamespace(all=lambda: [a, b])),
                         get=AsyncMock(return_value=SimpleNamespace(is_supplier=True)), add=Mock())
    await update_product_suppliers(db, product, {"supplier_codes": ["B"], "supplier_code": "B"}, "USER")
    assert not a.is_active and b.is_active
    assert product.supplier_code == "B"
    audit = db.add.call_args.args[0]
    assert isinstance(audit, ProductSupplierChange)
    assert audit.before_snapshot == {"supplier_codes": ["A", "B"], "supplier_code": "A"}
    assert audit.after_snapshot == {"supplier_codes": ["B"], "supplier_code": "B"}


@pytest.mark.asyncio
async def test_invalid_corporation_cannot_change_supplier_state():
    a = ProductSupplier(product_code="P", supplier_code="A", is_active=True)
    product = SimpleNamespace(code="P", supplier_code="A", supply_source=EXTERNAL)
    db = SimpleNamespace(scalars=AsyncMock(return_value=SimpleNamespace(all=lambda: [a])),
                         get=AsyncMock(return_value=SimpleNamespace(is_supplier=False)), add=Mock())
    with pytest.raises(HTTPException) as exc:
        await update_product_suppliers(db, product, {"supplier_codes": ["B"], "supplier_code": "B"}, "USER")
    assert exc.value.status_code == 422
    assert a.is_active and product.supplier_code == "A"
    db.add.assert_not_called()


def test_product_filter_uses_exists_to_preserve_pagination():
    sql = str(select(Product.code).where(supplier_filter("B")).compile(dialect=postgresql.dialect()))
    assert "EXISTS" in sql and "JOIN" not in sql
    assert "product_suppliers.is_active IS true" in sql
