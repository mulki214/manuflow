"""Add the Logistics / Courier system department and assign existing couriers.

Revision ID: 0049_logistics_courier_department
Revises: 0048_product_suppliers
"""

from collections.abc import Sequence

import sqlalchemy as sa

from alembic import op

revision: str = "0049_logistics_courier_department"
down_revision: str | None = "0048_product_suppliers"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.execute(
        "INSERT INTO departments (code, name, workflow_status) "
        "VALUES ('LOGISTICS', 'Logistics / Courier', 'submitted') "
        "ON CONFLICT (code) DO NOTHING"
    )
    op.create_table(
        "courier_department_backfill",
        sa.Column("user_id", sa.String(length=9), primary_key=True),
        sa.Column("previous_department_code", sa.String(length=15), nullable=True),
    )
    op.execute(
        "INSERT INTO courier_department_backfill (user_id, previous_department_code) "
        "SELECT id, department_code FROM users WHERE lower(trim(role)) = 'courier' "
        "ON CONFLICT (user_id) DO NOTHING"
    )
    op.execute("UPDATE users SET department_code = 'LOGISTICS' WHERE lower(trim(role)) = 'courier'")


def downgrade() -> None:
    op.execute(
        "UPDATE users AS u SET department_code = previous.previous_department_code "
        "FROM courier_department_backfill AS previous "
        "WHERE u.id = previous.user_id AND u.department_code = 'LOGISTICS'"
    )
    op.drop_table("courier_department_backfill")
    op.execute(
        "DELETE FROM departments WHERE code = 'LOGISTICS' "
        "AND NOT EXISTS (SELECT 1 FROM users WHERE department_code = 'LOGISTICS')"
    )
