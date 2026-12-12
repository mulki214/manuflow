from datetime import datetime
from decimal import Decimal
from html import escape
from io import BytesIO
from typing import Any

import jwt
from openpyxl import Workbook

from app.config import settings

_DISCRETE_UNITS = {"pcs", "bar", "pail"}


def format_document_quantity(value: Any, unit: str | None) -> str:
    """Format quantities consistently with the application UI."""
    numeric = Decimal(str(value))
    if unit in _DISCRETE_UNITS:
        return f"{numeric:,.0f}"
    return f"{numeric:,.3f}".rstrip("0").rstrip(".")


def _pdf_styles(styles: Any) -> tuple[Any, Any, Any, Any]:
    """Shared, wrapping-safe cell styles for every printable document."""
    from reportlab.lib import colors
    from reportlab.lib.enums import TA_LEFT, TA_RIGHT
    from reportlab.lib.styles import ParagraphStyle

    cell = ParagraphStyle("document-cell", parent=styles["BodyText"], fontSize=8, leading=10, wordWrap="CJK")
    label = ParagraphStyle("document-label", parent=cell, fontName="Helvetica-Bold")
    header = ParagraphStyle(
        "document-header", parent=cell, fontName="Helvetica-Bold", textColor=colors.white, alignment=TA_LEFT
    )
    right = ParagraphStyle("document-right", parent=cell, alignment=TA_RIGHT)
    return cell, label, header, right


def _pdf_text(value: Any, style: Any) -> Any:
    """Make every external value wrap inside its table cell and escape markup."""
    from reportlab.platypus import Paragraph

    if hasattr(value, "wrap"):
        return value
    text = "-" if value is None or str(value).strip() == "" else str(value)
    return Paragraph(escape(text).replace("\n", "<br/>"), style)


def _pdf_table(
    document: Any,
    rows: list[list[Any]],
    widths: list[float],
    cell_style: Any,
    *,
    header_style: Any | None = None,
    label_style: Any | None = None,
    metadata: bool = False,
    numeric_columns: tuple[int, ...] = (),
    repeat_rows: int = 0,
) -> Any:
    """A table that always fits printable width and wraps long content safely."""
    from reportlab.lib import colors
    from reportlab.platypus import Table

    scale = document.width / sum(widths)
    fitted_widths = [width * scale for width in widths]
    converted: list[list[Any]] = []
    for row_index, row in enumerate(rows):
        converted_row = []
        for column_index, value in enumerate(row):
            style = header_style if row_index == 0 and header_style is not None else cell_style
            if (
                metadata
                and row_index >= (1 if header_style is not None else 0)
                and column_index % 2 == 0
                and label_style is not None
            ):
                style = label_style
            converted_row.append(_pdf_text(value, style))
        converted.append(converted_row)
    style = [
        ("GRID", (0, 0), (-1, -1), 0.3, colors.grey),
        ("VALIGN", (0, 0), (-1, -1), "TOP"),
        ("LEFTPADDING", (0, 0), (-1, -1), 4),
        ("RIGHTPADDING", (0, 0), (-1, -1), 4),
        ("TOPPADDING", (0, 0), (-1, -1), 4),
        ("BOTTOMPADDING", (0, 0), (-1, -1), 4),
    ]
    if header_style is not None:
        style.extend(
            [("BACKGROUND", (0, 0), (-1, 0), colors.HexColor("#4F659F")), ("TEXTCOLOR", (0, 0), (-1, 0), colors.white)]
        )
    for column in numeric_columns:
        style.append(("ALIGN", (column, 1 if header_style is not None else 0), (column, -1), "RIGHT"))
    return Table(converted, repeatRows=repeat_rows, colWidths=fitted_widths, style=style, splitByRow=1)


def signed_document_payload(
    document_type: str,
    document_number: str,
    action: str,
    user_id: str,
    user_name: str,
    occurred_at: datetime,
) -> str:
    return jwt.encode(
        {
            "document_type": document_type,
            "document_number": document_number,
            "action": action,
            "user_id": user_id,
            "user_name": user_name,
            "occurred_at": occurred_at.isoformat(),
        },
        settings.jwt_secret,
        algorithm="HS256",
    )


def verify_document_payload(token: str) -> dict[str, Any]:
    return jwt.decode(token, settings.jwt_secret, algorithms=["HS256"])


def excel_bytes(title: str, headers: list[str], rows: list[list[Any]]) -> bytes:
    workbook = Workbook()
    sheet = workbook.active
    sheet.title = title[:31]
    sheet.append(headers)
    for row in rows:
        sheet.append(row)
    sheet.freeze_panes = "A2"
    sheet.auto_filter.ref = sheet.dimensions
    for column in sheet.columns:
        width = min(max(len(str(cell.value or "")) for cell in column) + 2, 45)
        sheet.column_dimensions[column[0].column_letter].width = width
    stream = BytesIO()
    workbook.save(stream)
    return stream.getvalue()


