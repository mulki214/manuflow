import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../shared/searchable_select_field.dart';
import '../../shared/select_option_labels.dart';
import '../../shared/units.dart';
import 'purchase_order_models.dart';

class PurchaseOrderFormDialog extends StatefulWidget {
  const PurchaseOrderFormDialog({super.key, required this.api, this.order});

  final ApiClient api;
  final PurchaseOrderModel? order;

  @override
  State<PurchaseOrderFormDialog> createState() =>
      _PurchaseOrderFormDialogState();
}

class _PurchaseOrderFormDialogState extends State<PurchaseOrderFormDialog> {
  final _formKey = GlobalKey<FormState>();
  final _quotationReference = TextEditingController();
  final _paymentTerms = TextEditingController(text: '30');
  final _discount = TextEditingController(text: '0');
  final _ppn = TextEditingController(text: '0');
  final _pph23 = TextEditingController(text: '0');
  final _notes = TextEditingController();
  final _revisionReason = TextEditingController();
  final List<_OrderItemDraft> _items = [];

  List<Map<String, dynamic>> _suppliers = [];
  List<Map<String, dynamic>> _plants = [];
  List<Map<String, dynamic>> _products = [];
  bool _productsLoaded = false;
  List<Map<String, dynamic>> _salesOrders = [];
  List<Map<String, dynamic>> _soCandidates = [];
  String? _supplierCode;
  String? _plantCode;
  String? _salesOrderNumber;
  String _orderKind = 'purchase';
  String _purchasePurpose = 'sales_order';
  late DateTime _poDate;
  late DateTime _deliveryDate;
  DateTime? _quotationDate;
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final order = widget.order;
    final now = DateTime.now();
    _poDate = order?.poDate ?? DateTime(now.year, now.month, now.day);
    _deliveryDate =
        order?.requestedDeliveryDate ?? _poDate.add(const Duration(days: 7));
    _quotationDate = order?.quotationDate;
    _supplierCode = order?.supplierCode;
    _plantCode = order?.deliveryPlantCode;
    _salesOrderNumber = order?.salesOrderNumber;
    _orderKind = order?.orderKind ?? 'purchase';
    _purchasePurpose = order == null
        ? 'sales_order'
        : order.salesOrderNumber == null
        ? 'internal_stock'
        : 'sales_order';
    _quotationReference.text = order?.quotationReference ?? '';
    _paymentTerms.text = order?.paymentTermsDays.toString() ?? '30';
    _discount.text = order?.discountAmount.toString() ?? '0';
    _ppn.text = order?.ppnRate.toString() ?? '0';
    _pph23.text = order?.pph23Rate.toString() ?? '0';
    _notes.text = order?.notes ?? '';
    _loadLookups();
  }

  @override
  void dispose() {
    _quotationReference.dispose();
    _paymentTerms.dispose();
    _discount.dispose();
    _ppn.dispose();
    _pph23.dispose();
    _notes.dispose();
    _revisionReason.dispose();
    for (final item in _items) {
      item.dispose();
    }
    super.dispose();
  }

  Future<void> _loadLookups() async {
    try {
      final responses = await Future.wait([
        widget.api.getJson(
          '/master-data/corporations?size=100&supplier_only=true',
        ),
        widget.api.getJson('/master-data/plants?size=100'),
        widget.api.getJson(
          '/purchasing/sales-orders-for-po?size=100${widget.order == null ? '' : '&exclude_po_number=${Uri.encodeQueryComponent(widget.order!.poNumber)}'}',
        ),
      ]);
      if (!mounted) return;
      _suppliers = List<Map<String, dynamic>>.from(
        responses[0]['items'] as List,
      );
      _plants = List<Map<String, dynamic>>.from(responses[1]['items'] as List);
      _salesOrders = List<Map<String, dynamic>>.from(
        responses[2]['items'] as List,
      );
      _selectSoCandidates(_salesOrderNumber);
      if (_supplierCode != null) await _loadProducts(_supplierCode!);
      final existing = widget.order;
      if (existing != null) {
        for (final item in existing.items) {
          _items.add(_OrderItemDraft.fromModel(item));
        }
      } else {
        _items.add(_OrderItemDraft());
      }
    } on ApiException catch (exception) {
      _error = exception.message;
    } catch (_) {
      _error = 'Unable to load Purchasing form data.';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadProducts(String supplierCode) async {
    _productsLoaded = false;
    final products = <Map<String, dynamic>>[];
    var page = 1;
    while (true) {
      final response = await widget.api.getJson(
        '/master-data/products?size=100&page=$page&supplier_code=${Uri.encodeQueryComponent(supplierCode)}',
      );
      final batch = List<Map<String, dynamic>>.from(response['items'] as List);
      products.addAll(batch);
      if (batch.isEmpty ||
          products.length >= (response['total'] as num? ?? products.length)) {
        break;
      }
      page++;
    }
    if (mounted && _supplierCode == supplierCode) {
      setState(() {
        _products = products;
        _productsLoaded = true;
      });
    }
  }

  Future<void> _changeSupplier(String? code) async {
    if (code == null || code == _supplierCode) return;
    setState(() {
      _supplierCode = code;
      _products = [];
      _productsLoaded = false;
    });
    try {
      await _loadProducts(code);
    } on ApiException catch (exception) {
      if (mounted) setState(() => _error = exception.message);
    }
  }

  void _selectSoCandidates(String? number) {
    _salesOrderNumber = number;
    final order = _salesOrders.cast<Map<String, dynamic>?>().firstWhere(
      (entry) => entry?['sales_order_number'] == number,
      orElse: () => null,
    );
    _soCandidates = List<Map<String, dynamic>>.from(
      order?['items'] as List? ?? const [],
    );
  }

  Future<void> _changeSalesOrder(String? number) async {
    setState(() {
      _selectSoCandidates(number);
      for (final item in _items) {
        item.salesOrderItemId = null;
        item.candidateKey = null;
        item.productCode = null;
        item.processFromCode = null;
        item.processToCode = null;
      }
    });
  }

  void _changePurchasePurpose(String? purpose) {
    if (purpose == null || purpose == _purchasePurpose) return;
    setState(() {
      _purchasePurpose = purpose;
      _salesOrderNumber = null;
      _soCandidates = [];
      for (final item in _items) {
        item.salesOrderItemId = null;
        item.candidateKey = null;
        item.productCode = null;
        item.quantity.clear();
        item.processFromCode = null;
        item.processToCode = null;
      }
    });
  }

  List<Map<String, dynamic>> _candidatesForItem() => _orderKind == 'subcontract'
      ? _soCandidates
            .where((candidate) => candidate['is_output'] == true)
            .toList()
      : _soCandidates
            .where(
              (candidate) =>
                  _products.any(
                    (p) => p['code'] == candidate['product_code'],
                  ) ||
                  (widget.order?.status == 'approved' &&
                      widget.order?.supplierCode == _supplierCode &&
                      widget.order!.items.any(
                        (i) => i.productCode == candidate['product_code'],
                      )),
            )
            .toList();

  bool _supplierCompatible(_OrderItemDraft item) {
    if (_orderKind == 'subcontract') return true;
    if (!_productsLoaded) return false;
    if (_products.any((p) => p['code'] == item.productCode)) return true;
    return widget.order?.status == 'approved' &&
        widget.order?.supplierCode == _supplierCode &&
        widget.order!.items.any(
          (original) =>
              original.id == item.id &&
              original.productCode == item.productCode &&
              (double.tryParse(item.quantity.text) ?? double.infinity) <=
                  original.quantityGrams,
        );
  }

  String _candidateKey(Map<String, dynamic> candidate) =>
      '${candidate['sales_order_item_id']}|${candidate['product_code']}';

  Future<DateTime?> _pickDate(DateTime initial) {
    return showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020),
      lastDate: DateTime(2200),
    );
  }

  String _date(DateTime value) {
    String two(int number) => number.toString().padLeft(2, '0');
    return '${value.year}-${two(value.month)}-${two(value.day)}';
  }

  void _addItem() => setState(() => _items.add(_OrderItemDraft()));

  void _removeItem(int index) {
    if (_items.length == 1) return;
    setState(() => _items.removeAt(index).dispose());
  }

  Future<void> _submit() async {
    setState(() => _error = null);
    if (!_formKey.currentState!.validate()) return;
    if (_supplierCode == null ||
        _plantCode == null ||
        (_purchasePurpose == 'sales_order' && _salesOrderNumber == null)) {
      setState(
        () => _error =
            'Supplier and Plant are required. Select a Sales Order for customer fulfillment.',
      );
      return;
    }
    if (_orderKind == 'subcontract' && _purchasePurpose != 'sales_order') {
      setState(
        () => _error =
            'Subcontract Purchase Orders must reference a Sales Order.',
      );
      return;
    }
    final productCodes = _items.map((item) => item.productCode).toList();
    if (_items.any((item) => !_supplierCompatible(item))) {
      setState(
        () => _error =
            'Some products are not available from this supplier. Update the marked items before saving.',
      );
      return;
    }
    if (productCodes.any((code) => code == null) ||
        (_purchasePurpose == 'sales_order' &&
            _items.any((item) => item.salesOrderItemId == null))) {
      setState(() => _error = 'Select a Product for every item.');
      return;
    }
    if (productCodes.toSet().length != productCodes.length) {
      setState(() => _error = 'The same Product cannot be added twice.');
      return;
    }

    setState(() => _saving = true);
    final body = <String, dynamic>{
      'po_date': _date(_poDate),
      'sales_order_number': _salesOrderNumber,
      'order_kind': _orderKind,
      'purchase_purpose': _purchasePurpose,
      'supplier_code': _supplierCode,
      'quotation_reference': _quotationReference.text.trim().isEmpty
          ? null
          : _quotationReference.text.trim(),
      'quotation_date': _quotationDate == null ? null : _date(_quotationDate!),
      'requested_delivery_date': _date(_deliveryDate),
      'delivery_plant_code': _plantCode,
      'notes': _notes.text.trim(),
      if (widget.order?.status == 'approved')
        'revision_reason': _revisionReason.text.trim(),
      'payment_terms_days': int.parse(_paymentTerms.text),
      'discount_amount': double.parse(_discount.text),
      'ppn_rate': double.parse(_ppn.text),
      'pph23_rate': double.parse(_pph23.text),
      'items': _items
          .map(
            (item) => {
              'id': item.id,
              'product_code': item.productCode,
              'sales_order_item_id': item.salesOrderItemId,
              'process_from_code': _orderKind == 'subcontract'
                  ? item.processFromCode
                  : null,
              'process_to_code': _orderKind == 'subcontract'
                  ? item.processToCode
                  : null,
              'quantity_grams': double.parse(item.quantity.text),
              'unit': item.unit,
              'unit_price': double.parse(item.price.text),
              'remark': item.remark.text.trim(),
            },
          )
          .toList(),
    };
    try {
      if (widget.order == null) {
        await widget.api.postJson('/purchasing', body);
      } else {
        await widget.api.patchJson(
          '/purchasing/${widget.order!.poNumber}',
          body,
        );
      }
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (exception) {
      if (mounted) setState(() => _error = exception.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Unable to save Purchase Order.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String? _positiveNumber(
    String? value,
    String label, {
    bool allowZero = false,
  }) {
    final parsed = double.tryParse(value ?? '');
    if (parsed == null || (allowZero ? parsed < 0 : parsed <= 0)) {
      return '$label must be ${allowZero ? 'zero or greater' : 'greater than zero'}';
    }
    return null;
  }

  String? _nonNegativeInteger(String? value, String label) {
    final parsed = int.tryParse(value ?? '');
    if (parsed == null || parsed < 0) return '$label must be a whole number';
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1000, maxHeight: 850),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 18, 12, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.order == null
                          ? 'Create Purchase Order'
                          : widget.order!.status == 'approved'
                          ? 'Revise ${widget.order!.poNumber}'
                          : 'Edit ${widget.order!.poNumber}',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: _saving ? null : () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _form(),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _saving ? null : () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 10),
                  FilledButton.icon(
                    onPressed: _saving || _loading ? null : _submit,
                    icon: _saving
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_outlined),
                    label: Text(
                      widget.order?.status == 'approved'
                          ? 'Save Revision'
                          : 'Save as Waiting Review',
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _form() {
    return Form(
      key: _formKey,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_error != null) ...[
              MaterialBanner(
                content: Text(_error!),
                actions: [
                  TextButton(
                    onPressed: () => setState(() => _error = null),
                    child: const Text('Close'),
                  ),
                ],
              ),
              const SizedBox(height: 16),
            ],
            if (widget.order?.status == 'approved') ...[
              _revisionNotice(),
              const SizedBox(height: 16),
              TextFormField(
                controller: _revisionReason,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: 'Revision Reason *',
                  helperText: 'Recorded in the order revision history.',
                ),
                validator: (value) => value == null || value.trim().length < 3
                    ? 'Enter a reason (at least 3 characters).'
                    : null,
              ),
              const SizedBox(height: 20),
            ],
            Text(
              'PO Information',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 16,
              runSpacing: 16,
              children: [
                _fieldBox(
                  DropdownButtonFormField<String>(
                    initialValue: _orderKind,
                    decoration: const InputDecoration(labelText: 'PO Type *'),
                    items: const [
                      DropdownMenuItem(
                        value: 'purchase',
                        child: Text('Purchase'),
                      ),
                      DropdownMenuItem(
                        value: 'subcontract',
                        child: Text('Subcontract'),
                      ),
                    ],
                    onChanged: (value) {
                      final nextKind = value ?? 'purchase';
                      if (widget.order != null &&
                          widget.order!.salesOrderNumber == null &&
                          nextKind == 'subcontract') {
                        setState(
                          () => _error =
                              'An internal stock PO cannot be converted to subcontract. Create a subcontract PO linked to an SO.',
                        );
                        return;
                      }
                      setState(() {
                        _error = null;
                        _orderKind = nextKind;
                        if (_orderKind == 'subcontract') {
                          _purchasePurpose = 'sales_order';
                          for (final item in _items) {
                            item.salesOrderItemId = null;
                            item.candidateKey = null;
                            item.productCode = null;
                            item.quantity.clear();
                          }
                        }
                        for (final item in _items) {
                          item.processFromCode = null;
                          item.processToCode = null;
                        }
                      });
                    },
                  ),
                ),
                _fieldBox(
                  DropdownButtonFormField<String>(
                    initialValue: _purchasePurpose,
                    decoration: const InputDecoration(labelText: 'Purpose *'),
                    items: const [
                      DropdownMenuItem(
                        value: 'sales_order',
                        child: Text('Sales Order fulfillment'),
                      ),
                      DropdownMenuItem(
                        value: 'internal_stock',
                        child: Text('Internal / Stock replenishment'),
                      ),
                    ],
                    onChanged:
                        widget.order != null || _orderKind == 'subcontract'
                        ? null
                        : _changePurchasePurpose,
                  ),
                ),
                if (_purchasePurpose == 'internal_stock')
                  _fieldBox(
                    InputDecorator(
                      decoration: const InputDecoration(labelText: 'SO Link'),
                      child: const Text('Internal stock, no SO'),
                    ),
                  ),
                if (_purchasePurpose == 'sales_order')
                  _fieldBox(
                    SearchableSelectField<String>(
                      value: _salesOrderNumber,
                      labelText: 'Sales Order *',
                      searchHint: 'Search approved Sales Order',
                      options: _salesOrders
                          .map(
                            (so) => SearchableSelectOption(
                              value: so['sales_order_number'].toString(),
                              label:
                                  '${so['sales_order_number']} — ${so['customer_name']}',
                              searchTerms: [
                                so['sales_order_number'].toString(),
                                so['customer_name']?.toString() ?? '',
                                so['customer_po_number']?.toString() ?? '',
                              ],
                            ),
                          )
                          .toList(),
                      onChanged: _changeSalesOrder,
                      validator: (value) =>
                          value == null ? 'Sales Order is required' : null,
                    ),
                  ),
                _fieldBox(
                  _dateField('PO Date', _poDate, (value) => _poDate = value),
                ),
                _fieldBox(
                  SearchableSelectField<String>(
                    value: _supplierCode,
                    labelText: 'Supplier *',
                    searchHint: 'Search supplier',
                    options: _suppliers
                        .map(
                          (supplier) => SearchableSelectOption(
                            value: supplier['code'].toString(),
                            label: '${supplier['code']} — ${supplier['name']}',
                            searchTerms: [
                              supplier['code'].toString(),
                              supplier['name']?.toString() ?? '',
                            ],
                          ),
                        )
                        .toList(),
                    onChanged: _changeSupplier,
                    enabled: widget.order?.status != 'approved' && !_saving,
                    validator: (value) =>
                        value == null ? 'Supplier is required' : null,
                  ),
                ),
                _fieldBox(
                  TextFormField(
                    controller: _quotationReference,
                    decoration: const InputDecoration(
                      labelText: 'Quotation Reference',
                    ),
                    validator: (value) =>
                        value != null &&
                            value.trim().isNotEmpty &&
                            _quotationDate == null
                        ? 'Select Quotation Date'
                        : null,
                  ),
                ),
                _fieldBox(
                  _dateField(
                    'Quotation Date',
                    _quotationDate,
                    (value) => _quotationDate = value,
                    optional: true,
                  ),
                ),
                _fieldBox(
                  _dateField(
                    'Requested Delivery Date',
                    _deliveryDate,
                    (value) => _deliveryDate = value,
                  ),
                ),
                _fieldBox(
                  SearchableSelectField<String>(
                    value: _plantCode,
                    labelText: 'Plant *',
                    searchHint: 'Search plant',
                    options: _plants
                        .map(
                          (plant) => SearchableSelectOption(
                            value: plant['code'].toString(),
                            label: '${plant['code']} — ${plant['name']}',
                            searchTerms: [
                              plant['code'].toString(),
                              plant['name']?.toString() ?? '',
                            ],
                          ),
                        )
                        .toList(),
                    onChanged: (value) => setState(() => _plantCode = value),
                    validator: (value) =>
                        value == null ? 'Plant is required' : null,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Order Items',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _supplierCode == null ? null : _addItem,
                  icon: const Icon(Icons.add),
                  label: const Text('Add Item'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ...List.generate(
              _items.length,
              (index) => _itemCard(index, _items[index]),
            ),
            const SizedBox(height: 20),
            Text(
              'Payment & Tax',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 16,
              runSpacing: 16,
              children: [
                _fieldBox(
                  TextFormField(
                    controller: _paymentTerms,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Payment Terms (days)',
                    ),
                    validator: (value) =>
                        _positiveNumber(
                          value,
                          'Payment terms',
                          allowZero: true,
                        ) ??
                        _nonNegativeInteger(value, 'Payment terms'),
                  ),
                ),
                _fieldBox(
                  _numberField(
                    _discount,
                    'Discount Amount (IDR)',
                    allowZero: true,
                  ),
                ),
                _fieldBox(_numberField(_ppn, 'PPN Rate (%)', allowZero: true)),
                _fieldBox(
                  _numberField(_pph23, 'PPh 23 Rate (%)', allowZero: true),
                ),
              ],
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _notes,
              minLines: 3,
              maxLines: 5,
              decoration: const InputDecoration(labelText: 'General Note'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _fieldBox(Widget child) => SizedBox(width: 285, child: child);

  Widget _numberField(
    TextEditingController controller,
    String label, {
    bool allowZero = false,
  }) {
    return TextFormField(
      controller: controller,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(labelText: label),
      validator: (value) => _positiveNumber(value, label, allowZero: allowZero),
    );
  }

  Widget _dateField(
    String label,
    DateTime? value,
    ValueChanged<DateTime> onChanged, {
    bool optional = false,
  }) {
    return InkWell(
      onTap: () async {
        final selected = await _pickDate(value ?? DateTime.now());
        if (selected != null) setState(() => onChanged(selected));
      },
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          suffixIcon: optional && value != null
              ? IconButton(
                  onPressed: () => setState(() => _quotationDate = null),
                  icon: const Icon(Icons.clear),
                )
              : const Icon(Icons.calendar_today_outlined),
        ),
        child: Text(value == null ? '-' : _date(value)),
      ),
    );
  }

  Widget _itemCard(int index, _OrderItemDraft item) {
    final candidates = _candidatesForItem();
    if (item.candidateKey != null &&
        !candidates.any((c) => _candidateKey(c) == item.candidateKey)) {
      candidates.addAll(
        _soCandidates.where((c) => _candidateKey(c) == item.candidateKey),
      );
    }
    final productOptions = [..._products];
    if (item.productCode != null &&
        !productOptions.any((p) => p['code'] == item.productCode)) {
      final old = widget.order?.items.where((p) => p.id == item.id);
      productOptions.add({
        'code': item.productCode,
        'part_name': old != null && old.isNotEmpty
            ? old.first.partName
            : item.productCode,
      });
    }
    return Card(
      key: ObjectKey(item),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            if (item.productCode != null &&
                _productsLoaded &&
                !_supplierCompatible(item))
              Text(
                'Product ${item.productCode} is not available from the selected supplier.',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Item ${index + 1}',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  onPressed: _items.length == 1
                      ? null
                      : () => _removeItem(index),
                  icon: const Icon(Icons.delete_outline),
                  color: Theme.of(context).colorScheme.error,
                ),
              ],
            ),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                if (_purchasePurpose == 'sales_order')
                  SizedBox(
                    width: 390,
                    child: SearchableSelectField<String>(
                      value: item.candidateKey,
                      labelText: _orderKind == 'subcontract'
                          ? 'SO Product *'
                          : 'SO Product / BOM Material *',
                      searchHint: _salesOrderNumber == null
                          ? 'Select Sales Order first'
                          : 'Search linked product',
                      options: candidates
                          .map(
                            (candidate) => SearchableSelectOption(
                              value: _candidateKey(candidate),
                              label:
                                  '${candidate['product_code']} — ${candidate['product_name']} • max ${formatQuantity(candidate['quantity'], candidate['unit'].toString())} ${candidate['unit']}',
                              searchTerms: [
                                candidate['product_code'].toString(),
                                candidate['product_name']?.toString() ?? '',
                                candidate['description']?.toString() ?? '',
                              ],
                            ),
                          )
                          .toList(),
                      onChanged: (key) => setState(() {
                        final candidate = candidates.firstWhere(
                          (entry) => _candidateKey(entry) == key,
                        );
                        item.candidateKey = key;
                        item.salesOrderItemId =
                            candidate['sales_order_item_id'] as int;
                        item.productCode = candidate['product_code'].toString();
                        item.unit = candidate['unit'].toString();
                        item.quantity.text = formatQuantity(
                          candidate['quantity'],
                          item.unit,
                        );
                        item.processFromCode = null;
                        item.processToCode = null;
                      }),
                      validator: (value) =>
                          value == null ? 'Linked product is required' : null,
                    ),
                  )
                else
                  SizedBox(
                    width: 310,
                    child: SearchableSelectField<String>(
                      value: item.productCode,
                      labelText: 'Product *',
                      searchHint: 'Search product',
                      options: productOptions
                          .map(
                            (product) => SearchableSelectOption(
                              value: product['code'].toString(),
                              label: productSelectLabel(product),
                              searchTerms: [
                                product['code'].toString(),
                                product['description']?.toString() ?? '',
                                product['part_name']?.toString() ?? '',
                                product['part_no']?.toString() ?? '',
                              ],
                            ),
                          )
                          .toList(),
                      onChanged: (value) =>
                          setState(() => item.productCode = value),
                      validator: (value) =>
                          value == null ? 'Product is required' : null,
                    ),
                  ),
                if (_orderKind == 'subcontract' && item.productCode != null)
                  ..._subcontractProcessFields(item, candidates),
                SizedBox(
                  width: 180,
                  child: TextFormField(
                    controller: item.quantity,
                    keyboardType: TextInputType.numberWithOptions(
                      decimal: !isDiscreteUnit(item.unit),
                    ),
                    decoration: const InputDecoration(labelText: 'Quantity'),
                    onChanged: (_) => setState(() {}),
                    validator: (value) =>
                        quantityValidationError(value, item.unit),
                  ),
                ),
                SizedBox(
                  width: 150,
                  child: DropdownButtonFormField<String>(
                    initialValue: item.unit,
                    decoration: const InputDecoration(labelText: 'Unit'),
                    items: inventoryUnits
                        .map(
                          (unit) => DropdownMenuItem(
                            value: unit,
                            child: Text(unitLabel(unit)),
                          ),
                        )
                        .toList(),
                    onChanged: _purchasePurpose == 'internal_stock'
                        ? (value) => setState(() => item.unit = value ?? 'pcs')
                        : null,
                  ),
                ),
                SizedBox(
                  width: 210,
                  child: _numberField(
                    item.price,
                    'Unit Price (IDR)',
                    allowZero: true,
                  ),
                ),
                SizedBox(
                  width: 260,
                  child: TextFormField(
                    controller: item.remark,
                    decoration: const InputDecoration(labelText: 'Remark'),
                  ),
                ),
              ],
            ),
            if (widget.order?.status == 'approved') ...[
              const SizedBox(height: 12),
              _revisionQuantityPreview(item),
            ],
          ],
        ),
      ),
    );
  }

  Widget _revisionNotice() => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: const Color(0xFFFFFAEB),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: const Color(0xFFFEC84B)),
    ),
    child: const Text(
      'Received quantities remain in the receiving history. Reducing the PO below received quantity closes it with excess receipt; increasing it can reopen the PO. Quantities already dispatched to a subcontractor cannot be reduced below the in-transit amount.',
    ),
  );

  Widget _revisionQuantityPreview(_OrderItemDraft item) {
    final proposed = double.tryParse(item.quantity.text) ?? 0;
    final outstanding = (proposed - item.receivedQuantity)
        .clamp(0, double.infinity)
        .toDouble();
    final excess = (item.receivedQuantity - proposed)
        .clamp(0, double.infinity)
        .toDouble();
    final unit = unitLabel(item.unit);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Wrap(
        spacing: 20,
        runSpacing: 8,
        children: [
          Text(
            'Received: ${formatQuantity(item.receivedQuantity, item.unit)} $unit',
          ),
          Text('Still due: ${formatQuantity(outstanding, item.unit)} $unit'),
          Text('Excess receipt: ${formatQuantity(excess, item.unit)} $unit'),
          if (item.inTransitQuantity > 0)
            Text(
              'Subcontract in transit: ${formatQuantity(item.inTransitQuantity, item.unit)} $unit',
            ),
          if (proposed < item.inTransitQuantity)
            const Text(
              'Quantity cannot be lower than subcontract output in transit.',
              style: TextStyle(color: Color(0xFFB42318)),
            ),
        ],
      ),
    );
  }

  List<Widget> _subcontractProcessFields(
    _OrderItemDraft item,
    List<Map<String, dynamic>> candidates,
  ) {
    final matching = candidates.where(
      (entry) =>
          entry['product_code'] == item.productCode &&
          entry['sales_order_item_id'] == item.salesOrderItemId,
    );
    final candidate = matching.isEmpty ? null : matching.first;
    final stages = List<Map<String, dynamic>>.from(
      candidate?['process_stages'] as List? ?? const [],
    );
    final options = stages
        .map(
          (stage) => SearchableSelectOption<String>(
            value: stage['code'].toString(),
            label: '${stage['code']} — ${stage['name']}',
            searchTerms: [
              stage['code'].toString(),
              stage['name']?.toString() ?? '',
            ],
          ),
        )
        .toList();
    return [
      SizedBox(
        width: 240,
        child: SearchableSelectField<String>(
          value: item.processFromCode,
          labelText: 'Subcontract starts after (optional)',
          searchHint: 'Select completed process',
          options: options,
          onChanged: (value) => setState(() => item.processFromCode = value),
        ),
      ),
      SizedBox(
        width: 240,
        child: SearchableSelectField<String>(
          value: item.processToCode,
          labelText: 'Return at process *',
          searchHint: 'Select return process',
          options: options,
          onChanged: (value) => setState(() => item.processToCode = value),
          validator: (value) =>
              value == null ? 'Return process is required' : null,
        ),
      ),
    ];
  }
}

