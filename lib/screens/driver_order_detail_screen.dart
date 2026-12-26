import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show consolidateHttpClientResponseBytes;
import 'package:url_launcher/url_launcher.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../theme/app_theme.dart';
import '../widgets/status_pill.dart';
import 'driver_proof_screen.dart';
import '../utils/qatar_time.dart';

class DriverOrderDetailScreen extends StatelessWidget {
  final Map<String, dynamic> order;
  const DriverOrderDetailScreen({super.key, required this.order});

  Widget _row(String label, String? value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 100, child: Text(label, style: const TextStyle(color: AppColors.textSecondary, fontSize: 13))),
          Expanded(child: Text(value?.isNotEmpty == true ? value! : '—', style: const TextStyle(fontSize: 14))),
        ],
      ),
    );
  }

  // Phone numbers are normally stored with the country code already, digits
  // only (e.g. "97433091153") — but nothing elsewhere in the app enforces
  // that format on entry, so this cleans up before building tel:/wa.me links:
  // strips anything non-numeric, then if what's left is exactly 8 digits
  // (a bare Qatar local number with no country code), prepends 974.
  String _normalizedPhone(String phone) {
    final digits = phone.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length == 8) return '974$digits';
    return digits;
  }

  Future<void> _call(BuildContext context, String phone) async {
    final uri = Uri.parse('tel:+${_normalizedPhone(phone)}');
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open the phone app')),
        );
      }
    }
  }

  Future<void> _whatsapp(BuildContext context, String phone) async {
    final uri = Uri.parse('https://wa.me/${_normalizedPhone(phone)}');
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open WhatsApp')),
        );
      }
    }
  }

  Widget _contactButton({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: OutlinedButton.icon(
        icon: Icon(icon, size: 18, color: color),
        label: Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w600)),
        style: OutlinedButton.styleFrom(
          side: BorderSide(color: color.withValues(alpha: 0.4)),
          padding: const EdgeInsets.symmetric(vertical: 12),
        ),
        onPressed: onTap,
      ),
    );
  }

  // ---- WMS items -------------------------------------------------------
  // For a partial delivery the driver's per-item result (items_delivered) is
  // the source; otherwise the plain list the WMS sent (wms_items).
  List<Map<String, dynamic>> get _items {
    final partial = order['partial_delivery'] == true;
    final delivered = order['items_delivered'];
    final source = (partial && delivered is List && delivered.isNotEmpty) ? delivered : order['wms_items'];
    if (source is! List) return [];
    return source.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
  }

  static num _num(dynamic v) => v is num ? v : (num.tryParse('${v ?? ''}') ?? 0);
  static String _qty(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  // The WMS used to put "WMS OUT… · customer" and "Items: …" lines into the
  // notes. Now that items have their own card, hide those two lines (the data
  // itself is untouched) and show only what a person actually wrote.
  static String? _cleanNotes(dynamic raw) {
    if (raw is! String) return null;
    final kept = raw.split('\n').where((l) {
      final t = l.trim();
      return t.isNotEmpty && !t.startsWith('Items:') && !t.startsWith('WMS ');
    }).join('\n');
    return kept.isEmpty ? null : kept;
  }

  Widget _itemRow(Map<String, dynamic> it, bool partial) {
    final ordered = _num(it['pcs']);
    final got = partial ? _num(it['delivered']) : ordered;
    final num short = partial ? ordered - got : 0;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: const BoxDecoration(border: Border(top: BorderSide(color: AppColors.border))),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: Text('${it['name'] ?? it['sku'] ?? ''}', style: const TextStyle(fontSize: 13, height: 1.35))),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                partial ? '${_qty(got)} of ${_qty(ordered)}' : '× ${_qty(ordered)}',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: short > 0 ? const Color(0xFFD97706) : null),
              ),
              if (short > 0)
                Container(
                  margin: const EdgeInsets.only(top: 3),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(color: const Color(0xFFFEF0D4), borderRadius: BorderRadius.circular(10)),
                  child: Text('Short ${_qty(short)}', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Color(0xFF92400E))),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _itemsCard() {
    final items = _items;
    final partial = order['partial_delivery'] == true;
    num totalPcs = 0;
    for (final it in items) {
      totalPcs += _num(it['pcs']);
    }
    final wmsNo = order['wms_order_no'] as String?;
    final note = (order['driver_comment'] as String?)?.trim();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text.rich(TextSpan(children: [
                    const TextSpan(text: 'Items ', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                    TextSpan(text: '(${items.length} items · ${_qty(totalPcs)} pcs)', style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                  ])),
                ),
                if (wmsNo != null && wmsNo.isNotEmpty) Text(wmsNo, style: const TextStyle(fontSize: 11, color: AppColors.textSecondary)),
              ],
            ),
            const SizedBox(height: 6),
            for (final it in items) _itemRow(it, partial),
            if (partial && note != null && note.isNotEmpty)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(top: 4),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF8EA),
                  border: Border.all(color: const Color(0xFFF3D9A4)),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text('Driver note: $note', style: const TextStyle(fontSize: 12, color: Color(0xFF92400E))),
              ),
          ],
        ),
      ),
    );
  }

  Widget _podPhoto(BuildContext context, String url) {
    return GestureDetector(
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => _FullscreenPhotoViewer(imageUrl: url))),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Image.network(
          url,
          fit: BoxFit.cover,
          height: 180,
          width: double.infinity,
          loadingBuilder: (context, child, progress) {
            if (progress == null) return child;
            return const SizedBox(
              height: 180,
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            );
          },
          errorBuilder: (context, error, stack) => Container(
            height: 180,
            color: AppColors.background,
            alignment: Alignment.center,
            child: const Text('Photo unavailable', style: TextStyle(color: AppColors.textSecondary)),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = order['status'] ?? 'pending';
    final canAct = status == 'out_for_delivery';
    final phone = (order['phone'] as String?)?.trim();
    final hasPhone = phone != null && phone.isNotEmpty;
    final merchantName = order['merchant'] is Map ? (order['merchant'] as Map)['full_name'] as String? : null;
    final hasItems = _items.isNotEmpty;

    final photo1 = order['proof_photo_url'] as String?;
    final photo2 = order['proof_photo_url_2'] as String?;
    final hasPod = status == 'delivered' && ((photo1?.isNotEmpty ?? false) || (photo2?.isNotEmpty ?? false));

    return Scaffold(
      appBar: AppBar(
        title: Text('Task #${order['order_number'] ?? ''}'),
        backgroundColor: AppColors.navy,
        foregroundColor: Colors.white,
      ),
      body: Container(
        color: AppColors.background,
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(order['consignee_name'] ?? '', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
                                ),
                                StatusPill(status: status),
                              ],
                            ),
                            if (hasPhone) ...[
                              const SizedBox(height: 14),
                              Row(
                                children: [
                                  _contactButton(
                                    icon: Icons.call,
                                    label: 'Call',
                                    color: AppColors.statusDelivered,
                                    onTap: () => _call(context, phone),
                                  ),
                                  const SizedBox(width: 10),
                                  _contactButton(
                                    icon: Icons.chat,
                                    label: 'WhatsApp',
                                    color: const Color(0xFF25D366),
                                    onTap: () => _whatsapp(context, phone),
                                  ),
                                ],
                              ),
                            ],
                            const Divider(height: 24),
                            if (merchantName != null && merchantName.isNotEmpty)
                              Container(
                                margin: const EdgeInsets.only(bottom: 4),
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                decoration: BoxDecoration(color: const Color(0xFFEAF2FC), borderRadius: BorderRadius.circular(8)),
                                child: Row(
                                  children: [
                                    const SizedBox(width: 90, child: Text('Merchant', style: TextStyle(color: AppColors.textSecondary, fontSize: 13))),
                                    Expanded(child: Text(merchantName, style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.navy))),
                                  ],
                                ),
                              ),
                            _row('Phone', order['phone']),
                            _row('Address', order['full_address']),
                            _row('City', order['city']),
                            _row('AWB', order['order_code']),
                            _row('Quantity', '${order['quantity'] ?? ''}'),
                            _row('COD Amount', '${order['cod_amount'] ?? ''}'),
                            _row('Delivery Window', order['delivery_window_start'] != null ? '${QatarTime.trimSeconds(order['delivery_window_start'])} - ${QatarTime.trimSeconds(order['delivery_window_end'])}' : null),
                            _row('Notes', hasItems ? _cleanNotes(order['notes']) : order['notes']),
                          ],
                        ),
                      ),
                    ),
                    if (hasItems) ...[
                      const SizedBox(height: 16),
                      _itemsCard(),
                    ],
                    if (hasPod) ...[
                      const SizedBox(height: 16),
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Proof of Delivery', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                              const SizedBox(height: 4),
                              const Text(
                                'Check this against the address above if you think this order may have gone to the wrong place.',
                                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
                              ),
                              const SizedBox(height: 12),
                              if (photo1?.isNotEmpty ?? false) _podPhoto(context, photo1!),
                              if ((photo1?.isNotEmpty ?? false) && (photo2?.isNotEmpty ?? false)) const SizedBox(height: 10),
                              if (photo2?.isNotEmpty ?? false) _podPhoto(context, photo2!),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (canAct)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Expanded(
                      child: FilledButton(
                        style: FilledButton.styleFrom(backgroundColor: AppColors.statusDelivered, padding: const EdgeInsets.symmetric(vertical: 16)),
                        onPressed: () => Navigator.push(context, MaterialPageRoute(
                            builder: (_) => DriverProofScreen(order: order, isComplete: true))),
                        child: const Text('COMPLETE'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        style: FilledButton.styleFrom(backgroundColor: AppColors.statusFailed, padding: const EdgeInsets.symmetric(vertical: 16)),
                        onPressed: () => Navigator.push(context, MaterialPageRoute(
                            builder: (_) => DriverProofScreen(order: order, isComplete: false))),
                        child: const Text('FAIL'),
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
}

class _FullscreenPhotoViewer extends StatefulWidget {
  final String imageUrl;
  const _FullscreenPhotoViewer({required this.imageUrl});

  @override
  State<_FullscreenPhotoViewer> createState() => _FullscreenPhotoViewerState();
}

class _FullscreenPhotoViewerState extends State<_FullscreenPhotoViewer> {
  bool _sharing = false;

  Future<void> _share() async {
    setState(() => _sharing = true);
    try {
      // The photo lives in Supabase Storage as a URL — share_plus needs an
      // actual local file to hand to WhatsApp/etc., so this downloads it
      // to a temp file first, then shares that.
      final request = await HttpClient().getUrl(Uri.parse(widget.imageUrl));
      final response = await request.close();
      final bytes = await consolidateHttpClientResponseBytes(response);

      final dir = await getTemporaryDirectory();
      final fileName = 'proof_of_delivery_${DateTime.now().millisecondsSinceEpoch}.jpg';
      final file = File('${dir.path}/$fileName');
      await file.writeAsBytes(bytes);

      await Share.shareXFiles([XFile(file.path)], text: 'Proof of Delivery');
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not share this photo')),
        );
      }
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        iconTheme: const IconThemeData(color: Colors.white),
        actions: [
          _sharing
              ? const Padding(
                  padding: EdgeInsets.all(16),
                  child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)),
                )
              : IconButton(icon: const Icon(Icons.share), onPressed: _share),
        ],
      ),
      body: Center(
        child: InteractiveViewer(
          minScale: 0.5,
          maxScale: 4,
          child: Image.network(widget.imageUrl),
        ),
      ),
    );
  }
}