def purchase_order_pdf_bytes(order: Any) -> bytes:
    """Render a printable PO with line items and signatures below the totals."""
    import qrcode
    from reportlab.lib import colors
    from reportlab.lib.enums import TA_CENTER, TA_RIGHT
    from reportlab.lib.pagesizes import A4
    from reportlab.lib.styles import ParagraphStyle, getSampleStyleSheet
    from reportlab.lib.units import mm
    from reportlab.platypus import Image, Paragraph, SimpleDocTemplate, Spacer, Table

    stream = BytesIO()
    document = SimpleDocTemplate(
        stream,
        pagesize=A4,
        rightMargin=14 * mm,
        leftMargin=14 * mm,
        topMargin=12 * mm,
        bottomMargin=12 * mm,
        title=f"Purchase Order {order.po_number}",
    )
    styles = getSampleStyleSheet()
    cell, label, header, _ = _pdf_styles(styles)
    center = ParagraphStyle("center", parent=styles["Normal"], alignment=TA_CENTER)
    right = ParagraphStyle("right", parent=styles["Normal"], alignment=TA_RIGHT)
    order_kind_value = getattr(
        getattr(order, "order_kind", "purchase"),
        "value",
        getattr(order, "order_kind", "purchase"),
    )
    sales_order_or_purpose = getattr(order, "sales_order_number", None) or (
        "Internal / Stock" if order_kind_value == "purchase" else "-"
    )
    story = [
        Paragraph("<b>PURCHASE ORDER</b>", styles["Title"]),
        Paragraph(f"<b>{order.po_number}</b>", center),
        Spacer(1, 5 * mm),
        _pdf_table(
            document,
            [
                ["PO Date", order.po_date.strftime("%d/%m/%Y"), "Supplier", order.supplier_name],
                [
                    "Plant",
                    order.delivery_plant_name,
                    "Requested Delivery",
                    order.requested_delivery_date.strftime("%d/%m/%Y"),
                ],
                [
                    "Sales Order / Purpose",
                    sales_order_or_purpose,
                    "PO Type",
                    str(
                        getattr(
                            getattr(order, "order_kind", "purchase"), "value", getattr(order, "order_kind", "purchase")
                        )
                    )
                    .replace("_", " ")
                    .title(),
                ],
                ["Address", order.delivery_address, "Quotation", order.quotation_reference or "-"],
            ],
            [28 * mm, 55 * mm, 35 * mm, 60 * mm],
            cell,
            label_style=label,
            metadata=True,
        ),
        Spacer(1, 5 * mm),
    ]
    item_rows = [["No", "Product", "Description", "Qty", "Unit", "Price", "Amount"]]
    for item in order.items:
        item_rows.append(
            [
                item.line_number,
                item.product_code,
                item.description,
                format_document_quantity(item.quantity_grams, item.unit),
                "grams" if item.unit == "gram" else item.unit,
                f"{item.unit_price:,.2f}",
                f"{item.amount:,.2f}",
            ]
        )
    story.append(
        _pdf_table(
            document,
            item_rows,
            [9 * mm, 22 * mm, 58 * mm, 20 * mm, 17 * mm, 27 * mm, 29 * mm],
            cell,
            header_style=header,
            numeric_columns=(3, 5, 6),
            repeat_rows=1,
        )
    )
    story.extend(
        [
            Spacer(1, 4 * mm),
            Table(
                [
                    ["Subtotal", Paragraph(f"{order.currency} {order.subtotal:,.2f}", right)],
                    ["Discount", Paragraph(f"{order.currency} {order.discount_amount:,.2f}", right)],
                    [f"PPN ({order.ppn_rate}%)", Paragraph(f"{order.currency} {order.ppn_amount:,.2f}", right)],
                    [f"PPh 23 ({order.pph23_rate}%)", Paragraph(f"{order.currency} -{order.pph23_amount:,.2f}", right)],
                    [
                        Paragraph("<b>Grand Total</b>", styles["Normal"]),
                        Paragraph(f"<b>{order.currency} {order.grand_total:,.2f}</b>", right),
                    ],
                ],
                colWidths=[40 * mm, 55 * mm],
                hAlign="RIGHT",
                style=[("LINEABOVE", (0, -1), (-1, -1), 0.7, colors.black)],
            ),
            Spacer(1, 9 * mm),
        ]
    )

    def qr_image(payload: str | None) -> Any:
        if not payload:
            return Paragraph("Pending approval", center)
        image_stream = BytesIO()
        qrcode.make(payload).save(image_stream, format="PNG")
        image_stream.seek(0)
        return Image(image_stream, width=25 * mm, height=25 * mm)

    signature_rows = [
        [
            Paragraph("<b>Supplier</b>", center),
            Paragraph("<b>Created By</b>", center),
            Paragraph("<b>Approved By</b>", center),
        ],
        ["", qr_image(order.creator_qr_payload), qr_image(order.approval_qr_payload)],
        [
            Paragraph("Signature & Company Stamp", center),
            Paragraph(order.created_by_name, center),
            Paragraph(order.reviewed_by_name or "-", center),
        ],
    ]
    story.append(
        Table(
            signature_rows,
            colWidths=[60 * mm, 60 * mm, 60 * mm],
            rowHeights=[6 * mm, 30 * mm, 6 * mm],
            hAlign="CENTER",
            style=[
                ("ALIGN", (0, 0), (-1, -1), "CENTER"),
                ("VALIGN", (0, 0), (-1, -1), "MIDDLE"),
                ("LINEABOVE", (0, 2), (0, 2), 0.7, colors.black),
            ],
        )
    )
    document.build(story)
    return stream.getvalue()


