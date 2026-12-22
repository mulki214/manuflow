from datetime import date
from decimal import Decimal

from app.routers.analytics import (
    delivered_delivery_report_row,
    product_stock_report_rows,
    stock_report_rows,
    wip_tracking_row,
)


def test_delivered_delivery_report_row_has_requested_columns_and_unit_aware_quantity() -> None:
    record = delivered_delivery_report_row(
        delivery_date=date(2026, 12, 18),
        customer_name="PT Sample",
        customer_po_no="CPO-001",
        product_code="P-01",
        part_no="PN-01",
        part_name="Bracket",
        description="Steel bracket",
        lot_no="LOT-001",
        quantity=Decimal("12"),
        unit="pcs",
        vehicle_number="B 1234 CD",
        driver_name="Driver Sample",
    )

    assert list(record) == [
        "delivery_date",
        "customer_name",
        "customer_po_no",
        "product_description",
        "lot_no",
        "qty_delivery",
        "no_mobil",
        "driver",
    ]
    assert record["product_description"] == "P-01 — PN-01 — Bracket — Steel bracket"
    assert record["qty_delivery"] == "12 pcs"


def test_delivered_delivery_report_row_handles_missing_customer_po_and_vehicle() -> None:
    record = delivered_delivery_report_row(
        delivery_date=date(2026, 12, 18),
        customer_name="PT Sample",
        customer_po_no=None,
        product_code="P-01",
        part_no="",
        part_name="Bracket",
        description="",
        lot_no="LOT-001",
        quantity=Decimal("1.250"),
        unit="kg",
        vehicle_number=None,
        driver_name=None,
    )

    assert record["customer_po_no"] == "-"
    assert record["no_mobil"] == "-"
    assert record["driver"] == "-"
    assert record["qty_delivery"] == "1.25 kg"


def test_stock_report_rows_include_names_and_descriptions_for_code_references() -> None:
    records = stock_report_rows(
        [
            (
                "PRD-01",
                "Part A",
                "Part A Description",
                "LOT-001",
                "PLT-01",
                "Plant One",
                "LOC-01",
                "Main Rack",
                "Raw material storage",
                "pcs",
                Decimal("12"),
            )
        ]
    )

    assert records == [
        {
            "record_type": "Warehouse Stock",
            "product_code": "PRD-01",
            "product_name": "Part A",
            "product_description": "Part A Description",
            "lot_number": "LOT-001",
            "lot_segment_code": "-",
            "quantity_basis": "On hand",
            "status": "In Stock",
            "process_code": "-",
            "process_name": "-",
            "plant_code": "PLT-01",
            "plant_name": "Plant One",
            "current_location": "Main Rack",
            "storage_location_code": "LOC-01",
            "storage_location_name": "Main Rack",
            "storage_location_description": "Raw material storage",
            "unit": "pcs",
            "quantity": Decimal("12"),
            "reference_number": "-",
            "open_output_quantity": None,
            "output_unit": None,
        }
    ]


def test_wip_tracking_row_keeps_segment_stage_location_and_unit_explicit() -> None:
    record = wip_tracking_row(
        record_type="Production WIP",
        product_code="PRD-01",
        product_name="Part A",
        product_description="Part A Description",
        lot_number="LOT-001",
        lot_segment_code="LOT-001-OP1-G12",
        quantity_basis="Current WIP",
        status="Queued",
        process_code="OP2",
        process_name="Machining",
        plant_code="PLT-02",
        plant_name="Plant Two",
        current_location="Production WIP",
        unit="pcs",
        quantity=Decimal("7"),
        reference_number="TR-001",
    )

    assert record["lot_number"] == "LOT-001"
    assert record["lot_segment_code"] == "LOT-001-OP1-G12"
    assert record["status"] == "Queued"
    assert record["process_name"] == "Machining"
    assert record["quantity"] == Decimal("7")
    assert record["unit"] == "pcs"
    assert record["storage_location_name"] == "-"


def test_subcontract_tracking_row_keeps_input_and_expected_output_units_separate() -> None:
    record = wip_tracking_row(
        record_type="Subcontract WIP",
        product_code="MAT-01",
        product_name="Material A",
        product_description="Material description",
        lot_number="LOT-002",
        lot_segment_code="LOT-002-OP1-G3",
        quantity_basis="Input dispatched",
        status="Partially Returned",
        process_code="OP2",
        process_name="Finishing",
        plant_code="PLT-01",
        plant_name="Plant One",
        current_location="Vendor One",
        unit="bar",
        quantity=Decimal("1"),
        reference_number="SCD-001",
        open_output_quantity=Decimal("9"),
        output_unit="pcs",
    )

    assert record["quantity"] == Decimal("1")
    assert record["unit"] == "bar"
    assert record["open_output_quantity"] == Decimal("9")
    assert record["output_unit"] == "pcs"


def test_product_stock_summary_keeps_units_separate_and_includes_zero_stock_products() -> None:
    records = product_stock_report_rows(
        [
            (
                "PRD-01",
                "Part A",
                "A-001",
                "Part A Description",
                "raw_material",
                "external_supplier",
                "pcs",
                2,
                Decimal("12"),
            ),
            (
                "PRD-02",
                "Part B",
                "B-001",
                "Part B Description",
                "finished_good",
                "manufactured_internally",
                None,
                0,
                Decimal("0"),
            ),
        ]
    )

    assert records[0]["unit"] == "pcs"
    assert records[0]["stock_on_hand"] == Decimal("12")
    assert records[1]["unit"] == "-"
    assert records[1]["active_lot_count"] == 0
    assert records[1]["stock_on_hand"] == Decimal("0")
