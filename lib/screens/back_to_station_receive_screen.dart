import 'package:flutter/material.dart';
import '../main.dart';
import '../theme/app_theme.dart';
import '../utils/handover_utils.dart';
import 'handover_receipt_screen.dart';

/// Receive cash and returned goods from one driver for a period.
/// The receiver's name is recorded automatically from the logged-in user.
class BackToStationReceiveScreen extends StatefulWidget {
  final String driverId;
  final String driverName;
  final DateTime from;
  final DateTime to;
  const BackToStationReceiveScreen({
    super.key,
    required this.driverId,
    required this.driverName,
    required this.from,
    required this.to,
  });

  @override
  State<BackToStationReceiveScreen> createState() => _BackToStationReceiveScreenState();
}

class _CashLine {
  final Map<String, dynamic> src;
  bool selected = true;
  final TextEditingController amount;
  _CashLine(this.src)
      : amount = TextEditingController(text: HandoverFmt.qty(HandoverFmt.toNum(src['cod_collected'])));
  num get expected => HandoverFmt.toNum(src['cod_collected']);
  num get received => num.tryParse(amount.text.trim()) ?? 0;
}

class _ItemLine {
  final Map<String, dynamic> src;
  final TextEditingController qty;
  _ItemLine(this.src) : qty = TextEditingController(text: HandoverFmt.qty(HandoverFmt.toNum(src['qty'])));
  num get expected => HandoverFmt.toNum(src['qty']);
  num get received => num.tryParse(qty.text.trim()) ?? 0;
}

class _GoodsLine {
  final Map<String, dynamic> src;
  bool selected = true;
  final List<_ItemLine> items;
  _GoodsLine(this.src)
      : items = ((src['expected_items'] as List?) ?? const [])
            .map((e) => _ItemLine(Map<String, dynamic>.from(e as Map)))
            .toList();
}

