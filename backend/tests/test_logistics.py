from datetime import date, datetime

import pytest

from app.document_services import delivery_note_pdf_bytes
from app.logistics_services import format_document_number
from app.master_data_services import reconcile_bom_items
from app.middleware import is_delivery_path, is_finish_good_path
from app.models import (
    BillOfMaterialItem,
    Delivery,
    DeliveryLine,
    DeliveryStatus,
    FinishGoodReceipt,
    FinishGoodStatus,
)
from app.routers.logistics import delivery_lines, delivery_response, delivery_router, finish_response, finish_router
from app.schemas import BillOfMaterialReplace, BomItemInput, DeliveryBatchCreate, DeliveryConfirm


def test_logistics_document_numbers_use_daily_sequences() -> None:
    assert format_document_number("FG", date(2026, 8, 21), 0) == "FG-210826-000"
    assert format_document_number("DLV", date(2026, 8, 21), 999) == "DLV-210826-999"
    with pytest.raises(ValueError):
        format_document_number("DLV", date(2026, 8, 21), 1000)


def test_logistics_paths_are_segment_safe() -> None:
    assert is_finish_good_path("/api/v1/finish-goods/queue")
    assert is_delivery_path("/api/v1/delivery")
    assert not is_delivery_path("/api/v1/delivery-report")


def test_delivery_response_only_allows_reversing_posted_records() -> None:
    record = Delivery(
        delivery_number="DLV-210826-000",
        delivery_date=date(2026, 8, 21),
        sales_order_item_id=1,
        sales_order_number="SO-001",
        customer_name="Customer A",
        product_code="FG-001",
        lot_id=10,
        lot_number="LOT-1",
        quantity=10,
        unit="pcs",
        notes="",
        status=DeliveryStatus.posted,
        performed_by="USR-001",
        created_at=datetime(2026, 8, 21),
    )

    assert delivery_response(record).can_reverse is True
    assert delivery_response(record).status == "delivered"
    assert delivery_response(record).can_confirm_delivery is False
    record.status = DeliveryStatus.reversed
    assert delivery_response(record).can_reverse is False


async def test_delivery_lines_returns_orm_models_not_sqlalchemy_rows() -> None:
    record = Delivery(
        delivery_number="DLV-210826-000",
        delivery_date=date(2026, 8, 21),
        sales_order_item_id=1,
        sales_order_number="SO-001",
        customer_name="Customer A",
        product_code="FG-001",
        lot_id=10,
        lot_number="LOT-1",
        quantity=10,
        unit="pcs",
        notes="",
        status=DeliveryStatus.dispatched,
        performed_by="USR-001",
        created_at=datetime(2026, 8, 21),
    )
    line = DeliveryLine(
        delivery_number=record.delivery_number,
        sales_order_item_id=1,
        lot_id=10,
        product_code="FG-001",
        lot_number="LOT-1",
        quantity=10,
        unit="pcs",
    )

    class Result:
        def scalars(self):
            return self

        def all(self):
            return [line]

    class Session:
        async def execute(self, statement):
            return Result()

    lines = await delivery_lines(Session(), record)
    assert lines == [line]
    assert delivery_response(record, lines).lines[0].product_code == "FG-001"


def test_finish_good_response_only_allows_reversing_posted_receipts() -> None:
    receipt = FinishGoodReceipt(
        receipt_number="FG-210826-000",
        receipt_date=date(2026, 8, 21),
        source_wip_job_id=1,
        product_code="FG-001",
        lot_number="LOT-1",
        lot_segment_code="LOT-1-01",
        quantity=10,
        unit="pcs",
        plant_code="PL001",
        storage_location_code="LOC-001",
        lot_id=1,
        status=FinishGoodStatus.posted,
        notes="",
        performed_by="USR-001",
        created_at=datetime(2026, 8, 21),
    )

    assert finish_response(receipt).can_reverse is True
    receipt.status = FinishGoodStatus.reversed
    assert finish_response(receipt).can_reverse is False


def test_bill_of_material_rejects_duplicate_material_products() -> None:
    with pytest.raises(ValueError, match="same material"):
        BillOfMaterialReplace(
            items=[
                BomItemInput(material_product_code="MAT-001", quantity=1, unit="pcs"),
                BomItemInput(material_product_code="MAT-001", quantity=2, unit="pcs"),
            ]
        )


def test_bill_of_material_rejects_fractional_discrete_quantity() -> None:
    with pytest.raises(ValueError, match="whole number"):
        BomItemInput(material_product_code="MAT-001", quantity="1.5", unit="pcs")


