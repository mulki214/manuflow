import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../shared/units.dart';
import '../../shared/searchable_select_field.dart';
import '../../shared/select_option_labels.dart';
import 'production_models.dart';

class WipExecutionFormDialog extends StatefulWidget {
  const WipExecutionFormDialog({
    super.key,
    required this.api,
    required this.job,
  });

  final ApiClient api;
  final ProductionWipJobModel job;

  @override
  State<WipExecutionFormDialog> createState() => _WipExecutionFormDialogState();
}

class _WipExecutionFormDialogState extends State<WipExecutionFormDialog> {
  final _key = GlobalKey<FormState>();
  final _processing = TextEditingController();
  final _good = TextEditingController();
  final _repair = TextEditingController(text: '0');
  final _ng = TextEditingController(text: '0');
  final _startTime = TextEditingController(text: '08:00');
  final _endTime = TextEditingController(text: '09:00');
  final _breakMinutes = TextEditingController(text: '0');
  final _ngOverrideReason = TextEditingController();
  final _notes = TextEditingController();
  DateTime _date = DateTime.now();
  String _shift = 'Shift 1';
  String? _nextProcess;
  String? _repairProcess;
  String? _repairRoute;
  String? _machine;
  String? _outputProduct;
  String? _outputUnit;
  List<ProductionProcessModel> _processes = [];
  List<Map<String, dynamic>> _machines = [];
  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _repairRoutes = [];
  Map<String, dynamic>? _outputBom;
  bool _loading = true;
  bool _saving = false;
  bool _goodManuallyAdjusted = false;
  bool _updatingDerivedGood = false;
  bool _updatingDerivedProcessing = false;
  String? _error;

  bool get _isMultiStageProduct => _products.any(
    (product) =>
        product['code']?.toString() == widget.job.productCode &&
        product['category']?.toString() == 'multi_stage_manufactured',
  );

  @override
  void initState() {
    super.initState();
    _processing.text = _number(widget.job.currentQuantity);
    _good.text = _number(widget.job.currentQuantity);
    _outputProduct = widget.job.productCode;
    _outputUnit = widget.job.unit;
    _processing.addListener(_onProcessingChanged);
    _repair.addListener(_onRepairOrNgChanged);
    _ng.addListener(_onRepairOrNgChanged);
    _good.addListener(() {
      if (!_updatingDerivedGood && _isBomConversion) {
        _goodManuallyAdjusted = true;
        _syncProcessingFromOutcomes();
      }
      if (mounted) setState(() {});
    });
    for (final controller in [_startTime, _endTime, _breakMinutes]) {
      controller.addListener(() {
        if (mounted) setState(() {});
      });
    }
    _load();
  }

  @override
  void dispose() {
    _processing.dispose();
    _good.dispose();
    _repair.dispose();
    _ng.dispose();
    _startTime.dispose();
    _endTime.dispose();
    _breakMinutes.dispose();
    _ngOverrideReason.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final responses = await Future.wait([
        widget.api.getJson(
          '/production/processes?page=1&size=100&active_only=true&plant_code=${widget.job.plantCode}',
        ),
        widget.api.getJson('/master-data/machines?page=1&size=100'),
        widget.api.getJson(
          '/production/wip-jobs/${widget.job.id}/output-products',
        ),
        widget.api.getJson(
          '/production/repair-routes?product_code=${widget.job.productCode}',
        ),
      ]);
      if (!mounted) return;
      setState(() {
        _processes = (responses[0]['items'] as List)
            .map(
              (item) =>
                  ProductionProcessModel.fromJson(item as Map<String, dynamic>),
            )
            .toList();
        _machines = (responses[1]['items'] as List)
            .cast<Map<String, dynamic>>()
            .where((item) => item['plant_code'] == widget.job.plantCode)
            .toList();
        _products = (responses[2] as List).cast<Map<String, dynamic>>();
        _repairRoutes = (responses[3] as List).cast<Map<String, dynamic>>();
      });
    } on ApiException catch (exception) {
      if (mounted) setState(() => _error = exception.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _pickDate() async {
    final selected = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2020),
      lastDate: DateTime(2200),
    );
    if (selected != null) setState(() => _date = selected);
  }

  bool get _isBomConversion =>
      !_isMultiStageProduct &&
      _outputProduct != null &&
      _outputProduct != widget.job.productCode;

  void _onProcessingChanged() {
    if (_updatingDerivedProcessing) {
      if (mounted) setState(() {});
      return;
    }
    _goodManuallyAdjusted = false;
    _syncGoodFromBom();
    if (mounted) setState(() {});
  }

