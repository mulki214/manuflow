from datetime import date, timedelta
from decimal import Decimal

from fastapi import APIRouter, Depends, HTTPException, Query
from fastapi.responses import StreamingResponse
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import aliased

from app.database import get_db
from app.dependencies import get_current_user
from app.document_services import excel_bytes, format_document_quantity
from app.models import (
    Corporation,
    Delivery,
    DeliveryLine,
    DeliveryStatus,
    FinishGoodReceipt,
    InterPlantWipTransfer,
    InterPlantWipTransferStatus,
    Plant,
    Product,
    ProductionExecution,
    ProductLot,
    ProductProcessStandard,
    PurchaseOrder,
    PurchaseOrderItem,
    QualityInspection,
    SalesOrder,
    SalesOrderItem,
    StorageLocation,
    SubcontractDispatch,
    SubcontractDispatchStatus,
    WipLotJob,
    WipLotStatus,
    WipProcess,
)
from app.production_services import effective_target_cycle_time

dashboard_router = APIRouter(prefix="/dashboard", tags=["Dashboard"])
reporting_router = APIRouter(prefix="/reporting", tags=["Reporting"])


def delivered_delivery_report_row(
    *,
    delivery_date: date,
    customer_name: str,
    customer_po_no: str | None,
    product_code: str,
    part_no: str,
    part_name: str,
    description: str,
    lot_no: str,
    quantity: Decimal,
    unit: str,
    vehicle_number: str | None,
    driver_name: str | None,
) -> dict:
    product_description = " — ".join(
        value.strip() for value in (product_code, part_no, part_name, description) if value and value.strip()
    )
    qty = f"{format_document_quantity(quantity, unit)} {unit}".strip()
    return {
        "delivery_date": delivery_date,
        "customer_name": customer_name,
        "customer_po_no": customer_po_no or "-",
        "product_description": product_description,
        "lot_no": lot_no,
        "qty_delivery": qty,
        "no_mobil": vehicle_number or "-",
        "driver": driver_name or "-",
    }


def stock_report_rows(rows) -> list[dict]:
    return [
        {
            "record_type": "Warehouse Stock",
            "product_code": r[0],
            "product_name": r[1],
            "product_description": r[2],
            "lot_number": r[3],
            "lot_segment_code": "-",
            "quantity_basis": "On hand",
            "status": "In Stock",
            "process_code": "-",
            "process_name": "-",
            "plant_code": r[4],
            "plant_name": r[5],
            "current_location": r[7],
            "storage_location_code": r[6],
            "storage_location_name": r[7],
            "storage_location_description": r[8],
            "unit": r[9],
            "quantity": r[10],
            "reference_number": "-",
            "open_output_quantity": None,
            "output_unit": None,
        }
        for r in rows
    ]


def wip_tracking_row(
    *,
    record_type: str,
    product_code: str,
    product_name: str,
    product_description: str,
    lot_number: str,
    lot_segment_code: str,
    quantity_basis: str,
    status: str,
    process_code: str,
    process_name: str,
    plant_code: str,
    plant_name: str,
    current_location: str,
    unit: str,
    quantity: Decimal,
    reference_number: str,
    open_output_quantity: Decimal | None = None,
    output_unit: str | None = None,
) -> dict:
    """Normalize a non-warehouse lot location into the Stock & WIP report shape."""
    return {
        "record_type": record_type,
        "product_code": product_code,
        "product_name": product_name,
        "product_description": product_description,
        "lot_number": lot_number,
        "lot_segment_code": lot_segment_code or "-",
        "quantity_basis": quantity_basis,
        "status": status,
        "process_code": process_code or "-",
        "process_name": process_name or "-",
        "plant_code": plant_code or "-",
        "plant_name": plant_name or "-",
        "current_location": current_location or "-",
        "storage_location_code": "-",
        "storage_location_name": "-",
        "storage_location_description": "-",
        "unit": unit,
        "quantity": quantity,
        "reference_number": reference_number or "-",
        "open_output_quantity": open_output_quantity,
        "output_unit": output_unit,
    }


def product_stock_report_rows(rows) -> list[dict]:
    return [
        {
            "product_code": row[0],
            "product_name": row[1],
            "part_no": row[2],
            "product_description": row[3],
            "category": row[4],
            "supply_source": row[5],
            "unit": row[6] or "-",
            "active_lot_count": row[7],
            "stock_on_hand": row[8],
        }
        for row in rows
    ]


