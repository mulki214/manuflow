import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../shared/app_sidebar.dart';
import '../../shared/crud_widgets.dart';
import '../../shared/mobile_product_scanner.dart';
import '../../shared/modal_widgets.dart';
import '../../shared/pdf_preview.dart';
import '../../shared/module_navigation.dart';
import '../../shared/searchable_select_field.dart';
import '../../shared/units.dart';
import '../auth/auth_controller.dart';
import '../master_data/master_data_page.dart';
import '../purchasing/purchasing_page.dart';
import '../quality/quality_page.dart';
import '../receiving/receiving_page.dart';
import '../sales_order/sales_order_page.dart';
import '../users/change_password_dialog.dart';
import '../warehouse/warehouse_page.dart';
import 'production_models.dart';
import 'consumable_disposition_dialog.dart';
import 'inter_plant_wip_transfer_dialog.dart';
import 'production_page.dart';
import 'wip_execution_form_dialog.dart';
import 'wip_queue_actions.dart';

enum _WipView { queue, transfers, history }

class WipProductionPage extends StatefulWidget {
  const WipProductionPage({super.key, required this.auth});

  final AuthController auth;

  @override
  State<WipProductionPage> createState() => _WipProductionPageState();
}

class _WipProductionPageState extends State<WipProductionPage> {
  final _search = TextEditingController();
  final List<String> _wipSearchTags = [];
  _WipView _view = _WipView.queue;
  List<ProductionWipJobModel> _jobs = [];
  List<InterPlantWipTransferModel> _transfers = [];
  List<ProductionExecutionModel> _executions = [];
  List<Map<String, dynamic>> _plants = [];
  List<ProductionProcessModel> _processes = [];
  String? _plantCode;
  String? _processCode;
  DateTime? _from;
  DateTime? _to;
  bool _loading = false;
  String? _error;
  int _page = 1;
  int _total = 0;
  final int _size = 10;

  int get _pages => _total == 0 ? 1 : (_total / _size).ceil();

