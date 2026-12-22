"""Create direct Receiving allocations for external raw-material SO lines.

Revision ID: 0050_external_raw_material_so_receiving
Revises: 0049_courier_dept
"""

from collections.abc import Sequence

from alembic import op

revision: str = "0050_external_raw_material_so_receiving"
down_revision: str | None = "0049_courier_dept"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    # Historical SO lines created before direct raw-material Receiving was
    # supported have no allocation row, so they cannot appear in the picker.
    # Backfill only external raw materials without an active BOM and only when
    # no allocation exists; BOM leaf allocations remain untouched.
    op.execute(
        """
        INSERT INTO sales_order_material_allocations
            (sales_order_item_id, material_product_code, required_quantity, received_quantity, unit)
        SELECT item.id, item.product_code, item.quantity_grams, 0, item.unit
        FROM sales_order_items AS item
        JOIN products AS product ON product.code = item.product_code
        WHERE product.category = 'raw_material'
          AND product.supply_source = 'external_supplier'
          AND NOT EXISTS (
              SELECT 1 FROM bill_of_material_items AS bom
              WHERE bom.finished_product_code = item.product_code AND bom.is_active IS TRUE
          )
          AND NOT EXISTS (
              SELECT 1 FROM sales_order_material_allocations AS allocation
              WHERE allocation.sales_order_item_id = item.id
          )
        """
    )


def downgrade() -> None:
    # Keep allocations created by this migration: Receiving transactions may
    # reference them after upgrade, and removing them would break audit history.
    pass