@dashboard_router.get("")
async def dashboard(
    from_date: date | None = Query(default=None),
    to_date: date | None = Query(default=None),
    db: AsyncSession = Depends(get_db),
    _=Depends(get_current_user),
) -> dict:
    async def count(model, *filters):
        return (await db.scalar(select(func.count()).select_from(model).where(*filters))) or 0

    performance_to = to_date or date.today()
    performance_from = from_date or performance_to - timedelta(days=6)
    if performance_from > performance_to:
        raise HTTPException(status_code=422, detail="From date must not be after to date")
    if (performance_to - performance_from).days > 6:
        raise HTTPException(status_code=422, detail="Dashboard performance range cannot exceed 7 days")

    standards = list(
        (
            await db.execute(
                select(ProductProcessStandard)
                .where(ProductProcessStandard.is_active.is_(True))
                .order_by(ProductProcessStandard.product_code, ProductProcessStandard.process_code)
            )
        ).scalars()
    )
    standards_by_machine = {(row.product_code, row.process_code, row.machine_code): row for row in standards}
    product_targets = {
        code: target
        for code, target in (await db.execute(select(Product.code, Product.default_cycle_time_seconds))).all()
    }
    executions = list(
        (
            await db.execute(
                select(ProductionExecution)
                .where(
                    ProductionExecution.process_date >= performance_from,
                    ProductionExecution.process_date <= performance_to,
                )
                .order_by(ProductionExecution.product_code, ProductionExecution.before_process_code)
            )
        ).scalars()
    )
    performance: dict[tuple[str, str], dict] = {}
    for execution in executions:
        actual_cycle = execution.observed_cycle_time_seconds or execution.cycle_time_seconds
        standard = standards_by_machine.get(
            (execution.product_code, execution.before_process_code, execution.machine_code)
        ) or standards_by_machine.get((execution.product_code, execution.before_process_code, None))
        target_cycle = effective_target_cycle_time(
            product_targets.get(execution.product_code),
            standard.target_cycle_time_seconds if standard else None,
        )
        if not target_cycle or not actual_cycle or actual_cycle <= 0:
            continue
        quantity = execution.good_quantity if execution.good_quantity > 0 else execution.processing_quantity
        if quantity <= 0:
            continue
        key = (execution.product_code, execution.before_process_code)
        metric = performance.setdefault(
            key,
            {
                "product_code": execution.product_code,
                "product_name": execution.product_name,
                "process_code": execution.before_process_code,
                "target_seconds": Decimal("0"),
                "actual_seconds": Decimal("0"),
                "quantity": Decimal("0"),
                "execution_count": 0,
            },
        )
        metric["target_seconds"] += target_cycle * quantity
        metric["actual_seconds"] += actual_cycle * quantity
        metric["quantity"] += quantity
        metric["execution_count"] += 1

    performance_items = []
    for metric in performance.values():
        quantity = metric["quantity"]
        performance_items.append(
            {
                "product_code": metric["product_code"],
                "product_name": metric["product_name"],
                "process_code": metric["process_code"],
                "target_cycle_time_seconds": (metric["target_seconds"] / quantity).quantize(Decimal("0.001")),
                "actual_cycle_time_seconds": (metric["actual_seconds"] / quantity).quantize(Decimal("0.001")),
                "performance_percent": (metric["target_seconds"] / metric["actual_seconds"] * 100).quantize(
                    Decimal("0.1")
                ),
                "execution_count": metric["execution_count"],
            }
        )
    return {
        "sales_orders": {
            "total": await count(SalesOrder),
            "open": await count(SalesOrder, SalesOrder.fulfillment_status == "open"),
        },
        "wip": {
            "production": await count(WipLotJob, WipLotJob.status.in_([WipLotStatus.queued, WipLotStatus.in_process])),
            "quality": await count(WipLotJob, WipLotJob.status == WipLotStatus.awaiting_qc),
            "finish_good_queue": await count(WipLotJob, WipLotJob.status == WipLotStatus.awaiting_finish_goods),
            "ng": await count(WipLotJob, WipLotJob.status == WipLotStatus.ng),
        },
        "finish_goods": await count(FinishGoodReceipt),
        "deliveries": await count(Delivery),
        "production_performance": {
            "from_date": performance_from,
            "to_date": performance_to,
            "items": performance_items,
        },
    }


