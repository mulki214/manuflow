from datetime import date
from decimal import Decimal
from types import SimpleNamespace

import pytest
from fastapi import HTTPException
from pydantic import ValidationError
from sqlalchemy.dialects import postgresql

from app.middleware import is_sales_order_path
from app.models import AccessLevel, ReceivingStatus, SalesOrderStatus
from app.module_permissions import ensure_department_head, resolve_department_access
from app.routers.sales_orders import detach_reversed_receiving_history, has_sales_order_downstream_activity
from app.sales_order_services import (
    bom_would_create_cycle,
    calculate_sales_line_amount,
    calculate_sales_total,
    ensure_sales_waiting_review,
    expand_bom_leaf_requirements,
    format_sales_order_number,
    sales_order_deletion_allowed,
    sales_order_receiving_requirements,
)
from app.schemas import SalesOrderCreate


def user(user_id: str = "130826000", active: bool = True) -> SimpleNamespace:
    return SimpleNamespace(
        id=user_id,
        is_active=active,
        access_level=AccessLevel.staff,
    )


def department(pic: str | None, head: str | None) -> SimpleNamespace:
    return SimpleNamespace(pic_user_id=pic, head_user_id=head)


def valid_order_data() -> dict:
    return {
        "po_receipt_date": date(2026, 8, 13),
        "customer_po_date": date(2026, 8, 12),
        "customer_po_number": "CPO-001",
        "customer_code": "CUS",
        "delivery_date": date(2026, 8, 20),
        "order_type": "regular",
        "items": [
            {
                "product_code": "PRD",
                "quantity_grams": Decimal("1000.000"),
                "unit_price": Decimal("2.5555"),
            }
        ],
    }


def test_sales_order_middleware_path_match_is_segment_safe() -> None:
    assert is_sales_order_path("/api/v1/sales-orders")
    assert is_sales_order_path("/api/v1/sales-orders/SO-130826-000")
    assert not is_sales_order_path("/api/v1/sales-orders-report")


def test_sales_pic_and_head_access_but_only_head_reviews() -> None:
    pic = resolve_department_access(user("PIC"), department("PIC", "HEAD"))
    head = resolve_department_access(user("HEAD"), department("PIC", "HEAD"))
    outsider = resolve_department_access(user("OTHER"), department("PIC", "HEAD"))

    assert pic.can_access and not pic.can_review
    assert head.can_access and head.can_review
    assert not outsider.can_access
    with pytest.raises(HTTPException) as error:
        ensure_department_head(pic, "Sales")
    assert error.value.status_code == 403


def test_sales_order_number_and_decimal_total() -> None:
    assert format_sales_order_number(date(2026, 8, 13), 0) == "SO-130826-000"
    first = calculate_sales_line_amount(Decimal("1000.000"), Decimal("2.5555"))
    second = calculate_sales_line_amount(Decimal("250.000"), Decimal("1.2000"))
    assert first == Decimal("2555.50")
    assert calculate_sales_total([first, second]) == Decimal("2855.50")


def test_sales_order_terminal_status_is_read_only() -> None:
    ensure_sales_waiting_review(SalesOrderStatus.waiting_review)
    for terminal_status in (SalesOrderStatus.approved, SalesOrderStatus.rejected):
        with pytest.raises(HTTPException) as error:
            ensure_sales_waiting_review(terminal_status)
        assert error.value.status_code == 409


def test_sales_head_can_delete_approved_order_only_before_downstream_activity() -> None:
    assert sales_order_deletion_allowed(
        SalesOrderStatus.approved, is_sales_head=True, has_downstream_activity=False
    )
    assert not sales_order_deletion_allowed(
        SalesOrderStatus.approved, is_sales_head=False, has_downstream_activity=False
    )
    assert not sales_order_deletion_allowed(
        SalesOrderStatus.approved, is_sales_head=True, has_downstream_activity=True
    )
    assert sales_order_deletion_allowed(
        SalesOrderStatus.waiting_review, is_sales_head=False, has_downstream_activity=True
    )


@pytest.mark.asyncio
async def test_sales_order_downstream_check_follows_finish_good_wip_relation() -> None:
    class ScalarCapture:
        statement = None

        async def scalar(self, statement):
            self.statement = statement
            return False

    db = ScalarCapture()
    order = SimpleNamespace(sales_order_number="SO-TEST")

    assert not await has_sales_order_downstream_activity(db, order)
    sql = str(db.statement.compile(dialect=postgresql.dialect()))
    assert "finish_good_receipts" in sql
    assert "source_wip_job_id" in sql
    assert "finish_good_receipts.sales_order_number" not in sql
    assert "receivings.status" in sql
    assert "posted" in str(db.statement.compile(dialect=postgresql.dialect()).params.values())


@pytest.mark.asyncio
async def test_deleting_sales_order_detaches_only_reversed_receipt_history() -> None:
    class ExecuteCapture:
        statement = None

        async def execute(self, statement):
            self.statement = statement

    db = ExecuteCapture()
    order = SimpleNamespace(
        sales_order_number="SO-TEST",
        items=[SimpleNamespace(id=123)],
    )

    await detach_reversed_receiving_history(db, order)

    compiled = db.statement.compile(dialect=postgresql.dialect())
    sql = str(compiled)
    assert "receivings.status" in sql
    assert "sales_order_item_id" in sql
    assert "sales_order_number" in sql
    assert "material_allocation_id" in sql
    assert ReceivingStatus.reversed.value in str(compiled.params.values())