def quotation_pdf_bytes(quotation: Any) -> bytes:
    """Render a standalone customer price quotation."""
    from reportlab.lib import colors
    from reportlab.lib.enums import TA_CENTER, TA_RIGHT
    from reportlab.lib.pagesizes import A4
    from reportlab.lib.styles import ParagraphStyle, getSampleStyleSheet
    from reportlab.lib.units import mm
    from reportlab.platypus import Paragraph, SimpleDocTemplate, Spacer, Table

    stream = BytesIO()
    document = SimpleDocTemplate(
        stream,
        pagesize=A4,
        rightMargin=14 * mm,
        leftMargin=14 * mm,
        topMargin=12 * mm,
        bottomMargin=12 * mm,
        title=f"Quotation {quotation.quotation_number}",
    )
    styles = getSampleStyleSheet()
    cell, label, header, _ = _pdf_styles(styles)
    center = ParagraphStyle("quotation-center", parent=styles["Normal"], alignment=TA_CENTER)
    right = ParagraphStyle("quotation-right", parent=styles["Normal"], alignment=TA_RIGHT)
    story = [
        Paragraph("<b>QUOTATION</b>", styles["Title"]),
        Paragraph(f"<b>{quotation.quotation_number}</b>", center),
        Spacer(1, 5 * mm),
        _pdf_table(
            document,
            [
                [
                    "Quotation Date",
                    quotation.quotation_date.strftime("%d/%m/%Y"),
                    "Valid Until",
                    quotation.valid_until.strftime("%d/%m/%Y"),
                ],
                ["Customer", quotation.customer_name, "Contact", quotation.customer_contact_person or "-"],
                ["Address", quotation.customer_address, "Phone", quotation.customer_phone or "-"],
            ],
            [30 * mm, 62 * mm, 30 * mm, 62 * mm],
            cell,
            label_style=label,
            metadata=True,
        ),
        Spacer(1, 5 * mm),
    ]
    rows = [["No", "Product", "Description", "Qty", "Unit", "Price", "Amount"]]
    for item in quotation.items:
        rows.append(
            [
                item.line_number,
                item.part_name,
                item.description,
                format_document_quantity(item.quantity, item.unit),
                "grams" if item.unit == "gram" else item.unit,
                f"{item.unit_price:,.2f}",
                f"{item.amount:,.2f}",
            ]
        )
    story.append(
        _pdf_table(
            document,
            rows,
            [9 * mm, 28 * mm, 53 * mm, 19 * mm, 16 * mm, 28 * mm, 28 * mm],
            cell,
            header_style=header,
            numeric_columns=(3, 5, 6),
            repeat_rows=1,
        )
    )
    story.extend(
        [
            Spacer(1, 4 * mm),
            Table(
                [
                    ["Subtotal", f"{quotation.currency} {quotation.subtotal:,.2f}"],
                    ["Discount", f"{quotation.currency} {quotation.discount_amount:,.2f}"],
                    [
                        f"{quotation.tax_label} ({quotation.tax_rate}%)",
                        f"{quotation.currency} {quotation.tax_amount:,.2f}",
                    ],
                    ["Grand Total", f"{quotation.currency} {quotation.grand_total:,.2f}"],
                ],
                colWidths=[125 * mm, 48 * mm],
                style=[
                    ("GRID", (0, 0), (-1, -1), 0.3, colors.grey),
                    ("ALIGN", (1, 0), (1, -1), "RIGHT"),
                    ("FONTNAME", (0, -1), (-1, -1), "Helvetica-Bold"),
                ],
            ),
        ]
    )
    if quotation.payment_terms:
        story.extend(
            [
                Spacer(1, 4 * mm),
                Paragraph("<b>Payment Terms</b>", styles["Heading4"]),
                Paragraph(quotation.payment_terms.replace("\n", "<br/>"), styles["BodyText"]),
            ]
        )
    if quotation.notes:
        story.extend(
            [
                Spacer(1, 3 * mm),
                Paragraph("<b>Notes</b>", styles["Heading4"]),
                Paragraph(quotation.notes.replace("\n", "<br/>"), styles["BodyText"]),
            ]
        )
    story.extend([Spacer(1, 12 * mm), Paragraph(f"Prepared by: {quotation.created_by_name}", right)])
    document.build(story)
    return stream.getvalue()