@reporting_router.get("/stock")
async def stock_report(db: AsyncSession = Depends(get_db), _=Depends(get_current_user)) -> list[dict]:
    rows = await db.execute(
        select(
            ProductLot.product_code,
            Product.part_name,
            Product.description,
            ProductLot.lot_number,
            ProductLot.plant_code,
            Plant.name,
            ProductLot.storage_location_code,
            StorageLocation.name,
            StorageLocation.description,
            ProductLot.unit,
            func.sum(ProductLot.current_quantity_grams),
        )
        .join(Product, Product.code == ProductLot.product_code)
        .join(Plant, Plant.code == ProductLot.plant_code)
        .join(StorageLocation, StorageLocation.code == ProductLot.storage_location_code)
        .group_by(
            ProductLot.product_code,
            Product.part_name,
            Product.description,
            ProductLot.lot_number,
            ProductLot.plant_code,
            Plant.name,
            ProductLot.storage_location_code,
            StorageLocation.name,
            StorageLocation.description,
            ProductLot.unit,
        )
    )
    records = stock_report_rows(rows.all())

    active_wip_statuses = (
        WipLotStatus.queued,
        WipLotStatus.in_process,
        WipLotStatus.awaiting_qc,
        WipLotStatus.awaiting_finish_goods,
        WipLotStatus.repair_required,
        WipLotStatus.repair_in_process,
        WipLotStatus.ng,
    )
    wip_rows = await db.execute(
        select(WipLotJob, Product.part_name, Product.description, Plant.name, WipProcess.name)
        .join(Product, Product.code == WipLotJob.product_code)
        .join(Plant, Plant.code == WipLotJob.plant_code)
        .outerjoin(WipProcess, WipProcess.code == WipLotJob.process_code)
        .where(WipLotJob.status.in_(active_wip_statuses), WipLotJob.current_quantity > 0)
    )
    for job, product_name, description, plant_name, process_name in wip_rows.all():
        records.append(
            wip_tracking_row(
                record_type="Production WIP",
                product_code=job.product_code,
                product_name=product_name,
                product_description=description,
                lot_number=job.lot_number,
                lot_segment_code=job.lot_segment_code,
                quantity_basis="Current WIP",
                status=job.status.value.replace("_", " ").title(),
                process_code=job.process_code,
                process_name=process_name,
                plant_code=job.plant_code,
                plant_name=plant_name,
                current_location="Production WIP",
                unit=job.unit,
                quantity=job.current_quantity,
                reference_number=job.source_transfer_number,
            )
        )

    transit_rows = await db.execute(
        select(InterPlantWipTransfer).where(InterPlantWipTransfer.status == InterPlantWipTransferStatus.in_transit)
    )
    for transfer in transit_rows.scalars():
        records.append(
            wip_tracking_row(
                record_type="Inter-Plant WIP",
                product_code=transfer.product_code,
                product_name=transfer.product_name,
                product_description=transfer.description,
                lot_number=transfer.lot_number,
                lot_segment_code=transfer.lot_segment_code,
                quantity_basis="In Transit",
                status="In Transit",
                process_code=transfer.destination_process_code,
                process_name=transfer.destination_process_name,
                plant_code=f"{transfer.source_plant_code} → {transfer.destination_plant_code}",
                plant_name=f"{transfer.source_plant_name} → {transfer.destination_plant_name}",
                current_location="Between Plants",
                unit=transfer.unit,
                quantity=transfer.quantity,
                reference_number=transfer.transfer_number,
            )
        )

    source_job = aliased(WipLotJob)
    source_lot = aliased(ProductLot)
    job_plant = aliased(Plant)
    lot_plant = aliased(Plant)
    subcontract_process = aliased(WipProcess)
    dispatch_rows = await db.execute(
        select(
            SubcontractDispatch,
            Product.part_name,
            Product.description,
            Corporation.name,
            PurchaseOrderItem.unit,
            source_job.lot_segment_code,
            source_job.plant_code,
            source_lot.plant_code,
            job_plant.name,
            lot_plant.name,
            subcontract_process.name,
        )
        .join(Product, Product.code == SubcontractDispatch.product_code)
        .join(Corporation, Corporation.code == SubcontractDispatch.subcontractor_code)
        .join(PurchaseOrderItem, PurchaseOrderItem.id == SubcontractDispatch.purchase_order_item_id)
        .outerjoin(source_job, source_job.id == SubcontractDispatch.source_wip_job_id)
        .outerjoin(source_lot, source_lot.id == SubcontractDispatch.source_lot_id)
        .outerjoin(job_plant, job_plant.code == source_job.plant_code)
        .outerjoin(lot_plant, lot_plant.code == source_lot.plant_code)
        .outerjoin(subcontract_process, subcontract_process.code == SubcontractDispatch.process_to_code)
        .where(
            SubcontractDispatch.status.in_(
                (SubcontractDispatchStatus.dispatched, SubcontractDispatchStatus.partially_received)
            )
        )
    )
    for (
        dispatch,
        product_name,
        product_description,
        subcontractor_name,
        output_unit,
        segment_code,
        job_plant_code,
        lot_plant_code,
        source_plant_name,
        lot_source_plant_name,
        process_name,
    ) in dispatch_rows.all():
        open_output = max(dispatch.expected_output_quantity - dispatch.returned_quantity, Decimal("0"))
        if open_output <= 0:
            continue
        source_plant_code = job_plant_code or lot_plant_code or "-"
        records.append(
            wip_tracking_row(
                record_type="Subcontract WIP",
                product_code=dispatch.product_code,
                product_name=product_name,
                product_description=product_description,
                lot_number=dispatch.lot_number,
                lot_segment_code=segment_code or "-",
                quantity_basis="Input dispatched",
                status=("Partially Returned" if dispatch.returned_quantity > 0 else "At Subcontractor"),
                process_code=dispatch.process_to_code,
                process_name=process_name,
                plant_code=source_plant_code,
                plant_name=source_plant_name or lot_source_plant_name or "-",
                current_location=subcontractor_name,
                unit=dispatch.unit,
                quantity=dispatch.quantity,
                reference_number=dispatch.dispatch_number,
                open_output_quantity=open_output,
                output_unit=output_unit,
            )
        )

    return sorted(
        records,
        key=lambda row: (
            row["product_code"],
            row["lot_number"],
            row["lot_segment_code"],
            row["record_type"],
        ),
    )


