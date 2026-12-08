import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../shared/app_module_scaffold.dart';
import '../../shared/app_sidebar.dart';
import '../../shared/modal_widgets.dart';
import '../../shared/pdf_preview.dart';
import '../../shared/product_qr_label_dialog.dart';
import '../../shared/searchable_select_field.dart';
import '../../shared/units.dart';
import '../auth/auth_controller.dart';

class PurchaseRequestPage extends StatefulWidget {
  const PurchaseRequestPage({super.key, required this.auth});
  final AuthController auth;
  @override
  State<PurchaseRequestPage> createState() => _PurchaseRequestPageState();
}

class _PurchaseRequestPageState extends State<PurchaseRequestPage> {
  List<Map<String, dynamic>> _items = [];
  List<Map<String, dynamic>> _salesOrders = [];
  List<Map<String, dynamic>> _plants = [];
  String? _error;
  bool _loading = true;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final responses = await Future.wait([
        widget.auth.api.getJson('/purchase-requests?page=1&size=100'),
        widget.auth.api.getJson('/master-data/plants?page=1&size=100'),
        widget.auth.api.getJson('/purchase-requests/sales-orders?size=100'),
      ]);
      if (mounted) {
        setState(() {
          _items = (responses[0]['items'] as List).cast<Map<String, dynamic>>();
          _plants = (responses[1]['items'] as List)
              .cast<Map<String, dynamic>>();
          _salesOrders = (responses[2]['items'] as List)
              .cast<Map<String, dynamic>>();
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _pdf(Map<String, dynamic> pr) async {
    final n = pr['request_number'].toString();
    try {
      await openPdfPreview(
        loadBytes: () => widget.auth.api.getBytes(
          '/purchase-requests/${Uri.encodeComponent(n)}/pdf',
        ),
        filename: 'purchase-request-$n.pdf',
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Purchase Request $n PDF opened')),
        );
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Unable to open PDF: $error')));
      }
    }
  }

  String _plantLabel(String code) {
    for (final plant in _plants) {
      if (plant['code']?.toString() == code) {
        return '${plant['code']} — ${plant['name']}';
      }
    }
    return code;
  }

  String _candidateKey(Map<String, dynamic> candidate) =>
      '${candidate['sales_order_item_id']}:${candidate['product_code']}';

  Future<void> _review(Map<String, dynamic> pr, bool approve) async {
    String reason = '';
    if (!approve) {
      final c = TextEditingController();
      reason =
          await showDialog<String>(
            context: context,
            builder: (x) => AlertDialog(
              title: const Text('Reject Purchase Request'),
              content: TextField(
                controller: c,
                decoration: const InputDecoration(labelText: 'Reason *'),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(x),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(x, c.text),
                  child: const Text('Reject'),
                ),
              ],
            ),
          ) ??
          '';
      if (reason.trim().length < 3) return;
    }
    try {
      await widget.auth.api.postJson(
        '/purchase-requests/${pr['request_number']}/${approve ? 'approve' : 'reject'}',
        approve ? {} : {'reason': reason.trim()},
      );
      await _load();
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  Future<void> _approvePartial(Map<String, dynamic> pr) async {
    try {
      pr = await widget.auth.api.getJson(
        '/purchase-requests/${Uri.encodeComponent(pr['request_number'].toString())}',
      );
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
      return;
    }
    if (!mounted) return;
    final lines = (pr['items'] as List)
        .cast<Map<String, dynamic>>()
        .map(_PurchaseRequestApprovalLine.fromJson)
        .toList();
    final reviewed = await showDialog<bool>(
      context: context,
      builder: (_) => _PurchaseRequestApprovalDialog(
        requestNumber: pr['request_number'].toString(),
        lines: lines,
        onSubmit: (payload) => widget.auth.api.postJson(
          '/purchase-requests/${Uri.encodeComponent(pr['request_number'].toString())}/approve',
          payload,
        ),
      ),
    );
    if (reviewed == true) _load();
  }

  Future<void> _showDetail(Map<String, dynamic> summary) async {
    final number = summary['request_number'].toString();
    try {
      final request = await widget.auth.api.getJson(
        '/purchase-requests/${Uri.encodeComponent(number)}',
      );
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => _PurchaseRequestDetailDialog(
          request: request,
          plantLabel: _plantLabel,
        ),
      );
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  @override
  Widget build(BuildContext context) => AppModuleScaffold(
    auth: widget.auth,
    activeModule: AppModule.purchaseRequest,
    title: 'Purchase Request',
    floatingActionButton: FloatingActionButton.extended(
      onPressed: () => _form(context),
      icon: const Icon(Icons.add),
      label: const Text('Create Request'),
    ),
    body: SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Purchase Requests',
              style: Theme.of(
                context,
              ).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              '${_items.length} request records',
              style: const TextStyle(color: Color(0xFF667085)),
            ),
            const SizedBox(height: 20),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                  ? Center(child: Text(_error!))
                  : ListView.separated(
                      itemCount: _items.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (_, i) {
                        final p = _items[i];
                        return Card(
                          child: ListTile(
                            onTap: () => _showDetail(p),
                            title: Text(
                              '${p['request_number']} — ${p['created_by_name']}',
                            ),
                            subtitle: Text(
                              '${p['status']} • ${p['request_type'] == 'free_text' ? 'Free-text' : 'Master Data'} • SO ${p['sales_order_number'] ?? '-'} • ${(p['items'] as List).length} product(s)\n${(p['items'] as List).map((item) => '${item['product_code'] ?? item['part_name']} — ${item['description']}').join('\n')}',
                            ),
                            isThreeLine: true,
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: 'View PDF',
                                  onPressed: () => _pdf(p),
                                  icon: const Icon(
                                    Icons.picture_as_pdf_outlined,
                                  ),
                                ),
                                if (p['can_edit'] == true ||
                                    p['can_review'] == true)
                                  PopupMenuButton<String>(
                                    onSelected: (a) {
                                      if (a == 'edit') {
                                        _form(context, existing: p);
                                      }
                                      if (a == 'approve') {
                                        _approvePartial(p);
                                      }
                                      if (a == 'reject') {
                                        _review(p, false);
                                      }
                                    },
                                    itemBuilder: (_) => [
                                      if (p['can_edit'] == true)
                                        const PopupMenuItem(
                                          value: 'edit',
                                          child: Text('Edit'),
                                        ),
                                      if (p['can_review'] == true) ...[
                                        const PopupMenuItem(
                                          value: 'approve',
                                          child: Text('Approve'),
                                        ),
                                        const PopupMenuItem(
                                          value: 'reject',
                                          child: Text('Reject'),
                                        ),
                                      ],
                                    ],
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    ),
  );
  Future<void> _form(
    BuildContext context, {
    Map<String, dynamic>? existing,
  }) async {
    final existingItems = (existing?['items'] as List? ?? const []);
    final lines = existingItems.isEmpty
        ? [_PurchaseRequestLine()]
        : existingItems
              .map(
                (item) =>
                    _PurchaseRequestLine.fromJson(item as Map<String, dynamic>),
              )
              .toList();
    final notes = TextEditingController(
      text: existing?['notes']?.toString() ?? '',
    );
    var requestType = existing?['request_type']?.toString() ?? 'master_data';
    String? plantCode = existing?['delivery_plant_code']?.toString();
    String? salesOrderNumber = existing?['sales_order_number']?.toString();
    var requestedDeliveryDate =
        DateTime.tryParse(
          existing?['requested_delivery_date']?.toString() ?? '',
        ) ??
        DateTime.now();
    final ok = await showDialog<bool>(
      context: context,
      builder: (x) => StatefulBuilder(
        builder: (x, setDialogState) => AlertDialog(
          title: Text(
            existing == null
                ? 'Create Purchase Request'
                : 'Edit Purchase Request',
          ),
          content: SizedBox(
            width: 560,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (existing == null)
                    SearchableSelectField<String>(
                      value: requestType,
                      labelText: 'Product Source *',
                      searchHint: 'Select product source',
                      options: const [
                        SearchableSelectOption(
                          value: 'master_data',
                          label: 'Master Data Product',
                        ),
                        SearchableSelectOption(
                          value: 'free_text',
                          label: 'Free-text Product',
                        ),
                      ],
                      onChanged: (value) => setDialogState(() {
                        if (value == null) return;
                        requestType = value;
                        salesOrderNumber = null;
                        for (final line in lines) {
                          line.clearProduct();
                        }
                      }),
                    )
                  else
                    InputDecorator(
                      decoration: const InputDecoration(
                        labelText: 'Request Type',
                      ),
                      child: Text(
                        requestType == 'free_text'
                            ? 'Free-text Product'
                            : 'Master Data Product',
                      ),
                    ),
                  if (requestType == 'master_data') ...[
                    const SizedBox(height: 12),
                    SearchableSelectField<String>(
                      value: salesOrderNumber,
                      labelText: 'Sales Order *',
                      searchHint: 'Search SO or customer',
                      options: _salesOrders
                          .map(
                            (order) => SearchableSelectOption(
                              value: order['sales_order_number'].toString(),
                              label:
                                  '${order['sales_order_number']} — ${order['customer_name']}',
                              searchTerms: [
                                order['sales_order_number'].toString(),
                                order['customer_po_number']?.toString() ?? '',
                                order['customer_name']?.toString() ?? '',
                              ],
                            ),
                          )
                          .toList(),
                      onChanged: (value) => setDialogState(() {
                        salesOrderNumber = value;
                        for (final line in lines) {
                          line.clearProduct();
                        }
                      }),
                      validator: (value) => value == null ? 'Required' : null,
                    ),
                  ],
                  const SizedBox(height: 12),
                  SearchableSelectField<String>(
                    value: plantCode,
                    labelText: 'Receiving Plant *',
                    searchHint: 'Search receiving plant',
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
                    onChanged: (value) =>
                        setDialogState(() => plantCode = value),
                    validator: (value) => value == null ? 'Required' : null,
                  ),
                  const SizedBox(height: 8),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Expected Arrival Date *'),
                    subtitle: Text(
                      '${requestedDeliveryDate.year.toString().padLeft(4, '0')}-${requestedDeliveryDate.month.toString().padLeft(2, '0')}-${requestedDeliveryDate.day.toString().padLeft(2, '0')}',
                    ),
                    trailing: const Icon(Icons.calendar_today_outlined),
                    onTap: () async {
                      final value = await showDatePicker(
                        context: x,
                        initialDate: requestedDeliveryDate,
                        firstDate: DateTime.now(),
                        lastDate: DateTime(2200),
                      );
                      if (value != null) {
                        setDialogState(() => requestedDeliveryDate = value);
                      }
                    },
                  ),
                  const Divider(),
                  const Text('Requested Products'),
                  const SizedBox(height: 8),
                  for (var index = 0; index < lines.length; index++) ...[
                    _PurchaseRequestLineFields(
                      key: ObjectKey(lines[index]),
                      index: index,
                      line: lines[index],
                      freeText: requestType == 'free_text',
                      candidates: _candidatesForSalesOrder(
                        salesOrderNumber,
                        lines,
                      ),
                      onChanged: (candidate) => setDialogState(() {
                        final line = lines[index];
                        line.selectCandidate(candidate);
                      }),
                      onUnitChanged: (unit) => setDialogState(() {
                        lines[index].unit = unit;
                      }),
                      canRemove: lines.length > 1,
                      onRemove: () => setDialogState(() {
                        lines.removeAt(index).dispose();
                      }),
                    ),
                    const SizedBox(height: 12),
                  ],
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: () => setDialogState(
                        () => lines.add(_PurchaseRequestLine()),
                      ),
                      icon: const Icon(Icons.add),
                      label: const Text('Add Product'),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: notes,
                    maxLines: 2,
                    decoration: const InputDecoration(labelText: 'Notes'),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(x),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                if (plantCode == null ||
                    (requestType == 'master_data' &&
                        salesOrderNumber == null) ||
                    lines.any(
                      (line) =>
                          (requestType == 'master_data' &&
                              (line.productCode == null ||
                                  line.salesOrderItemId == null)) ||
                          (requestType == 'free_text' &&
                              line.productNameController.text.trim().isEmpty) ||
                          line.quantity.text.trim().isEmpty ||
                          line.unit == null,
                    )) {
                  ScaffoldMessenger.of(x).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'Complete the required product, quantity, and unit fields for every line',
                      ),
                    ),
                  );
                  return;
                }
                try {
                  final body = {
                    'request_date': DateTime.now().toIso8601String().substring(
                      0,
                      10,
                    ),
                    'request_type': requestType,
                    'requested_delivery_date': requestedDeliveryDate
                        .toIso8601String()
                        .substring(0, 10),
                    'sales_order_number': requestType == 'master_data'
                        ? salesOrderNumber
                        : null,
                    'delivery_plant_code': plantCode,
                    'notes': notes.text,
                    'items': [
                      for (final line in lines)
                        {
                          'product_code': requestType == 'master_data'
                              ? line.productCode
                              : null,
                          'sales_order_item_id': requestType == 'master_data'
                              ? line.salesOrderItemId
                              : null,
                          'part_name': requestType == 'free_text'
                              ? line.productNameController.text.trim()
                              : null,
                          'part_no': requestType == 'free_text'
                              ? line.partNoController.text.trim()
                              : null,
                          'description': requestType == 'free_text'
                              ? line.descriptionController.text.trim()
                              : line.description ?? '',
                          'quantity': line.quantity.text.trim(),
                          'unit': line.unit,
                          'remark': line.remark.text.trim(),
                        },
                    ],
                  };
                  if (existing == null) {
                    await widget.auth.api.postJson('/purchase-requests', body);
                  } else {
                    await widget.auth.api.patchJson(
                      '/purchase-requests/${Uri.encodeComponent(existing['request_number'].toString())}',
                      body,
                    );
                  }
                  if (x.mounted) Navigator.pop(x, true);
                } on ApiException catch (e) {
                  if (x.mounted) {
                    ScaffoldMessenger.of(
                      x,
                    ).showSnackBar(SnackBar(content: Text(e.message)));
                  }
                }
              },
              child: const Text('Submit'),
            ),
          ],
        ),
      ),
    );
    for (final line in lines) {
      line.dispose();
    }
    notes.dispose();
    if (ok == true) _load();
  }

