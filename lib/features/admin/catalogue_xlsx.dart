import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';
import 'package:xml/xml_events.dart';

const catalogueWorkbookMaxBytes = 512 * 1024;
const _maxXmlDepth = 32;
const _maxExpandedBytes = 2 * 1024 * 1024;
const _relationshipNamespace =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
final _sheetPath = RegExp(r'^xl/worksheets/[A-Za-z0-9_]+\.xml$');
final _cellReference = RegExp(r'^([A-F])([1-9][0-9]{0,2})$');

/// Reads one small, values-only XLSX sheet. Data is never extracted to disk.
List<List<String>> readCatalogueWorkbook(Uint8List bytes) {
  final workbook = _WorkbookArchive(bytes);
  final book = workbook.xml('xl/workbook.xml');
  final sheets =
      book.rootElement.getElement('sheets')?.findElements('sheet').toList() ??
      [];
  if (sheets.length != 1) {
    throw const FormatException('Use a workbook with one catalogue sheet.');
  }
  final relationshipId = sheets.single.getAttribute(
    'id',
    namespace: _relationshipNamespace,
  );
  final relationships = workbook.xml('xl/_rels/workbook.xml.rels');
  final links = relationships.rootElement.findElements('Relationship').toList();
  if (links.any((link) => link.getAttribute('TargetMode') == 'External')) {
    throw const FormatException('External workbook links are unsupported.');
  }
  final link = links
      .where((link) => link.getAttribute('Id') == relationshipId)
      .firstOrNull;
  final target = link?.getAttribute('Target');
  if (target == null ||
      link?.getAttribute('Type') != '$_relationshipNamespace/worksheet') {
    throw const FormatException('The workbook sheet could not be found.');
  }
  final path = target.startsWith('/') ? target.substring(1) : 'xl/$target';
  if (!_sheetPath.hasMatch(path)) {
    throw const FormatException('Unsupported workbook sheet path.');
  }
  final shared = workbook.has('xl/sharedStrings.xml')
      ? workbook
            .xml('xl/sharedStrings.xml')
            .rootElement
            .findElements('si')
            .map(_text)
            .toList()
      : const <String>[];
  final sheet = workbook.xml(path).rootElement;
  if (sheet.descendants.whereType<XmlElement>().any(
    (element) => element.name.local == 'f',
  )) {
    throw const FormatException(
      'Remove formulas and paste their values before importing.',
    );
  }

  final rows = <List<String>>[];
  final data = sheet.getElement('sheetData');
  if (data == null) return rows;
  for (final row in data.findElements('row')) {
    final rowNumber = int.tryParse(row.getAttribute('r') ?? '');
    if (rowNumber == null || rowNumber < 1 || rowNumber > 201) {
      throw const FormatException('Import up to 200 products per workbook.');
    }
    final fields = List.filled(6, '');
    final occupied = <int>{};
    for (final cell in row.findElements('c')) {
      final coordinate = _cellReference.firstMatch(
        cell.getAttribute('r') ?? '',
      );
      final kind = cell.getAttribute('t');
      if (coordinate == null ||
          int.parse(coordinate.group(2)!) != rowNumber ||
          cell.getAttribute('cm') != null) {
        throw const FormatException(
          'Use the six sample columns and plain cell values.',
        );
      }
      final index = coordinate.group(1)!.codeUnitAt(0) - 65;
      if (!occupied.add(index)) {
        throw const FormatException('The workbook repeats a cell.');
      }
      final value = cell.getElement('v')?.innerText ?? '';
      fields[index] = switch (kind) {
        'inlineStr' => _text(cell.getElement('is')),
        'str' => value,
        's' => _sharedValue(shared, value),
        null || 'n' when index != 2 || rowNumber == 1 || value.isEmpty => value,
        null || 'n' => throw const FormatException(
          'Format the barcode column as Text to preserve its digits.',
        ),
        _ => throw const FormatException(
          'Use plain text or whole numbers in the workbook.',
        ),
      };
      if (fields[index].length > 256) {
        throw const FormatException('A workbook cell is too long.');
      }
    }
    if (fields.any((value) => value.trim().isNotEmpty)) {
      if (rows.isEmpty && rowNumber != 1) {
        throw const FormatException('Put the workbook header in row 1.');
      }
      rows.add(fields);
    }
    if (rows.length > 201) {
      throw const FormatException('Import up to 200 products per workbook.');
    }
  }
  return rows;
}

String _text(XmlElement? element) {
  if (element == null) return '';
  return [
    if (element.getElement('t') case final text?) text.innerText,
    for (final run in element.findElements('r'))
      if (run.getElement('t') case final text?) text.innerText,
  ].join();
}

String _sharedValue(List<String> shared, String value) {
  final index = int.tryParse(value);
  if (index == null || index < 0 || index >= shared.length) {
    throw const FormatException('Workbook shared text is invalid.');
  }
  return shared[index];
}

class _BoundedTreeBuffer extends OutputMemoryStream {
  _BoundedTreeBuffer(this.limit) : super(size: limit);

  final int limit;

  void _verify(int count) {
    if (count < 0 || count > limit - length) {
      throw const FormatException(
        'A workbook entry exceeds its declared size.',
      );
    }
  }

  @override
  void writeByte(int value) {
    _verify(1);
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    _verify(length ?? bytes.length);
    super.writeBytes(bytes, length: length);
  }