async def product_stock_report(db: AsyncSession, _=None) -> list[dict]:
    """Summarize live inventory by product and unit without mixing UOMs."""
    rows = await db.execute(
        select(
            Product.code,
            Product.part_name,
            Product.part_no,
            Product.description,
            Product.category,
            Product.supply_source,
            ProductLot.unit,
            func.count(ProductLot.id),
            func.coalesce(func.sum(ProductLot.current_quantity_grams), 0),
        )
        .outerjoin(ProductLot, ProductLot.product_code == Product.code)
        .group_by(
            Product.code,
            Product.part_name,
            Product.part_no,
            Product.description,
            Product.category,
            Product.supply_source,
            ProductLot.unit,
        )
        .order_by(Product.code, ProductLot.unit)
    )
    return product_stock_report_rows(rows.all())


@reporting_router.get("/stock/export-excel")
async def export_stock_report(db: AsyncSession = Depends(get_db), _=Depends(get_current_user)) -> StreamingResponse:
    records = await stock_report(db, _)
    content = excel_bytes(
        "Stock & WIP by Lot",
        [
            "Record Type",
            "Product Code",
            "Product Name",
            "Product Description",
            "Lot",
            "Lot Segment",
            "Quantity Basis",
            "Quantity",
            "Unit",
            "Status",
            "Process Code",
            "Process Name",
            "Plant Code",
            "Plant Name",
            "Current Location",
            "Storage Location Code",
            "Storage Location Name",
            "Storage Location Description",
            "Reference Number",
            "Open Output Quantity",
            "Output Unit",
        ],
        [
            [
                row["record_type"],
                row["product_code"],
                row["product_name"],
                row["product_description"],
                row["lot_number"],
                row["lot_segment_code"],
                row["quantity_basis"],
                float(row["quantity"]),
                row["unit"],
                row["status"],
                row["process_code"],
                row["process_name"],
                row["plant_code"],
                row["plant_name"],
                row["current_location"],
                row["storage_location_code"],
                row["storage_location_name"],
                row["storage_location_description"],
                row["reference_number"],
                float(row["open_output_quantity"]) if row["open_output_quantity"] is not None else None,
                row["output_unit"] or "",
            ]
            for row in records
        ],
    )
    return StreamingResponse(
        iter([content]),
        media_type="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        headers={"Content-Disposition": 'attachment; filename="stock-by-lot.xlsx"'},
    )