  void _onRepairOrNgChanged() {
    if (_goodManuallyAdjusted) {
      _syncProcessingFromOutcomes();
    } else {
      _syncGoodFromBom();
    }
    if (mounted) setState(() {});
  }

  void _syncGoodFromBom() {
    if (!_isBomConversion || _outputBom == null || _goodManuallyAdjusted) {
      return;
    }
    final good = _calculatedGood;
    _updatingDerivedGood = true;
    _good.value = TextEditingValue(
      text: _number(good),
      selection: TextSelection.collapsed(offset: _number(good).length),
    );
    _updatingDerivedGood = false;
  }

  void _syncProcessingFromOutcomes() {
    if (!_isBomConversion || _outputBom == null) return;
    final items = (_outputBom!['items'] as List).cast<Map<String, dynamic>>();
    for (final item in items) {
      if (item['material_product_code']?.toString() != widget.job.productCode) {
        continue;
      }
      final inputPerBatch = double.tryParse(item['quantity'].toString()) ?? 0;
      final outputPerBatch =
          double.tryParse(_outputBom!['output_quantity'].toString()) ?? 0;
      if (inputPerBatch <= 0 || outputPerBatch <= 0) return;
      final outputTotal = _value(_good) + _value(_repair) + _value(_ng);
      final requiredInput = outputTotal * inputPerBatch / outputPerBatch;
      final processing = isDiscreteUnit(widget.job.unit)
          ? requiredInput.ceilToDouble()
          : double.parse(requiredInput.toStringAsFixed(3));
      _updatingDerivedProcessing = true;
      final text = _number(processing);
      _processing.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      _updatingDerivedProcessing = false;
      return;
    }
  }

  Map<String, dynamic>? get _outputProductRecord {
    for (final product in _products) {
      if (product['code']?.toString() == _outputProduct) return product;
    }
    return null;
  }

  double get _calculatedGood {
    if (!_isBomConversion || _outputBom == null) return _value(_good);
    final items = (_outputBom!['items'] as List).cast<Map<String, dynamic>>();
    final material = items
        .where(
          (item) =>
              item['material_product_code']?.toString() ==
              widget.job.productCode,
        )
        .cast<Map<String, dynamic>?>()
        .firstWhere((item) => item != null, orElse: () => null);
    if (material == null) return 0;
    final inputPerBatch = double.tryParse(material['quantity'].toString()) ?? 0;
    final outputPerBatch =
        double.tryParse(_outputBom!['output_quantity'].toString()) ?? 0;
    if (inputPerBatch <= 0) return 0;
    final convertedQuantity =
        (_value(_processing) / inputPerBatch) * outputPerBatch;
    return (convertedQuantity - _value(_repair) - _value(_ng))
        .clamp(0, double.infinity)
        .toDouble();
  }

  double get _bomConsumableInputEquivalent {
    if (!_isBomConversion || _outputBom == null) return 0;
    final items = (_outputBom!['items'] as List).cast<Map<String, dynamic>>();
    final material = items.where(
      (item) =>
          item['material_product_code']?.toString() == widget.job.productCode,
    );
    if (material.isEmpty) return 0;
    final inputPerBatch =
        double.tryParse(material.first['quantity'].toString()) ?? 0;
    final outputPerBatch =
        double.tryParse(_outputBom!['output_quantity'].toString()) ?? 0;
    if (inputPerBatch <= 0 || outputPerBatch <= 0) return 0;
    final varianceOutput =
        (_value(_processing) / inputPerBatch * outputPerBatch) -
        _value(_good) -
        _value(_repair) -
        _value(_ng);
    if (varianceOutput <= 0) return 0;
    return varianceOutput * inputPerBatch / outputPerBatch;
  }

  double get _bomExpectedOutput {
    if (!_isBomConversion || _outputBom == null) return 0;
    final items = (_outputBom!['items'] as List).cast<Map<String, dynamic>>();
    for (final item in items) {
      if (item['material_product_code']?.toString() == widget.job.productCode) {
        final inputPerBatch = double.tryParse(item['quantity'].toString()) ?? 0;
        final outputPerBatch =
            double.tryParse(_outputBom!['output_quantity'].toString()) ?? 0;
        if (inputPerBatch <= 0) return 0;
        return _value(_processing) / inputPerBatch * outputPerBatch;
      }
    }
    return 0;
  }

