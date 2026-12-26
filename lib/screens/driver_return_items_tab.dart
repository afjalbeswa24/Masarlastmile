import 'package:flutter/material.dart';
import '../main.dart';
import '../theme/app_theme.dart';
import '../utils/qatar_time.dart';

enum _Preset { today, yesterday, last7, custom }

enum _Show { all, withYou, handedOver }

/// Items the driver must hand back (failed, returned, partially delivered or
/// cancelled WMS orders) and the ones the station already received.
class DriverReturnItemsTab extends StatefulWidget {
  const DriverReturnItemsTab({super.key});

  @override
  State<DriverReturnItemsTab> createState() => _DriverReturnItemsTabState();
}

class _DriverReturnItemsTabState extends State<DriverReturnItemsTab> {
  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  List<Map<String, dynamic>> _orders = [];
  bool _loading = true;
  String? _error;
  String? _confirmingId;

  _Preset _preset = _Preset.last7;
  _Show _show = _Show.all;
  late DateTime _from;
  late DateTime _to;

  @override
  void initState() {
    super.initState();
    final t = _today();
    _to = t;
    _from = _addDays(t, -6);
    _load();
  }

  DateTime _today() {
    final n = QatarTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  DateTime _addDays(DateTime d, int n) => DateTime(d.year, d.month, d.day + n);
  String _two(int v) => v.toString().padLeft(2, '0');
  String _ymd(DateTime d) => '${d.year}-${_two(d.month)}-${_two(d.day)}';
  String _fmtDate(DateTime d) => '${d.day} ${_months[d.month - 1]} ${d.year}';
  String get _rangeLabel => _from == _to ? _fmtDate(_from) : '${_fmtDate(_from)} – ${_fmtDate(_to)}';
  String _qty(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  String _fmtWhen(dynamic iso) {
    if (iso is! String) return '';
    final d = QatarTime.fromIso(iso);
    return '${d.day} ${_months[d.month - 1]} · ${_two(d.hour)}:${_two(d.minute)}';
  }

  Future<void> _setPreset(_Preset p) async {
    final today = _today();
    if (p == _Preset.custom) {
      final picked = await showDateRangePicker(
        context: context,
        firstDate: _addDays(today, -180),
        lastDate: today,
        initialDateRange: DateTimeRange(start: _from, end: _to),
        helpText: 'Select period',
      );
      if (picked == null) return;
      setState(() {
        _preset = _Preset.custom;
        _from = DateTime(picked.start.year, picked.start.month, picked.start.day);
        _to = DateTime(picked.end.year, picked.end.month, picked.end.day);
      });
    } else {
      setState(() {
        _preset = p;
        if (p == _Preset.today) {
          _from = today;
          _to = today;
        } else if (p == _Preset.yesterday) {
          _from = _addDays(today, -1);
          _to = _from;
        } else {
          _from = _addDays(today, -6);
          _to = today;
        }
      });
    }
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await supabase.rpc('fn_driver_return_items', params: {'p_from': _ymd(_from), 'p_to': _ymd(_to)});
      setState(() {
        _orders = (r as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _error = 'Could not load items. Pull down to try again.';
        _loading = false;
      });
    }
  }

  Map<String, dynamic>? _receipt(Map<String, dynamic> o) => o['receipt'] is Map ? Map<String, dynamic>.from(o['receipt'] as Map) : null;
  List<Map<String, dynamic>> _expected(Map<String, dynamic> o) =>
      ((o['expected_items'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  num _pcs(Map<String, dynamic> o) => _expected(o).fold<num>(0, (s, i) => s + ((i['qty'] as num?) ?? 0));

  Future<void> _confirm(Map<String, dynamic> r) async {
    final id = r['handover_id'] as String;
    setState(() => _confirmingId = id);
    try {
      await supabase.rpc('fn_handover_driver_confirm', params: {'p_id': id});
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Receipt ${r['receipt_no']} confirmed')));
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not confirm. Try again.')));
    } finally {
      if (mounted) setState(() => _confirmingId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final withYou = _orders.where((o) => _receipt(o) == null).toList();
    final handed = _orders.where((o) => _receipt(o) != null).toList();
    final shown = _show == _Show.all ? _orders : (_show == _Show.withYou ? withYou : handed);
    num pcsWithYou = 0;
    for (final o in withYou) {
      pcsWithYou += _pcs(o);
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(12),
        children: [
          _presetChips(),
          const SizedBox(height: 10),
          _rangeCard(),
          const SizedBox(height: 12),
          if (_loading)
            const Padding(padding: EdgeInsets.only(top: 60), child: Center(child: CircularProgressIndicator()))
          else if (_error != null)
            Padding(padding: const EdgeInsets.only(top: 60), child: Center(child: Text(_error!, style: const TextStyle(color: AppColors.statusFailed))))
          else if (_orders.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 60),
              child: Center(child: Text('No items to hand back in this period', style: TextStyle(color: AppColors.textSecondary))),
            )
          else ...[
            _summary(pcsWithYou, withYou.length, handed.length),
            const SizedBox(height: 12),
            _showChips(withYou.length, handed.length),
            const SizedBox(height: 8),
            if (shown.isEmpty)
              const Padding(padding: EdgeInsets.only(top: 30), child: Center(child: Text('Nothing to show here', style: TextStyle(color: AppColors.textSecondary)))),
            ...shown.map(_orderCard),
          ],
        ],
      ),
    );
  }

  Widget _presetChips() {
    Widget chip(String label, _Preset p) {
      final selected = _preset == p;
      return ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => _setPreset(p),
        selectedColor: AppColors.navy,
        labelStyle: TextStyle(color: selected ? Colors.white : null, fontWeight: selected ? FontWeight.w600 : FontWeight.w400),
        showCheckmark: false,
      );
    }

    return Wrap(spacing: 8, runSpacing: 4, children: [
      chip('Today', _Preset.today),
      chip('Yesterday', _Preset.yesterday),
      chip('Last 7 days', _Preset.last7),
      chip('Custom', _Preset.custom),
    ]);
  }

  Widget _rangeCard() {
    return Card(
      margin: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _setPreset(_Preset.custom),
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

  Widget _summary(num pcsWithYou, int withYouCount, int handedCount) {
    Widget cell(String label, String value, {Color? color}) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: const TextStyle(fontSize: 11, color: Color(0xFF9DB6D8))),
            const SizedBox(height: 2),
            Text(value, style: TextStyle(fontWeight: FontWeight.w700, color: color ?? Colors.white)),
          ]),
        );
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: const Color(0xFF14305A), borderRadius: BorderRadius.circular(14)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Items still with you to hand back', style: TextStyle(fontSize: 12, color: Color(0xFF9DB6D8))),
        const SizedBox(height: 2),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(_qty(pcsWithYou), style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700, color: Colors.white)),
          const SizedBox(width: 6),
          const Padding(padding: EdgeInsets.only(bottom: 5), child: Text('pcs', style: TextStyle(fontSize: 14, color: Color(0xFF9DB6D8)))),
        ]),
        const SizedBox(height: 12),
        Container(height: 1, color: Colors.white24),
        const SizedBox(height: 10),
        Row(children: [
          cell('Orders with you', '$withYouCount', color: withYouCount > 0 ? const Color(0xFFFFC46B) : null),
          cell('Handed over', '$handedCount orders'),
        ]),
      ]),
    );
  }

  Widget _showChips(int withYou, int handed) {
    Widget chip(String label, _Show s) {
      final selected = _show == s;
      return ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => setState(() => _show = s),
        selectedColor: AppColors.navy,
        labelStyle: TextStyle(color: selected ? Colors.white : null, fontWeight: selected ? FontWeight.w600 : FontWeight.w400),
        showCheckmark: false,
      );
    }

    return Wrap(spacing: 8, children: [
      chip('All', _Show.all),
      chip('With you ($withYou)', _Show.withYou),
      chip('Handed over ($handed)', _Show.handedOver),
    ]);
  }

  Widget _pill(String text, Color bg, Color fg) => Container(
        margin: const EdgeInsets.only(right: 6, top: 4),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
        child: Text(text, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: fg)),
      );

  String _reason(Map<String, dynamic> o) {
    if (o['partial_delivery'] == true) return 'Partial delivery';
    switch (o['status']) {
      case 'failed':
        return 'Failed delivery';
      case 'returned_to_shipper':
      case 'returned':
        return 'Returned';
      case 'cancelled':
        return 'Cancelled after pickup';
      default:
        return '${o['status']}';
    }
  }

  Widget _orderCard(Map<String, dynamic> o) {
    final r = _receipt(o);
    final items = _expected(o);
    final comment = (o['driver_comment'] ?? '').toString().trim();
    final merchant = (o['merchant'] ?? '—').toString();
    final received = <String, num>{};
    if (r != null) {
      for (final i in ((r['items_returned'] as List?) ?? const [])) {
        final k = '${i['product_id'] ?? i['barcode'] ?? i['sku'] ?? i['name']}';
        received[k] = (received[k] ?? 0) + ((i['qty'] as num?) ?? 0);
      }
    }
    final confirmed = r != null && r['driver_confirmed_at'] != null;
    final busy = r != null && _confirmingId == r['handover_id'];

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${o['order_code'] ?? ''}${o['wms_order_no'] == null ? '' : '  ·  ${o['wms_order_no']}'}', style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 1),
                Text('${o['consignee_name'] ?? ''}', style: const TextStyle(fontSize: 13)),
                Text('$merchant · ${o['delivery_date'] ?? ''}', style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
              ]),
            ),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              _pill(_reason(o), const Color(0xFFFEF0D4), const Color(0xFF92400E)),
              r == null ? _pill('With you', const Color(0xFFFDE8D3), const Color(0xFF9A3412)) : _pill('Handed over', const Color(0xFFEAF2FC), AppColors.navy),
            ]),
          ]),
          if (comment.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text('Your note: $comment', style: const TextStyle(fontSize: 12, fontStyle: FontStyle.italic, color: AppColors.textSecondary)),
          ],
          const Divider(height: 18),
          ...items.map((i) {
            final k = '${i['product_id'] ?? i['barcode'] ?? i['sku'] ?? i['name']}';
            final exp = (i['qty'] as num?) ?? 0;
            final got = received[k];
            final differs = r != null && got != null && got != exp;
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: Text('${i['name'] ?? i['sku'] ?? ''}', style: const TextStyle(fontSize: 13.5))),
                const SizedBox(width: 8),
                Text(differs ? '${_qty(got)} of ${_qty(exp)}' : '× ${_qty(exp)}',
                    style: TextStyle(fontWeight: FontWeight.w700, color: differs ? const Color(0xFFB45309) : AppColors.textPrimary)),
              ]),
            );
          }),
          if (r != null) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: const Color(0xFFF3F7FC), borderRadius: BorderRadius.circular(8)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Receipt ${r['receipt_no']}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
                Text('Received by ${r['received_by_name'] ?? '—'} · ${_fmtWhen(r['received_at'])}', style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                const SizedBox(height: 2),
                Text(confirmed ? 'You confirmed this receipt' : 'Waiting for your confirmation',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: confirmed ? AppColors.statusDelivered : const Color(0xFF92400E))),
              ]),
            ),
            if (!confirmed)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: AppColors.navy),
                    onPressed: busy ? null : () => _confirm(r),
                    child: busy
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : const Text('Yes, I handed this over'),
                  ),
                ),
              ),
          ] else
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('Hand these items back at the station.', style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
            ),
        ]),
      ),
    );
  }
}
