from datetime import date
from decimal import Decimal

import pytest
from fastapi import HTTPException
from sqlalchemy import select
from sqlalchemy.dialects import postgresql

from app.document_services import interplant_wip_delivery_note_pdf_bytes
from app.middleware import is_production_path
from app.models import WipLotStatus, WipProcessType
from app.production_services import (
    bom_consumable_input_equivalent,
    child_segment_code,
    effective_target_cycle_time,
    ensure_production_execution_reversible,
    format_production_number,
    interplant_job_segment_code,
    next_job_status,
    validate_execution_quantities,
    validate_interplant_destination,
)
from app.routers.production import ensure_production_process_type, wip_job_search_filter
from app.routers.production import router as production_router
from app.schemas import ProductProcessStandardCreate


def test_production_middleware_path_match_is_segment_safe() -> None:
    assert is_production_path("/api/v1/production")
    assert is_production_path("/api/v1/production/processes")
    assert not is_production_path("/api/v1/production-report")


def test_production_owns_production_and_repair_process_types() -> None:
    ensure_production_process_type(WipProcessType.production)
    ensure_production_process_type(WipProcessType.repair)


def test_production_rejects_quality_process_type() -> None:
    with pytest.raises(HTTPException) as error:
        ensure_production_process_type(WipProcessType.quality)
    assert error.value.status_code == 422


def test_wip_queue_search_includes_product_name_and_description_without_losing_existing_fields() -> None:
    from app.models import WipLotJob

    statement = select(WipLotJob).where(wip_job_search_filter(["boss", "lot 23"]))
    sql = str(statement.compile(dialect=postgresql.dialect())).lower()
    params = statement.compile(dialect=postgresql.dialect()).params

    assert "products.part_name ilike" in sql
    assert "products.description ilike" in sql
    assert "wip_lot_jobs.product_code ilike" in sql
    assert "wip_lot_jobs.lot_number ilike" in sql
    assert "wip_lot_jobs.lot_segment_code ilike" in sql
    assert "wip_lot_jobs.source_transfer_number ilike" in sql
    assert " and " in sql
    assert "%boss%" in params.values()
    assert "%lot 23%" in params.values()


def test_interplant_transfer_pdf_route_is_available() -> None:
    routes = {(route.path, method) for route in production_router.routes for method in getattr(route, "methods", set())}
    assert ("/production/inter-plant-transfers/{transfer_id}/pdf", "GET") in routes


def test_interplant_delivery_note_pdf_supports_optional_customer_po() -> None:
    from types import SimpleNamespace

    document = interplant_wip_delivery_note_pdf_bytes(
        SimpleNamespace(
            transfer_number="IPW-131126-0001",
            transfer_date=date(2026, 11, 13),
            customer_po_number="CPO-2026-001",
            product_code="B001",
            product_name="Part B",
            description="Long product description",
            lot_number="LOT-1",
            lot_segment_code="LOT-1-01",
            quantity=Decimal("10"),
            unit="pcs",
            source_plant_code="DS6",
            source_plant_name="Plant DS6",
            source_process_code="OP1",
            source_process_name="Process 1",
            destination_plant_code="MDS",
            destination_plant_name="Plant MDS",
            destination_process_code="OP3",
            destination_process_name="Process 3",
            status_label="In Transit",
            dispatched_by_name="Sender",
            received_by_name=None,
            notes="Careful handling",
        )
    )
    assert document.startswith(b"%PDF")
    assert len(document) > 1000


def test_production_execution_conserves_partial_outcomes() -> None:
    values = validate_execution_quantities(Decimal("100"), Decimal("50"), Decimal("30"), Decimal("15"), Decimal("5"))
    assert values[1:] == (Decimal("50.000"), Decimal("30.000"), Decimal("15.000"), Decimal("5.000"))
    assert next_job_status(Decimal("50")) == WipLotStatus.queued
    assert next_job_status(Decimal("0")) == WipLotStatus.completed


