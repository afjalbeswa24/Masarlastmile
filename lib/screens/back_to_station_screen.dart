import 'package:flutter/material.dart';
import '../main.dart';
import '../theme/app_theme.dart';
import '../utils/handover_utils.dart';
import 'back_to_station_receive_screen.dart';
import 'handover_receipt_screen.dart';

enum _Period { today, yesterday, last7, custom }

/// Back to station: staff receive cash (COD) and returned goods from drivers.
/// The same flow exists in the WMS; both systems share one record, so an
/// order can only be received once.
class BackToStationScreen extends StatefulWidget {
  const BackToStationScreen({super.key});

  @override
  State<BackToStationScreen> createState() => _BackToStationScreenState();
}

class _BackToStationScreenState extends State<BackToStationScreen> {
  _Period _period = _Period.last7;
  late DateTime _from;
  late DateTime _to;
  int _tab = 0; // 0 = to receive, 1 = receipts

  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _drivers = [];
  List<Map<String, dynamic>> _receipts = [];
  Map<String, dynamic>? _sync;
  bool _syncing = false;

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
              'wms_push_status, driver_confirmed_at, lines:cod_handover_orders(items_returned, cod_received)')
          .gte('received_at', HandoverFmt.qatarDayStartUtc(_from))
          .lt('received_at', HandoverFmt.qatarDayStartUtc(HandoverFmt.addDays(_to, 1)))
          .order('received_at', ascending: false)
          .limit(200);
      setState(() {
        _drivers = (out as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        _receipts = List<Map<String, dynamic>>.from(rec);
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _error = 'Could not load. Pull down or tap Retry.';
        _loading = false;
      });
    }
  }

  Future<void> _setPeriod(_Period p) async {
    final today = HandoverFmt.today();
    if (p == _Period.custom) {
      final picked = await showDateRangePicker(
        context: context,
        firstDate: HandoverFmt.addDays(today, -180),
        lastDate: today,
        initialDateRange: DateTimeRange(start: _from, end: _to),
        helpText: 'Select period',
      );
      if (picked == null) return;
      setState(() {
        _period = _Period.custom;
        _from = DateTime(picked.start.year, picked.start.month, picked.start.day);
        _to = DateTime(picked.end.year, picked.end.month, picked.end.day);
      });
    } else {
      setState(() {
        _period = p;
        if (p == _Period.today) {
          _from = today;
          _to = today;
        } else if (p == _Period.yesterday) {
          _from = HandoverFmt.addDays(today, -1);
          _to = _from;
        } else {
          _from = HandoverFmt.addDays(today, -6);
          _to = today;
        }
      });
    }
    _load();
  }

  String get _rangeLabel => _from == _to ? HandoverFmt.date(_from) : '${HandoverFmt.date(_from)} – ${HandoverFmt.date(_to)}';

  @override
  Widget build(BuildContext context) {
    final notConfirmed = ((_sync?['waiting'] ?? 0) as num).toInt() + ((_sync?['failed'] ?? 0) as num).toInt();
    return Container(
      color: AppColors.background,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: RefreshIndicator(
            onRefresh: _syncThenLoad,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(14),
              children: [
                const Text('Back to station', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
                const SizedBox(height: 2),
                const Text('Receive cash and returned goods from drivers. The WMS sees the same receipts.',
                    style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                const SizedBox(height: 12),
                _periodChips(),
                const SizedBox(height: 10),
                _rangeCard(),
                if (notConfirmed > 0) ...[
                  const SizedBox(height: 10),
                  _syncBanner(notConfirmed),
                ],
                const SizedBox(height: 12),
                _tabChips(),
                const SizedBox(height: 8),
                if (_loading)
                  const Padding(padding: EdgeInsets.only(top: 50), child: Center(child: CircularProgressIndicator()))
                else if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 40),
                    child: Column(children: [
                      Text(_error!, style: const TextStyle(color: AppColors.statusFailed)),
                      TextButton(onPressed: _syncThenLoad, child: const Text('Retry')),
                    ]),
                  )
                else if (_tab == 0)
                  ..._toReceiveList()
                else
                  ..._receiptsList(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _periodChips() {
    Widget chip(String label, _Period p) {
      final selected = _period == p;
      return ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => _setPeriod(p),
        selectedColor: AppColors.navy,
        labelStyle: TextStyle(color: selected ? Colors.white : null, fontWeight: selected ? FontWeight.w600 : FontWeight.w400),
        showCheckmark: false,
      );
    }

    return Wrap(spacing: 8, runSpacing: 4, children: [
      chip('Today', _Period.today),
      chip('Yesterday', _Period.yesterday),
      chip('Last 7 days', _Period.last7),
      chip('Custom', _Period.custom),
    ]);
  }

  Widget _rangeCard() {
    return Card(
      margin: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _setPeriod(_Period.custom),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(children: [
            const Icon(Icons.date_range, size: 20, color: AppColors.navy),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Delivery period', style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                Text(_rangeLabel, style: const TextStyle(fontWeight: FontWeight.w600)),
              ]),
            ),
            const Text('Change', style: TextStyle(color: AppColors.navy, fontWeight: FontWeight.w600, fontSize: 13)),
          ]),
        ),
      ),
    );
  }

  Widget _syncBanner(int n) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF8EA),
        border: Border.all(color: const Color(0xFFF3D9A4)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(children: [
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

  Widget _tabChips() {
    Widget chip(String label, int i) {
      final selected = _tab == i;
      return ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => setState(() => _tab = i),
        selectedColor: AppColors.navy,
        labelStyle: TextStyle(color: selected ? Colors.white : null, fontWeight: selected ? FontWeight.w600 : FontWeight.w400),
        showCheckmark: false,
      );
    }

    return Wrap(spacing: 8, children: [
      chip('To receive (${_drivers.length})', 0),
      chip('Receipts (${_receipts.length})', 1),
    ]);
  }

  List<Widget> _toReceiveList() {
    if (_drivers.isEmpty) {
      return const [
        Padding(
          padding: EdgeInsets.only(top: 40),
          child: Center(child: Text('Nothing is waiting to be received in this period.', style: TextStyle(color: AppColors.textSecondary))),
        ),
      ];
    }
    return _drivers.map(_driverTile).toList();
  }

  Widget _driverTile(Map<String, dynamic> d) {
    final name = (d['driver_name'] ?? '') as String;
    final cashOrders = HandoverFmt.toNum(d['cash_orders']).toInt();
    final goodsOrders = HandoverFmt.toNum(d['goods_orders']).toInt();
    final cashTotal = HandoverFmt.toNum(d['cash_total']);
    final parts = <String>[];
    if (cashOrders > 0) parts.add('Cash · $cashOrders ${cashOrders == 1 ? 'order' : 'orders'}');
    if (goodsOrders > 0) parts.add('Returned goods · $goodsOrders ${goodsOrders == 1 ? 'order' : 'orders'}');
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        onTap: () async {
          final changed = await Navigator.push<bool>(
            context,
            MaterialPageRoute(
              builder: (_) => BackToStationReceiveScreen(
                driverId: d['driver_id'] as String,
                driverName: name,
                from: _from,
                to: _to,
              ),
            ),
          );
          if (changed == true) _syncThenLoad();
        },
        leading: CircleAvatar(
          backgroundColor: AppColors.purpleLight,
          child: Text(name.isEmpty ? '?' : name[0].toUpperCase(), style: const TextStyle(color: AppColors.navy, fontWeight: FontWeight.w700)),
        ),
        title: Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(parts.join('   ·   '), style: const TextStyle(fontSize: 12)),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (cashOrders > 0)
            Text(HandoverFmt.money(cashTotal), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
          const SizedBox(width: 4),
          const Icon(Icons.chevron_right),
        ]),
      ),
    );
  }

  List<Widget> _receiptsList() {
    if (_receipts.isEmpty) {
      return const [
        Padding(
          padding: EdgeInsets.only(top: 40),
          child: Center(child: Text('No receipts in this period.', style: TextStyle(color: AppColors.textSecondary))),
        ),
      ];
    }
    return _receipts.map(_receiptTile).toList();
  }

  Widget _chip(String text, Color bg, Color fg) => Container(
        margin: const EdgeInsets.only(right: 6, top: 4),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
        child: Text(text, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: fg)),
      );

  Widget _receiptTile(Map<String, dynamic> r) {
    final lines = (r['lines'] as List?) ?? const [];
    final goodsLines = lines.where((l) => l is Map && l['items_returned'] != null).length;
    final cash = r['cash_received'];
    final fromWms = r['source'] == 'wms';
    final push = r['wms_push_status'] as String? ?? 'n/a';
    final confirmed = r['driver_confirmed_at'] != null;

    final chips = <Widget>[
      _chip(fromWms ? 'Received in WMS' : 'Received in Last Mile', const Color(0xFFEAF2FC), AppColors.navy),
    ];
    if (!fromWms) {
      if (push == 'sent') chips.add(_chip('Waiting for WMS', const Color(0xFFFEF0D4), const Color(0xFF92400E)));
      if (push == 'confirmed') chips.add(_chip('WMS updated', const Color(0xFFE8F6EE), const Color(0xFF166534)));
      if (push == 'rejected') chips.add(_chip('WMS refused', const Color(0xFFFDE2E2), const Color(0xFF991B1B)));
      if (push == 'failed') chips.add(_chip('WMS not reached', const Color(0xFFFDE2E2), const Color(0xFF991B1B)));
      chips.add(confirmed
          ? _chip('Driver confirmed', const Color(0xFFE8F6EE), const Color(0xFF166534))
          : _chip('Driver not confirmed', const Color(0xFFF1F3F6), AppColors.textSecondary));
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () async {
          await Navigator.push(context, MaterialPageRoute(builder: (_) => HandoverReceiptScreen(handoverId: r['id'] as String)));
          _syncThenLoad();
        },
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(r['receipt_no'] ?? '', style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text('${r['driver_name'] ?? '—'}  ·  by ${r['received_by_name'] ?? '—'}  ·  ${HandoverFmt.shortDateTime(r['received_at'])}',
                    style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                Wrap(children: chips),
              ]),
            ),
            const SizedBox(width: 10),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              if (cash != null) Text(HandoverFmt.money(HandoverFmt.toNum(cash)), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              if (goodsLines > 0)
                Text('$goodsLines returned ${goodsLines == 1 ? 'order' : 'orders'}', style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
            ]),
          ]),
        ),
      ),
    );
  }
}
