import 'package:flutter/material.dart';
import '../main.dart';
import '../theme/app_theme.dart';
import '../utils/handover_utils.dart';
import '../utils/qatar_time.dart';
import 'back_to_station_receive_screen.dart';
import 'handover_receipt_screen.dart';

/// Back to station: staff receive cash (COD) and returned goods from drivers.
/// The same flow exists in the WMS; both systems share one record, so an
/// order can only be received once.
class BackToStationScreen extends StatefulWidget {
  const BackToStationScreen({super.key});

  @override
  State<BackToStationScreen> createState() => _BackToStationScreenState();
}

class _BackToStationScreenState extends State<BackToStationScreen> {
  late DateTime _from;
  late DateTime _to;
  int _tab = 0; // 0 = to receive, 1 = receipts

  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _drivers = [];
  List<Map<String, dynamic>> _receipts = [];
  Map<String, dynamic>? _sync;
  bool _syncing = false;
  DateTime? _loadedAt;

  @override
  void initState() {
    super.initState();
    final t = HandoverFmt.today();
    _to = t;
    _from = HandoverFmt.addDays(t, -6);
    _syncThenLoad();
  }

  Future<void> _runSync() async {
    try {
      final r = await supabase.rpc('fn_handover_sync');
      if (r is Map) _sync = Map<String, dynamic>.from(r);
    } catch (_) {
      // Sync is best-effort; the lists below still load.
    }
  }

  Future<void> _syncThenLoad() async {
    await _runSync();
    await _load();
  }

  Future<void> _resendNow() async {
    setState(() => _syncing = true);
    await _runSync();
    if (mounted) setState(() => _syncing = false);
    await _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final out = await supabase.rpc('fn_handover_outstanding', params: {
        'p_from': HandoverFmt.ymd(_from),
        'p_to': HandoverFmt.ymd(_to),
      });
      final rec = await supabase
          .from('cod_handovers')
          .select('id, receipt_no, source, received_by_name, received_at, driver_name, cash_expected, cash_received, '
              'wms_push_status, driver_confirmed_at, status, note, lines:cod_handover_orders(items_returned, cod_received, active)')
          .gte('received_at', HandoverFmt.qatarDayStartUtc(_from))
          .lt('received_at', HandoverFmt.qatarDayStartUtc(HandoverFmt.addDays(_to, 1)))
          .order('received_at', ascending: false)
          .limit(300);
      setState(() {
        _drivers = (out as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        _receipts = List<Map<String, dynamic>>.from(rec);
        _loadedAt = QatarTime.now();
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _error = 'Could not load. Tap Retry.';
        _loading = false;
      });
    }
  }

