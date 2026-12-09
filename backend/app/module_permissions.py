from dataclasses import dataclass

from fastapi import HTTPException, status

from app.models import AccessLevel, Department, User

LOGISTICS_DEPARTMENT_CODE = "LOGISTICS"


def can_access_delivery(user: User | None) -> bool:
    """Delivery is available to active administrators and Logistics couriers."""
    if user is None or not user.is_active:
        return False
    if user.access_level == AccessLevel.administrator:
        return True
    return (
        user.role.strip().lower() == "courier"
        and user.department_code == LOGISTICS_DEPARTMENT_CODE
    )


@dataclass(frozen=True)
class DepartmentModuleAccess:
    can_access: bool
    is_pic: bool
    is_head: bool

    @property
    def can_review(self) -> bool:
        return self.is_head


def resolve_department_access(user: User, department: Department | None) -> DepartmentModuleAccess:
    if not user.is_active:
        return DepartmentModuleAccess(can_access=False, is_pic=False, is_head=False)
    if user.access_level == AccessLevel.administrator:
        return DepartmentModuleAccess(can_access=True, is_pic=False, is_head=False)
    if department is None:
        return DepartmentModuleAccess(can_access=False, is_pic=False, is_head=False)
    pics = getattr(department, "pics", ())
    is_pic = any(pic.id == user.id for pic in pics) or getattr(department, "pic_user_id", None) == user.id
    is_head = department.head_user_id == user.id
    return DepartmentModuleAccess(can_access=is_pic or is_head, is_pic=is_pic, is_head=is_head)


def resolve_invoice_department_access(
    user: User,
    sales_department: Department | None,
    purchasing_department: Department | None,
) -> DepartmentModuleAccess:
    """Invoices are available to the Sales or Purchasing department access groups."""
    sales_access = resolve_department_access(user, sales_department)
    purchasing_access = resolve_department_access(user, purchasing_department)
    return DepartmentModuleAccess(
        can_access=sales_access.can_access or purchasing_access.can_access,
        is_pic=sales_access.is_pic or purchasing_access.is_pic,
        is_head=sales_access.is_head or purchasing_access.is_head,
    )


def resolve_department_membership(user: User, department: Department | None) -> DepartmentModuleAccess:
    if not user.is_active:
        return DepartmentModuleAccess(can_access=False, is_pic=False, is_head=False)
    if user.access_level == AccessLevel.administrator:
        return DepartmentModuleAccess(can_access=True, is_pic=False, is_head=False)
    if department is None:
        return DepartmentModuleAccess(can_access=False, is_pic=False, is_head=False)
    is_pic = any(pic.id == user.id for pic in getattr(department, "pics", ())) or (
        getattr(department, "pic_user_id", None) == user.id
    )
    is_head = department.head_user_id == user.id
    return DepartmentModuleAccess(
        can_access=user.department_code == department.code or is_pic or is_head,
        is_pic=is_pic,
        is_head=is_head,
    )


def ensure_department_access(access: DepartmentModuleAccess, department_name: str) -> None:
    if not access.can_access:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=f"Only the {department_name} PIC or Head can access this module",
        )


def ensure_department_head(access: DepartmentModuleAccess, department_name: str) -> None:
    if not access.is_head:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=f"Only the {department_name} Head can review this transaction",
        )
