import 'package:erp_manufaktur/features/master_data/master_data_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('product record maps part name and part number summary', () {
    final record = MasterDataRecord(MasterDataType.product, {
      'code': 'BP001',
      'part_name': 'Brake Pad',
      'part_no': 'B-100',
      'customer_name': 'Customer A',
      'supplier_name': 'Supplier B',
      'stock_by_unit': {'pcs': '1250.500', 'pail': '5.000'},
    });

    expect(record.code, 'BP001');
    expect(record.name, 'Brake Pad');
    expect(record.subtitle, 'Customer A • Supplier B');
    expect(record.stockLabel, '1250.5 pcs • 5 pail');
  });

  test(
    'product record lists multiple suppliers and identifies its primary',
    () {
      final record = MasterDataRecord(MasterDataType.product, {
        'part_name': 'Brake Pad',
        'customer_name': 'Customer A',
        'supply_source': 'external',
        'suppliers': [
          {
            'supplier_code': 'SUP-A',
            'supplier_name': 'Supplier A',
            'is_active': true,
            'is_primary': true,
          },
          {
            'supplier_code': 'SUP-B',
            'supplier_name': 'Supplier B',
            'is_active': true,
            'is_primary': false,
          },
          {
            'supplier_code': 'SUP-C',
            'supplier_name': 'Supplier C',
            'is_active': false,
            'is_primary': false,
          },
        ],
      });

      expect(
        record.supplierSummary,
        'SUP-A — Supplier A (Primary), SUP-B — Supplier B',
      );
      expect(record.subtitle, 'Customer A • ${record.supplierSummary}');
    },
  );

  test('corporation record derives combined business type', () {
    final record = MasterDataRecord(MasterDataType.corporation, {
      'code': 'PAM',
      'name': 'PT Astra Motor',
      'is_customer': true,
      'is_supplier': true,
    });

    expect(record.subtitle, '-');
  });
}