def _plain(value):
    if isinstance(value, Decimal):
        return float(value)
    if hasattr(value, "value"):
        return value.value
    if hasattr(value, "isoformat"):
        return value.isoformat()
    return value


async def _operational_report(
    report_type: str,
    db: AsyncSession,
    date_from: date | None,
    date_to: date | None,
) -> list[dict]:
    if report_type == "delivered-delivery":
        filters = [Delivery.status.in_([DeliveryStatus.delivered, DeliveryStatus.posted])]
        if date_from:
            filters.append(Delivery.delivery_date >= date_from)
        if date_to:
            filters.append(Delivery.delivery_date <= date_to)
        effective_product_code = func.coalesce(DeliveryLine.product_code, Delivery.product_code)
        effective_lot_number = func.coalesce(DeliveryLine.lot_number, Delivery.lot_number)
        effective_quantity = func.coalesce(DeliveryLine.quantity, Delivery.quantity)
        effective_unit = func.coalesce(DeliveryLine.unit, Delivery.unit)
        records = (
            await db.execute(
                select(
                    Delivery.delivery_date,
                    Delivery.customer_name,
                    SalesOrder.customer_po_number,
                    effective_product_code,
                    Product.part_no,
                    Product.part_name,
                    Product.description,
                    effective_lot_number,
                    effective_quantity,
                    effective_unit,
                    Delivery.vehicle_number,
                    Delivery.driver_name,
                )
                .join(SalesOrder, SalesOrder.sales_order_number == Delivery.sales_order_number)
                .outerjoin(DeliveryLine, DeliveryLine.delivery_number == Delivery.delivery_number)
                .join(Product, Product.code == effective_product_code)
                .where(*filters)
                .order_by(Delivery.delivery_date.desc(), Delivery.delivery_number, DeliveryLine.id)
            )
        ).all()
        return [
            delivered_delivery_report_row(
                delivery_date=row[0],
                customer_name=row[1],
                customer_po_no=row[2],
                product_code=row[3],
                part_no=row[4],
                part_name=row[5],
                description=row[6],
                lot_no=row[7],
                quantity=row[8],
                unit=row[9],
                vehicle_number=row[10],
                driver_name=row[11],
            )
            for row in records
        ]
    if report_type == "product-stock":
        return await product_stock_report(db)
    if report_type in {"production", "machine", "operator"}:
        filters = []
        if date_from:
            filters.append(ProductionExecution.process_date >= date_from)
        if date_to:
            filters.append(ProductionExecution.process_date <= date_to)
        executions = list((await db.execute(select(ProductionExecution).where(*filters))).scalars())
        if report_type == "production":
            return [
                {
                    "production_number": row.production_number,
                    "date": row.process_date,
                    "shift": row.shift,
                    "product": row.product_code,
                    "product_name": row.product_name,
                    "product_description": row.description,
                    "lot": row.lot_number,
                    "process": row.before_process_name,
                    "machine": row.machine_name or "-",
                    "operator": row.performed_by_name,
                    "processed": row.processing_quantity,
                    "good": row.good_quantity,
                    "repair": row.repair_quantity,
                    "ng": row.ng_quantity,
                    "unit": row.unit,
                    "started_at": row.started_at,
                    "ended_at": row.ended_at,
                    "cycle_time_seconds": row.cycle_time_seconds,
                    "ng_override": row.ng_limit_exceeded,
                }
                for row in executions
            ]
        key_name = "machine" if report_type == "machine" else "operator"
        grouped: dict[str, dict] = {}
        for row in executions:
            key = (row.machine_name or "Unassigned") if report_type == "machine" else row.performed_by_name
            item = grouped.setdefault(
                key,
                {key_name: key, "executions": 0, "processed": Decimal("0"), "good": Decimal("0"), "ng": Decimal("0")},
            )
            item["executions"] += 1
            item["processed"] += row.processing_quantity
            item["good"] += row.good_quantity
            item["ng"] += row.ng_quantity
        return list(grouped.values())
    if report_type == "quality":
        filters = []
        if date_from:
            filters.append(QualityInspection.inspection_date >= date_from)
        if date_to:
            filters.append(QualityInspection.inspection_date <= date_to)
        records = list((await db.execute(select(QualityInspection).where(*filters))).scalars())
        return [
            {
                "quality_number": row.quality_number,
                "date": row.inspection_date,
                "shift": row.shift,
                "product": row.product_code,
                "product_name": row.product_name,
                "product_description": row.description,
                "lot": row.lot_number,
                "before_process": row.before_process_name,
                "inspected": row.inspection_quantity,
                "passed": row.pass_quantity,
                "repair": row.repair_quantity,
                "ng": row.ng_quantity,
                "unit": row.unit,
                "problem": row.problem,
                "inspector": row.performed_by_name,
                "ng_override": row.ng_limit_exceeded,
            }
            for row in records
        ]
    if report_type == "sales-order-fulfillment":
        filters = []
        if date_from:
            filters.append(SalesOrder.po_receipt_date >= date_from)
        if date_to:
            filters.append(SalesOrder.po_receipt_date <= date_to)
        records = (
            await db.execute(
                select(SalesOrder, SalesOrderItem)
                .join(SalesOrderItem, SalesOrderItem.sales_order_number == SalesOrder.sales_order_number)
                .where(*filters)
                .order_by(SalesOrder.po_receipt_date.desc(), SalesOrderItem.line_number)
            )
        ).all()
        return [
            {
                "sales_order": order.sales_order_number,
                "customer_po": order.customer_po_number,
                "customer": order.customer_name,
                "product": item.product_code,
                "product_name": item.part_name,
                "description": item.description,
                "ordered": item.quantity_grams,
                "delivered": item.delivered_quantity,
                "outstanding": max(item.quantity_grams - item.delivered_quantity, Decimal("0")),
                "unit": item.unit,
                "fulfillment_status": order.fulfillment_status,
                "outstanding_note": item.outstanding_note,
            }
            for order, item in records
        ]
    if report_type == "purchase-order":
        filters = []
        if date_from:
            filters.append(PurchaseOrder.po_date >= date_from)
        if date_to:
            filters.append(PurchaseOrder.po_date <= date_to)
        records = (
            await db.execute(
                select(PurchaseOrder, PurchaseOrderItem)
                .join(PurchaseOrderItem, PurchaseOrderItem.purchase_order_number == PurchaseOrder.po_number)
                .where(*filters)
                .order_by(PurchaseOrder.po_date.desc(), PurchaseOrderItem.line_number)
            )
        ).all()
        return [
            {
                "purchase_order": order.po_number,
                "date": order.po_date,
                "supplier": order.supplier_name,
                "product": item.product_code,
                "product_name": item.part_name,
                "description": item.description,
                "ordered": item.quantity_grams,
                "received": item.received_quantity,
                "outstanding": max(item.quantity_grams - item.received_quantity, Decimal("0")),
                "unit": item.unit,
                "approval_status": order.status,
                "fulfillment_status": order.fulfillment_status,
            }
            for order, item in records
        ]
    raise HTTPException(status_code=404, detail="Report type not found")


