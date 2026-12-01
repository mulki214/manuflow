"""Opt-in regression test; runs ONLY against a disposable local supplier_test DB.

Set MULTI_SUPPLIER_TEST_DATABASE_URL to the temporary PostgreSQL container URL.
The container is discarded by the caller after testing. Never use an app DB.
"""

import os
import subprocess
import sys
from datetime import date
from decimal import Decimal
from pathlib import Path
from uuid import uuid4

import pytest
from fastapi import HTTPException
from sqlalchemy import func, select
from sqlalchemy.engine import make_url
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

from app.models import (
    AccessLevel,
    Corporation,
    Gender,
    Plant,
    Product,
    ProductLot,
    ProductSupplier,
    PurchaseOrder,
    PurchaseRequest,
    PurchaseRequestItem,
    SalesOrder,
    SalesOrderItem,
    SalesOrderMaterialAllocation,
    SalesOrderStatus,
    SalesOrderType,
    StorageLocation,
    StorageType,
    User,
    WarehouseStorage,
)
from app.models import (
    Receiving as ReceivingRecord,
)
from app.product_supplier_services import supplier_allowed
from app.routers import master_data, purchase_requests, receiving
from app.schemas import ProductUpdate, PurchaseRequestApproval, ReceivingCreate, ReceivingReversal

URL = os.environ.get("MULTI_SUPPLIER_TEST_DATABASE_URL")
pytestmark = pytest.mark.skipif(not URL, reason="Requires disposable local supplier_test database")