  List<Map<String, dynamic>> _candidatesForSalesOrder(
    String? soNumber,
    List<_PurchaseRequestLine> lines,
  ) {
    for (final order in _salesOrders) {
      if (order['sales_order_number']?.toString() == soNumber) {
        final candidates = (order['items'] as List)
            .cast<Map<String, dynamic>>()
            .toList();
        for (final line in lines) {
          if (line.productCode == null || line.salesOrderItemId == null) {
            continue;
          }
          final key = '${line.salesOrderItemId}:${line.productCode}';
          if (candidates.every(
            (candidate) => _candidateKey(candidate) != key,
          )) {
            candidates.add({
              'sales_order_item_id': line.salesOrderItemId,
              'product_code': line.productCode,
              'product_name': line.productName ?? line.productCode,
              'description': line.description ?? '',
              'quantity': line.quantity.text,
              'unit': line.unit ?? 'pcs',
            });
          }
        }
        return candidates;
      }
    }
    return const [];
  }
}

class _PurchaseRequestApprovalLine {
  _PurchaseRequestApprovalLine({
    required this.itemId,
    required this.productLabel,
    required this.requestedQuantity,
    required this.unit,
    required this.requiresSupplier,
    required this.suppliers,
  }) : approvedQuantity = TextEditingController(text: requestedQuantity),
       reason = TextEditingController() {
    final primary = suppliers.where((s) => s['is_primary'] == true);
    supplierCode = primary.isNotEmpty
        ? primary.first['supplier_code']?.toString()
        : suppliers.length == 1
        ? suppliers.first['supplier_code']?.toString()
        : null;
  }