class _BackToStationReceiveScreenState extends State<BackToStationReceiveScreen> {
  bool _loading = true;
  bool _saving = false;
  String? _error;
  List<_CashLine> _cash = [];
  List<_GoodsLine> _goods = [];
  final _note = TextEditingController();
  String _me = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _note.dispose();
    for (final c in _cash) {
      c.amount.dispose();
    }
    for (final g in _goods) {
      for (final i in g.items) {
        i.qty.dispose();
      }
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final uid = supabase.auth.currentUser?.id;
      if (uid != null) {
        final p = await supabase.from('profiles').select('full_name').eq('id', uid).maybeSingle();
        _me = (p?['full_name'] ?? '') as String;
      }
      final r = await supabase.rpc('fn_handover_candidates', params: {
        'p_driver_id': widget.driverId,
        'p_from': HandoverFmt.ymd(widget.from),
        'p_to': HandoverFmt.ymd(widget.to),
      });
      final m = Map<String, dynamic>.from(r as Map);
      setState(() {
        _cash = ((m['cash'] as List?) ?? const []).map((e) => _CashLine(Map<String, dynamic>.from(e as Map))).toList();
        _goods = ((m['goods'] as List?) ?? const []).map((e) => _GoodsLine(Map<String, dynamic>.from(e as Map))).toList();
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _error = 'Could not load this driver. Tap Retry.';
        _loading = false;
      });
    }
  }

  // ---- totals ----
  num get _expectedCash => _cash.where((c) => c.selected).fold<num>(0, (s, c) => s + c.expected);
  num get _receivedCash => _cash.where((c) => c.selected).fold<num>(0, (s, c) => s + c.received);
  num get _cashDiff => _receivedCash - _expectedCash;

  bool get _anyGoodsDiff => _goods
      .where((g) => g.selected)
      .any((g) => g.items.any((i) => i.received != i.expected));
  bool get _anyCashDiff => _cash.where((c) => c.selected).any((c) => c.received != c.expected);
  bool get _hasDifference => _anyCashDiff || _anyGoodsDiff;
  int get _selectedCount => _cash.where((c) => c.selected).length + _goods.where((g) => g.selected).length;

  String _errText(String? code) {
    switch (code) {
      case 'already_received':
        return 'already received';
      case 'note_required':
        return 'a note is needed';
      case 'not_delivered':
        return 'order is not delivered';
      case 'nothing_to_return':
        return 'nothing to return';
      case 'no_cod':
        return 'has no COD amount';
      case 'amount_mismatch':
        return 'amount is not valid';
      case 'order_not_found':
        return 'order not found';
      default:
        return code ?? 'could not be saved';
    }
  }

  Future<void> _confirm() async {
    if (_selectedCount == 0) return;
    if (_hasDifference && _note.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('There is a difference. Please add a note explaining it.')),
      );
      return;
    }
    final lines = <String, Map<String, dynamic>>{};
    for (final c in _cash.where((c) => c.selected)) {
      final id = c.src['order_id'] as String;
      lines.putIfAbsent(id, () => {'order_id': id})['cod_received'] = c.received;
    }
    for (final g in _goods.where((g) => g.selected)) {
      final id = g.src['order_id'] as String;
      lines.putIfAbsent(id, () => {'order_id': id})['items_returned'] = g.items
          .map((i) => {
                'product_id': i.src['product_id'],
                'sku': i.src['sku'],
                'barcode': i.src['barcode'],
                'name': i.src['name'],
                'qty': i.received,
              })
          .toList();
    }

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm receipt'),
        content: Text(
          'Receive from ${widget.driverName}'
          '${_cash.any((c) => c.selected) ? '\nCash: ${HandoverFmt.money(_receivedCash)}' : ''}'
          '${_goods.any((g) => g.selected) ? '\nReturned goods: ${_goods.where((g) => g.selected).length} orders' : ''}'
          '\n\nReceived by ${_me.isEmpty ? 'you' : _me}. This cannot be undone.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Confirm')),
        ],
      ),
    );
    if (ok != true) return;

    setState(() => _saving = true);
    try {
      final r = await supabase.rpc('fn_lm_receive_handover', params: {
        'p_driver_id': widget.driverId,
        'p_orders': lines.values.toList(),
        'p_note': _note.text.trim().isEmpty ? null : _note.text.trim(),
      });
      final m = Map<String, dynamic>.from(r as Map);
      if (m['ok'] == true) {
        if (!mounted) return;
        await Navigator.pushReplacement<bool, bool>(
          context,
          MaterialPageRoute(builder: (_) => HandoverReceiptScreen(handoverId: m['handover_id'] as String, justCreated: true)),
          result: true,
        );
        return;
      }
      await _showFailure(m);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not save. Check the connection and try again.')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _showFailure(Map<String, dynamic> m) async {
    final orders = ((m['orders'] as List?) ?? const []).where((o) => o is Map && o['error'] != null).toList();
    final msgs = <String>[];
    if (m['error'] != null) msgs.add(_errText(m['error'] as String?));
    for (final o in orders) {
      final om = Map<String, dynamic>.from(o as Map);
      var t = '${om['order_code'] ?? 'Order'} · ${om['part'] ?? ''}: ${_errText(om['error'] as String?)}';
      if (om['error'] == 'already_received') {
        t += '\n   by ${om['received_by'] ?? '—'} · ${HandoverFmt.shortDateTime(om['received_at'])} · ${om['receipt_no'] ?? ''}';
      }
      msgs.add(t);
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Nothing was saved'),
        content: SingleChildScrollView(child: Text(msgs.isEmpty ? 'Please try again.' : msgs.join('\n\n'))),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
    _load(); // refresh: someone (e.g. the WMS) may have received it meanwhile
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.navy,
        foregroundColor: Colors.white,
        title: Text('Receive from ${widget.driverName}', style: const TextStyle(fontSize: 17)),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(_error!, style: const TextStyle(color: AppColors.statusFailed)),
                    TextButton(onPressed: _load, child: const Text('Retry')),
                  ]),
                )
              : (_cash.isEmpty && _goods.isEmpty)
                  ? const Center(child: Text('Nothing left to receive from this driver.', style: TextStyle(color: AppColors.textSecondary)))
                  : Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 900),
                        child: Column(children: [
                          Expanded(
                            child: ListView(padding: const EdgeInsets.all(14), children: [
                              _receiverCard(),
                              if (_cash.isNotEmpty) ...[
                                const SizedBox(height: 14),
                                _sectionTitle('Cash (COD)'),
                                ..._cash.map(_cashTile),
                                _cashTotals(),
                              ],
                              if (_goods.isNotEmpty) ...[
                                const SizedBox(height: 14),
                                _sectionTitle('Returned goods'),
                                ..._goods.map(_goodsTile),
                              ],
                              const SizedBox(height: 14),
                              TextField(
                                controller: _note,
                                maxLines: 2,
                                onChanged: (_) => setState(() {}),
                                decoration: InputDecoration(
                                  labelText: _hasDifference ? 'Note (required — there is a difference)' : 'Note (optional)',
                                  border: const OutlineInputBorder(),
                                  filled: true,
                                  fillColor: Colors.white,
                                ),
                              ),
                              const SizedBox(height: 20),
                            ]),
                          ),
                          _bottomBar(),
                        ]),
                      ),
                    ),
    );
  }

  Widget _sectionTitle(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(t, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
      );

  Widget _receiverCard() {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(children: [
          const Icon(Icons.badge_outlined, color: AppColors.navy),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Received by', style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
              Text(_me.isEmpty ? 'You (logged-in user)' : _me, style: const TextStyle(fontWeight: FontWeight.w700)),
            ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            const Text('Period', style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
            Text(widget.from == widget.to ? HandoverFmt.date(widget.from) : '${HandoverFmt.date(widget.from)} – ${HandoverFmt.date(widget.to)}',
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          ]),
        ]),
      ),
    );
  }

  Widget _cashTile(_CashLine c) {
    final diff = c.received - c.expected;
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 12, 8),
        child: Row(children: [
          Checkbox(value: c.selected, onChanged: (v) => setState(() => c.selected = v ?? false)),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${c.src['order_code'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w700)),
              Text(
                '${c.src['consignee_name'] ?? ''}${(c.src['merchant'] ?? '').toString().isEmpty ? '' : '  ·  ${c.src['merchant']}'}',
                style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Text('Collected ${HandoverFmt.money(c.expected)}${c.src['partial_delivery'] == true ? '  ·  Partial delivery' : ''}',
                  style: const TextStyle(fontSize: 12)),
            ]),
          ),
          SizedBox(
            width: 110,
            child: TextField(
              controller: c.amount,
              enabled: c.selected,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              textAlign: TextAlign.right,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                isDense: true,
                labelText: 'Received',
                border: const OutlineInputBorder(),
                helperText: (c.selected && diff != 0) ? (diff > 0 ? '+${HandoverFmt.money(diff)}' : HandoverFmt.money(diff)) : null,
                helperStyle: const TextStyle(color: Color(0xFFB45309), fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _cashTotals() {
    final diff = _cashDiff;
    return Container(
      margin: const EdgeInsets.only(top: 2),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: AppColors.navy, borderRadius: BorderRadius.circular(12)),
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        _total('Expected', HandoverFmt.money(_expectedCash)),
        _total('You receive', HandoverFmt.money(_receivedCash)),
        _total('Difference', diff == 0 ? '0.00' : (diff > 0 ? '+${HandoverFmt.money(diff)}' : HandoverFmt.money(diff)),
            color: diff == 0 ? Colors.white : const Color(0xFFFFD28A)),
      ]),
    );
  }

  Widget _total(String label, String value, {Color color = Colors.white}) => Column(children: [
        Text(label, style: const TextStyle(fontSize: 11, color: Colors.white70)),
        const SizedBox(height: 2),
        Text(value, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: color)),
      ]);

  Widget _goodsTile(_GoodsLine g) {
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 12, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Checkbox(value: g.selected, onChanged: (v) => setState(() => g.selected = v ?? false)),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${g.src['order_code'] ?? ''}${g.src['wms_order_no'] == null ? '' : '  ·  ${g.src['wms_order_no']}'}',
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                Text(
                  '${g.src['consignee_name'] ?? ''}  ·  ${g.src['partial_delivery'] == true ? 'Partial delivery — undelivered items' : _statusLabel(g.src['status'])}',
                  style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                ),
              ]),
            ),
          ]),
          if (g.selected)
            ...g.items.map((i) {
              final short = i.received != i.expected;
              return Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 0, 0),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${i.src['name'] ?? i.src['sku'] ?? ''}', style: const TextStyle(fontSize: 13), maxLines: 2, overflow: TextOverflow.ellipsis),
                      Text('Expected ${HandoverFmt.qty(i.expected)}', style: const TextStyle(fontSize: 11, color: AppColors.textSecondary)),
                    ]),
                  ),
                  SizedBox(
                    width: 82,
                    child: TextField(
                      controller: i.qty,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      textAlign: TextAlign.center,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: 'Returned',
                        border: const OutlineInputBorder(),
                        enabledBorder: short ? const OutlineInputBorder(borderSide: BorderSide(color: Color(0xFFD97706))) : null,
                      ),
                    ),
                  ),
                ]),
              );
            }),
        ]),
      ),
    );
  }

  String _statusLabel(dynamic s) {
    switch (s) {
      case 'failed':
        return 'Failed delivery';
      case 'returned_to_shipper':
        return 'Returned to shipper';
      default:
        return '$s';
    }
  }

  Widget _bottomBar() {
    final parts = <String>[];
    final nc = _cash.where((c) => c.selected).length;
    final ng = _goods.where((g) => g.selected).length;
    if (nc > 0) parts.add('Cash ${HandoverFmt.money(_receivedCash)} ($nc)');
    if (ng > 0) parts.add('Goods ($ng)');
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
      decoration: const BoxDecoration(color: Colors.white, border: Border(top: BorderSide(color: AppColors.border))),
      child: SafeArea(
        top: false,
        child: Row(children: [
          Expanded(
            child: Text(parts.isEmpty ? 'Nothing selected' : parts.join('   ·   '),
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: AppColors.navy, padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14)),
            onPressed: (_saving || _selectedCount == 0) ? null : _confirm,
            icon: _saving
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.check),
            label: const Text('Confirm receipt'),
          ),
        ]),
      ),
    );
  }
}