@pytest.mark.asyncio
async def test_backfill_pr_supplier_grouping_and_historical_receiving():
    url = make_url(URL)
    assert url.host in {"127.0.0.1", "localhost"} and url.database == "supplier_test"
    root = Path(__file__).resolve().parents[1]
    env = {**os.environ, "DATABASE_URL": URL}

    def migrate(*args):
        subprocess.run([sys.executable, "-m", "alembic", *args], cwd=root, env=env, check=True, capture_output=True)

    migrate("upgrade", "head")
    migrate("downgrade", "0047_pr_free_text")
    engine = create_async_engine(URL)
    sessions = async_sessionmaker(engine, expire_on_commit=False)
    suffix = uuid4().hex[:6]
    actor_id, head_id = f"a{suffix}", f"h{suffix}"
    supplier_a, supplier_b = f"sa{suffix}", f"sb{suffix}"
    product_codes = [f"p{i}{suffix}" for i in range(3)]
    customer, plant_code = f"c{suffix}", suffix[:5]
    today = date(2026, 12, 1)
    async with sessions() as db:
        for identifier, access, department in [
            (actor_id, AccessLevel.administrator, None),
            (head_id, AccessLevel.head, "PURCHASING"),
        ]:
            db.add(
                User(
                    id=identifier,
                    first_name="Supplier test",
                    last_name="User",
                    email=f"{identifier}@example.com",
                    gender=Gender.male,
                    role="Test",
                    access_level=access,
                    department_code=department,
                    ktp_number=identifier,
                    password_hash="test-not-a-login",
                )
            )
        for code in [customer, supplier_a, supplier_b]:
            db.add(
                Corporation(
                    code=code,
                    name=code,
                    address="Test address",
                    phone_number="1",
                    contact_person_name="Test",
                    contact_person_phone="1",
                    npwp=code,
                    is_customer=code == customer,
                    is_supplier=code != customer,
                )
            )
        await db.flush()
        for code in product_codes:
            db.add(
                Product(
                    code=code,
                    customer_code=customer,
                    supplier_code=supplier_a,
                    part_name=code,
                    part_no=code,
                    description="Test part",
                    gross_weight=1,
                    nett_weight=1,
                )
            )
        db.add(Plant(code=plant_code, name="Test", full_address="Test"))
        await db.commit()
    await engine.dispose()
    migrate("upgrade", "head")
    try:
        async with sessions() as db:
            admin = await db.get(User, actor_id)
            head = await db.get(User, head_id)
            assert (
                await db.scalar(
                    select(func.count())
                    .select_from(ProductSupplier)
                    .where(ProductSupplier.product_code.in_(product_codes))
                )
                == 3
            )
            for code in product_codes:
                await master_data.update_product(
                    code, ProductUpdate(supplier_codes=[supplier_a, supplier_b], supplier_code=supplier_a), db, admin
                )
            # Legacy update changes primary without erasing secondary membership.
            result = await master_data.update_product(
                product_codes[0], ProductUpdate(supplier_code=supplier_b), db, admin
            )
            assert set(result.supplier_codes) == {supplier_a, supplier_b}
            for supplier in [supplier_a, supplier_b]:
                page = await master_data.list_products(
                    page=1,
                    size=1,
                    search=None,
                    supplier_code=supplier,
                    customer_code=customer,
                    db=db,
                    current_user=admin,
                )
                assert page.total == 3 and len(page.items) == 1
            so = SalesOrder(
                sales_order_number=f"SO-{suffix}",
                po_receipt_date=today,
                customer_po_date=today,
                customer_po_number="CUSTOMER-PO",
                customer_code=customer,
                customer_name=customer,
                bill_to_address="Test",
                bill_to_phone="1",
                ship_to_name="Test",
                ship_to_address="Test",
                ship_to_contact_person="Test",
                ship_to_phone="1",
                delivery_date=today,
                order_type=SalesOrderType.mass_pro,
                subtotal=30,
                grand_total=30,
                status=SalesOrderStatus.approved,
                department_code="SALES",
                created_by=actor_id,
                items=[
                    SalesOrderItem(
                        line_number=i + 1,
                        product_code=code,
                        part_name=code,
                        part_no=code,
                        description="Test",
                        quantity_grams=10,
                        unit="pcs",
                        unit_price=1,
                        amount=10,
                    )
                    for i, code in enumerate(product_codes)
                ],
            )
            db.add(so)
            await db.flush()
            for line in so.items:
                db.add(
                    SalesOrderMaterialAllocation(
                        sales_order_item_id=line.id,
                        material_product_code=line.product_code,
                        required_quantity=10,
                        received_quantity=0,
                        unit="pcs",
                    )
                )
            pr = PurchaseRequest(
                request_number=f"PR-{suffix}",
                request_date=today,
                sales_order_number=so.sales_order_number,
                requested_delivery_date=today,
                delivery_plant_code=plant_code,
                created_by=actor_id,
                items=[
                    PurchaseRequestItem(
                        line_number=i + 1,
                        product_code=line.product_code,
                        sales_order_item_id=line.id,
                        part_name=line.part_name,
                        part_no=line.part_no,
                        description="Test",
                        quantity=10,
                        unit="pcs",
                    )
                    for i, line in enumerate(so.items)
                ],
            )
            db.add(pr)
            storage = WarehouseStorage(
                code=f"ws{suffix}", name="Receiving", plant_code=plant_code, storage_type=StorageType.general
            )
            db.add(storage)
            await db.flush()
            location = StorageLocation(
                code=f"loc{suffix}", name="Receiving", plant_code=plant_code, storage_code=storage.code
            )
            db.add(location)
            await db.commit()
            selection = [supplier_b, supplier_a, supplier_b]
            approved = await purchase_requests.approve(
                pr.request_number,
                PurchaseRequestApproval(
                    items=[
                        {"item_id": line.id, "approved": True, "supplier_code": selection[i]}
                        for i, line in enumerate(pr.items)
                    ]
                ),
                db,
                head,
            )
            assert [line.supplier_code for line in approved.items] == selection
            orders = (
                await db.scalars(select(PurchaseOrder).where(PurchaseOrder.sales_order_number == so.sales_order_number))
            ).all()
            assert len(orders) == 2
            assert {order.supplier_code: len(order.items) for order in orders} == {supplier_a: 1, supplier_b: 2}
            with pytest.raises(HTTPException) as duplicate:
                await purchase_requests.approve(pr.request_number, None, db, head)
            assert duplicate.value.status_code == 409
            # Supplier B is deactivated AFTER approval; existing PO remains receivable.
            await master_data.update_product(
                product_codes[0], ProductUpdate(supplier_codes=[supplier_a], supplier_code=supplier_a), db, admin
            )
            assert not await supplier_allowed(db, product_codes[0], supplier_b)
            po = next(order for order in orders if order.supplier_code == supplier_b)
            po_line = next(line for line in po.items if line.product_code == product_codes[0])
            source = await receiving.list_receiving_source_items(
                source_type=None,
                source_code=supplier_b,
                document_type="purchase_order",
                customer_code=None,
                db=db,
                current_user=admin,
            )
            assert po_line.id in [line.item_id for line in source.items]
            common = dict(
                receipt_date=today,
                source_type="customer",
                source_code=supplier_b,
                document_type="purchase_order",
                source_document_item_id=po_line.id,
                lot_number=f"lot{suffix}",
                plant_code=plant_code,
                storage_location_code=location.code,
            )
            first = await receiving.create_receiving(ReceivingCreate(**common, quantity_grams=4), db, admin)
            second = await receiving.create_receiving(ReceivingCreate(**common, quantity_grams=6), db, admin)
            first_record = await db.get(ReceivingRecord, first.receipt_number)
            second_record = await db.get(ReceivingRecord, second.receipt_number)
            assert first_record.lot_id == second_record.lot_id
            assert po_line.received_quantity == Decimal("10")
            with pytest.raises(HTTPException):
                await receiving.create_receiving(ReceivingCreate(**common, quantity_grams=1), db, admin)
            await receiving.reverse_receiving(
                second.receipt_number, ReceivingReversal(reason="Test reversal"), db, admin
            )
            assert po_line.received_quantity == Decimal("4")
            lot = await db.get(ProductLot, first_record.lot_id)
            assert lot.current_quantity_grams == Decimal("4")
            history = await master_data.product_supplier_history(product_codes[0], db, admin)
            assert history[0]["after"]["supplier_codes"] == [supplier_a]
            assert po.supplier_code == supplier_b
    finally:
        await engine.dispose()