def test_bill_of_material_rejects_fractional_discrete_batch_output() -> None:
    with pytest.raises(ValueError, match="whole number"):
        BillOfMaterialReplace(output_quantity="1.5", output_unit="pcs", items=[])


def test_bill_of_material_update_reuses_existing_material_row() -> None:
    existing = BillOfMaterialItem(
        id=21,
        finished_product_code="SP003",
        material_product_code="H",
        quantity=1,
        unit="bar",
        is_active=True,
    )
    requested = [BomItemInput(material_product_code="H", quantity=1, unit="bar")]

    additions, removals = reconcile_bom_items("SP003", [existing], requested)

    assert additions == []
    assert removals == []
    assert existing.id == 21
    assert existing.quantity == 1
    assert existing.unit == "bar"


def test_bill_of_material_reconcile_only_inserts_new_and_removes_omitted_rows() -> None:
    existing = BillOfMaterialItem(
        id=21,
        finished_product_code="SP003",
        material_product_code="H",
        quantity=1,
        unit="bar",
        is_active=True,
    )
    requested = [BomItemInput(material_product_code="NEW", quantity=2, unit="pcs")]

    additions, removals = reconcile_bom_items("SP003", [existing], requested)

    assert [(row.material_product_code, row.quantity, row.unit) for row in additions] == [("NEW", 2, "pcs")]
    assert removals == [existing]


def test_finish_good_and_delivery_routes_expose_the_required_lifecycle_actions() -> None:
    finish_routes = {
        (route.path, method) for route in finish_router.routes for method in getattr(route, "methods", set())
    }
    delivery_routes = {
        (route.path, method) for route in delivery_router.routes for method in getattr(route, "methods", set())
    }
    assert ("/finish-goods/queue", "GET") in finish_routes
    assert ("/finish-goods/queue/{job_id}/post", "POST") in finish_routes
    assert ("/finish-goods/{receipt_number}/reverse", "POST") in finish_routes
    assert ("/delivery/lookup/sales-order-items", "GET") in delivery_routes
    assert ("/delivery/lookup/finish-good-lots", "GET") in delivery_routes
    assert ("/delivery/batch", "POST") in delivery_routes
    assert ("/delivery/{delivery_number_value}", "GET") in delivery_routes
    assert ("/delivery/{delivery_number_value}/pdf", "GET") in delivery_routes
    assert ("/delivery/{delivery_number_value}/deliver", "POST") in delivery_routes
    assert ("/delivery/{delivery_number_value}/reverse", "POST") in delivery_routes


def test_delivery_batch_rejects_duplicate_item_and_lot() -> None:
    with pytest.raises(ValueError, match="can only appear once"):
        DeliveryBatchCreate.model_validate(
            {
                "delivery_date": "2026-08-21",
                "driver_name": "Driver A",
                "lines": [
                    {"sales_order_item_id": 1, "lot_id": 5, "quantity": 1},
                    {"sales_order_item_id": 1, "lot_id": 5, "quantity": 2},
                ],
            }
        )


def test_delivery_confirmation_accepts_optional_notes() -> None:
    assert DeliveryConfirm(notes="Received by customer").notes == "Received by customer"


def test_delivery_note_pdf_contains_a_delivery_document() -> None:
    from types import SimpleNamespace

    document = delivery_note_pdf_bytes(
        SimpleNamespace(
            delivery_number="DLV-210826-000",
            delivery_date=date(2026, 8, 21),
            sales_order_number="SO-001",
            customer_po_number="CPO-2026-001",
            customer_name="Customer A",
            ship_to_name="Customer Warehouse",
            ship_to_address="Industrial Estate",
            ship_to_contact="Receiver — 0812",
            vehicle_number="B 1234 ABC",
            transportation_name="Truck",
            driver_name="Driver A",
            status_label="Dispatched",
            notes="Handle carefully",
            prepared_by_name="Warehouse Staff",
            lines=[
                SimpleNamespace(
                    product_code="FG-001",
                    description="Finished Product",
                    lot_number="LOT-1",
                    quantity=10,
                    unit="pcs",
                )
            ],
        )
    )
    assert document.startswith(b"%PDF")
    assert len(document) > 1000


def test_delivery_note_pdf_accepts_missing_customer_po_reference() -> None:
    from types import SimpleNamespace

    document = delivery_note_pdf_bytes(
        SimpleNamespace(
            delivery_number="DLV-210826-001",
            delivery_date=date(2026, 8, 21),
            sales_order_number="SO-001",
            customer_po_number=None,
            customer_name="Customer A",
            ship_to_name="Customer Warehouse",
            ship_to_address="Industrial Estate",
            ship_to_contact="Receiver",
            vehicle_number=None,
            transportation_name=None,
            driver_name=None,
            status_label="Dispatched",
            notes="",
            prepared_by_name="Warehouse Staff",
            lines=[],
        )
    )
    assert document.startswith(b"%PDF")