def invoice_pdf_bytes(invoice: Any, *, customer_po_number: str | None = None) -> bytes:
    """Render a tax invoice using the existing PO/quotation document theme."""
    from reportlab.lib import colors
    from reportlab.lib.enums import TA_CENTER, TA_RIGHT
    from reportlab.lib.pagesizes import A4
    from reportlab.lib.styles import ParagraphStyle, getSampleStyleSheet
    from reportlab.lib.units import mm
    from reportlab.platypus import Paragraph, SimpleDocTemplate, Spacer, Table

    from app.invoice_services import invoice_amount_in_words

    stream = BytesIO()
    document = SimpleDocTemplate(
        stream,
        pagesize=A4,
        rightMargin=14 * mm,
        leftMargin=14 * mm,
        topMargin=12 * mm,
        bottomMargin=12 * mm,
        title=f"Invoice {invoice.invoice_number}",
    )
    styles = getSampleStyleSheet()
    cell, label, header, right = _pdf_styles(styles)
    center = ParagraphStyle("invoice-center", parent=styles["Normal"], alignment=TA_CENTER)
    right = ParagraphStyle("invoice-right", parent=right, alignment=TA_RIGHT)
    status = getattr(invoice.status, "value", invoice.status)
    status = str(status).upper()
    story = [
        Paragraph("<b>INVOICE</b>", styles["Title"]),
        Paragraph(f"<b>{invoice.invoice_number}</b>", center),
    ]
    if status == "VOID":
        story.extend([Spacer(1, 2 * mm), Paragraph("<b>VOID</b>", center)])
    story.extend(
        [
            Spacer(1, 5 * mm),
            _pdf_table(
                document,
                [
                    ["Bill To", invoice.customer_name, "Invoice Date", invoice.invoice_date.strftime("%d/%m/%Y")],
                    [
                        "Address",
                        invoice.customer_address,
                        "Due Date",
                        invoice.due_date.strftime("%d/%m/%Y") if invoice.due_date else "-",
                    ],
                    ["Contact", invoice.customer_contact_person or "-", "Phone", invoice.customer_phone or "-"],
                    ["Customer PO", customer_po_number or "-", "Status", status.title()],
                    ["Sales Order", invoice.sales_order_number, "Currency", invoice.currency],
                    ["Payment Terms", invoice.payment_terms or "-", "", ""],
                ],
                [25 * mm, 70 * mm, 27 * mm, 53 * mm],
                cell,
                label_style=label,
                metadata=True,
            ),
            Spacer(1, 5 * mm),
        ]
    )
    rows = [["No", "Delivery / SO", "Product / Description", "Lot", "Qty", "Unit Price", "Amount"]]
    for item in invoice.items:
        product_text = Paragraph(
            f"<b>{escape(str(item.part_name))}</b><br/>{escape(str(item.description)).replace(chr(10), '<br/>')}",
            cell,
        )
        rows.append(
            [
                item.line_number,
                f"{item.delivery_number}<br/>{item.sales_order_number}",
                product_text,
                item.lot_number,
                f"{format_document_quantity(item.quantity, item.unit)} "
                f"{('grams' if item.unit == 'gram' else item.unit)}",
                f"{invoice.currency} {item.unit_price:,.4f}",
                f"{invoice.currency} {item.amount:,.2f}",
            ]
        )
    story.append(
        _pdf_table(
            document,
            rows,
            [8 * mm, 32 * mm, 53 * mm, 22 * mm, 25 * mm, 29 * mm, 30 * mm],
            cell,
            header_style=header,
            numeric_columns=(4, 5, 6),
            repeat_rows=1,
        )
    )
    totals = [
        ["Subtotal", f"{invoice.currency} {invoice.subtotal:,.2f}"],
        ["Discount", f"{invoice.currency} {invoice.discount_amount:,.2f}"],
        [f"{invoice.tax_label} ({invoice.tax_rate}%)", f"{invoice.currency} {invoice.tax_amount:,.2f}"],
        ["Grand Total", f"{invoice.currency} {invoice.grand_total:,.2f}"],
    ]
    story.extend(
        [
            Spacer(1, 4 * mm),
            Table(
                [[_pdf_text(row[0], label), _pdf_text(row[1], right)] for row in totals],
                colWidths=[125 * mm, 48 * mm],
                hAlign="RIGHT",
                style=[
                    ("GRID", (0, 0), (-1, -1), 0.3, colors.grey),
                    ("ALIGN", (1, 0), (1, -1), "RIGHT"),
                    ("FONTNAME", (0, -1), (-1, -1), "Helvetica-Bold"),
                    ("BACKGROUND", (0, -1), (-1, -1), colors.HexColor("#EEF2FF")),
                ],
            ),
        ]
    )
    story.extend(
        [
            Spacer(1, 2 * mm),
            Paragraph(
                f"<b>Amount in Words:</b> {escape(invoice_amount_in_words(invoice.grand_total, invoice.currency))}",
                cell,
            ),
        ]
    )
    if invoice.payment_terms:
        story.extend(
            [
                Spacer(1, 4 * mm),
                Paragraph("<b>Payment Terms</b>", styles["Heading4"]),
                _pdf_text(invoice.payment_terms, cell),
            ]
        )
    if invoice.notes:
        story.extend([Spacer(1, 3 * mm), Paragraph("<b>Notes</b>", styles["Heading4"]), _pdf_text(invoice.notes, cell)])
    if invoice.void_reason:
        story.extend(
            [
                Spacer(1, 3 * mm),
                Paragraph(f"<b>Void Reason:</b> {escape(str(invoice.void_reason))}", cell),
            ]
        )
    story.extend(
        [
            Spacer(1, 12 * mm),
            Table(
                [
                    [Paragraph("<b>Customer</b>", center), Paragraph("<b>Authorized Signature</b>", center)],
                    [Spacer(1, 27 * mm), Spacer(1, 27 * mm)],
                    [Paragraph("Customer Signature", center), Paragraph("Authorized Signature", center)],
                ],
                colWidths=[78 * mm, 78 * mm],
                hAlign="CENTER",
                style=[("ALIGN", (0, 0), (-1, -1), "CENTER"), ("VALIGN", (0, 0), (-1, -1), "MIDDLE")],
            ),
        ]
    )
    document.build(story)
    return stream.getvalue()


def purchase_request_pdf_bytes(request: Any) -> bytes:
    """Printable Purchase Request with verifiable submit/review QR signatures."""
    import qrcode
    from reportlab.lib.enums import TA_CENTER
    from reportlab.lib.pagesizes import A4
    from reportlab.lib.styles import ParagraphStyle, getSampleStyleSheet
    from reportlab.lib.units import mm
    from reportlab.platypus import Image, Paragraph, SimpleDocTemplate, Spacer, Table

    stream = BytesIO()
    document = SimpleDocTemplate(
        stream, pagesize=A4, rightMargin=14 * mm, leftMargin=14 * mm, topMargin=12 * mm, bottomMargin=12 * mm
    )
    styles = getSampleStyleSheet()
    cell, label, header, _ = _pdf_styles(styles)
    center = ParagraphStyle("pr-center", parent=styles["Normal"], alignment=TA_CENTER)
    story = [
        Paragraph("<b>PURCHASE REQUEST</b>", styles["Title"]),
        Paragraph(f"<b>{request.request_number}</b>", center),
        Spacer(1, 5 * mm),
    ]
    status_value = getattr(request.status, "value", request.status)
    status_label = str(status_value).replace("_", " ").title()
    decision_label = "Rejected By" if status_value == "rejected" else "Approved By"
    metadata = [
        ["Date", request.request_date.strftime("%d/%m/%Y"), "Status", status_label],
        [
            "Request Type",
            "Free-text Product"
            if getattr(request, "request_type", "master_data") == "free_text"
            else "Master Data Product",
            "Sales Order",
            getattr(request, "sales_order_number", None) or "-",
        ],
        ["Requested By", request.created_by_name, "Department", request.department_code or "-"],
        [
            "Receiving Plant",
            request.delivery_plant_code or "-",
            "Expected Arrival",
            request.requested_delivery_date.strftime("%d/%m/%Y") if request.requested_delivery_date else "-",
        ],
        ["Notes", request.notes or "-", decision_label, request.reviewed_by_name or "Pending review"],
        ["Reviewed At", request.reviewed_at.strftime("%d/%m/%Y %H:%M") if request.reviewed_at else "-", "", ""],
    ]
    story.append(
        _pdf_table(document, metadata, [28 * mm, 55 * mm, 35 * mm, 60 * mm], cell, label_style=label, metadata=True)
    )
    rows = [["No", "Product", "Description", "Requested", "Approved", "Status", "Review Reason", "PO / Supplier"]]
    for item in request.items:
        requested = f"{format_document_quantity(item.quantity, item.unit)} {item.unit}"
        approved = (
            "-"
            if item.approved_quantity is None
            else f"{format_document_quantity(item.approved_quantity, item.unit)} {item.unit}"
        )
        item_status = getattr(item.approval_status, "value", item.approval_status)
        rows.append(
            [
                item.line_number,
                f"{item.part_name} ({item.product_code})" if item.product_code else item.part_name,
                item.description,
                requested,
                approved,
                str(item_status).replace("_", " ").title(),
                item.review_reason or "-",
                "\n".join(filter(None, [item.purchase_order_number,
                                       getattr(item, "supplier_name", None)])) or "-",
            ]
        )
    story.extend(
        [
            Spacer(1, 5 * mm),
            _pdf_table(
                document,
                rows,
                [8 * mm, 21 * mm, 40 * mm, 19 * mm, 19 * mm, 20 * mm, 31 * mm, 24 * mm],
                cell,
                header_style=header,
                repeat_rows=1,
            ),
        ]
    )

    def qr(payload: str | None):
        if not payload:
            return Paragraph("Pending review", center)
        image = BytesIO()
        qrcode.make(payload).save(image, format="PNG")
        image.seek(0)
        return Image(image, width=25 * mm, height=25 * mm)

    story.extend(
        [
            Spacer(1, 9 * mm),
            Table(
                [
                    [Paragraph("<b>Submitted By</b>", center), Paragraph(f"<b>{decision_label}</b>", center)],
                    [qr(request.creator_qr_payload), qr(request.review_qr_payload)],
                    [Paragraph(request.created_by_name, center), Paragraph(request.reviewed_by_name or "-", center)],
                ],
                colWidths=[65 * mm, 65 * mm],
                hAlign="CENTER",
                style=[("ALIGN", (0, 0), (-1, -1), "CENTER")],
            ),
        ]
    )
    document.build(story)
    return stream.getvalue()


