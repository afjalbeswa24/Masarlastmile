import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';

/// Some spreadsheet tools (and Excel in some regional settings) write
/// built-in number format IDs (0-163, e.g. 56 or 42/44) into the file's
/// *custom* number format list, which should only hold IDs 164 and above.
/// Excel tolerates that, but the `excel` package throws
/// "custom numFmtId starts at 164 but found a value of X".
///
/// This opens the xlsx (a zip), moves every such custom format to a free ID
/// of 164+ (updating the cell styles that use it, so the formats keep their
/// meaning), and returns the repaired bytes. Cell data is untouched. If the
/// file isn't a zip, has no styles.xml, or nothing needs fixing, the original
/// bytes are returned unchanged.
Uint8List repairXlsxNumFmts(Uint8List bytes) {
  try {
    final archive = ZipDecoder().decodeBytes(bytes);
    ArchiveFile? stylesFile;
    for (final f in archive.files) {
      if (f.name == 'xl/styles.xml') {
        stylesFile = f;
        break;
      }
    }
    if (stylesFile == null) return bytes;

    final original =
        utf8.decode(stylesFile.content as List<int>, allowMalformed: true);

    // Every <numFmt ...> tag (not <numFmts>), whatever the attribute order
    // and whatever characters (including "/") the format code contains.
    final fmtTag = RegExp(r'<numFmt\s[^>]*>');
    final idAttr = RegExp(r'numFmtId="(\d+)"');

    var maxId = 163;
    final lowIds = <int>{};
    for (final m in fmtTag.allMatches(original)) {
      final id = int.tryParse(idAttr.firstMatch(m[0]!)?.group(1) ?? '');
      if (id == null) continue;
      if (id < 164) {
        lowIds.add(id);
      } else if (id > maxId) {
        maxId = id;
      }
    }
    if (lowIds.isEmpty) return bytes; // nothing to repair

    final remap = <int, int>{};
    for (final id in lowIds) {
      maxId += 1;
      remap[id] = maxId;
    }

    String swapId(String tag) => tag.replaceFirstMapped(idAttr, (m) {
          final id = int.tryParse(m.group(1)!) ?? -1;
          return remap.containsKey(id) ? 'numFmtId="${remap[id]}"' : m[0]!;
        });

    // 1) the format definitions themselves
    var fixed = original.replaceAllMapped(fmtTag, (m) => swapId(m[0]!));
    // 2) cell styles that point at those definitions
    fixed = fixed.replaceAllMapped(RegExp(r'<xf\s[^>]*>'), (m) => swapId(m[0]!));

    final newArchive = Archive();
    for (final file in archive.files) {
      if (file.name == 'xl/styles.xml') {
        final data = Uint8List.fromList(utf8.encode(fixed));
        newArchive.addFile(ArchiveFile('xl/styles.xml', data.length, data));
      } else if (file.isFile) {
        newArchive.addFile(ArchiveFile(file.name, file.size, file.content));
      }
    }

    final encoded = ZipEncoder().encode(newArchive);
    return encoded != null ? Uint8List.fromList(encoded) : bytes;
  } catch (_) {
    // Never make things worse: fall back to the original bytes.
    return bytes;
  }
}
