import 'package:flutter/material.dart';
import '../main.dart';
import '../theme/app_theme.dart';
import '../utils/qatar_time.dart';

enum _Preset { today, yesterday, last7, custom }

enum _Show { all, collected, notCollected }

class DriverCodScreen extends StatefulWidget {
  final bool embedded;
  const DriverCodScreen({super.key, this.embedded = false});

  @override
  State<DriverCodScreen> createState() => _DriverCodScreenState();
}

class _DriverCodScreenState extends State<DriverCodScreen> {
  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  static const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  List<Map<String, dynamic>> _orders = [];
  List<Map<String, dynamic>> _toConfirm = [];
  String? _confirmingId;
  bool _loading = true;
  String? _error;

  _Preset _preset = _Preset.today;
  _Show _show = _Show.all;
  late DateTime _from;
  late DateTime _to;

  @override
  void initState() {
    super.initState();
    final t = _today();
    _from = t;
    _to = t;
    _load();
  }

  // ---- dates (always Qatar time, never the phone's own timezone) ----------
  DateTime _today() {
    final n = QatarTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  DateTime _addDays(DateTime d, int n) => DateTime(d.year, d.month, d.day + n);
  String _two(int v) => v.toString().padLeft(2, '0');
  String _ymd(DateTime d) => '${d.year}-${_two(d.month)}-${_two(d.day)}';
  String _fmtDate(DateTime d) => '${d.day} ${_months[d.month - 1]} ${d.year}';
  String _fmtDay(DateTime d) => '${_days[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}';

  String get _rangeLabel => _from == _to ? _fmtDate(_from) : '${_fmtDate(_from)} – ${_fmtDate(_to)}';

  String _money(double v) {
    final parts = v.toStringAsFixed(2).split('.');
    final neg = parts[0].startsWith('-');
    final digits = neg ? parts[0].substring(1) : parts[0];
    final buf = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) buf.write(',');
      buf.write(digits[i]);
    }
    return '${neg ? '-' : ''}$buf.${parts[1]}';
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
        switch (p) {
          case _Preset.today:
            _from = today;
            _to = today;
            break;
          case _Preset.yesterday:
            _from = _addDays(today, -1);
            _to = _from;
            break;
          case _Preset.last7:
            _from = _addDays(today, -6);
            _to = today;
            break;
          case _Preset.custom:
            break;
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
      final driverId = supabase.auth.currentUser!.id;
      final data = await supabase
          .from('orders')
          .select('''
            id, order_code, consignee_name, full_address, status,
            cod_amount, collected_amount, delivered_at, delivery_date, partial_delivery,
            merchant:profiles!orders_merchant_id_fkey(full_name),
            handed:cod_handover_orders(cod_received, active, handover:cod_handovers(receipt_no, received_by_name, received_at, status))
          ''')
          .eq('assigned_driver_id', driverId)
          .gte('delivery_date', _ymd(_from))
          .lte('delivery_date', _ymd(_to))
          .gt('cod_amount', 0)
          .order('delivery_date', ascending: false)
          .order('delivered_at', ascending: false)
          .limit(1000);
      List<Map<String, dynamic>> pending = [];
      try {
        final pr = await supabase
            .from('cod_handovers')
            .select('id, receipt_no, received_by_name, received_at, cash_received, status, lines:cod_handover_orders(items_returned, cod_received, active, order:orders(order_code))')
            .eq('driver_id', driverId)
            .eq('status', 'confirmed')
            .isFilter('driver_confirmed_at', null)
            .order('received_at', ascending: false)
            .limit(20);
        pending = List<Map<String, dynamic>>.from(pr);
      } catch (_) {
        // The receipts-to-confirm card is optional; the COD list still loads.
      }
      setState(() {
        _orders = List<Map<String, dynamic>>.from(data);
        _toConfirm = pending;
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _error = 'Could not load COD orders. Pull down to try again.';
        _loading = false;
      });
    }
  }

  double _cod(Map<String, dynamic> o) => ((o['cod_amount'] ?? 0) as num).toDouble();
  double _got(Map<String, dynamic> o) => ((o['collected_amount'] ?? o['cod_amount'] ?? 0) as num).toDouble();
  bool _isDelivered(Map<String, dynamic> o) => o['status'] == 'delivered';

  /// The active cash receipt for this order, or null when the cash is still with the driver.
  Map<String, dynamic>? _cashReceipt(Map<String, dynamic> o) {
    final h = o['handed'];
    if (h is! List) return null;
    for (final l in h) {
      if (l is Map && l['active'] == true && l['cod_received'] != null) return Map<String, dynamic>.from(l);
    }
    return null;
  }

  Future<void> _confirmReceipt(Map<String, dynamic> r) async {
    setState(() => _confirmingId = r['id'] as String);
    try {
      await supabase.rpc('fn_handover_driver_confirm', params: {'p_id': r['id']});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Receipt ${r['receipt_no']} confirmed')));
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not confirm. Try again.')));
      }
    } finally {
      if (mounted) setState(() => _confirmingId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final delivered = _orders.where(_isDelivered).toList();
    final notCollected = _orders.where((o) => !_isDelivered(o)).toList();

    double expected = 0, collected = 0, handedOver = 0;
    for (final o in delivered) {
      expected += _cod(o);
      collected += _got(o);
      final rc = _cashReceipt(o);
      if (rc != null) handedOver += ((rc['cod_received'] ?? 0) as num).toDouble();
    }
    final withYou = collected - handedOver;
    final diff = collected - expected;

    final shown = _orders
        .where((o) => _show == _Show.all || (_show == _Show.collected ? _isDelivered(o) : !_isDelivered(o)))
        .toList();

    // Group by delivery day, newest first (the query is already ordered).
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final o in shown) {
      groups.putIfAbsent((o['delivery_date'] ?? '') as String, () => []).add(o);
    }

    final content = RefreshIndicator(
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
              Padding(
                padding: const EdgeInsets.only(top: 60),
                child: Center(child: Text(_error!, style: const TextStyle(color: AppColors.statusFailed))),
              )
            else if (_orders.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 60),
                child: Center(child: Text('No COD orders in this period', style: TextStyle(color: AppColors.textSecondary))),
              )
            else ...[
              if (_toConfirm.isNotEmpty) ..._toConfirm.map(_confirmCard),
              _summaryCard(collected, expected, diff, delivered.length, notCollected.length, handedOver, withYou),
              const SizedBox(height: 12),
              _showChips(),
              const SizedBox(height: 8),
              if (shown.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 30),
                  child: Center(child: Text('Nothing to show here', style: TextStyle(color: AppColors.textSecondary))),
                ),
              ...groups.entries.map((e) => _dayCard(e.key, e.value)),
            ],
          ],
        ),
      );
    if (widget.embedded) return content;
    return Scaffold(
      appBar: AppBar(
        title: const Text('My COD'),
        backgroundColor: AppColors.navy,
        foregroundColor: Colors.white,
      ),
      body: content,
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

    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        chip('Today', _Preset.today),
        chip('Yesterday', _Preset.yesterday),
        chip('Last 7 days', _Preset.last7),
        chip('Custom', _Preset.custom),
      ],
    );
  }

  Widget _rangeCard() {
    return Card(
      margin: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _setPreset(_Preset.custom),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            children: [
              const Icon(Icons.date_range, size: 20, color: AppColors.navy),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Period', style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                    Text(_rangeLabel, style: const TextStyle(fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
              const Text('Change', style: TextStyle(color: AppColors.navy, fontWeight: FontWeight.w600, fontSize: 13)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _summaryCard(double collected, double expected, double diff, int deliveredCount, int notCollectedCount, double handedOver, double withYou) {
    Widget cell(String label, String value, {Color? color}) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: const TextStyle(fontSize: 11, color: Color(0xFF9DB6D8))),
              const SizedBox(height: 2),
              Text(value, style: TextStyle(fontWeight: FontWeight.w700, color: color ?? Colors.white)),
            ],
          ),
        );

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: const Color(0xFF14305A), borderRadius: BorderRadius.circular(14)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Cash collected in this period', style: TextStyle(fontSize: 12, color: Color(0xFF9DB6D8))),
          const SizedBox(height: 2),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(_money(collected), style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700, color: Colors.white)),
              const SizedBox(width: 6),
              const Padding(
                padding: EdgeInsets.only(bottom: 5),
                child: Text('QAR', style: TextStyle(fontSize: 14, color: Color(0xFF9DB6D8))),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(height: 1, color: Colors.white24),
          const SizedBox(height: 10),
          Row(
            children: [
              cell('Expected', _money(expected)),
              cell('Delivered', '$deliveredCount orders'),
              cell('Not collected', '$notCollectedCount orders', color: notCollectedCount > 0 ? const Color(0xFFFFC46B) : null),
            ],
          ),
          const SizedBox(height: 10),
          Container(height: 1, color: Colors.white24),
          const SizedBox(height: 10),
          Row(
            children: [
              cell('Handed over to station', _money(handedOver)),
              cell('Still with you', _money(withYou), color: withYou > 0.001 ? const Color(0xFFFFC46B) : null),
            ],
          ),
          if (diff.abs() > 0.001) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(color: Colors.white12, borderRadius: BorderRadius.circular(8)),
              child: Text(
                diff > 0 ? 'Collected is ${_money(diff)} more than expected' : 'Collected is ${_money(-diff)} less than expected',
                style: const TextStyle(fontSize: 12, color: Color(0xFFFFC46B)),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _confirmCard(Map<String, dynamic> r) {
    final cash = r['cash_received'];
    final lines = (r['lines'] as List?) ?? const [];
    final goods = lines.where((l) => l is Map && l['active'] == true && l['items_returned'] != null).length;
    final d = r['received_at'] is String ? QatarTime.fromIso(r['received_at'] as String) : null;
    final when = d == null ? '' : '${d.day} ${_months[d.month - 1]} · ${_two(d.hour)}:${_two(d.minute)}';
    final parts = <String>[];
    if (cash != null) parts.add('Cash ${_money((cash as num).toDouble())}');
    if (goods > 0) parts.add('$goods returned ${goods == 1 ? 'order' : 'orders'}');
    final busy = _confirmingId == r['id'];
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF8EA),
        border: Border.all(color: const Color(0xFFF3D9A4)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Confirm receipt ${r['receipt_no']}', style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text('Received by ${r['received_by_name'] ?? '—'} · $when', style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
          const SizedBox(height: 2),
          Text(parts.join('  ·  '), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          ...lines.where((l) => l is Map && l['active'] == true).expand((l) {
            final m = Map<String, dynamic>.from(l as Map);
            final code = m['order'] is Map ? (m['order']['order_code'] ?? '') : '';
            final out = <Widget>[];
            if (m['cod_received'] != null) {
              out.add(Text('$code · cash ${_money((m['cod_received'] as num).toDouble())}', style: const TextStyle(fontSize: 12)));
            }
            for (final i in ((m['items_returned'] as List?) ?? const [])) {
              final q = (i['qty'] as num?) ?? 0;
              out.add(Text('$code · ${q == q.roundToDouble() ? q.toInt() : q} × ${i['name'] ?? i['sku'] ?? ''}', style: const TextStyle(fontSize: 12)));
            }
            return out;
          }),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.navy),
              onPressed: busy ? null : () => _confirmReceipt(r),
              child: busy
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Text('Yes, I handed this over'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _showChips() {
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

    return Wrap(
      spacing: 8,
      children: [
        chip('All', _Show.all),
        chip('Collected', _Show.collected),
        chip('Not collected', _Show.notCollected),
      ],
    );
  }

  Widget _dayCard(String dateStr, List<Map<String, dynamic>> list) {
    final day = DateTime.tryParse(dateStr);
    double total = 0;
    for (final o in list) {
      if (_isDelivered(o)) total += _got(o);
    }
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(day == null ? 'No date' : _fmtDay(day), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                Text('Day total ${_money(total)}', style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
              ],
            ),
            const SizedBox(height: 4),
            ...list.map(_orderRow),
          ],
        ),
      ),
    );
  }

  Widget _orderRow(Map<String, dynamic> o) {
    final delivered = _isDelivered(o);
    final cod = _cod(o);
    final got = _got(o);
    final mismatch = delivered && (got - cod).abs() > 0.001;
    final partial = o['partial_delivery'] == true;
    final merchant = (o['merchant'] is Map ? (o['merchant'] as Map)['full_name'] : null) ?? '—';

    String? time;
    if (delivered && o['delivered_at'] != null) {
      final d = QatarTime.fromIso(o['delivered_at'] as String);
      time = '${_two(d.hour)}:${_two(d.minute)}';
    }

    Widget pill(String text, Color bg, Color fg) => Container(
          margin: const EdgeInsets.only(top: 4, right: 6),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
          child: Text(text, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: fg)),
        );

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: const BoxDecoration(border: Border(top: BorderSide(color: AppColors.border))),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${o['consignee_name'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                const SizedBox(height: 1),
                Text('$merchant · ${o['order_code'] ?? ''}', style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                Wrap(
                  children: [
                    if (delivered) pill(time != null ? 'Collected $time' : 'Collected', const Color(0xFFE8F6EE), const Color(0xFF166534))
                    else pill('Not collected', const Color(0xFFFDE8D3), const Color(0xFF9A3412)),
                    if (partial) pill('Partial delivery', const Color(0xFFFEF0D4), const Color(0xFF92400E)),
                    if (delivered)
                      (_cashReceipt(o) != null
                          ? pill('Handed over', const Color(0xFFEAF2FC), AppColors.navy)
                          : pill('With you', const Color(0xFFFEF0D4), const Color(0xFF92400E))),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                _money(delivered ? got : cod),
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                  color: !delivered ? AppColors.textSecondary : (mismatch ? AppColors.statusFailed : AppColors.statusDelivered),
                ),
              ),
              if (mismatch)
                Text('expected ${_money(cod)}', style: const TextStyle(fontSize: 11, color: AppColors.statusFailed)),
            ],
          ),
        ],
      ),
    );
  }
}