  factory _PurchaseRequestApprovalLine.fromJson(
    Map<String, dynamic> json,
  ) => _PurchaseRequestApprovalLine(
    itemId: json['id'] as int,
    productLabel:
        '${json['product_code'] ?? json['part_name']} — ${json['description']}',
    requestedQuantity: formatQuantity(
      json['quantity'],
      json['unit']?.toString() ?? 'pcs',
    ),
    unit: json['unit']?.toString() ?? 'pcs',
    requiresSupplier: json['product_code'] != null,
    suppliers: (json['available_suppliers'] as List? ?? const [])
        .cast<Map<String, dynamic>>()
        .where((s) => s['is_active'] == true)
        .toList(),
  );

  final int itemId;
  final String productLabel;
  final String requestedQuantity;
  final String unit;
  final bool requiresSupplier;
  final List<Map<String, dynamic>> suppliers;
  String? supplierCode;
  bool approved = true;
  final TextEditingController approvedQuantity;
  final TextEditingController reason;

  void dispose() {
    approvedQuantity.dispose();
    reason.dispose();
  }
}

class _PurchaseRequestApprovalDialog extends StatefulWidget {
  const _PurchaseRequestApprovalDialog({
    required this.requestNumber,
    required this.lines,
    required this.onSubmit,
  });