def sales_order_pdf_bytes(order: Any) -> bytes:
    """Render a printable Sales Order using the same signature layout as PO."""
    import qrcode
    from reportlab.lib import colors
    from reportlab.lib.enums import TA_CENTER, TA_RIGHT
    from reportlab.lib.pagesizes import A4
    from reportlab.lib.styles import ParagraphStyle, getSampleStyleSheet
    from reportlab.lib.units import mm
    from reportlab.platypus import Image, Paragraph, SimpleDocTemplate, Spacer, Table

    stream = BytesIO()
    document = SimpleDocTemplate(
        stream,
        pagesize=A4,
        rightMargin=14 * mm,
        leftMargin=14 * mm,
        topMargin=12 * mm,
        bottomMargin=12 * mm,
        title=f"Sales Order {order.sales_order_number}",
    )
    styles = getSampleStyleSheet()
    cell, label, header, _ = _pdf_styles(styles)
    center = ParagraphStyle("so-center", parent=styles["Normal"], alignment=TA_CENTER)
    right = ParagraphStyle("so-right", parent=styles["Normal"], alignment=TA_RIGHT)
    story = [
        Paragraph("<b>SALES ORDER</b>", styles["Title"]),
        Paragraph(f"<b>{order.sales_order_number}</b>", center),
        Spacer(1, 5 * mm),
        _pdf_table(
            document,
            [
                ["PO Receipt", order.po_receipt_date.strftime("%d/%m/%Y"), "Customer", order.customer_name],
                ["Customer PO", order.customer_po_number, "Delivery", order.delivery_date.strftime("%d/%m/%Y")],
                ["Ship To", order.ship_to_name, "Address", order.ship_to_address],
            ],
            [28 * mm, 55 * mm, 35 * mm, 60 * mm],
            cell,
            label_style=label,
            metadata=True,
        ),
        Spacer(1, 5 * mm),
    ]
    rows = [["No", "Product", "Description", "Qty", "Unit", "Price", "Amount"]]
    for item in order.items:
        rows.append(
            [
                item.line_number,
                item.product_code,
                item.description,
                format_document_quantity(item.quantity_grams, item.unit),
                "grams" if item.unit == "gram" else item.unit,
                f"{item.unit_price:,.2f}",
                f"{item.amount:,.2f}",
            ]
        )
    story.append(
        _pdf_table(
            document,
            rows,
            [9 * mm, 22 * mm, 58 * mm, 20 * mm, 17 * mm, 27 * mm, 29 * mm],
            cell,
            header_style=header,
            numeric_columns=(3, 5, 6),
            repeat_rows=1,
        )
    )
    story.extend(
        [
            Spacer(1, 4 * mm),
            Table(
                [
                    [
                        Paragraph("<b>Grand Total</b>", styles["Normal"]),
                        Paragraph(f"<b>{order.currency} {order.grand_total:,.2f}</b>", right),
                    ]
                ],
                colWidths=[40 * mm, 55 * mm],
                hAlign="RIGHT",
                style=[("LINEABOVE", (0, 0), (-1, -1), 0.7, colors.black)],
            ),
            Spacer(1, 9 * mm),
        ]
    )

    def qr(payload: str | None) -> Any:
        if not payload:
            return Paragraph("Pending approval", center)
        image_stream = BytesIO()
        qrcode.make(payload).save(image_stream, format="PNG")
        image_stream.seek(0)
        return Image(image_stream, width=25 * mm, height=25 * mm)

    story.append(
        Table(
            [
                [Paragraph("<b>Created By</b>", center), Paragraph("<b>Approved By</b>", center)],
                [qr(order.creator_qr_payload), qr(order.approval_qr_payload)],
                [Paragraph(order.created_by_name, center), Paragraph(order.reviewed_by_name or "-", center)],
            ],
            colWidths=[65 * mm, 65 * mm],
            hAlign="CENTER",
            style=[("ALIGN", (0, 0), (-1, -1), "CENTER"), ("VALIGN", (0, 0), (-1, -1), "MIDDLE")],
        )
    )
    document.build(story)
    return stream.getvalue()


