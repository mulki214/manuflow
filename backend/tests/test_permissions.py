from types import SimpleNamespace

import pytest
from fastapi import HTTPException

from app.models import AccessLevel
from app.module_permissions import LOGISTICS_DEPARTMENT_CODE, can_access_delivery
from app.permissions import can_manage_department, ensure_can_assign_access, ensure_can_manage
from app.routers.users import validate_courier_department
from app.schemas import PasswordChangeRequest


def actor(access_level: AccessLevel, department_code: str = "PROD") -> SimpleNamespace:
    return SimpleNamespace(access_level=access_level, department_code=department_code)


def test_administrator_can_manage_every_department() -> None:
    assert can_manage_department(actor(AccessLevel.administrator), "FIN")


def test_head_can_only_manage_own_department() -> None:
    head = actor(AccessLevel.head)
    assert can_manage_department(head, "PROD")
    assert not can_manage_department(head, "FIN")


def test_staff_can_submit_but_cannot_edit_submitted_data() -> None:
    with pytest.raises(HTTPException) as error:
        ensure_can_manage(actor(AccessLevel.staff), "PROD")
    assert error.value.status_code == 403


def test_non_admin_cannot_assign_administrator_access() -> None:
    with pytest.raises(HTTPException) as error:
        ensure_can_assign_access(actor(AccessLevel.head), AccessLevel.administrator)
    assert error.value.status_code == 403


def delivery_user(
    *,
    role: str = "Courier",
    department_code: str | None = LOGISTICS_DEPARTMENT_CODE,
    access_level: AccessLevel = AccessLevel.staff,
    is_active: bool = True,
) -> SimpleNamespace:
    return SimpleNamespace(
        role=role,
        department_code=department_code,
        access_level=access_level,
        is_active=is_active,
    )


def test_delivery_access_requires_courier_role_and_logistics_department() -> None:
    assert can_access_delivery(delivery_user())
    assert not can_access_delivery(delivery_user(department_code="WAREHOUSE"))
    assert not can_access_delivery(delivery_user(role="Warehouse"))


def test_delivery_access_allows_active_administrator_in_any_department() -> None:
    assert can_access_delivery(
        delivery_user(role="Administrator", department_code="SALES", access_level=AccessLevel.administrator)
    )
    assert not can_access_delivery(
        delivery_user(
            role="Administrator",
            department_code="SALES",
            access_level=AccessLevel.administrator,
            is_active=False,
        )
    )


def test_courier_department_is_enforced_for_user_assignments() -> None:
    validate_courier_department("Courier", LOGISTICS_DEPARTMENT_CODE)
    with pytest.raises(HTTPException) as error:
        validate_courier_department("Courier", "WAREHOUSE")
    assert error.value.status_code == 422
    validate_courier_department("Warehouse", "WAREHOUSE")


def test_password_change_requires_a_different_password() -> None:
    with pytest.raises(ValueError):
        PasswordChangeRequest(current_password="Password123!", new_password="Password123!")