def test_production_execution_rejects_overdraw_and_unbalanced_outcomes() -> None:
    with pytest.raises(ValueError, match="exceeds available"):
        validate_execution_quantities(Decimal("10"), Decimal("10.001"), Decimal("10.001"), Decimal("0"), Decimal("0"))
    with pytest.raises(ValueError, match="must equal"):
        validate_execution_quantities(Decimal("10"), Decimal("10"), Decimal("5"), Decimal("3"), Decimal("1"))


def test_bom_conversion_records_source_equivalent_consumable_variance() -> None:
    assert bom_consumable_input_equivalent(
        Decimal("1"),
        Decimal("1"),
        Decimal("10"),
        Decimal("9"),
        Decimal("0"),
        Decimal("0"),
    ) == Decimal("0.100")
    assert bom_consumable_input_equivalent(
        Decimal("1"),
        Decimal("1"),
        Decimal("10"),
        Decimal("8"),
        Decimal("1"),
        Decimal("1"),
    ) == Decimal("0.000")
    with pytest.raises(ValueError, match="cannot exceed"):
        bom_consumable_input_equivalent(
            Decimal("1"),
            Decimal("1"),
            Decimal("10"),
            Decimal("11"),
            Decimal("0"),
            Decimal("0"),
        )


def test_production_number_and_child_segment_are_traceable() -> None:
    assert format_production_number(date(2026, 8, 19), 0) == "WP-190826-000"
    assert child_segment_code("LOT-001-SM-190826-000", 12, "G") == "LOT-001-SM-190826-000-12G"


def test_interplant_destination_allows_any_active_production_op_at_another_plant() -> None:
    # Destination selection is intentionally independent of product process standards.
    validate_interplant_destination("PLANT1", "OP1", "production", "PLANT2", "OP3", "production", True)

    with pytest.raises(ValueError, match="another Plant"):
        validate_interplant_destination("PLANT1", "OP1", "production", "PLANT1", "OP2", "production", True)
    with pytest.raises(ValueError, match="differ"):
        validate_interplant_destination("PLANT1", "OP1", "production", "PLANT2", "OP1", "production", True)
    with pytest.raises(ValueError, match="active Production"):
        validate_interplant_destination("PLANT1", "OP1", "production", "PLANT2", "OP2", "repair", True)
    with pytest.raises(ValueError, match="active Production"):
        validate_interplant_destination("PLANT1", "OP1", "production", "PLANT2", "OP2", "production", False)


def test_interplant_received_segment_is_unique_and_within_storage_limit() -> None:
    first = interplant_job_segment_code("LONG-SOURCE-SEGMENT-CODE-123456789", 7)
    second = interplant_job_segment_code("LONG-SOURCE-SEGMENT-CODE-123456789", 8)
    assert len(first) <= 40
    assert first != second
    assert first.endswith("-IP7")


def test_production_reverse_rejects_used_output_or_consumables() -> None:
    ensure_production_execution_reversible(1, False, False)
    with pytest.raises(ValueError, match="already been used"):
        ensure_production_execution_reversible(1, True, False)
    with pytest.raises(ValueError, match="consumables"):
        ensure_production_execution_reversible(1, False, True)


def test_process_standard_rejects_fractional_discrete_output() -> None:
    with pytest.raises(ValueError, match="whole number"):
        ProductProcessStandardCreate(
            product_code="MAT-001",
            process_code="OP1",
            working_hours="1",
            expected_output_quantity="1.5",
            output_unit="pcs",
            target_cycle_time_seconds="10",
        )


def test_process_standard_can_use_product_default_cycle_time() -> None:
    standard = ProductProcessStandardCreate(
        product_code="MAT-001",
        process_code="OP1",
        working_hours="1",
        expected_output_quantity="1",
        output_unit="pcs",
    )
    assert standard.target_cycle_time_seconds is None


def test_cycle_time_prefers_product_process_override() -> None:
    assert effective_target_cycle_time(Decimal("60"), None) == Decimal("60")
    assert effective_target_cycle_time(Decimal("60"), Decimal("45")) == Decimal("45")
    assert effective_target_cycle_time(None, None) is None