  String get _effectiveOutputUnit => _isBomConversion
      ? (_outputBom?['output_unit']?.toString() ??
            _outputUnit ??
            widget.job.unit)
      : (_outputUnit ?? widget.job.unit);

  double? get _targetCycle => double.tryParse(
    _outputProductRecord?['default_cycle_time_seconds']?.toString() ?? '',
  );

  double get _productivityPercentage =>
      double.tryParse(
        _outputProductRecord?['productivity_percentage']?.toString() ?? '',
      ) ??
      95;

  double? get _targetOutcome {
    final start = _dateTimeValue(_date, _startTime.text);
    final end = _dateTimeValue(_date, _endTime.text);
    final cycle = _targetCycle;
    if (start == null ||
        end == null ||
        !end.isAfter(start) ||
        cycle == null ||
        cycle <= 0) {
      return null;
    }
    final productiveSeconds =
        end.difference(start).inSeconds - (_value(_breakMinutes) * 60).round();
    if (productiveSeconds <= 0) return null;
    return ((productiveSeconds / cycle) * (_productivityPercentage / 100))
        .floorToDouble();
  }

  Future<void> _selectOutputProduct(String? value) async {
    setState(() {
      _outputProduct = value;
      _outputBom = null;
      _outputUnit = value == widget.job.productCode ? widget.job.unit : null;
      _goodManuallyAdjusted = false;
      _repairRoute = null;
    });
    try {
      final selectedProduct = value ?? widget.job.productCode;
      final responses = await Future.wait([
        if (value != null && value != widget.job.productCode)
          widget.api.getJson(
            '/master-data/products/${Uri.encodeComponent(value)}/bom',
          ),
        widget.api.getJson(
          '/production/repair-routes?product_code=${Uri.encodeComponent(selectedProduct)}',
        ),
      ]);
      if (mounted) {
        setState(() {
          if (value != null && value != widget.job.productCode) {
            final bom = responses.first as Map<String, dynamic>;
            _outputBom = bom;
            _outputUnit = bom['output_unit']?.toString();
          }
          _repairRoutes = (responses.last as List).cast<Map<String, dynamic>>();
        });
        _syncGoodFromBom();
      }
    } on ApiException catch (exception) {
      if (mounted) setState(() => _error = exception.message);
    }
  }

  double _value(TextEditingController controller) =>
      double.tryParse(controller.text.trim()) ?? 0;

