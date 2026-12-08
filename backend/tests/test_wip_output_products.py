from decimal import Decimal
from types import SimpleNamespace

import pytest
from sqlalchemy.dialects import postgresql

from app.models import AccessLevel, ProductCategory
from app.routers.production import list_wip_output_products


class _ScalarResult:
    def __init__(self, values):
        self._values = values

    def scalars(self):
        return self

    def all(self):
        return self._values


class _FakeDb:
    def __init__(self, source_product, outputs=()):
        self.source_product = source_product
        self.outputs = list(outputs)
        self.executed_statement = None

    async def get(self, model, key):
        if model.__name__ == "WipLotJob":
            return SimpleNamespace(id=key, product_code="RAW-A", unit="bar")
        if model.__name__ == "Product":
            return self.source_product
        return None

    async def execute(self, statement):
        self.executed_statement = statement
        return _ScalarResult(self.outputs)


def _product(code, category=ProductCategory.finished_good):
    return SimpleNamespace(
        code=code,
        part_name=f"Product {code}",
        part_no=f"PART-{code}",
        description=f"Description {code}",
        category=category,
        default_cycle_time_seconds=Decimal("2.5"),
        productivity_percentage=Decimal("95"),
    )


def _admin():
    return SimpleNamespace(access_level=AccessLevel.administrator, is_active=True)


@pytest.mark.asyncio
async def test_wip_output_options_include_source_and_only_query_compatible_bom_outputs():
    source = _product("RAW-A", ProductCategory.raw_material)
    output = _product("FG-A")
    db = _FakeDb(source, [output])

    options = await list_wip_output_products(12, db, _admin())

    assert [option.code for option in options] == ["RAW-A", "FG-A"]
    assert options[1].default_cycle_time_seconds == Decimal("2.5")
    sql = str(db.executed_statement.compile(dialect=postgresql.dialect())).lower()
    assert "count(bill_of_material_items.id)" in sql
    assert "bill_of_material_items.material_product_code" in sql
    assert "bill_of_material_items.unit" in sql
    assert "bill_of_materials.output_unit is not null" in sql


@pytest.mark.asyncio
async def test_multi_stage_wip_only_offers_the_current_product():
    source = _product("WIP-A", ProductCategory.multi_stage_manufactured)
    db = _FakeDb(source, [_product("FG-A")])

    options = await list_wip_output_products(12, db, _admin())

    assert [option.code for option in options] == ["WIP-A"]
    assert db.executed_statement is None
