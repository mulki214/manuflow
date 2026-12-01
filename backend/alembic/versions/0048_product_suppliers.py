"""Multiple product suppliers and supplier decisions on PR approval.

Revision ID: 0048_product_suppliers
Revises: 0047_pr_free_text
"""

import sqlalchemy as sa

from alembic import op

revision = "0048_product_suppliers"
down_revision = "0047_pr_free_text"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "product_suppliers",
        sa.Column("product_code", sa.String(15), sa.ForeignKey("products.code", ondelete="CASCADE"), primary_key=True),
        sa.Column(
            "supplier_code", sa.String(15), sa.ForeignKey("corporations.code", ondelete="RESTRICT"), primary_key=True
        ),
        sa.Column("is_active", sa.Boolean(), nullable=False, server_default=sa.true()),
    )
    op.execute("""INSERT INTO product_suppliers (product_code, supplier_code, is_active)
                  SELECT code, supplier_code, true FROM products WHERE supplier_code IS NOT NULL""")
    op.create_table(
        "product_supplier_changes",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("product_code", sa.String(15), nullable=False),
        sa.Column("changed_by", sa.String(20), sa.ForeignKey("users.id", ondelete="SET NULL")),
        sa.Column("before_snapshot", sa.JSON(), nullable=False),
        sa.Column("after_snapshot", sa.JSON(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.func.now(), nullable=False),
    )
    op.create_index("ix_product_supplier_changes_product_code", "product_supplier_changes", ["product_code"])
    op.add_column("purchase_request_items", sa.Column("supplier_code", sa.String(15), nullable=True))
    op.add_column("purchase_request_items", sa.Column("supplier_name", sa.String(200), nullable=True))
    op.create_foreign_key(
        "fk_pr_item_supplier",
        "purchase_request_items",
        "corporations",
        ["supplier_code"],
        ["code"],
        ondelete="RESTRICT",
    )
    op.execute("""UPDATE purchase_request_items AS item
                  SET supplier_code = po.supplier_code, supplier_name = po.supplier_name
                  FROM purchase_orders AS po WHERE item.purchase_order_number = po.po_number""")


def downgrade() -> None:
    op.drop_constraint("fk_pr_item_supplier", "purchase_request_items", type_="foreignkey")
    op.drop_column("purchase_request_items", "supplier_name")
    op.drop_column("purchase_request_items", "supplier_code")
    op.drop_index("ix_product_supplier_changes_product_code", table_name="product_supplier_changes")
    op.drop_table("product_supplier_changes")
    op.drop_table("product_suppliers")
