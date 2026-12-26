import 'qatar_time.dart';

/// Small formatting helpers shared by the Back to station screens.
/// All dates are Qatar time, never the device's own timezone.
class HandoverFmt {
  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  static String two(int v) => v.toString().padLeft(2, '0');
  static String ymd(DateTime d) => '${d.year}-${two(d.month)}-${two(d.day)}';
  static String date(DateTime d) => '${d.day} ${_months[d.month - 1]} ${d.year}';

  static DateTime today() {
    final n = QatarTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  static DateTime addDays(DateTime d, int n) => DateTime(d.year, d.month, d.day + n);

  /// Start of a Qatar day as a UTC ISO string (for filtering timestamps).
  static String qatarDayStartUtc(DateTime d) =>
      DateTime.utc(d.year, d.month, d.day).subtract(const Duration(hours: 3)).toIso8601String();

  static String money(num v) {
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

  static String qty(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  static num toNum(dynamic v) => v is num ? v : (num.tryParse('${v ?? ''}') ?? 0);

  /// "26 Dec 2026 · 11:42" from a stored UTC timestamp.
  static String dateTime(dynamic iso) {
    if (iso is! String || iso.isEmpty) return '—';
    final d = QatarTime.fromIso(iso);
    return '${d.day} ${_months[d.month - 1]} ${d.year} · ${two(d.hour)}:${two(d.minute)}';
  }

  static String shortDateTime(dynamic iso) {
    if (iso is! String || iso.isEmpty) return '—';
    final d = QatarTime.fromIso(iso);
    return '${d.day} ${_months[d.month - 1]} · ${two(d.hour)}:${two(d.minute)}';
  }
}