  Future<void> _save() async {
    if (!_key.currentState!.validate()) return;
    final processing = _value(_processing);
    final good = _value(_good);
    final repair = _value(_repair);
    final ng = _value(_ng);
    if (_isBomConversion && _outputBom == null) {
      setState(
        () => _error =
            'Selected output product needs a valid single-material BOM.',
      );
      return;
    }
    if (_isBomConversion && good + repair + ng > _bomExpectedOutput + 0.0001) {
      setState(
        () => _error =
            'Good, Repair, and NG cannot exceed the BOM converted quantity.',
      );
      return;
    }
    if (!_isBomConversion && (good + repair + ng - processing).abs() > 0.0001) {
      setState(
        () => _error =
            'Good + Repair + NG Quantity must equal Processing Quantity.',
      );
      return;
    }
    if (processing > widget.job.currentQuantity) {
      setState(() => _error = 'Processing Quantity exceeds available WIP.');
      return;
    }
    if (repair > 0 && _repairProcess == null && _repairRoute == null) {
      setState(() => _error = 'Select a Repair Route or Repair Process.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.api.postJson(
        '/production/wip-jobs/${widget.job.id}/complete',
        {
          'process_date': _apiDate(_date),
          'shift': _shift,
          'started_at': _dateTime(_date, _startTime.text),
          'ended_at': _dateTime(_date, _endTime.text),
          'break_duration_minutes': int.tryParse(_breakMinutes.text) ?? 0,
          'ng_override_reason': _ngOverrideReason.text.trim().isEmpty
              ? null
              : _ngOverrideReason.text.trim(),
          'processing_quantity': processing,
          'good_quantity': good,
          'repair_quantity': repair,
          'ng_quantity': ng,
          'next_process_code': good > 0 ? _nextProcess : null,
          'repair_process_code': repair > 0 ? _repairProcess : null,
          'repair_route_code': repair > 0 ? _repairRoute : null,
          'output_product_code': good > 0
              ? (_isMultiStageProduct ? widget.job.productCode : _outputProduct)
              : null,
          'output_unit': good > 0
              ? (_isMultiStageProduct ? widget.job.unit : _effectiveOutputUnit)
              : null,
          'machine_code': _machine,
          'notes': _notes.text.trim(),
        },
      );
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (exception) {
      if (mounted) setState(() => _error = exception.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Dialog(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 820, maxHeight: 820),
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : Form(
              key: _key,
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Record WIP Production Result',
                            style: Theme.of(context).textTheme.titleLarge
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        IconButton(
                          onPressed: _saving
                              ? null
                              : () => Navigator.pop(context),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        _error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                    const SizedBox(height: 18),
                    Wrap(
                      spacing: 14,
                      runSpacing: 14,
                      children: [
                        _summary('Plant', widget.job.plantName),
                        _summary(
                          'Product',
                          '${widget.job.productCode} — ${widget.job.description}',
                        ),
                        _summary(
                          'Lot / Segment',
                          '${widget.job.lotNumber} / ${widget.job.segmentCode}',
                        ),
                        _summary(
                          'Before Process',
                          '${widget.job.processCode} — ${widget.job.processName}',
                        ),
                        if (_targetCycle != null)
                          _summary(
                            'Target Cycle Time',
                            '${_number(_targetCycle!)} seconds / ${unitLabel(_effectiveOutputUnit)}',
                          ),
                        _summary(
                          'Productivity',
                          '${_number(_productivityPercentage)}%',
                        ),
                        _summary(
                          'Target Outcome',
                          _targetOutcome == null
                              ? 'Set valid start, end, break, and cycle time'
                              : '${_number(_targetOutcome!)} ${unitLabel(_effectiveOutputUnit)}',
                        ),
                        _summary(
                          'Available WIP',
                          '${_number(widget.job.currentQuantity)} ${unitLabel(widget.job.unit)}',
                        ),
                        _summary(
                          'Warehouse Transfer',
                          widget.job.sourceTransferNumber,
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final wide = constraints.maxWidth >= 620;
                        final fields = [
                          InkWell(
                            onTap: _pickDate,
                            child: InputDecorator(
                              decoration: const InputDecoration(
                                labelText: 'Production Date *',
                              ),
                              child: Text(_displayDate(_date)),
                            ),
                          ),
                          DropdownButtonFormField<String>(
                            initialValue: _shift,
                            decoration: const InputDecoration(
                              labelText: 'Shift *',
                            ),
                            items: const [
                              DropdownMenuItem(
                                value: 'Shift 1',
                                child: Text('Shift 1'),
                              ),
                              DropdownMenuItem(
                                value: 'Shift 2',
                                child: Text('Shift 2'),
                              ),
                              DropdownMenuItem(
                                value: 'Shift 3',
                                child: Text('Shift 3'),
                              ),
                            ],
                            onChanged: (value) =>
                                setState(() => _shift = value ?? 'Shift 1'),
                          ),
                        ];
                        return wide
                            ? Row(
                                children: fields
                                    .map(
                                      (field) => Expanded(
                                        child: Padding(
                                          padding: const EdgeInsets.only(
                                            right: 10,
                                          ),
                                          child: field,
                                        ),
                                      ),
                                    )
                                    .toList(),
                              )
                            : Column(
                                children: fields
                                    .map(
                                      (field) => Padding(
                                        padding: const EdgeInsets.only(
                                          bottom: 12,
                                        ),
                                        child: field,
                                      ),
                                    )
                                    .toList(),
                              );
                      },
                    ),
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        _textField(
                          _startTime,
                          'Start Time (HH:mm) *',
                          width: 180,
                        ),
                        _textField(_endTime, 'End Time (HH:mm) *', width: 180),
                        _textField(
                          _breakMinutes,
                          'Break (minutes)',
                          width: 180,
                          number: true,
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _processing,
                      keyboardType: TextInputType.numberWithOptions(
                        decimal: !isDiscreteUnit(widget.job.unit),
                      ),
                      decoration: InputDecoration(
                        labelText:
                            'Processing Quantity (${unitLabel(widget.job.unit)}) *',
                      ),
                      validator: (value) {
                        final parsed = double.tryParse(value ?? '');
                        if (parsed == null || parsed <= 0) {
                          return 'Enter a valid Quantity';
                        }
                        final unitError = quantityValidationError(
                          value,
                          widget.job.unit,
                        );
                        if (unitError != null) return unitError;
                        if (parsed > widget.job.currentQuantity) {
                          return 'Quantity exceeds available WIP';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 14),
                    Text(
                      'Outcome',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Good, Repair, and NG: ${unitLabel(_effectiveOutputUnit)}',
                      style: const TextStyle(color: Color(0xFF667085)),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        _quantityField(
                          _good,
                          'Good Quantity',
                          _effectiveOutputUnit,
                        ),
                        _quantityField(
                          _repair,
                          'Repair Quantity',
                          _effectiveOutputUnit,
                        ),
                        _quantityField(
                          _ng,
                          'NG Quantity',
                          _effectiveOutputUnit,
                          danger: true,
                        ),
                      ],
                    ),
                    if (_isBomConversion) ...[
                      const SizedBox(height: 8),
                      Text(
                        'BOM consumable variance: ${formatQuantity(_bomConsumableInputEquivalent, widget.job.unit)} ${unitLabel(widget.job.unit)} input equivalent',
                        style: const TextStyle(color: Color(0xFF667085)),
                      ),
                    ],
                    const SizedBox(height: 14),
                    SearchableSelectField<String?>(
                      value: _nextProcess,
                      labelText: 'After Process for Good Output',
                      searchHint: 'Search process',
                      options: [
                        const SearchableSelectOption(
                          value: null,
                          label: 'Quality Queue (final Production process)',
                        ),
                        ..._processes
                            .where(
                              (item) =>
                                  item.type == 'production' &&
                                  item.code != widget.job.processCode,
                            )
                            .map(
                              (item) => SearchableSelectOption(
                                value: item.code,
                                label: '${item.code} — ${item.name}',
                                searchTerms: [item.code, item.name],
                              ),
                            ),
                      ],
                      onChanged: (value) =>
                          setState(() => _nextProcess = value),
                    ),
                    const SizedBox(height: 14),
                    SearchableSelectField<String?>(
                      value: _repairRoute,
                      labelText: 'Repair Route',
                      searchHint: 'Search repair route',
                      options: [
                        const SearchableSelectOption(
                          value: null,
                          label: 'Use a single Repair Process',
                        ),
                        ..._repairRoutes.map(
                          (item) => SearchableSelectOption(
                            value: item['code'].toString(),
                            label:
                                '${item['code']} — ${item['name']} (${(item['step_process_codes'] as List).join(' → ')})',
                            searchTerms: [
                              item['code'].toString(),
                              item['name']?.toString() ?? '',
                            ],
                          ),
                        ),
                      ],
                      onChanged: (value) => setState(() {
                        _repairRoute = value;
                        if (value != null) _repairProcess = null;
                      }),
                    ),
                    const SizedBox(height: 14),
                    SearchableSelectField<String?>(
                      value: _repairProcess,
                      labelText: 'Repair Process',
                      searchHint: 'Search repair process',
                      options: [
                        const SearchableSelectOption(
                          value: null,
                          label: 'Select when Repair Quantity is entered',
                        ),
                        ..._processes
                            .where((item) => item.type == 'repair')
                            .map(
                              (item) => SearchableSelectOption(
                                value: item.code,
                                label: '${item.code} — ${item.name}',
                                searchTerms: [item.code, item.name],
                              ),
                            ),
                      ],
                      onChanged: _repairRoute != null
                          ? null
                          : (value) => setState(() => _repairProcess = value),
                    ),
                    const SizedBox(height: 14),
                    SearchableSelectField<String?>(
                      value: _machine,
                      labelText: 'Machine',
                      allowClear: true,
                      searchHint: 'Search machine',
                      options: [
                        const SearchableSelectOption(
                          value: null,
                          label: 'No Machine / Manual Process',
                        ),
                        ..._machines.map(
                          (item) => SearchableSelectOption(
                            value: item['code'].toString(),
                            label: '${item['code']} — ${item['name']}',
                            searchTerms: [
                              item['code'].toString(),
                              item['name']?.toString() ?? '',
                            ],
                          ),
                        ),
                      ],
                      onChanged: (value) => setState(() => _machine = value),
                    ),
                    const SizedBox(height: 14),
                    if (_isMultiStageProduct) ...[
                      Text(
                        'Output stays ${widget.job.productCode} in ${unitLabel(widget.job.unit)}. '
                        'Its stage changes through WIP, QC, and Finished Goods.',
                      ),
                      const SizedBox(height: 14),
                    ] else ...[
                      SearchableSelectField<String>(
                        value: _outputProduct,
                        labelText: 'Good Output Product',
                        searchHint: 'Search output product',
                        helperText:
                            'Only this product and compatible products configured in BOM are available.',
                        options: _products
                            .map(
                              (item) => SearchableSelectOption(
                                value: item['code'].toString(),
                                label: productSelectLabel(item),
                                searchTerms: [
                                  item['code'].toString(),
                                  item['description']?.toString() ?? '',
                                  item['part_name']?.toString() ?? '',
                                  item['part_no']?.toString() ?? '',
                                ],
                              ),
                            )
                            .toList(),
                        onChanged: _selectOutputProduct,
                      ),
                      const SizedBox(height: 14),
                      if (_isBomConversion)
                        Text(
                          'BOM conversion output unit: ${unitLabel(_effectiveOutputUnit)}',
                        ),
                      if (_isBomConversion) const SizedBox(height: 14),
                      if (!_isBomConversion)
                        DropdownButtonFormField<String>(
                          initialValue: _outputUnit,
                          decoration: const InputDecoration(
                            labelText: 'Good Output Unit',
                          ),
                          items: inventoryUnits
                              .map(
                                (unit) => DropdownMenuItem(
                                  value: unit,
                                  child: Text(unitLabel(unit)),
                                ),
                              )
                              .toList(),
                          onChanged: (value) =>
                              setState(() => _outputUnit = value),
                        ),
                      const SizedBox(height: 14),
                    ],
                    TextFormField(
                      controller: _ngOverrideReason,
                      minLines: 2,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'Head NG Override Reason',
                        helperText:
                            'Required only when NG exceeds the configured maximum.',
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _notes,
                      minLines: 2,
                      maxLines: 4,
                      decoration: const InputDecoration(labelText: 'Notes'),
                    ),
                    const SizedBox(height: 20),
                    Align(
                      alignment: Alignment.centerRight,
                      child: Wrap(
                        spacing: 10,
                        children: [
                          TextButton(
                            onPressed: _saving
                                ? null
                                : () => Navigator.pop(context),
                            child: const Text('Cancel'),
                          ),
                          FilledButton.icon(
                            onPressed: _saving ? null : _save,
                            icon: const Icon(Icons.task_alt),
                            label: const Text('Complete Process'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
    ),
  );

  Widget _quantityField(
    TextEditingController controller,
    String label,
    String unit, {
    bool danger = false,
  }) => SizedBox(
    width: 220,
    child: TextFormField(
      controller: controller,
      keyboardType: TextInputType.numberWithOptions(
        decimal: !isDiscreteUnit(unit),
      ),
      decoration: InputDecoration(
        labelText: '$label *',
        labelStyle: danger ? const TextStyle(color: Colors.red) : null,
        enabledBorder: danger
            ? const OutlineInputBorder(
                borderSide: BorderSide(color: Colors.red),
              )
            : null,
        focusedBorder: danger
            ? const OutlineInputBorder(
                borderSide: BorderSide(color: Colors.red, width: 2),
              )
            : null,
      ),
      validator: (value) =>
          quantityValidationError(value, unit, allowZero: true),
    ),
  );

  Widget _textField(
    TextEditingController controller,
    String label, {
    double width = 220,
    bool number = false,
  }) => SizedBox(
    width: width,
    child: TextFormField(
      controller: controller,
      keyboardType: number
          ? const TextInputType.numberWithOptions(decimal: true)
          : null,
      decoration: InputDecoration(labelText: label),
    ),
  );

  String? _dateTime(DateTime date, String time) {
    final parts = time.trim().split(':');
    if (parts.length != 2) return null;
    final hour = int.tryParse(parts[0]);
    final minute = int.tryParse(parts[1]);
    if (hour == null || minute == null || hour > 23 || minute > 59) return null;
    return DateTime(
      date.year,
      date.month,
      date.day,
      hour,
      minute,
    ).toIso8601String();
  }

  DateTime? _dateTimeValue(DateTime date, String time) {
    final value = _dateTime(date, time);
    return value == null ? null : DateTime.tryParse(value);
  }

  Widget _summary(String label, String value) => SizedBox(
    width: 230,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(color: Color(0xFF667085), fontSize: 12),
        ),
        const SizedBox(height: 3),
        Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
      ],
    ),
  );
}

String _apiDate(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';

String _displayDate(DateTime value) =>
    '${value.day.toString().padLeft(2, '0')}/${value.month.toString().padLeft(2, '0')}/${value.year}';

String _number(double value) => value == value.roundToDouble()
    ? value.toInt().toString()
    : value
          .toStringAsFixed(3)
          .replaceFirst(RegExp(r'0+$'), '')
          .replaceFirst(RegExp(r'\.$'), '');