  @override
  void writeStream(InputStream stream) {
    _verify(stream.length);
    super.writeStream(stream);
  }
}

typedef _ArchiveEntry = ({
  int start,
  int packed,
  int expanded,
  int crc,
  int method,
});

class _WorkbookArchive {
  _WorkbookArchive(this.bytes) : _data = ByteData.sublistView(bytes) {
    if (bytes.length < 22 || bytes.length > catalogueWorkbookMaxBytes) {
      throw const FormatException('Choose a valid workbook below 512 KB.');
    }
    final end = _findDirectoryEnd();
    final directoryStart = _u32(end + 16);
    final count = _u16(end + 10);
    if (_u16(end + 4) != 0 ||
        _u16(end + 6) != 0 ||
        _u16(end + 8) != count ||
        count < 1 ||
        count > 128 ||
        directoryStart + _u32(end + 12) != end) {
      throw const FormatException('Unsupported workbook archive directory.');
    }
    var offset = directoryStart;
    var expandedTotal = 0;
    for (var index = 0; index < count; index++) {
      if (offset + 46 > end || _u32(offset) != 0x02014b50) {
        throw const FormatException('The workbook directory is invalid.');
      }
      final crc = _u32(offset + 16);
      final packed = _u32(offset + 20);
      final expanded = _u32(offset + 24);
      final nameLength = _u16(offset + 28);
      final flags = _u16(offset + 8);
      final method = _u16(offset + 10);
      final external = _u32(offset + 38);
      final local = _u32(offset + 42);
      final next =
          offset + 46 + nameLength + _u16(offset + 30) + _u16(offset + 32);
      expandedTotal += expanded;
      if (next > end ||
          local + 30 > directoryStart ||
          _u32(local) != 0x04034b50 ||
          _u16(offset + 34) != 0 ||
          (flags & 1) != 0 ||
          ((external >> 16) & 0xf000) == 0xa000 ||
          _u16(local + 6) != flags ||
          _u16(local + 8) != method ||
          (method != 0 && method != 8) ||
          (method == 0 && packed != expanded) ||
          expanded > catalogueWorkbookMaxBytes ||
          expandedTotal > _maxExpandedBytes) {
        throw const FormatException(
          'The workbook contains an unsupported or oversized entry.',
        );
      }
      final dataStart = local + 30 + _u16(local + 26) + _u16(local + 28);
      if (dataStart + packed > directoryStart ||
          _u16(local + 26) != nameLength) {
        throw const FormatException(
          'The workbook entry points outside the file.',
        );
      }
      final name = utf8.decode(
        bytes.sublist(offset + 46, offset + 46 + nameLength),
      );
      final localName = utf8.decode(
        bytes.sublist(local + 30, local + 30 + nameLength),
      );
      final lower = name.toLowerCase();
      if (name != localName ||
          _entries.containsKey(name) ||
          name.startsWith('/') ||
          name.contains('\\') ||
          name.split('/').contains('..') ||
          lower.contains('vbaproject') ||
          lower.contains('/activex/') ||
          lower.contains('/embeddings/') ||
          lower.contains('/externallinks/')) {
        throw const FormatException(
          'Active content and unsafe workbook paths are unsupported.',
        );
      }
      _entries[name] = (
        start: dataStart,
        packed: packed,
        expanded: expanded,
        crc: crc,
        method: method,
      );
      offset = next;
    }
    if (offset != end) {
      throw const FormatException('The workbook directory is incomplete.');
    }
  }

  final Uint8List bytes;
  final ByteData _data;
  final _entries = <String, _ArchiveEntry>{};

  bool has(String path) => _entries.containsKey(path);
  int _u16(int offset) => _data.getUint16(offset, Endian.little);
  int _u32(int offset) => _data.getUint32(offset, Endian.little);

  int _findDirectoryEnd() {
    final first = bytes.length > 65557 ? bytes.length - 65557 : 0;
    for (var index = bytes.length - 22; index >= first; index--) {
      if (_u32(index) == 0x06054b50 &&
          index + 22 + _u16(index + 20) == bytes.length) {
        return index;
      }
    }
    throw const FormatException('The workbook archive could not be opened.');
  }

  XmlDocument xml(String path) {
    final entry = _entries[path];
    if (entry == null) {
      throw const FormatException('A required workbook entry is missing.');
    }
    final packed = Uint8List.sublistView(
      bytes,
      entry.start,
      entry.start + entry.packed,
    );
    late final Uint8List contents;
    if (entry.method == 0) {
      contents = packed;
    } else {
      final output = _BoundedTreeBuffer(entry.expanded);
      contents = Inflate(packed, output: output).getBytes();
    }
    if (contents.length != entry.expanded || getCrc32(contents) != entry.crc) {
      throw const FormatException('The workbook entry is damaged.');
    }
    final source = utf8.decode(contents);
    if (RegExp(
      r'<!\s*(DOCTYPE|ENTITY)',
      caseSensitive: false,
    ).hasMatch(source)) {
      throw const FormatException(
        'Workbook document declarations are unsupported.',
      );
    }
    // Check structural depth before building the document tree.
    var depth = 0;
    for (final event in parseEvents(source)) {
      if (event is XmlStartElementEvent &&
          !event.isSelfClosing &&
          ++depth > _maxXmlDepth) {
        throw const FormatException('The workbook XML is nested too deeply.');
      }
      if (event is XmlEndElementEvent) depth--;
    }
    return XmlDocument.parse(source);
  }
}