  final String requestNumber;
  final List<_PurchaseRequestApprovalLine> lines;
  final Future<void> Function(Map<String, dynamic> payload) onSubmit;

  @override
  State<_PurchaseRequestApprovalDialog> createState() =>
      _PurchaseRequestApprovalDialogState();
}

class _PurchaseRequestApprovalDialogState
    extends State<_PurchaseRequestApprovalDialog> {
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final line in widget.lines) {
      line.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() => _error = null);
    for (final line in widget.lines) {
      final quantity = double.tryParse(line.approvedQuantity.text.trim());
      if (line.approved && line.requiresSupplier && line.supplierCode == null) {
        setState(
          () => _error = 'Select a supplier for every approved product.',
        );
        return;
      }
      if (line.approved && (quantity == null || quantity <= 0)) {
        setState(
          () => _error = 'Enter an approved quantity for every selected item.',
        );
        return;
      }
      final changed =
          line.approved &&
          line.approvedQuantity.text.trim() != line.requestedQuantity;
      if ((!line.approved || changed) && line.reason.text.trim().length < 3) {
        setState(
          () =>
              _error = 'A reason is required for a rejected or adjusted item.',
        );
        return;
      }
    }
    setState(() => _saving = true);
    try {
      await widget.onSubmit({
        'items': widget.lines
            .map(
              (line) => {
                'item_id': line.itemId,
                'approved': line.approved,
                'approved_quantity': line.approved
                    ? line.approvedQuantity.text.trim()
                    : '0',
                'reason': line.reason.text.trim(),
                if (line.approved && line.requiresSupplier)
                  'supplier_code': line.supplierCode,
              },
            )
            .toList(),
      });
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Review ${widget.requestNumber}'),
    content: SizedBox(
      width: 720,
      child: ModalScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Select the items to approve. Adjusted or rejected items require a reason.',
            ),
            const SizedBox(height: 12),
            ...widget.lines.map(
              (line) => Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        value: line.approved,
                        title: Text(line.productLabel),
                        subtitle: Text(
                          'Requested: ${line.requestedQuantity} ${line.unit}',
                        ),
                        onChanged: _saving
                            ? null
                            : (value) => setState(
                                () => line.approved = value ?? false,
                              ),
                      ),
                      if (line.requiresSupplier) ...[
                        SearchableSelectField<String>(
                          value: line.supplierCode,
                          labelText: 'Supplier *',
                          searchHint: 'Search supplier code or name',
                          enabled: line.approved && !_saving,
                          options: line.suppliers
                              .map(
                                (s) => SearchableSelectOption<String>(
                                  value: s['supplier_code'].toString(),
                                  label:
                                      '${s['supplier_code']} — ${s['supplier_name']}${s['is_primary'] == true ? ' (Primary)' : ''}',
                                ),
                              )
                              .toList(),
                          emptyMessage:
                              'No active suppliers. Update the product in Master Data first.',
                          onChanged: (value) =>
                              setState(() => line.supplierCode = value),
                        ),
                        const SizedBox(height: 12),
                      ],
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: line.approvedQuantity,
                              enabled: line.approved && !_saving,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                              decoration: InputDecoration(
                                labelText: 'Approved Quantity (${line.unit})',
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: line.reason,
                              enabled: !_saving,
                              decoration: const InputDecoration(
                                labelText: 'Reason',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _saving ? null : () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _saving ? null : _submit,
        child: Text(_saving ? 'Reviewing...' : 'Submit Review'),
      ),
    ],
  );
}