class _OrderItemDraft {
  _OrderItemDraft({
    this.id,
    this.productCode,
    this.salesOrderItemId,
    this.candidateKey,
    this.processFromCode,
    this.processToCode,
    String quantity = '',
    String price = '',
    String remark = '',
    this.unit = 'pcs',
    this.receivedQuantity = 0,
    this.inTransitQuantity = 0,
  }) : quantity = TextEditingController(text: quantity),
       price = TextEditingController(text: price),
       remark = TextEditingController(text: remark);

  factory _OrderItemDraft.fromModel(PurchaseOrderItemModel item) {
    return _OrderItemDraft(
      id: item.id,
      productCode: item.productCode,
      salesOrderItemId: item.salesOrderItemId,
      candidateKey: item.salesOrderItemId == null
          ? null
          : '${item.salesOrderItemId}|${item.productCode}',
      processFromCode: item.processFromCode,
      processToCode: item.processToCode,
      quantity: formatQuantity(item.quantityGrams, item.unit),
      price: item.unitPrice.toString(),
      remark: item.remark,
      unit: item.unit,
      receivedQuantity: item.receivedQuantity,
      inTransitQuantity: item.inTransitQuantity,
    );
  }

  String? productCode;
  int? salesOrderItemId;
  String? candidateKey;
  String? processFromCode;
  String? processToCode;
  final int? id;
  String unit;
  final double receivedQuantity;
  final double inTransitQuantity;
  final TextEditingController quantity;
  final TextEditingController price;
  final TextEditingController remark;

  void dispose() {
    quantity.dispose();
    price.dispose();
    remark.dispose();
  }
}