def test_delivery_note_metadata_places_so_customer_po_and_vehicle_on_right(monkeypatch) -> None:
    from types import SimpleNamespace

    captured: dict[str, object] = {}

    def capture_layout(**kwargs):
        captured.update(kwargs)
        return b"%PDF sample"

    monkeypatch.setattr("app.document_services._compact_delivery_note_pdf", capture_layout)
    delivery_note_pdf_bytes(
        SimpleNamespace(
            delivery_number="DLV-TEST",
            delivery_date=date(2026, 8, 21),
            sales_order_number="SO-001",
            customer_po_number="CPO-001",
            customer_name="Customer A",
            ship_to_name="Customer Warehouse",
            ship_to_address="Industrial Estate",
            ship_to_contact="Receiver",
            vehicle_number="B 1234 ABC",
            transportation_name="Truck",
            driver_name="Driver A",
            status_label="Dispatched",
            notes="",
            prepared_by_name="Warehouse Staff",
            lines=[],
        )
    )

    details = captured["details"]
    assert details[:6] == [
        ("Date / Status", "21/08/2026 / Dispatched"),
        ("Customer PO", "CPO-001"),
        ("Contact", "Receiver"),
        ("SO", "SO-001"),
        ("Driver", "Driver A"),
        ("Vehicle / Carrier", "B 1234 ABC / Truck"),
    ]


def test_delivery_note_pdf_uses_portrait_a4_and_places_two_slips_on_one_sheet() -> None:
    from types import SimpleNamespace

    lines = [
        SimpleNamespace(
            product_code=f"FG-{index:02}",
            description=f"Product {index}",
            lot_number=f"LOT-{index}",
            quantity=index,
            unit="pcs",
        )
        for index in range(1, 10)
    ]
    document = delivery_note_pdf_bytes(
        SimpleNamespace(
            delivery_number="DLV-TEST",
            delivery_date=date(2026, 12, 10),
            sales_order_number="SO-TEST",
            customer_po_number="CUSTOMER-PO-TEST",
            customer_name="Customer",
            ship_to_name="Warehouse",
            ship_to_address="Long customer address",
            ship_to_contact="Receiver",
            vehicle_number="B 1234 ABC",
            transportation_name="Truck",
            driver_name="Driver",
            status_label="Dispatched",
            notes="",
            prepared_by_name="Warehouse Staff",
            lines=lines,
        )
    )

    assert document.startswith(b"%PDF")
    # Nine products make two half-page slips, but still fit on one A4 sheet.
    assert b"/Count 1" in document
    assert b"/MediaBox [ 0 0 595.2756 841.8898 ]" in document