@reporting_router.get("/{report_type}")
async def operational_report(
    report_type: str,
    date_from: date | None = None,
    date_to: date | None = None,
    db: AsyncSession = Depends(get_db),
    _=Depends(get_current_user),
) -> list[dict]:
    if report_type == "stock":
        return await stock_report(db, _)
    records = await _operational_report(report_type, db, date_from, date_to)
    return [{key: _plain(value) for key, value in row.items()} for row in records]


@reporting_router.get("/{report_type}/export-excel")
async def export_operational_report(
    report_type: str,
    date_from: date | None = Query(default=None),
    date_to: date | None = Query(default=None),
    db: AsyncSession = Depends(get_db),
    _=Depends(get_current_user),
) -> StreamingResponse:
    records = await operational_report(report_type, date_from, date_to, db, _)
    headers = (
        [
            "delivery_date",
            "customer_name",
            "customer_po_no",
            "product_description",
            "lot_no",
            "qty_delivery",
            "no_mobil",
            "driver",
        ]
        if report_type == "delivered-delivery"
        else list(records[0].keys())
        if records
        else ["message"]
    )
    rows = [[row.get(header) for header in headers] for row in records] if records else [["No records"]]
    excel_headers = (
        [
            "Tanggal Delivery",
            "Customer Name",
            "Customer PO No",
            "Produk / Description",
            "No Lot",
            "Qty Delivery",
            "No Mobil",
            "Driver",
        ]
        if report_type == "delivered-delivery"
        else [h.replace("_", " ").title() for h in headers]
    )
    content = excel_bytes(report_type.replace("-", " ").title(), excel_headers, rows)
    return StreamingResponse(
        iter([content]),
        media_type="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        headers={"Content-Disposition": f'attachment; filename="{report_type}.xlsx"'},
    )
