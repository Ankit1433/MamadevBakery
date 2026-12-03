import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_bakery/features/admin/catalogue_xlsx.dart';

const _relationships =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';

Uint8List workbook(
  String cell, {
  String targetMode = '',
  Map<String, String> entries = const {},
}) {
  final files = Archive();
  final parts = {
    'xl/workbook.xml':
        '<workbook xmlns:r="$_relationships"><sheets>'
        '<sheet r:id="rId1"/></sheets></workbook>',
    'xl/_rels/workbook.xml.rels':
        '<Relationships><Relationship Id="rId1" '
        'Type="$_relationships/worksheet" Target="worksheets/sheet1.xml" '
        '$targetMode/></Relationships>',
    'xl/worksheets/sheet1.xml':
        '<worksheet><sheetData><row r="1">'
        '<c r="C1" t="inlineStr"><is><t>barcode</t></is></c>'
        '</row><row r="2">$cell</row></sheetData></worksheet>',
    ...entries,
  };
  for (final part in parts.entries) {
    files.addFile(ArchiveFile.string(part.key, part.value));
  }
  return ZipEncoder().encodeBytes(files);
}

void main() {
  const barcode = '<c r="C2" t="inlineStr"><is><t>0012345</t></is></c>';

  test('an XLSX text barcode retains leading zeros', () {
    final rows = readCatalogueWorkbook(workbook(barcode));
    expect(rows[0][2], 'barcode');
    expect(rows[1][2], '0012345');
  });

  test('XLSX import rejects formulas and numeric barcodes', () {
    for (final cell in [
      '<c r="D2"><f>1+1</f><v>2</v></c>',
      '<c r="C2"><v>12345</v></c>',
    ]) {
      expect(
        () => readCatalogueWorkbook(workbook(cell)),
        throwsFormatException,
      );
    }
  });

  test('XLSX import rejects external links and embedded macros', () {
    expect(
      () => readCatalogueWorkbook(
        workbook(barcode, targetMode: 'TargetMode="External"'),
      ),
      throwsFormatException,
    );
    expect(
      () => readCatalogueWorkbook(
        workbook(barcode, entries: {'xl/vbaProject.bin': 'fixture'}),
      ),
      throwsFormatException,
    );
  });
}