def test_sales_order_validates_dates_and_unique_products() -> None:
    invalid_date = valid_order_data()
    invalid_date["po_receipt_date"] = date(2026, 8, 11)
    with pytest.raises(ValidationError, match="receipt date"):
        SalesOrderCreate(**invalid_date)

    duplicate = valid_order_data()
    duplicate["items"] = [duplicate["items"][0], duplicate["items"][0]]
    with pytest.raises(ValidationError, match="same product"):
        SalesOrderCreate(**duplicate)


def test_sales_order_accepts_supported_order_types() -> None:
    for order_type in ("mass_pro", "job_order", "trial"):
        data = valid_order_data()
        data["order_type"] = order_type
        assert SalesOrderCreate(**data).order_type.value == order_type


def test_sales_order_maps_legacy_order_types() -> None:
    expected = {
        "regular": "mass_pro",
        "sample": "job_order",
        "replacement": "job_order",
        "trial": "trial",
    }
    for old_value, new_value in expected.items():
        data = valid_order_data()
        data["order_type"] = old_value
        assert SalesOrderCreate(**data).order_type.value == new_value


def bom(output: str, material: str, quantity: str, unit: str = "pcs") -> SimpleNamespace:
    return SimpleNamespace(
        finished_product_code=output,
        material_product_code=material,
        quantity=Decimal(quantity),
        unit=unit,
    )


def test_multilevel_bom_allocates_only_leaf_raw_materials() -> None:
    rows = [
        bom("FG-ABC", "WIP-OP2", "1"),
        bom("WIP-OP2", "WIP-OP1", "3"),
        bom("WIP-OP1", "RM-ALPHA", "2", "kg"),
    ]
    assert expand_bom_leaf_requirements("FG-ABC", Decimal("10"), rows) == [
        ("RM-ALPHA", Decimal("60"), "kg")
    ]


def test_external_raw_material_without_bom_is_directly_receivable_from_so() -> None:
    assert sales_order_receiving_requirements(
        "B002",
        Decimal("12000"),
        "pcs",
        "raw_material",
        "external_supplier",
        [],
    ) == [("B002", Decimal("12000"), "pcs")]


def test_raw_material_with_bom_keeps_leaf_material_allocation() -> None:
    rows = [bom("B002", "RM-STEEL", "2", "kg")]

    assert sales_order_receiving_requirements(
        "B002",
        Decimal("12000"),
        "pcs",
        "raw_material",
        "external_supplier",
        rows,
        bom_outputs={"B002": (Decimal("1"), "pcs")},
    ) == [("RM-STEEL", Decimal("24000"), "kg")]


def test_internal_raw_material_without_bom_does_not_create_receiving_demand() -> None:
    assert sales_order_receiving_requirements(
        "B002",
        Decimal("12000"),
        "pcs",
        "raw_material",
        "manufactured_internally",
        [],
    ) == []


def test_multi_stage_so_receives_the_so_product_not_bom_leaves() -> None:
    rows = [bom("B002", "RM-STEEL", "2", "kg")]

    assert sales_order_receiving_requirements(
        "B002",
        Decimal("12"),
        "pcs",
        "multi_stage_manufactured",
        "external_supplier",
        rows,
    ) == [("B002", Decimal("12"), "pcs")]


def test_bom_batch_yield_converts_discrete_input_to_output_units() -> None:
    rows = [bom("PRODUCT-B", "MATERIAL-A", "1", "bar")]
    outputs = {"PRODUCT-B": (Decimal("10"), "pcs")}

    assert expand_bom_leaf_requirements(
        "PRODUCT-B",
        Decimal("50"),
        rows,
        output_unit="pcs",
        bom_outputs=outputs,
    ) == [("MATERIAL-A", Decimal("5"), "bar")]


def test_bom_batch_yield_rounds_discrete_materials_up_after_calculation() -> None:
    rows = [bom("PRODUCT-B", "MATERIAL-A", "1", "bar")]

    assert expand_bom_leaf_requirements(
        "PRODUCT-B",
        Decimal("25"),
        rows,
        output_unit="pcs",
        bom_outputs={"PRODUCT-B": (Decimal("10"), "pcs")},
    ) == [("MATERIAL-A", Decimal("3"), "bar")]


def test_bom_batch_yield_supports_pail_to_gram() -> None:
    assert expand_bom_leaf_requirements(
        "PRODUCT-F",
        Decimal("750"),
        [bom("PRODUCT-F", "CHEMICAL", "1", "pail")],
        output_unit="gram",
        bom_outputs={"PRODUCT-F": (Decimal("500"), "gram")},
    ) == [("CHEMICAL", Decimal("2"), "pail")]


def test_bom_batch_yield_rejects_a_mismatched_output_unit() -> None:
    with pytest.raises(ValueError, match="output unit"):
        expand_bom_leaf_requirements(
            "PRODUCT-B",
            Decimal("10"),
            [bom("PRODUCT-B", "MATERIAL-A", "1", "bar")],
            output_unit="kg",
            bom_outputs={"PRODUCT-B": (Decimal("10"), "pcs")},
        )


def test_bom_cycle_is_detected_before_saving_wip_bom() -> None:
    rows = [bom("WIP-OP2", "WIP-OP1", "1")]

    assert bom_would_create_cycle("WIP-OP1", ["WIP-OP2"], rows) is True