def delivery_note_pdf_bytes(delivery: Any) -> bytes:
    """Render the standard monochrome half-A4 landscape delivery note."""
    details = [
        ("Date / Status", f"{delivery.delivery_date.strftime('%d/%m/%Y')} / {delivery.status_label}"),
        ("Customer PO", delivery.customer_po_number or "-"),
        ("Contact", delivery.ship_to_contact),
        ("SO", delivery.sales_order_number),
        ("Driver", delivery.driver_name or "-"),
        ("Vehicle / Carrier", f"{delivery.vehicle_number or '-'} / {delivery.transportation_name or '-'}"),
        ("Customer / Ship To", f"{delivery.customer_name} / {delivery.ship_to_name}"),
        ("Address", delivery.ship_to_address),
    ]
    lines = [
        {
            "product": f"{line.product_code} - {line.description or '-'}",
            "lot": line.lot_number,
            "quantity": (
                f"{format_document_quantity(line.quantity, line.unit)} {'grams' if line.unit == 'gram' else line.unit}"
            ),
        }
        for line in delivery.lines
    ]
    return _compact_delivery_note_pdf(
        title="DELIVERY NOTE",
        number=delivery.delivery_number,
        details=details,
        lines=lines,
        signatures=[
            ("Prepared By", delivery.prepared_by_name),
            ("Driver", delivery.driver_name or "-"),
            ("Received By", "Name / Signature / Date"),
        ],
        notes=delivery.notes,
    )


def interplant_wip_delivery_note_pdf_bytes(transfer: Any) -> bytes:
    """Render an inter-plant WIP note using the shared delivery-note layout."""
    details = [
        ("Date", transfer.transfer_date.strftime("%d/%m/%Y")),
        ("Transfer No.", transfer.transfer_number),
        ("Customer PO", transfer.customer_po_number or "-"),
        (
            "From Plant / OP",
            f"{transfer.source_plant_code} - {transfer.source_plant_name} / "
            f"{transfer.source_process_code} - {transfer.source_process_name}",
        ),
        (
            "To Plant / OP",
            f"{transfer.destination_plant_code} - {transfer.destination_plant_name} / "
            f"{transfer.destination_process_code} - {transfer.destination_process_name}",
        ),
        ("Status", transfer.status_label),
    ]
    return _compact_delivery_note_pdf(
        title="INTER-PLANT DELIVERY NOTE",
        number=transfer.transfer_number,
        details=details,
        lines=[
            {
                "product": f"{transfer.product_code} - {transfer.product_name} - {transfer.description or '-'}",
                "lot": f"{transfer.lot_number} / {transfer.lot_segment_code}",
                "quantity": f"{format_document_quantity(transfer.quantity, transfer.unit)} {transfer.unit}",
            }
        ],
        signatures=[
            ("Dispatched By", transfer.dispatched_by_name),
            ("Received By", transfer.received_by_name or "Name / Signature / Date"),
        ],
        notes=transfer.notes,
    )


def _delivery_note_sheets(
    lines: list[dict[str, str]], lines_per_slip: int = 8
) -> list[tuple[list[dict[str, str]], list[dict[str, str]] | None]]:
    """Group lines into two half-page slips per sheet; leave an unused half blank."""
    line_groups = [lines[index : index + lines_per_slip] for index in range(0, len(lines), lines_per_slip)] or [[]]
    return [
        (line_groups[index], line_groups[index + 1] if index + 1 < len(line_groups) else None)
        for index in range(0, len(line_groups), 2)
    ]