class _PurchaseRequestDetailDialog extends StatelessWidget {
  const _PurchaseRequestDetailDialog({
    required this.request,
    required this.plantLabel,
  });

  final Map<String, dynamic> request;
  final String Function(String code) plantLabel;

  String _text(Object? value) {
    final result = value?.toString().trim() ?? '';
    return result.isEmpty ? '-' : result;
  }

  String _quantity(Map<String, dynamic> item) =>
      formatQuantity(item['quantity'], item['unit']?.toString() ?? 'pcs');

  @override
  Widget build(BuildContext context) {
    final status = _text(request['status']).replaceAll('_', ' ');
    final items = (request['items'] as List? ?? const [])
        .cast<Map<String, dynamic>>();
    final plantCode = _text(request['delivery_plant_code']);
    return AlertDialog(
      title: const Text('Purchase Request Detail'),
      content: SizedBox(
        width: 900,
        child: ModalScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DetailValue(
                label: 'Request Number',
                value: _text(request['request_number']),
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 28,
                runSpacing: 12,
                children: [
                  _detail('Status', status),
                  _detail(
                    'Request Type',
                    request['request_type'] == 'free_text'
                        ? 'Free-text Product'
                        : 'Master Data Product',
                  ),
                  _detail('Request Date', _text(request['request_date'])),
                  _detail('Sales Order', _text(request['sales_order_number'])),
                  _detail(
                    'Expected Arrival Date',
                    _text(request['requested_delivery_date']),
                  ),
                  _detail('Requested By', _text(request['created_by_name'])),
                  _detail('Department Code', _text(request['department_code'])),
                  _detail(
                    'Receiving Plant',
                    plantCode == '-' ? '-' : plantLabel(plantCode),
                  ),
                  if (request['reviewed_at'] != null)
                    _detail('Reviewed At', _text(request['reviewed_at'])),
                ],
              ),
              const SizedBox(height: 20),
              Text(
                'Requested Products',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              ModalHorizontalScroll(
                child: DataTable(
                  headingRowColor: const WidgetStatePropertyAll(Colors.white),
                  columns: const [
                    DataColumn(label: Text('Product')),
                    DataColumn(label: Text('Part No')),
                    DataColumn(label: Text('Description')),
                    DataColumn(label: Text('Requested Qty'), numeric: true),
                    DataColumn(label: Text('Approved Qty'), numeric: true),
                    DataColumn(label: Text('Line Status')),
                    DataColumn(label: Text('Review Reason')),
                    DataColumn(label: Text('Remark')),
                    DataColumn(label: Text('Generated PO')),
                    DataColumn(label: Text('Supplier')),
                  ],
                  rows: items
                      .map(
                        (item) => DataRow(
                          cells: [
                            DataCell(
                              item['product_code'] == null
                                  ? SelectableText(_text(item['part_name']))
                                  : CopyableCodeText(
                                      _text(item['product_code']),
                                    ),
                            ),
                            DataCell(SelectableText(_text(item['part_no']))),
                            DataCell(
                              SizedBox(
                                width: 220,
                                child: SelectableText(
                                  _text(item['description']),
                                ),
                              ),
                            ),
                            DataCell(
                              Text('${_quantity(item)} ${_text(item['unit'])}'),
                            ),
                            DataCell(
                              Text(
                                item['approved_quantity'] == null
                                    ? '-'
                                    : '${formatQuantity(item['approved_quantity'], item['unit']?.toString() ?? 'pcs')} ${_text(item['unit'])}',
                              ),
                            ),
                            DataCell(
                              Text(
                                _text(
                                  item['approval_status'],
                                ).replaceAll('_', ' '),
                              ),
                            ),
                            DataCell(
                              SizedBox(
                                width: 180,
                                child: SelectableText(
                                  _text(item['review_reason']),
                                ),
                              ),
                            ),
                            DataCell(
                              SizedBox(
                                width: 180,
                                child: SelectableText(_text(item['remark'])),
                              ),
                            ),
                            DataCell(
                              CopyableCodeText(
                                _text(item['purchase_order_number']),
                              ),
                            ),
                            DataCell(
                              SizedBox(
                                width: 200,
                                child: SelectableText(
                                  item['supplier_code'] == null
                                      ? '-'
                                      : '${item['supplier_code']} — ${item['supplier_name'] ?? ''}',
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                      .toList(),
                ),
              ),
              const SizedBox(height: 16),
              _detail('Notes', _text(request['notes']), maxWidth: 800),
              const Divider(height: 30),
              Wrap(
                spacing: 28,
                runSpacing: 14,
                children: [
                  _qrSignature(
                    'Requested By',
                    _text(request['created_by_name']),
                    _text(request['creator_qr_payload']),
                  ),
                  if (_text(request['review_qr_payload']) != '-')
                    _qrSignature(
                      status == 'rejected' ? 'Rejected By' : 'Approved By',
                      _text(request['reviewed_by_name']),
                      _text(request['review_qr_payload']),
                    ),
                ],
              ),
              if (_text(request['rejection_reason']) != '-') ...[
                const SizedBox(height: 16),
                _detail(
                  'Rejection Reason',
                  _text(request['rejection_reason']),
                  maxWidth: 520,
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }

  Widget _detail(String label, String value, {double maxWidth = 260}) =>
      SizedBox(
        width: maxWidth,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: const TextStyle(color: Color(0xFF667085), fontSize: 12),
            ),
            const SizedBox(height: 3),
            DetailValue(label: label, value: value),
          ],
        ),
      );

  Widget _qrSignature(String label, String name, String payload) => SizedBox(
    width: 150,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(color: Color(0xFF667085))),
        const SizedBox(height: 6),
        QrPayloadImage(data: payload, size: 96),
        const SizedBox(height: 4),
        Text(name, style: const TextStyle(fontWeight: FontWeight.w700)),
      ],
    ),
  );
}

class _PurchaseRequestLine {
  String? productCode;
  int? salesOrderItemId;
  String? candidateKey;
  String? productName;
  String? description;
  final productNameController = TextEditingController();
  final partNoController = TextEditingController();
  final descriptionController = TextEditingController();
  final quantity = TextEditingController();
  String? unit;
  final remark = TextEditingController();

  _PurchaseRequestLine();

  _PurchaseRequestLine.fromJson(Map<String, dynamic> json)
    : productCode = json['product_code']?.toString(),
      salesOrderItemId = json['sales_order_item_id'] as int?,
      candidateKey = json['sales_order_item_id'] == null
          ? null
          : '${json['sales_order_item_id']}:${json['product_code']}',
      productName = json['part_name']?.toString(),
      description = json['description']?.toString(),
      unit = json['unit']?.toString() {
    quantity.text = formatQuantity(json['quantity'], unit ?? 'pcs');
    remark.text = json['remark']?.toString() ?? '';
    productNameController.text = productName ?? '';
    partNoController.text = json['part_no']?.toString() ?? '';
    descriptionController.text = description ?? '';
  }

  void selectCandidate(Map<String, dynamic>? candidate) {
    if (candidate == null) return;
    productCode = candidate['product_code'].toString();
    salesOrderItemId = candidate['sales_order_item_id'] as int;
    candidateKey = '$salesOrderItemId:$productCode';
    productName = candidate['product_name']?.toString();
    description = candidate['description']?.toString();
    productNameController.text = productName ?? '';
    descriptionController.text = description ?? '';
    unit = candidate['unit']?.toString();
    if (quantity.text.trim().isEmpty) {
      quantity.text = formatQuantity(candidate['quantity'], unit ?? 'pcs');
    }
  }

  void clearProduct() {
    productCode = null;
    salesOrderItemId = null;
    candidateKey = null;
    productName = null;
    description = null;
    productNameController.clear();
    partNoController.clear();
    descriptionController.clear();
    unit = null;
    quantity.clear();
  }

  void dispose() {
    quantity.dispose();
    remark.dispose();
    productNameController.dispose();
    partNoController.dispose();
    descriptionController.dispose();
  }
}

class _PurchaseRequestLineFields extends StatelessWidget {
  const _PurchaseRequestLineFields({
    super.key,
    required this.index,
    required this.line,
    required this.freeText,
    required this.candidates,
    required this.onChanged,
    required this.onUnitChanged,
    required this.canRemove,
    required this.onRemove,
  });

  final int index;
  final _PurchaseRequestLine line;
  final bool freeText;
  final List<Map<String, dynamic>> candidates;
  final ValueChanged<Map<String, dynamic>?> onChanged;
  final ValueChanged<String?> onUnitChanged;
  final bool canRemove;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(child: Text('Product ${index + 1}')),
              if (canRemove)
                IconButton(
                  tooltip: 'Remove product',
                  onPressed: onRemove,
                  icon: const Icon(Icons.delete_outline),
                ),
            ],
          ),
          if (freeText) ...[
            TextField(
              controller: line.productNameController,
              decoration: const InputDecoration(labelText: 'Product Name *'),
              maxLength: 200,
            ),
            TextField(
              controller: line.partNoController,
              decoration: const InputDecoration(
                labelText: 'Part No (optional)',
              ),
              maxLength: 100,
            ),
            TextField(
              controller: line.descriptionController,
              decoration: const InputDecoration(labelText: 'Description'),
              maxLines: 2,
              maxLength: 4000,
            ),
          ] else
            SearchableSelectField<String>(
              value: line.candidateKey,
              labelText: 'Product *',
              searchHint: 'Search product',
              options: candidates
                  .map(
                    (candidate) => SearchableSelectOption(
                      value:
                          '${candidate['sales_order_item_id']}:${candidate['product_code']}',
                      label:
                          '${candidate['product_name']} — ${candidate['product_code']} • max ${formatQuantity(candidate['quantity'], candidate['unit'].toString())} ${candidate['unit']}',
                      searchTerms: [
                        candidate['product_code'].toString(),
                        candidate['product_name']?.toString() ?? '',
                        candidate['description']?.toString() ?? '',
                      ],
                    ),
                  )
                  .toList(),
              onChanged: (key) {
                for (final candidate in candidates) {
                  if ('${candidate['sales_order_item_id']}:${candidate['product_code']}' ==
                      key) {
                    onChanged(candidate);
                    break;
                  }
                }
              },
              validator: (value) => value == null ? 'Required' : null,
            ),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: line.quantity,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(labelText: 'Quantity *'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: freeText
                    ? DropdownButtonFormField<String>(
                        key: ValueKey('purchase-request-unit-${line.unit}'),
                        initialValue: line.unit,
                        decoration: const InputDecoration(labelText: 'Unit *'),
                        items: inventoryUnits
                            .map(
                              (unit) => DropdownMenuItem(
                                value: unit,
                                child: Text(unit),
                              ),
                            )
                            .toList(),
                        onChanged: onUnitChanged,
                      )
                    : InputDecorator(
                        decoration: const InputDecoration(labelText: 'Unit *'),
                        child: Text(line.unit ?? '-'),
                      ),
              ),
            ],
          ),
          TextField(
            controller: line.remark,
            decoration: const InputDecoration(labelText: 'Remark'),
          ),
        ],
      ),
    ),
  );
}