  @override
  void initState() {
    super.initState();
    _loadLookups();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _loadLookups() async {
    try {
      final responses = await Future.wait([
        widget.auth.api.getJson('/master-data/plants?page=1&size=100'),
        widget.auth.api.getJson('/production/processes?page=1&size=100'),
      ]);
      if (!mounted) return;
      setState(() {
        _plants = (responses[0]['items'] as List).cast<Map<String, dynamic>>();
        _processes = (responses[1]['items'] as List)
            .map(
              (item) =>
                  ProductionProcessModel.fromJson(item as Map<String, dynamic>),
            )
            .toList();
      });
    } on ApiException catch (_) {
      // The page remains usable with text search when optional filters fail.
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final term = _search.text.trim();
      final query = [
        'page=$_page',
        'size=$_size',
        if (_view == _WipView.queue)
          ..._wipSearchTags.map(
            (tag) => 'search_terms=${Uri.encodeQueryComponent(tag)}',
          )
        else if (term.isNotEmpty)
          'search=${Uri.encodeQueryComponent(term)}',
        if (_plantCode != null) 'plant_code=$_plantCode',
        if (_view != _WipView.transfers && _processCode != null)
          'process_code=$_processCode',
        if (_view == _WipView.queue) 'active_only=true',
        if (_view == _WipView.history && _from != null)
          'date_from=${_apiDate(_from!)}',
        if (_view == _WipView.history && _to != null)
          'date_to=${_apiDate(_to!)}',
      ].join('&');
      final response = await widget.auth.api.getJson(
        _view == _WipView.queue
            ? '/production/wip-jobs?$query'
            : _view == _WipView.transfers
            ? '/production/inter-plant-transfers?$query'
            : '/production/executions?$query',
      );
      if (!mounted) return;
      setState(() {
        if (_view == _WipView.queue) {
          _jobs = (response['items'] as List)
              .map(
                (item) => ProductionWipJobModel.fromJson(
                  item as Map<String, dynamic>,
                ),
              )
              .toList();
        } else if (_view == _WipView.transfers) {
          _transfers = (response['items'] as List)
              .map(
                (item) => InterPlantWipTransferModel.fromJson(
                  item as Map<String, dynamic>,
                ),
              )
              .toList();
        } else {
          _executions = (response['items'] as List)
              .map(
                (item) => ProductionExecutionModel.fromJson(
                  item as Map<String, dynamic>,
                ),
              )
              .toList();
        }
        _total = response['total'] as int;
      });
    } on ApiException catch (exception) {
      if (exception.statusCode == 401) {
        await widget.auth.logout();
      } else if (mounted) {
        setState(() => _error = exception.message);
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _addWipSearchTag(String value) {
    final tag = value.trim();
    if (tag.isEmpty) return;
    if (_wipSearchTags.any(
      (existing) => existing.toLowerCase() == tag.toLowerCase(),
    )) {
      _search.clear();
      return;
    }
    if (_wipSearchTags.length >= 8) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('You can search with up to 8 terms.')),
      );
      return;
    }
    setState(() {
      _wipSearchTags.add(tag);
      _search.clear();
      _page = 1;
    });
    _load();
  }

  void _removeWipSearchTag(String tag) {
    setState(() {
      _wipSearchTags.remove(tag);
      _page = 1;
    });
    _load();
  }

  Future<void> _complete(ProductionWipJobModel job) async {
    final changed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => WipExecutionFormDialog(api: widget.auth.api, job: job),
    );
    if (changed == true) {
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('WIP Production result recorded.')),
        );
      }
    }
  }

  Future<void> _dispatchToPlant(ProductionWipJobModel job) async {
    final changed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          InterPlantWipTransferDialog(api: widget.auth.api, job: job),
    );
    if (changed == true) {
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('WIP dispatched to another plant.')),
        );
      }
    }
  }

  Future<void> _receiveInterPlant(InterPlantWipTransferModel transfer) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Receive Inter-Plant WIP?'),
        content: Text(
          '${transfer.number}\n${transfer.productName} • Lot ${transfer.lotNumber}\n'
          '${_number(transfer.quantity)} ${unitLabel(transfer.unit)} → '
          '${transfer.destinationPlantCode} — ${transfer.destinationProcessCode}\n\n'
          'Confirm that the full dispatched quantity has arrived. This action cannot be repeated.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Confirm Receipt'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await widget.auth.api.postJson(
        '/production/inter-plant-transfers/${transfer.id}/receive',
        const {},
      );
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('WIP received into the destination OP.'),
          ),
        );
      }
    } on ApiException catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(exception.message)));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Unable to open PDF: $error')));
      }
    }
  }

  Future<void> _downloadInterPlantNote(
    InterPlantWipTransferModel transfer,
  ) async {
    try {
      await openPdfPreview(
        loadBytes: () => widget.auth.api.getBytes(
          '/production/inter-plant-transfers/${transfer.id}/pdf',
        ),
        filename: 'inter-plant-delivery-note-${transfer.number}.pdf',
      );
    } on ApiException catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(exception.message)));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Unable to open PDF: $error')));
      }
    }
  }

  Future<void> _scanWipJob() async {
    final scans = await scanProducts(context, widget.auth.api);
    if (scans == null || scans.isEmpty) return;
    if (scans.length != 1) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Scan exactly one product or lot for WIP Production.',
            ),
          ),
        );
      }
      return;
    }
    final scan = scans.first;
    final candidates = _jobs
        .where(
          (item) =>
              item.productCode == scan.productCode &&
              (scan.lotNumber == null || item.lotNumber == scan.lotNumber) &&
              item.canComplete,
        )
        .toList();
    if (candidates.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'No matching WIP job is available for the scanned product / lot.',
            ),
          ),
        );
      }
      return;
    }
    final job = candidates.length == 1
        ? candidates.single
        : await _pickScannedWipJob(candidates);
    if (job == null || !mounted) return;
    await _complete(job);
  }

  Future<ProductionWipJobModel?> _pickScannedWipJob(
    List<ProductionWipJobModel> candidates,
  ) {
    return showDialog<ProductionWipJobModel>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Select WIP Job'),
        content: SizedBox(
          width: 520,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: candidates.length,
            itemBuilder: (_, index) {
              final job = candidates[index];
              return ListTile(
                title: Text('${job.processCode} — ${job.processName}'),
                subtitle: Text(
                  '${job.productCode} — ${job.productName}\n'
                  '${job.description}\nLot ${job.lotNumber}',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => Navigator.pop(context, job),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
  }

  Future<void> _reverse(ProductionExecutionModel execution) async {
    final reason = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reverse Production Execution?'),
        content: TextField(
          controller: reason,
          minLines: 3,
          maxLines: 5,
          decoration: const InputDecoration(
            labelText: 'Reason *',
            helperText: 'The source WIP will return to the production queue.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Reverse Production'),
          ),
        ],
      ),
    );
    final value = reason.text.trim();
    reason.dispose();
    if (confirmed != true || value.length < 3) return;
    try {
      await widget.auth.api.postJson(
        '/production/executions/${execution.id}/reverse',
        {'reason': value},
      );
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Production execution reversed.')),
        );
      }
    } on ApiException catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(exception.message)));
      }
    }
  }

  Future<void> _pickRange() async {
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime(2200),
      initialDateRange: _from == null || _to == null
          ? null
          : DateTimeRange(start: _from!, end: _to!),
    );
    if (range != null) {
      setState(() {
        _from = range.start;
        _to = range.end;
        _page = 1;
      });
      _load();
    }
  }

  Future<void> _showStock() async {
    try {
      final result =
          (await widget.auth.api.getJson('/production/stock') as List)
              .cast<Map<String, dynamic>>();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Available Product Stock'),
          content: SizedBox(
            width: 760,
            child: result.isEmpty
                ? const Center(child: Text('No stock available.'))
                : ModalHorizontalScroll(
                    child: DataTable(
                      columns: const [
                        DataColumn(label: Text('PRODUCT')),
                        DataColumn(label: Text('LOT')),
                        DataColumn(label: Text('QUANTITY')),
                        DataColumn(label: Text('UNIT')),
                        DataColumn(label: Text('LOCATION')),
                      ],
                      rows: result
                          .map(
                            (row) => DataRow(
                              cells: [
                                DataCell(
                                  CopyableCodeText(
                                    row['product_code'].toString(),
                                  ),
                                ),
                                DataCell(
                                  CopyableCodeText(
                                    row['lot_number'].toString(),
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    formatQuantity(
                                      row['quantity'],
                                      row['unit'].toString(),
                                    ),
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    row['unit'].toString() == 'gram'
                                        ? 'grams'
                                        : row['unit'].toString(),
                                  ),
                                ),
                                DataCell(
                                  CopyableCodeText(
                                    row['storage_location_code'].toString(),
                                  ),
                                ),
                              ],
                            ),
                          )
                          .toList(),
                    ),
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } on ApiException catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(exception.message)));
      }
    }
  }

  // ignore: unused_element
  void _selectModule(AppModule module) {
    Widget? page;
    if (module == AppModule.user) {
      Navigator.of(context).popUntil((route) => route.isFirst);
      return;
    }
    if (module == AppModule.masterData) {
      page = MasterDataPage(auth: widget.auth);
    }
    if (module == AppModule.purchasing && widget.auth.canAccessPurchasing) {
      page = PurchasingPage(auth: widget.auth);
    }
    if (module == AppModule.salesOrder && widget.auth.canAccessSalesOrder) {
      page = SalesOrderPage(auth: widget.auth);
    }
    if (module == AppModule.receiving && widget.auth.canAccessReceiving) {
      page = ReceivingPage(auth: widget.auth);
    }
    if (module == AppModule.warehouse && widget.auth.canAccessWarehouse) {
      page = WarehousePage(auth: widget.auth);
    }
    if (module == AppModule.production) {
      page = ProductionPage(auth: widget.auth);
    }
    if (module == AppModule.quality && widget.auth.canAccessQuality) {
      page = QualityPage(auth: widget.auth);
    }
    if (page != null) {
      Navigator.of(
        context,
      ).pushReplacement(MaterialPageRoute<void>(builder: (_) => page!));
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final desktop = constraints.maxWidth >= 1000;
      final content = _content(desktop);
      if (!desktop) {
        return Scaffold(
          appBar: AppBar(
            title: const Text('WIP Production'),
            actions: [
              if (supportsMobileProductScanner)
                IconButton(
                  tooltip: 'Scan WIP QR',
                  onPressed: _scanWipJob,
                  icon: const Icon(Icons.qr_code_scanner),
                ),
            ],
          ),
          drawer: Drawer(
            child: SafeArea(
              child: AppSidebar(
                auth: widget.auth,
                activeModule: AppModule.production,
                onModuleSelected: (module) => navigateToModule(
                  context,
                  widget.auth,
                  module,
                  activeModule: AppModule.production,
                ),
              ),
            ),
          ),
          body: content,
        );
      }
      return Scaffold(
        body: Row(
          children: [
            AppSidebar(
              auth: widget.auth,
              activeModule: AppModule.production,
              onModuleSelected: (module) => navigateToModule(
                context,
                widget.auth,
                module,
                activeModule: AppModule.production,
              ),
              onChangePassword: () => showDialog<bool>(
                context: context,
                builder: (_) => ChangePasswordDialog(api: widget.auth.api),
              ),
            ),
            Expanded(
              child: Scaffold(
                appBar: AppBar(title: const Text('Production')),
                body: content,
              ),
            ),
          ],
        ),
      );
    },
  );

  Widget _content(bool desktop) => SafeArea(
    child: Padding(
      padding: EdgeInsets.all(desktop ? 32 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (desktop)
            Row(
              children: [
                Expanded(child: _titleBlock()),
                _headerActions(),
              ],
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _titleBlock(),
                const SizedBox(height: 12),
                _headerActions(),
              ],
            ),
          const SizedBox(height: 16),
          if (desktop)
            SegmentedButton<_WipView>(
              segments: const [
                ButtonSegment(
                  value: _WipView.queue,
                  icon: Icon(Icons.hourglass_top_outlined),
                  label: Text('WIP Queue'),
                ),
                ButtonSegment(
                  value: _WipView.transfers,
                  icon: Icon(Icons.swap_horiz),
                  label: Text('Plant Transfers'),
                ),
                ButtonSegment(
                  value: _WipView.history,
                  icon: Icon(Icons.history),
                  label: Text('Process History'),
                ),
              ],
              selected: {_view},
              onSelectionChanged: _changeView,
            )
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SegmentedButton<_WipView>(
                segments: const [
                  ButtonSegment(
                    value: _WipView.queue,
                    icon: Icon(Icons.hourglass_top_outlined),
                    label: Text('WIP Queue'),
                  ),
                  ButtonSegment(
                    value: _WipView.transfers,
                    icon: Icon(Icons.swap_horiz),
                    label: Text('Plant Transfers'),
                  ),
                  ButtonSegment(
                    value: _WipView.history,
                    icon: Icon(Icons.history),
                    label: Text('Process History'),
                  ),
                ],
                selected: {_view},
                onSelectionChanged: _changeView,
              ),
            ),
          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (_view == _WipView.queue)
                    _wipSearchField(desktop)
                  else
                    SizedBox(
                      width: 300,
                      child: TextField(
                        controller: _search,
                        onSubmitted: (_) {
                          _page = 1;
                          _load();
                        },
                        decoration: const InputDecoration(
                          prefixIcon: Icon(Icons.search),
                          hintText:
                              'Search lot, segment, product, or number...',
                          isDense: true,
                        ),
                      ),
                    ),
                  _filterDropdown(
                    'Plant',
                    _plantCode,
                    _plants
                        .map(
                          (item) => MapEntry(
                            item['code'].toString(),
                            '${item['code']} — ${item['name']}',
                          ),
                        )
                        .toList(),
                    (value) {
                      setState(() {
                        _plantCode = value;
                        _page = 1;
                      });
                      _load();
                    },
                  ),
                  if (_view != _WipView.transfers)
                    _filterDropdown(
                      'Process',
                      _processCode,
                      _processes
                          .map(
                            (item) => MapEntry(
                              item.code,
                              '${item.code} — ${item.name}',
                            ),
                          )
                          .toList(),
                      (value) {
                        setState(() {
                          _processCode = value;
                          _page = 1;
                        });
                        _load();
                      },
                    ),
                  if (_view == _WipView.history)
                    OutlinedButton.icon(
                      onPressed: _pickRange,
                      icon: const Icon(Icons.date_range),
                      label: Text(
                        _from == null
                            ? 'Date Range'
                            : '${_date(_from!)} – ${_date(_to!)}',
                      ),
                    ),
                  IconButton.filledTonal(
                    onPressed: () {
                      if (_view == _WipView.queue &&
                          _search.text.trim().isNotEmpty) {
                        _addWipSearchTag(_search.text);
                        return;
                      }
                      _page = 1;
                      _load();
                    },
                    icon: const Icon(Icons.search),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          Expanded(child: _body(desktop)),
          if (!_loading && _error == null)
            CrudPaginationBar(
              currentPage: _page,
              totalPages: _pages,
              totalRecords: _total,
              onPrevious: _page > 1
                  ? () {
                      _page--;
                      _load();
                    }
                  : null,
              onNext: _page < _pages
                  ? () {
                      _page++;
                      _load();
                    }
                  : null,
            ),
        ],
      ),
    ),
  );

  Widget _titleBlock() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        'WIP Production',
        style: Theme.of(
          context,
        ).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 4),
      Text(
        '$_total ${switch (_view) {
          _WipView.queue => 'active WIP jobs',
          _WipView.transfers => 'inter-plant WIP transfers',
          _WipView.history => 'production executions',
        }}',
        style: const TextStyle(color: Color(0xFF667085)),
      ),
    ],
  );

  Widget _headerActions() => Wrap(
    spacing: 10,
    runSpacing: 10,
    children: [
      OutlinedButton.icon(
        onPressed: _showStock,
        icon: const Icon(Icons.inventory_2_outlined),
        label: const Text('Check Stock'),
      ),
      OutlinedButton.icon(
        onPressed: () => Navigator.of(context).pushReplacement(
          MaterialPageRoute<void>(
            builder: (_) => ProductionPage(auth: widget.auth),
          ),
        ),
        icon: const Icon(Icons.settings_outlined),
        label: const Text('Process Master'),
      ),
    ],
  );

  Widget _wipSearchField(bool desktop) => SizedBox(
    width: desktop ? 420 : 300,
    child: InputDecorator(
      decoration: const InputDecoration(
        prefixIcon: Icon(Icons.search),
        isDense: true,
        border: OutlineInputBorder(),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_wipSearchTags.isNotEmpty) ...[
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: _wipSearchTags
                  .map(
                    (tag) => InputChip(
                      label: Text(tag),
                      onDeleted: () => _removeWipSearchTag(tag),
                      visualDensity: VisualDensity.compact,
                    ),
                  )
                  .toList(),
            ),
            const SizedBox(height: 4),
          ],
          TextField(
            controller: _search,
            maxLength: 100,
            onSubmitted: _addWipSearchTag,
            decoration: InputDecoration(
              hintText: _wipSearchTags.isEmpty
                  ? 'Type a term and press Enter'
                  : 'Add another search term',
              border: InputBorder.none,
              isDense: true,
              contentPadding: EdgeInsets.zero,
              counterText: '',
            ),
          ),
        ],
      ),
    ),
  );

  void _changeView(Set<_WipView> value) {
    setState(() {
      _view = value.first;
      _page = 1;
      _search.clear();
      _processCode = null;
    });
    _load();
  }

  Widget _filterDropdown(
    String label,
    String? selected,
    List<MapEntry<String, String>> values,
    ValueChanged<String?> onChanged,
  ) => SizedBox(
    width: 200,
    child: SearchableSelectField<String?>(
      value: selected,
      labelText: label,
      allowClear: true,
      searchHint: 'Search $label',
      options: [
        const SearchableSelectOption(value: null, label: 'All'),
        ...values.map(
          (item) => SearchableSelectOption(
            value: item.key,
            label: item.value,
            searchTerms: [item.key, item.value],
          ),
        ),
      ],
      onChanged: onChanged,
    ),
  );

  Widget _body(bool desktop) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return Center(child: Text(_error!));
    if (_view == _WipView.queue && _jobs.isEmpty) {
      return const Center(
        child: Text(
          'No active WIP Jobs found. Transfer material from Warehouse to a Production Process first.',
        ),
      );
    }
    if (_view == _WipView.transfers && _transfers.isEmpty) {
      return const Center(child: Text('No Inter-Plant WIP Transfers found.'));
    }
    if (_view == _WipView.history && _executions.isEmpty) {
      return const Center(child: Text('No Production Executions found.'));
    }
    return desktop ? _table() : _cards();
  }

  Widget _table() {
    if (_view == _WipView.transfers) return _transferTable();
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ScrollableDataTable(
        child: _view == _WipView.queue
            ? DataTable(
                dataRowMinHeight: 68,
                dataRowMaxHeight: 84,
                columns: const [
                  DataColumn(label: Text('LOT / SEGMENT')),
                  DataColumn(label: Text('PRODUCT / DESCRIPTION')),
                  DataColumn(label: Text('QTY / UNIT')),
                  DataColumn(label: Text('PLANT')),
                  DataColumn(label: Text('CURRENT PROCESS')),
                  DataColumn(label: Text('SOURCE')),
                  DataColumn(label: Text('STATUS')),
                  DataColumn(label: Text('ACTION')),
                ],
                rows: _jobs
                    .map(
                      (job) => DataRow(
                        cells: [
                          DataCell(
                            Text('${job.lotNumber}\n${job.segmentCode}'),
                          ),
                          DataCell(
                            SizedBox(
                              width: 230,
                              child: Text(
                                '${job.productCode} — ${job.description}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                          DataCell(
                            Text(
                              '${_number(job.currentQuantity)} ${unitLabel(job.unit)}',
                            ),
                          ),
                          DataCell(Text(job.plantName)),
                          DataCell(
                            Text('${job.processCode} — ${job.processName}'),
                          ),
                          DataCell(Text(job.sourceTransferNumber)),
                          DataCell(_jobStatus(job.status)),
                          DataCell(
                            SizedBox(
                              width: 390,
                              child: WipQueueActions(
                                canProcess: job.canComplete,
                                canTransfer:
                                    job.canComplete &&
                                    job.processType == 'production',
                                onProcess: () => _complete(job),
                                onTransfer: () => _dispatchToPlant(job),
                              ),
                            ),
                          ),
                        ],
                      ),
                    )
                    .toList(),
              )
            : DataTable(
                columns: const [
                  DataColumn(label: Text('DATE')),
                  DataColumn(label: Text('NUMBER')),
                  DataColumn(label: Text('SHIFT')),
                  DataColumn(label: Text('DESCRIPTION / LOT')),
                  DataColumn(label: Text('QTY / UNIT')),
                  DataColumn(label: Text('PLANT')),
                  DataColumn(label: Text('BEFORE')),
                  DataColumn(label: Text('AFTER')),
                  DataColumn(label: Text('MACHINE')),
                  DataColumn(label: Text('GOOD / REPAIR / NG')),
                  DataColumn(label: Text('ACTION')),
                ],
                rows: _executions
                    .map(
                      (item) => DataRow(
                        onSelectChanged: (_) => _executionDetail(item),
                        cells: [
                          DataCell(Text(_date(item.date))),
                          DataCell(
                            Text(
                              item.number,
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          DataCell(Text(item.shift)),
                          DataCell(
                            SizedBox(
                              width: 220,
                              child: Text(
                                '${item.description}\nLot ${item.lotNumber}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                          DataCell(
                            Text(
                              '${_number(item.processingQuantity)} ${unitLabel(item.unit)}',
                            ),
                          ),
                          DataCell(Text(item.plantName)),
                          DataCell(Text(item.beforeProcess)),
                          DataCell(Text(item.afterProcess)),
                          DataCell(Text(item.machineName)),
                          DataCell(
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  '${formatQuantity(item.goodQuantity, item.outputUnit)} / ${formatQuantity(item.repairQuantity, item.outputUnit)} / ${formatQuantity(item.ngQuantity, item.outputUnit)}',
                                ),
                                if (item.bomConsumableQuantity > 0)
                                  Text(
                                    'Consumable ${formatQuantity(item.bomConsumableQuantity, item.unit)} ${unitLabel(item.unit)}',
                                    style: const TextStyle(
                                      color: Color(0xFF667085),
                                      fontSize: 12,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          DataCell(
                            item.canReverse
                                ? OutlinedButton(
                                    onPressed: () => _reverse(item),
                                    child: const Text('Reverse'),
                                  )
                                : const Text('-'),
                          ),
                        ],
                      ),
                    )
                    .toList(),
              ),
      ),
    );
  }

  Widget _transferTable() => Card(
    clipBehavior: Clip.antiAlias,
    child: ScrollableDataTable(
      child: DataTable(
        columns: const [
          DataColumn(label: Text('DATE / NUMBER')),
          DataColumn(label: Text('PRODUCT / LOT')),
          DataColumn(label: Text('QTY / UNIT')),
          DataColumn(label: Text('FROM PLANT / OP')),
          DataColumn(label: Text('TO PLANT / OP')),
          DataColumn(label: Text('STATUS')),
          DataColumn(label: Text('ACTION')),
        ],
        rows: _transfers
            .map(
              (transfer) => DataRow(
                cells: [
                  DataCell(Text('${_date(transfer.date)}\n${transfer.number}')),
                  DataCell(
                    SizedBox(
                      width: 220,
                      child: Text(
                        '${transfer.productName}\nLot ${transfer.lotNumber} • ${transfer.segmentCode}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  DataCell(
                    Text(
                      '${_number(transfer.quantity)} ${unitLabel(transfer.unit)}',
                    ),
                  ),
                  DataCell(
                    Text(
                      '${transfer.sourcePlantCode} — ${transfer.sourcePlantName}\n'
                      '${transfer.sourceProcessCode} — ${transfer.sourceProcessName}',
                    ),
                  ),
                  DataCell(
                    Text(
                      '${transfer.destinationPlantCode} — ${transfer.destinationPlantName}\n'
                      '${transfer.destinationProcessCode} — ${transfer.destinationProcessName}',
                    ),
                  ),
                  DataCell(_transferStatus(transfer.status)),
                  DataCell(
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () => _downloadInterPlantNote(transfer),
                          icon: const Icon(Icons.picture_as_pdf_outlined),
                          label: const Text('Delivery Note'),
                        ),
                        if (transfer.canReceive)
                          FilledButton(
                            onPressed: () => _receiveInterPlant(transfer),
                            child: const Text('Receive'),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            )
            .toList(),
      ),
    ),
  );

  Widget _cards() => ListView.separated(
    padding: const EdgeInsets.only(bottom: 88),
    itemCount: switch (_view) {
      _WipView.queue => _jobs.length,
      _WipView.transfers => _transfers.length,
      _WipView.history => _executions.length,
    },
    separatorBuilder: (_, _) => const SizedBox(height: 10),
    itemBuilder: (context, index) {
      if (_view == _WipView.queue) {
        final job = _jobs[index];
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${job.processCode} — ${job.processName}',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    _jobStatus(job.status),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '${job.description}\nLot ${job.lotNumber} • ${_number(job.currentQuantity)} ${unitLabel(job.unit)}\n${job.plantCode} — ${job.plantName}',
                ),
                if (job.canComplete) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: () => _complete(job),
                        icon: const Icon(Icons.precision_manufacturing),
                        label: const Text('Process'),
                      ),
                      if (job.processType == 'production')
                        OutlinedButton.icon(
                          onPressed: () => _dispatchToPlant(job),
                          icon: const Icon(Icons.swap_horiz),
                          label: const Text('Transfer Plant'),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        );
      }
      if (_view == _WipView.transfers) {
        final transfer = _transfers[index];
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        transfer.number,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    _transferStatus(transfer.status),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '${transfer.productName} — ${transfer.description}\n'
                  'Lot ${transfer.lotNumber} • ${_number(transfer.quantity)} ${unitLabel(transfer.unit)}\n'
                  '${transfer.sourcePlantCode} / ${transfer.sourceProcessCode} → '
                  '${transfer.destinationPlantCode} / ${transfer.destinationProcessCode}\n'
                  'Dispatched ${_date(transfer.date)} by ${transfer.dispatchedByName}'
                  '${transfer.receivedByName == null ? '' : '\nReceived by ${transfer.receivedByName}'}',
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.end,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => _downloadInterPlantNote(transfer),
                      icon: const Icon(Icons.picture_as_pdf_outlined),
                      label: const Text('Delivery Note'),
                    ),
                    if (transfer.canReceive)
                      FilledButton.icon(
                        onPressed: () => _receiveInterPlant(transfer),
                        icon: const Icon(Icons.move_to_inbox_outlined),
                        label: const Text('Receive WIP'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      }
      final item = _executions[index];
      return Card(
        child: ListTile(
          onTap: () => _executionDetail(item),
          title: Text(item.number),
          subtitle: Text(
            '${item.description}\n${item.beforeProcess} → ${item.afterProcess}\nGood ${formatQuantity(item.goodQuantity, item.outputUnit)} • Repair ${formatQuantity(item.repairQuantity, item.outputUnit)} • NG ${formatQuantity(item.ngQuantity, item.outputUnit)}${item.bomConsumableQuantity > 0 ? '\nBOM consumable ${formatQuantity(item.bomConsumableQuantity, item.unit)} ${unitLabel(item.unit)}' : ''}',
          ),
          isThreeLine: true,
          trailing: item.canReverse
              ? OutlinedButton(
                  onPressed: () => _reverse(item),
                  child: const Text('Reverse'),
                )
              : null,
        ),
      );
    },
  );

  void _executionDetail(ProductionExecutionModel item) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: CopyableCodeText(item.number),
        content: SizedBox(
          width: 620,
          child: ModalScrollView(
            child: Wrap(
              spacing: 24,
              runSpacing: 16,
              children: [
                _detail('Date', _date(item.date)),
                _detail('Shift', item.shift),
                _detail('Lot Number', item.lotNumber),
                _detail('Segment Code', item.segmentCode),
                _detail('Before Process', item.beforeProcess),
                _detail('After Process', item.afterProcess),
                _detail('Machine', item.machineName),
                _detail(
                  'Processed',
                  '${_number(item.processingQuantity)} ${unitLabel(item.unit)}',
                ),
                _detail(
                  'Good',
                  '${formatQuantity(item.goodQuantity, item.outputUnit)} ${unitLabel(item.outputUnit)}',
                ),
                _detail(
                  'Repair',
                  '${formatQuantity(item.repairQuantity, item.outputUnit)} ${unitLabel(item.outputUnit)}',
                ),
                _detail(
                  'NG',
                  '${formatQuantity(item.ngQuantity, item.outputUnit)} ${unitLabel(item.outputUnit)}',
                ),
                if (item.bomConsumableQuantity > 0)
                  _detail(
                    'BOM Consumable / Variance',
                    '${formatQuantity(item.bomConsumableQuantity, item.unit)} ${unitLabel(item.unit)} input equivalent',
                  ),
                _detail(
                  'Time Range',
                  item.startedAt == null || item.endedAt == null
                      ? '-'
                      : '${item.startedAt!.toLocal()}\n${item.endedAt!.toLocal()}',
                ),
                _detail('Break', '${item.breakDurationMinutes} minutes'),
                _detail(
                  'Calculated Cycle Time',
                  item.cycleTimeSeconds == null
                      ? '-'
                      : '${_number(item.cycleTimeSeconds!)} seconds',
                ),
                _detail(
                  'Observed Cycle Time',
                  item.observedCycleTimeSeconds == null
                      ? '-'
                      : '${_number(item.observedCycleTimeSeconds!)} seconds',
                ),
                _detail(
                  'Target Outcome',
                  item.targetOutcomeQuantity == null
                      ? '-'
                      : '${formatQuantity(item.targetOutcomeQuantity!, item.outputUnit)} ${unitLabel(item.outputUnit)}'
                            '${item.targetProductivityPercentage == null ? '' : ' (${_number(item.targetProductivityPercentage!)}%)'}',
                ),
                _detail(
                  'Outcome Achievement',
                  item.outcomeAchievementPercentage == null
                      ? '-'
                      : '${_number(item.outcomeAchievementPercentage!)}%',
                ),
                _detail(
                  'NG Control',
                  item.ngLimitExceeded
                      ? 'Head override: ${item.ngOverrideReason ?? '-'}'
                      : 'Within limit',
                ),
                _detail('Performed By', item.performedBy),
              ],
            ),
          ),
        ),
        actions: [
          OutlinedButton.icon(
            onPressed: () async {
              Navigator.pop(context);
              await showDialog<bool>(
                context: this.context,
                barrierDismissible: false,
                builder: (_) => ConsumableDispositionDialog(
                  api: widget.auth.api,
                  executionId: item.id,
                ),
              );
            },
            icon: const Icon(Icons.recycling_outlined),
            label: const Text('Consumables'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _detail(String label, String value) => SizedBox(
    width: 180,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(color: Color(0xFF667085), fontSize: 12),
        ),
        const SizedBox(height: 3),
        DetailValue(
          label: label,
          value: value,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
      ],
    ),
  );

  Widget _jobStatus(String value) => Chip(
    visualDensity: VisualDensity.compact,
    label: Text(value.replaceAll('_', ' ').toUpperCase()),
  );

  Widget _transferStatus(String value) => Chip(
    visualDensity: VisualDensity.compact,
    label: Text(value == 'in_transit' ? 'IN TRANSIT' : 'RECEIVED'),
    backgroundColor: value == 'in_transit'
        ? const Color(0xFFFFF4D6)
        : const Color(0xFFE3F4EC),
  );
}

String _apiDate(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
String _date(DateTime value) =>
    '${value.day.toString().padLeft(2, '0')}/${value.month.toString().padLeft(2, '0')}/${value.year}';
String _number(double value) => value == value.roundToDouble()
    ? value.toInt().toString()
    : value
          .toStringAsFixed(3)
          .replaceFirst(RegExp(r'0+$'), '')
          .replaceFirst(RegExp(r'\.$'), '');