def _compact_delivery_note_pdf(
    *,
    title: str,
    number: str,
    details: list[tuple[str, Any]],
    lines: list[dict[str, str]],
    signatures: list[tuple[str, str]],
    notes: str | None = None,
    creator_qr_payload: str | None = None,
) -> bytes:
    """Print up to two monochrome half-page delivery notes on portrait A4 sheets."""
    from math import ceil

    from reportlab.lib.pagesizes import A4
    from reportlab.lib.units import mm
    from reportlab.pdfbase.pdfmetrics import stringWidth
    from reportlab.pdfgen import canvas

    page_width, sheet_height = A4
    slip_height = sheet_height / 2
    # Match the supplied Excel print template's effective content inset:
    # 4 mm page margins plus its blank outer columns (about 4.5 mm left and
    # 6.5 mm right). This preserves a clear gutter around binder holes while
    # using substantially more of the printable page than the old 25 mm.
    margin = 8.5 * mm
    right_margin = 10.5 * mm
    content_width = page_width - margin - right_margin
    stream = BytesIO()
    pdf = canvas.Canvas(stream, pagesize=(page_width, sheet_height), pageCompression=1)
    pdf.setTitle(f"{title.title()} {number}")

    def safe(value: Any) -> str:
        return str(value if value not in (None, "") else "-").encode("cp1252", "replace").decode("cp1252")

    def wrap(value: Any, max_width: float, font: str, font_size: float, max_lines: int = 2) -> list[str]:
        text = safe(value)
        # Split exceptionally long codes/lot numbers too; whitespace-only
        # wrapping lets a single unbroken value escape its table column.
        words: list[tuple[str, bool]] = []
        for word in text.split():
            fragments: list[str] = []
            remaining = word
            while stringWidth(remaining, font, font_size) > max_width:
                split_at = len(remaining) - 1
                while split_at > 1 and stringWidth(remaining[:split_at], font, font_size) > max_width:
                    split_at -= 1
                fragments.append(remaining[:split_at])
                remaining = remaining[split_at:]
            fragments.append(remaining)
            words.extend((fragment, bool(words) if index == 0 else False) for index, fragment in enumerate(fragments))

        output: list[str] = []
        current = ""
        truncated = False
        for word, needs_space in words:
            candidate = f"{current}{' ' if current and needs_space else ''}{word}"
            if current and stringWidth(candidate, font, font_size) > max_width:
                output.append(current)
                current = word
                if len(output) >= max_lines:
                    truncated = True
                    break
            else:
                current = candidate
        if len(output) < max_lines and current:
            output.append(current)
        elif current:
            truncated = True
        if truncated and output:
            last = output[-1]
            while last and stringWidth(last + "...", font, font_size) > max_width:
                last = last[:-1]
            output[-1] = last.rstrip() + "..."
        return output or ["-"]

    def draw_wrapped(
        value: Any, x: float, top: float, max_width: float, *, font: str, size: float, max_lines: int = 2
    ) -> None:
        pdf.setFont(font, size)
        for line_index, text in enumerate(wrap(value, max_width, font, size, max_lines)):
            pdf.drawString(x, top - size - line_index * (size + 1), text)

    sheets = _delivery_note_sheets(lines)
    total_pages = sum(1 + (1 if second_slip is not None else 0) for _, second_slip in sheets)
    total_sheets = len(sheets)

    def draw_slip(page_index: int, page_lines: list[dict[str, str]], slot_index: int) -> None:
        # Draw using a half-page local coordinate system. The upper slip's
        # origin is moved to the A4 midpoint; the lower slip starts at y=0.
        pdf.saveState()
        pdf.translate(0, slip_height if slot_index == 0 else 0)
        pdf.setStrokeColorRGB(0, 0, 0)
        pdf.setFillColorRGB(0, 0, 0)
        # Keep rules monochrome and prominent, while using regular-weight
        # body text like the customer's clear Excel print template.
        pdf.setLineWidth(0.8)

        # Plain text information block instead of the old metadata grid.
        pdf.setFont("Helvetica-Bold", 14)
        pdf.drawString(margin, slip_height - 25, safe(title))
        pdf.setFont("Helvetica-Bold", 9)
        pdf.drawRightString(page_width - right_margin, slip_height - 22, safe(number))
        pdf.setFont("Helvetica-Bold", 8)
        pdf.drawRightString(
            page_width - right_margin,
            slip_height - 34,
            f"Page {page_index + 1} of {total_pages} / Sheet {page_index // 2 + 1} of {total_sheets}",
        )
        pdf.line(margin, slip_height - 42, page_width - right_margin, slip_height - 42)

        info_top = slip_height - 49
        pair_width = content_width / 2
        label_width = 104
        # Long identity fields need their own row. Keeping these in the
        # two-column grid made labels such as "Customer / Ship To" collide
        # with values, and constrained the address to an unreadably narrow
        # column. Full-width rows also let addresses wrap without truncation.
        full_width_details = [
            item for item in details if item[0].strip().lower() in {"address", "customer / ship to"}
        ]
        paired_details = [item for item in details if item not in full_width_details]
        detail_rows = max(3 if full_width_details else 4, ceil(len(paired_details) / 2))
        row_heights: list[float] = []
        for row_index in range(detail_rows):
            max_value_lines = 1
            for pair_index in range(2):
                item_index = row_index * 2 + pair_index
                if item_index < len(paired_details):
                    max_value_lines = max(
                        max_value_lines,
                        len(
                            wrap(
                                paired_details[item_index][1],
                                pair_width - label_width - 5,
                                "Helvetica",
                                9,
                                max_lines=2,
                            )
                        ),
                    )
            row_heights.append(max(20, 2 + max_value_lines * 10))
        row_tops: list[float] = []
        running_top = info_top
        for row_height in row_heights:
            row_tops.append(running_top)
            running_top -= row_height
        for row_index in range(detail_rows):
            y_top = row_tops[row_index]
            for pair_index in range(2):
                item_index = row_index * 2 + pair_index
                if item_index >= len(paired_details):
                    continue
                label_text, value = paired_details[item_index]
                x = margin + pair_index * pair_width
                pdf.setFont("Helvetica-Bold", 9)
                pdf.drawString(x, y_top - 8, safe(label_text).upper() + ":")
                draw_wrapped(
                    value,
                    x + label_width,
                    y_top,
                    pair_width - label_width - 5,
                    font="Helvetica",
                    size=9,
                    max_lines=2,
                )

        for label_text, value in full_width_details:
            # Full-width metadata is never shortened: grow each row to fit all
            # wrapped lines while preserving a fixed label/value boundary.
            value_text = safe(value)
            value_width = content_width - label_width - 5
            value_lines = wrap(
                value_text,
                value_width,
                "Helvetica",
                9,
                max_lines=max(1, len(value_text)),
            )
            row_top = running_top
            pdf.setFont("Helvetica-Bold", 9)
            pdf.drawString(margin, row_top - 8, safe(label_text).upper() + ":")
            draw_wrapped(
                value,
                margin + label_width,
                row_top,
                value_width,
                font="Helvetica",
                size=9,
                max_lines=max(1, len(value_text)),
            )
            running_top -= max(20, 2 + len(value_lines) * 10)

        table_top = running_top - 3
        header_height = 18
        # Give lot/segment a little more room, taken from product description.
        # Split quantity and unit; keep 36pt for a five-character unit such as
        # "grams" and allocate the remaining former quantity width to qty.
        columns = [24, content_width - 212, 102, 50, 36]
        # Dot-matrix-friendly: white background, black rules, no colored fills.
        x_positions = [margin]
        for width in columns:
            x_positions.append(x_positions[-1] + width)
        table_font_size = 10
        headers = ["NO.", "PRODUCT / DESCRIPTION", "LOT / SEGMENT", "QTY", "UNIT"]
        pdf.rect(margin, table_top - header_height, content_width, header_height)
        for column_index, heading in enumerate(headers):
            pdf.setFont("Helvetica", 10)
            header_text_y = table_top - header_height / 2 - 3
            pdf.drawString(x_positions[column_index] + 3, header_text_y, heading)
        y = table_top - header_height
        for line_index in range(8):
            row_height = 16
            text_values: list[str] | None = None
            if line_index < len(page_lines):
                item = page_lines[line_index]
                quantity_text = str(item.get("quantity", "-") or "-")
                quantity_parts = quantity_text.rsplit(maxsplit=1)
                text_values = [
                    str(page_index * 8 + line_index + 1),
                    item.get("product", "-"),
                    item.get("lot", "-"),
                    quantity_parts[0] if len(quantity_parts) > 1 else quantity_text,
                    quantity_parts[1].upper() if len(quantity_parts) > 1 else "-",
                ]
                wrapped_cell_lines = max(
                    len(
                        wrap(
                            value,
                            columns[column_index] - 6,
                            "Helvetica",
                            table_font_size,
                            max_lines=2,
                        )
                    )
                    for column_index, value in enumerate(text_values)
                )
                # Reserve enough vertical space for up to two wrapped lines;
                # single-line and empty rows stay compact to protect the
                # notes/signature area on a half-A4 slip.
                row_height = 21 if wrapped_cell_lines > 1 else 17
            pdf.rect(margin, y - row_height, content_width, row_height)
            if text_values:
                for column_index, value in enumerate(text_values):
                    cell_lines = wrap(
                        value,
                        columns[column_index] - 6,
                        "Helvetica",
                        table_font_size,
                        max_lines=2,
                    )
                    line_height = table_font_size + 1
                    text_block_height = len(cell_lines) * line_height
                    row_center = y - row_height / 2
                    first_baseline = row_center + text_block_height / 2 - table_font_size * 0.8
                    pdf.setFont("Helvetica", table_font_size)
                    for text_index, cell_line in enumerate(cell_lines):
                        pdf.drawString(
                            x_positions[column_index] + 3,
                            first_baseline - text_index * line_height,
                            cell_line,
                        )
            y -= row_height
        for x in x_positions[1:-1]:
            pdf.line(x, table_top, x, y)

        if notes:
            pdf.setFont("Helvetica-Bold", 9)
            pdf.drawString(margin, y - 10, "NOTES:")
            draw_wrapped(notes, margin + 48, y - 1, content_width - 52, font="Helvetica", size=9, max_lines=1)

        signature_top = 66
        signature_width = content_width / len(signatures)
        for index, (heading, signer) in enumerate(signatures):
            x = margin + index * signature_width
            pdf.rect(x, 20, signature_width, signature_top - 20)
            pdf.setFont("Helvetica-Bold", 9)
            pdf.drawCentredString(x + signature_width / 2, signature_top - 11, safe(heading).upper())
            if creator_qr_payload and heading.lower() == "dispatched by":
                import qrcode
                from reportlab.lib.utils import ImageReader

                qr_stream = BytesIO()
                qrcode.make(creator_qr_payload).save(qr_stream, format="PNG")
                qr_stream.seek(0)
                pdf.drawImage(
                    ImageReader(qr_stream),
                    x + signature_width / 2 - 16,
                    29,
                    width=32,
                    height=32,
                    preserveAspectRatio=True,
                    mask="auto",
                )
            else:
                pdf.setFont("Helvetica", 9)
                pdf.drawCentredString(x + signature_width / 2, 26, safe(signer))
        pdf.restoreState()

    page_index = 0
    for first_slip, second_slip in sheets:
        draw_slip(page_index, first_slip, slot_index=0)
        page_index += 1
        if second_slip is not None:
            # A light monochrome separator marks the two printable halves.
            pdf.saveState()
            pdf.setStrokeColorRGB(0.45, 0.45, 0.45)
            pdf.setDash(1, 2)
            pdf.setLineWidth(0.5)
            pdf.line(margin, slip_height, page_width - right_margin, slip_height)
            pdf.restoreState()
            draw_slip(page_index, second_slip, slot_index=1)
            page_index += 1
        pdf.showPage()

    pdf.save()
    return stream.getvalue()


