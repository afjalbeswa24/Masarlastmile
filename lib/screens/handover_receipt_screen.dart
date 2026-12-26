import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import '../main.dart';
import '../theme/app_theme.dart';
import '../utils/handover_utils.dart';

/// A handover receipt (from Last Mile or WMS). Shareable as text.
class HandoverReceiptScreen extends StatefulWidget {
  final String handoverId;
  final bool justCreated;
  const HandoverReceiptScreen({super.key, required this.handoverId, this.justCreated = false});

  @override
  State<HandoverReceiptScreen> createState() => _HandoverReceiptScreenState();
}

class _HandoverReceiptScreenState extends State<HandoverReceiptScreen> {
  Map<String, dynamic>? _h;
  List<Map<String, dynamic>> _lines = [];
  bool _loading = true;
  String? _error;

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
      final h = await supabase.from('cod_handovers').select('*').eq('id', widget.handoverId).single();
      final l = await supabase
          .from('cod_handover_orders')
          .select('cod_expected, cod_collected, cod_received, items_returned, order:orders(order_code, consignee_name, wms_order_no)')
          .eq('handover_id', widget.handoverId)
          .eq('active', true);
      setState(() {
        _h = Map<String, dynamic>.from(h);
        _lines = List<Map<String, dynamic>>.from(l);
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _error = 'Could not load the receipt.';
        _loading = false;
      });
    }
  }

  String _orderCode(Map<String, dynamic> l) => (l['order'] is Map ? (l['order']['order_code'] ?? '') : '').toString();

  String _shareText() {
    final h = _h!;
    final b = StringBuffer()
      ..writeln('Back to station receipt ${h['receipt_no']}')
      ..writeln('Driver: ${h['driver_name'] ?? '—'}')
      ..writeln('Received by: ${h['received_by_name'] ?? '—'}')
      ..writeln('Date: ${HandoverFmt.dateTime(h['received_at'])}');
    if (h['cash_received'] != null) {
      b.writeln('Cash expected: ${HandoverFmt.money(HandoverFmt.toNum(h['cash_expected']))}');
      b.writeln('Cash received: ${HandoverFmt.money(HandoverFmt.toNum(h['cash_received']))}');
    }
    for (final l in _lines) {
      if (l['cod_received'] != null) b.writeln('  ${_orderCode(l)}  cash ${HandoverFmt.money(HandoverFmt.toNum(l['cod_received']))}');
      final items = (l['items_returned'] as List?) ?? const [];
      for (final i in items) {
        b.writeln('  ${_orderCode(l)}  returned ${HandoverFmt.qty(HandoverFmt.toNum(i['qty']))} × ${i['name'] ?? i['sku'] ?? ''}');
      }
    }
    if ((h['note'] ?? '').toString().isNotEmpty) b.writeln('Note: ${h['note']}');
    return b.toString();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.navy,
        foregroundColor: Colors.white,
        title: Text(_h?['receipt_no'] ?? 'Receipt', style: const TextStyle(fontSize: 17)),
        actions: [
          if (_h != null)
            IconButton(
              tooltip: 'Share receipt',
              icon: const Icon(Icons.share),
              onPressed: () => Share.share(_shareText()),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(_error!),
                    TextButton(onPressed: _load, child: const Text('Retry')),
                  ]),
                )
              : _body(),
    );
  }

  Widget _row(String k, String v, {bool bold = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 130, child: Text(k, style: const TextStyle(color: AppColors.textSecondary, fontSize: 13))),
          Expanded(child: Text(v, style: TextStyle(fontWeight: bold ? FontWeight.w700 : FontWeight.w500, fontSize: 14))),
        ]),
      );

  Widget _body() {
    final h = _h!;
    final fromWms = h['source'] == 'wms';
    final push = (h['wms_push_status'] ?? 'n/a').toString();
    final cashExp = HandoverFmt.toNum(h['cash_expected']);
    final cashRec = h['cash_received'] == null ? null : HandoverFmt.toNum(h['cash_received']);
    final diff = cashRec == null ? 0 : cashRec - cashExp;

    String pushText = '';
    if (!fromWms) {
      switch (push) {
        case 'confirmed':
          pushText = 'Updated in WMS';
          break;
        case 'sent':
          pushText = 'Sent to WMS, waiting for confirmation';
          break;
        case 'rejected':
          pushText = 'WMS refused this receipt';
          break;
        case 'failed':
          pushText = 'WMS could not be reached (will retry)';
          break;
        default:
          pushText = 'No WMS items on this receipt';
      }
    }

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 700),
        child: ListView(padding: const EdgeInsets.all(14), children: [
          if (widget.justCreated)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: const Color(0xFFE8F6EE), borderRadius: BorderRadius.circular(10)),
              child: const Row(children: [
                Icon(Icons.check_circle, color: AppColors.statusDelivered),
                SizedBox(width: 8),
                Expanded(child: Text('Receipt saved. The driver can confirm it in the driver app.', style: TextStyle(fontSize: 13))),
              ]),
            ),
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _row('Receipt', '${h['receipt_no']}', bold: true),
                _row('Driver', '${h['driver_name'] ?? '—'}'),
                _row('Received by', '${h['received_by_name'] ?? '—'}'),
                _row('Date & time', HandoverFmt.dateTime(h['received_at'])),
                _row('Recorded in', fromWms ? 'WMS' : 'Last Mile'),
                if (!fromWms) _row('WMS', pushText),
                if (!fromWms) _row('Driver confirmed', h['driver_confirmed_at'] == null ? 'Not yet' : HandoverFmt.dateTime(h['driver_confirmed_at'])),
                if (h['status'] == 'voided') _row('Status', 'Voided', bold: true),
              ]),
            ),
          ),
          if (cashRec != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(color: AppColors.navy, borderRadius: BorderRadius.circular(12)),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                _tot('Expected', HandoverFmt.money(cashExp)),
                _tot('Received', HandoverFmt.money(cashRec)),
                _tot('Difference', diff == 0 ? '0.00' : (diff > 0 ? '+${HandoverFmt.money(diff)}' : HandoverFmt.money(diff)),
                    color: diff == 0 ? Colors.white : const Color(0xFFFFD28A)),
              ]),
            ),
          ],
          const SizedBox(height: 12),
          ..._lines.map(_lineCard),
          if ((h['note'] ?? '').toString().isNotEmpty) ...[
            const SizedBox(height: 4),
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('Note', style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                  const SizedBox(height: 4),
                  Text('${h['note']}'),
                ]),
              ),
            ),
          ],
          const SizedBox(height: 16),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.navy, padding: const EdgeInsets.symmetric(vertical: 14)),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Done'),
          ),
        ]),
      ),
    );
  }

  Widget _tot(String label, String value, {Color color = Colors.white}) => Column(children: [
        Text(label, style: const TextStyle(fontSize: 11, color: Colors.white70)),
        const SizedBox(height: 2),
        Text(value, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: color)),
      ]);

  Widget _lineCard(Map<String, dynamic> l) {
    final items = (l['items_returned'] as List?) ?? const [];
    final hasCash = l['cod_received'] != null;
    final hasGoods = l['items_returned'] != null;
    final o = l['order'] is Map ? Map<String, dynamic>.from(l['order'] as Map) : <String, dynamic>{};
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Text('${o['order_code'] ?? ''}${o['wms_order_no'] == null ? '' : '  ·  ${o['wms_order_no']}'}',
                  style: const TextStyle(fontWeight: FontWeight.w700)),
            ),
            if (hasCash) Text(HandoverFmt.money(HandoverFmt.toNum(l['cod_received'])), style: const TextStyle(fontWeight: FontWeight.w700)),
          ]),
          if ((o['consignee_name'] ?? '').toString().isNotEmpty)
            Text('${o['consignee_name']}', style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
          if (hasGoods && items.isEmpty)
            const Padding(padding: EdgeInsets.only(top: 4), child: Text('Checked: nothing returned', style: TextStyle(fontSize: 12))),
          ...items.map((i) => Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text('Returned ${HandoverFmt.qty(HandoverFmt.toNum(i['qty']))} × ${i['name'] ?? i['sku'] ?? ''}', style: const TextStyle(fontSize: 13)),
              )),
        ]),
      ),
    );
  }
}