  Future<void> _pickRange() async {
    final today = HandoverFmt.today();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: HandoverFmt.addDays(today, -365),
      lastDate: today,
      initialDateRange: DateTimeRange(start: _from, end: _to),
      helpText: 'Select delivery period',
      saveText: 'Apply',
    );
    if (picked == null) return;
    setState(() {
      _from = DateTime(picked.start.year, picked.start.month, picked.start.day);
      _to = DateTime(picked.end.year, picked.end.month, picked.end.day);
    });
    _load();
  }

  void _quick(DateTime from, DateTime to) {
    setState(() {
      _from = from;
      _to = to;
    });
    _load();
  }

  String get _rangeLabel => _from == _to ? HandoverFmt.date(_from) : '${HandoverFmt.date(_from)}  –  ${HandoverFmt.date(_to)}';

  int get _days => _to.difference(_from).inDays + 1;

  // ---- numbers for the summary cards ----
  num get _cashWaiting => _drivers.fold<num>(0, (s, d) => s + HandoverFmt.toNum(d['cash_total']));
  int get _cashOrders => _drivers.fold<int>(0, (s, d) => s + HandoverFmt.toNum(d['cash_orders']).toInt());
  int get _goodsOrders => _drivers.fold<int>(0, (s, d) => s + HandoverFmt.toNum(d['goods_orders']).toInt());
  num get _cashReceived =>
      _receipts.where((r) => r['status'] != 'voided').fold<num>(0, (s, r) => s + (r['cash_received'] == null ? 0 : HandoverFmt.toNum(r['cash_received'])));
  num get _cashDifference =>
      _receipts.where((r) => r['status'] != 'voided' && r['cash_received'] != null).fold<num>(
          0, (s, r) => s + (HandoverFmt.toNum(r['cash_received']) - HandoverFmt.toNum(r['cash_expected'])));

  @override
  Widget build(BuildContext context) {
    final notConfirmed = ((_sync?['waiting'] ?? 0) as num).toInt() + ((_sync?['failed'] ?? 0) as num).toInt();
    return Container(
      color: AppColors.background,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1180),
          child: RefreshIndicator(
            onRefresh: _syncThenLoad,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 30),
              children: [
                _header(),
                const SizedBox(height: 16),
                if (notConfirmed > 0) ...[
                  _syncBanner(notConfirmed),
                  const SizedBox(height: 12),
                ],
                _summaryCards(),
                const SizedBox(height: 18),
                _tabBar(),
                const SizedBox(height: 10),
                if (_loading)
                  const Padding(padding: EdgeInsets.only(top: 60), child: Center(child: CircularProgressIndicator()))
                else if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 50),
                    child: Column(children: [
                      Text(_error!, style: const TextStyle(color: AppColors.statusFailed)),
                      TextButton(onPressed: _syncThenLoad, child: const Text('Retry')),
                    ]),
                  )
                else if (_tab == 0)
                  _toReceiveTable()
                else
                  _receiptsTable(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------------ header
  Widget _header() {
    final t = HandoverFmt.today();
    return Wrap(
      spacing: 20,
      runSpacing: 12,
      crossAxisAlignment: WrapCrossAlignment.center,
      alignment: WrapAlignment.spaceBetween,
      children: [
        Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          const Text('Back to station', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
          const SizedBox(height: 2),
          Text('Receive cash and returned goods from drivers. Receipts are shared with the WMS.',
              style: const TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
        ]),
        Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          _quickLink('Today', () => _quick(t, t), _from == t && _to == t),
          _quickLink('Yesterday', () => _quick(HandoverFmt.addDays(t, -1), HandoverFmt.addDays(t, -1)),
              _from == HandoverFmt.addDays(t, -1) && _to == HandoverFmt.addDays(t, -1)),
          _quickLink('Last 7 days', () => _quick(HandoverFmt.addDays(t, -6), t), _from == HandoverFmt.addDays(t, -6) && _to == t),
          _quickLink('This month', () => _quick(DateTime(t.year, t.month, 1), t), _from == DateTime(t.year, t.month, 1) && _to == t),
          OutlinedButton.icon(
            onPressed: _pickRange,
            icon: const Icon(Icons.date_range, size: 18),
            label: Text('$_rangeLabel  ·  $_days ${_days == 1 ? 'day' : 'days'}', style: const TextStyle(fontWeight: FontWeight.w600)),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.navy,
              backgroundColor: Colors.white,
              side: const BorderSide(color: AppColors.navy),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            ),
          ),
          IconButton(tooltip: 'Refresh', onPressed: _syncThenLoad, icon: const Icon(Icons.refresh, color: AppColors.navy)),
        ]),
      ],
    );
  }

  Widget _quickLink(String label, VoidCallback onTap, bool active) => InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Text(label,
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  color: active ? AppColors.navy : AppColors.textSecondary,
                  decoration: active ? TextDecoration.underline : null)),
        ),
      );

  Widget _syncBanner(int n) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF8EA),
        border: Border.all(color: const Color(0xFFF3D9A4)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(children: [
        const Icon(Icons.sync_problem, size: 18, color: Color(0xFF92400E)),
        const SizedBox(width: 8),
        Expanded(
          child: Text('$n ${n == 1 ? 'receipt is' : 'receipts are'} not yet confirmed by the WMS.',
              style: const TextStyle(fontSize: 13, color: Color(0xFF92400E))),
        ),
        _syncing
            ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
            : TextButton(onPressed: _resendNow, child: const Text('Resend now')),
      ]),
    );
  }

  // ----------------------------------------------------------- summary cards
  Widget _summaryCards() {
    final diff = _cashDifference;
    final cards = <Widget>[
      _kpi(Icons.payments_outlined, 'Cash to receive', HandoverFmt.money(_cashWaiting), 'QAR · $_cashOrders ${_cashOrders == 1 ? 'order' : 'orders'} with drivers',
          accent: const Color(0xFFD97706)),
      _kpi(Icons.inventory_2_outlined, 'Goods to receive', '$_goodsOrders', _goodsOrders == 1 ? 'order with returned goods' : 'orders with returned goods',
          accent: const Color(0xFF7C3AED)),
      _kpi(Icons.people_alt_outlined, 'Drivers waiting', '${_drivers.length}', _drivers.isEmpty ? 'everything received' : 'have cash or goods to hand in',
          accent: AppColors.navy),
      _kpi(Icons.task_alt, 'Received in period', HandoverFmt.money(_cashReceived),
          'QAR · ${_receipts.length} ${_receipts.length == 1 ? 'receipt' : 'receipts'}${diff.abs() > 0.004 ? ' · diff ${diff > 0 ? '+' : ''}${HandoverFmt.money(diff)}' : ''}',
          accent: AppColors.statusDelivered),
    ];
    return LayoutBuilder(builder: (context, c) {
      final cols = c.maxWidth >= 900 ? 4 : (c.maxWidth >= 520 ? 2 : 1);
      const gap = 12.0;
      final w = (c.maxWidth - gap * (cols - 1)) / cols;
      return Wrap(spacing: gap, runSpacing: gap, children: cards.map((k) => SizedBox(width: w, child: k)).toList());
    });
  }

  Widget _kpi(IconData icon, String label, String value, String sub, {required Color accent}) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          padding: const EdgeInsets.all(9),
          decoration: BoxDecoration(color: accent.withOpacity(0.12), borderRadius: BorderRadius.circular(10)),
          child: Icon(icon, size: 22, color: accent),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: const TextStyle(fontSize: 12, color: AppColors.textSecondary, fontWeight: FontWeight.w600)),
            const SizedBox(height: 3),
            Text(value, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
            const SizedBox(height: 2),
            Text(sub, style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary), maxLines: 2, overflow: TextOverflow.ellipsis),
          ]),
        ),
      ]),
    );
  }

  // -------------------------------------------------------------------- tabs
  Widget _tabBar() {
    Widget tab(String label, int i, int count) {
      final selected = _tab == i;
      return InkWell(
        onTap: () => setState(() => _tab = i),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: selected ? AppColors.navy : Colors.transparent, width: 3)),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(label, style: TextStyle(fontWeight: FontWeight.w700, color: selected ? AppColors.navy : AppColors.textSecondary)),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                  color: selected ? AppColors.navy : const Color(0xFFE9EDF2), borderRadius: BorderRadius.circular(10)),
              child: Text('$count', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: selected ? Colors.white : AppColors.textSecondary)),
            ),
          ]),
        ),
      );
    }

    return Container(
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.border))),
      child: Row(children: [
        tab('To receive', 0, _drivers.length),
        tab('Receipts', 1, _receipts.length),
        const Spacer(),
        if (_loadedAt != null)
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Text('Updated ${HandoverFmt.two(_loadedAt!.hour)}:${HandoverFmt.two(_loadedAt!.minute)}',
                style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary)),
          ),
      ]),
    );
  }

  // ------------------------------------------------------------- shared bits
  Widget _hcell(String t, {int flex = 1, TextAlign align = TextAlign.left}) => Expanded(
        flex: flex,
        child: Text(t.toUpperCase(),
            textAlign: align,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.5, color: AppColors.textSecondary)),
      );

  Widget _tableShell({required Widget header, required List<Widget> rows}) => Container(
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppColors.border)),
        child: Column(children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
            decoration: const BoxDecoration(
              color: Color(0xFFF3F5F8),
              borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
            ),
            child: header,
          ),
          ...rows,
        ]),
      );

  Widget _pill(String text, Color bg, Color fg) => Container(
        margin: const EdgeInsets.only(right: 6, top: 3, bottom: 3),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
        child: Text(text, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: fg)),
      );

  Widget _empty(IconData icon, String text) => Container(
        padding: const EdgeInsets.symmetric(vertical: 60),
        width: double.infinity,
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppColors.border)),
        child: Column(children: [
          Icon(icon, size: 40, color: const Color(0xFFB8C2CF)),
          const SizedBox(height: 10),
          Text(text, style: const TextStyle(color: AppColors.textSecondary)),
        ]),
      );

  // ------------------------------------------------------------- to receive
  Widget _toReceiveTable() {
    if (_drivers.isEmpty) {
      return _empty(Icons.check_circle_outline, 'Nothing is waiting to be received for $_rangeLabel.');
    }
    return LayoutBuilder(builder: (context, c) {
      final wide = c.maxWidth >= 700;
      if (!wide) return Column(children: _drivers.map(_driverCard).toList());
      return _tableShell(
        header: Row(children: [
          _hcell('Driver', flex: 4),
          _hcell('Cash orders', flex: 2, align: TextAlign.center),
          _hcell('Cash to receive', flex: 3, align: TextAlign.right),
          _hcell('Goods orders', flex: 2, align: TextAlign.center),
          const SizedBox(width: 130),
        ]),
        rows: _drivers.map(_driverRow).toList(),
      );
    });
  }

  Future<void> _openDriver(Map<String, dynamic> d) async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => BackToStationReceiveScreen(
          driverId: d['driver_id'] as String,
          driverName: (d['driver_name'] ?? '') as String,
          from: _from,
          to: _to,
        ),
      ),
    );
    if (changed == true) _syncThenLoad();
  }

  Widget _avatar(String name) => CircleAvatar(
        radius: 18,
        backgroundColor: AppColors.purpleLight,
        child: Text(name.isEmpty ? '?' : name[0].toUpperCase(), style: const TextStyle(color: AppColors.navy, fontWeight: FontWeight.w700)),
      );

  Widget _driverRow(Map<String, dynamic> d) {
    final name = (d['driver_name'] ?? '') as String;
    final cashOrders = HandoverFmt.toNum(d['cash_orders']).toInt();
    final goodsOrders = HandoverFmt.toNum(d['goods_orders']).toInt();
    final cashTotal = HandoverFmt.toNum(d['cash_total']);
    return InkWell(
      onTap: () => _openDriver(d),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: AppColors.border))),
        child: Row(children: [
          Expanded(
            flex: 4,
            child: Row(children: [
              _avatar(name),
              const SizedBox(width: 12),
              Flexible(child: Text(name, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5), overflow: TextOverflow.ellipsis)),
            ]),
          ),
          Expanded(flex: 2, child: Center(child: Text(cashOrders == 0 ? '—' : '$cashOrders'))),
          Expanded(
            flex: 3,
            child: Text(cashOrders == 0 ? '—' : '${HandoverFmt.money(cashTotal)} QAR',
                textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
          ),
          Expanded(
            flex: 2,
            child: Center(
              child: goodsOrders == 0 ? const Text('—') : _pill('$goodsOrders', const Color(0xFFF1E8FD), const Color(0xFF6D28D9)),
            ),
          ),
          SizedBox(
            width: 130,
            child: Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: AppColors.navy, padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12)),
                onPressed: () => _openDriver(d),
                child: const Text('Receive'),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _driverCard(Map<String, dynamic> d) {
    final name = (d['driver_name'] ?? '') as String;
    final cashOrders = HandoverFmt.toNum(d['cash_orders']).toInt();
    final goodsOrders = HandoverFmt.toNum(d['goods_orders']).toInt();
    final cashTotal = HandoverFmt.toNum(d['cash_total']);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        onTap: () => _openDriver(d),
        leading: _avatar(name),
        title: Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text([
          if (cashOrders > 0) 'Cash · $cashOrders ${cashOrders == 1 ? 'order' : 'orders'}',
          if (goodsOrders > 0) 'Goods · $goodsOrders',
        ].join('   ·   '), style: const TextStyle(fontSize: 12)),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (cashOrders > 0) Text(HandoverFmt.money(cashTotal), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
          const Icon(Icons.chevron_right),
        ]),
      ),
    );
  }

  // --------------------------------------------------------------- receipts
  Widget _receiptsTable() {
    if (_receipts.isEmpty) return _empty(Icons.receipt_long_outlined, 'No receipts for $_rangeLabel.');
    return LayoutBuilder(builder: (context, c) {
      final wide = c.maxWidth >= 860;
      if (!wide) return Column(children: _receipts.map(_receiptCard).toList());
      return _tableShell(
        header: Row(children: [
          _hcell('Receipt', flex: 3),
          _hcell('Date & time', flex: 3),
          _hcell('Driver', flex: 3),
          _hcell('Received by', flex: 3),
          _hcell('Cash (QAR)', flex: 2, align: TextAlign.right),
          _hcell('Goods', flex: 2, align: TextAlign.center),
          _hcell('Status', flex: 4),
        ]),
        rows: _receipts.map(_receiptRow).toList(),
      );
    });
  }

  int _goodsCount(Map<String, dynamic> r) {
    final lines = (r['lines'] as List?) ?? const [];
    return lines.where((l) => l is Map && l['active'] == true && l['items_returned'] != null).length;
  }

  List<Widget> _statusPills(Map<String, dynamic> r) {
    final fromWms = r['source'] == 'wms';
    final push = (r['wms_push_status'] ?? 'n/a').toString();
    final confirmed = r['driver_confirmed_at'] != null;
    final pills = <Widget>[];
    if (r['status'] == 'voided') pills.add(_pill('Voided', const Color(0xFFFDE2E2), const Color(0xFF991B1B)));
    pills.add(_pill(fromWms ? 'WMS' : 'Last Mile', const Color(0xFFEAF2FC), AppColors.navy));
    if (!fromWms) {
      if (push == 'sent') pills.add(_pill('Waiting for WMS', const Color(0xFFFEF0D4), const Color(0xFF92400E)));
      if (push == 'confirmed') pills.add(_pill('WMS updated', const Color(0xFFE8F6EE), const Color(0xFF166534)));
      if (push == 'rejected') pills.add(_pill('WMS refused', const Color(0xFFFDE2E2), const Color(0xFF991B1B)));
      if (push == 'failed') pills.add(_pill('WMS not reached', const Color(0xFFFDE2E2), const Color(0xFF991B1B)));
      pills.add(confirmed
          ? _pill('Driver confirmed', const Color(0xFFE8F6EE), const Color(0xFF166534))
          : _pill('Driver pending', const Color(0xFFF1F3F6), AppColors.textSecondary));
    }
    return pills;
  }

  Future<void> _openReceipt(Map<String, dynamic> r) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => HandoverReceiptScreen(handoverId: r['id'] as String)));
    _syncThenLoad();
  }

  Widget _receiptRow(Map<String, dynamic> r) {
    final cash = r['cash_received'];
    final exp = r['cash_expected'];
    final diff = (cash != null && exp != null) ? HandoverFmt.toNum(cash) - HandoverFmt.toNum(exp) : 0;
    final goods = _goodsCount(r);
    return InkWell(
      onTap: () => _openReceipt(r),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: AppColors.border))),
        child: Row(children: [
          Expanded(flex: 3, child: Text(r['receipt_no'] ?? '', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5))),
          Expanded(flex: 3, child: Text(HandoverFmt.dateTime(r['received_at']), style: const TextStyle(fontSize: 13))),
          Expanded(flex: 3, child: Text('${r['driver_name'] ?? '—'}', style: const TextStyle(fontSize: 13), overflow: TextOverflow.ellipsis)),
          Expanded(flex: 3, child: Text('${r['received_by_name'] ?? '—'}', style: const TextStyle(fontSize: 13), overflow: TextOverflow.ellipsis)),
          Expanded(
            flex: 2,
            child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text(cash == null ? '—' : HandoverFmt.money(HandoverFmt.toNum(cash)), style: const TextStyle(fontWeight: FontWeight.w700)),
              if (diff.abs() > 0.004)
                Text('${diff > 0 ? '+' : ''}${HandoverFmt.money(diff)}', style: const TextStyle(fontSize: 11, color: Color(0xFFB45309), fontWeight: FontWeight.w600)),
            ]),
          ),
          Expanded(flex: 2, child: Center(child: Text(goods == 0 ? '—' : '$goods ${goods == 1 ? 'order' : 'orders'}', style: const TextStyle(fontSize: 13)))),
          Expanded(flex: 4, child: Wrap(children: _statusPills(r))),
        ]),
      ),
    );
  }

  Widget _receiptCard(Map<String, dynamic> r) {
    final cash = r['cash_received'];
    final goods = _goodsCount(r);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _openReceipt(r),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(r['receipt_no'] ?? '', style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text('${r['driver_name'] ?? '—'}  ·  by ${r['received_by_name'] ?? '—'}  ·  ${HandoverFmt.shortDateTime(r['received_at'])}',
                    style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                Wrap(children: _statusPills(r)),
              ]),
            ),
            const SizedBox(width: 10),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              if (cash != null) Text(HandoverFmt.money(HandoverFmt.toNum(cash)), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              if (goods > 0) Text('$goods returned', style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
            ]),
          ]),
        ),
      ),
    );
  }
}