def subcontract_dispatch_note_pdf_bytes(dispatch: Any) -> bytes:
    """Render a subcontract dispatch using the shared monochrome delivery-note layout."""
    status = getattr(dispatch.status, "value", dispatch.status)
    source_unit = "grams" if dispatch.unit == "gram" else dispatch.unit
    output_unit = "grams" if dispatch.expected_output_unit == "gram" else dispatch.expected_output_unit
    product = f"{dispatch.source_product_code} - {dispatch.source_product_name}"
    if dispatch.expected_product_code != dispatch.source_product_code:
        product += f"; expected output: {dispatch.expected_product_code} - {dispatch.expected_product_name}"
    return _compact_delivery_note_pdf(
        title="SUBCONTRACT DELIVERY NOTE",
        number=dispatch.dispatch_number,
        details=[
            ("Dispatch Date / Status", f"{dispatch.dispatched_at.strftime('%d/%m/%Y %H:%M')} / {str(status).title()}"),
            ("Purchase Order", dispatch.po_number),
            ("Sales Order", dispatch.sales_order_number or "-"),
            ("Subcontractor", f"{dispatch.subcontractor_code} - {dispatch.subcontractor_name}"),
            ("Contact / Phone", f"{dispatch.subcontractor_contact or '-'} / {dispatch.subcontractor_phone or '-'}"),
            ("Address", dispatch.subcontractor_address or "-"),
            ("Delivery Plant", f"{dispatch.plant_code} - {dispatch.plant_name}; {dispatch.plant_address or '-'}"),
            ("Process Route", f"{dispatch.source_process_name or 'Start'} > {dispatch.process_to_name}"),
        ],
        lines=[
            {
                "product": product,
                "lot": dispatch.lot_number,
                "quantity": (
                    f"Sent {format_document_quantity(dispatch.quantity, dispatch.unit)} {source_unit}; "
                    "Return "
                    f"{format_document_quantity(dispatch.expected_output_quantity, dispatch.expected_output_unit)} "
                    f"{output_unit}"
                ),
            }
        ],
        signatures=[
            ("Received By (Subcontractor)", "Name / Signature / Date"),
            ("Dispatched By", dispatch.dispatched_by_name),
        ],
        notes=dispatch.notes,
        creator_qr_payload=dispatch.creator_qr_payload,
    )