def test_compact_delivery_note_pdf_uses_dot_matrix_readable_typography(monkeypatch) -> None:
    from reportlab.lib.pagesizes import A4
    from reportlab.lib.units import mm
    from reportlab.pdfbase.pdfmetrics import stringWidth
    from reportlab.pdfgen import canvas as reportlab_canvas

    from app.document_services import _compact_delivery_note_pdf

    original_canvas = reportlab_canvas.Canvas
    font_sizes: list[float] = []
    line_widths: list[float] = []
    drawn_strings: list[str] = []
    positioned_strings: list[tuple[float, str]] = []
    vertical_strings: list[tuple[float, str]] = []
    centered_strings: list[tuple[float, str]] = []
    rectangles: list[tuple[float, float, float, float]] = []

    class TrackingCanvas:
        def __init__(self, *args, **kwargs) -> None:
            self._canvas = original_canvas(*args, **kwargs)

        def __getattr__(self, name):
            return getattr(self._canvas, name)

        def setFont(self, font_name, font_size, *args, **kwargs):
            font_sizes.append(font_size)
            return self._canvas.setFont(font_name, font_size, *args, **kwargs)

        def setLineWidth(self, line_width):
            line_widths.append(line_width)
            return self._canvas.setLineWidth(line_width)

        def drawString(self, x, y, text, *args, **kwargs):
            drawn_strings.append(text)
            positioned_strings.append((x, text))
            vertical_strings.append((y, text))
            return self._canvas.drawString(x, y, text, *args, **kwargs)

        def drawCentredString(self, x, y, text, *args, **kwargs):
            centered_strings.append((y, text))
            return self._canvas.drawCentredString(x, y, text, *args, **kwargs)

        def rect(self, x, y, width, height, *args, **kwargs):
            rectangles.append((x, y, width, height))
            return self._canvas.rect(x, y, width, height, *args, **kwargs)

    monkeypatch.setattr(reportlab_canvas, "Canvas", TrackingCanvas)
    document = _compact_delivery_note_pdf(
        title="DELIVERY NOTE",
        number="DLV-TEST",
        details=[
            ("Date / Status", "12/12/2026 / Dispatched"),
            ("SO / Customer PO", "SO-001 / CUSTOMER-PO-001"),
            ("Customer / Ship To", "Customer Name / Receiving Warehouse"),
            (
                "Address",
                "A long address that should wrap across the full available width without shortening any part "
                "including the final postal code 41361 FULL ADDRESS END",
            ),
            ("Contact", "Receiver Name"),
            ("Vehicle / Carrier", "B 1234 ABC / Truck"),
            ("Driver", "Driver Name"),
        ],
        lines=[
            {
                "product": f"Product {index} - Long description",
                "lot": f"LOT-{index}-WITH-AN-UNBROKEN-LONG-SEGMENT-00000000000000000000",
                "quantity": "10 pcs",
            }
            for index in range(1, 9)
        ],
        signatures=[("Prepared By", "Staff"), ("Driver", "Driver"), ("Received By", "Name / Signature / Date")],
        notes="Dot-matrix readability test",
    )

    assert document.startswith(b"%PDF")
    assert 14 in font_sizes  # Larger bold document title.
    assert 10 in font_sizes  # Larger table type, with content-fit row heights.
    assert 0.8 in line_widths  # Stronger rules for continuous-form printing.
    assert "NO." in drawn_strings
    assert "QTY" in drawn_strings
    assert "UNIT" in drawn_strings
    assert "PCS" in drawn_strings
    assert not any(text == "..." for text in drawn_strings)
    assert "41361 FULL ADDRESS END" in " ".join(drawn_strings)
    customer_label_x = next(x for x, text in positioned_strings if text == "CUSTOMER / SHIP TO:")
    customer_value_x = next(x for x, text in positioned_strings if text.startswith("Customer Name"))
    assert customer_value_x >= customer_label_x + stringWidth("CUSTOMER / SHIP TO:", "Helvetica-Bold", 8)
    notes_y = next(y for y, text in vertical_strings if text == "NOTES:")
    signature_title_y = next(y for y, text in centered_strings if text == "PREPARED BY")
    assert notes_y > signature_title_y + 10
    table_x, _, table_width, _ = rectangles[0]
    assert abs(table_x - 8.5 * mm) < 0.1
    assert abs(table_x + table_width - (A4[0] - 10.5 * mm)) < 0.1


def test_delivery_note_pdf_leaves_lower_half_blank_when_only_one_slip_is_needed() -> None:
    from app.document_services import _delivery_note_sheets

    lines = [{"product": f"Product {index}", "lot": f"LOT-{index}", "quantity": "1 pcs"} for index in range(1, 9)]

    sheets = _delivery_note_sheets(lines)

    assert len(sheets) == 1
    assert len(sheets[0][0]) == 8
    assert sheets[0][1] is None


def test_delivery_note_pdf_starts_a_second_sheet_after_sixteen_products() -> None:
    from types import SimpleNamespace

    lines = [
        SimpleNamespace(
            product_code=f"FG-{index:02}",
            description=f"Product {index}",
            lot_number=f"LOT-{index}",
            quantity=index,
            unit="pcs",
        )
        for index in range(1, 18)
    ]
    document = delivery_note_pdf_bytes(
        SimpleNamespace(
            delivery_number="DLV-TEST-17",
            delivery_date=date(2026, 12, 10),
            sales_order_number="SO-TEST",
            customer_po_number="CUSTOMER-PO-TEST",
            customer_name="Customer",
            ship_to_name="Warehouse",
            ship_to_address="Long customer address",
            ship_to_contact="Receiver",
            vehicle_number="B 1234 ABC",
            transportation_name="Truck",
            driver_name="Driver",
            status_label="Dispatched",
            notes="",
            prepared_by_name="Warehouse Staff",
            lines=lines,
        )
    )

    # 17 products form three slips (8 + 8 + 1) across two physical A4 sheets.
    assert b"/Count 2" in document


def test_delivery_batch_accepts_an_excess_reason() -> None:
    batch = DeliveryBatchCreate.model_validate(
        {
            "delivery_date": "2026-08-21",
            "driver_name": "Driver A",
            "excess_reason": "Customer requested the additional stock",
            "lines": [{"sales_order_item_id": 1, "lot_id": 5, "quantity": 1}],
        }
    )
    assert batch.excess_reason == "Customer requested the additional stock"
