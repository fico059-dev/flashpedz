import 'dart:io';
import 'dart:typed_data';

import 'package:flashcards/data/services/local/pdf_export_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;

// A 1×1 PNG.
final _png = Uint8List.fromList([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, //
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0xF8, 0xCF, 0xC0, 0xF0,
  0x1F, 0x00, 0x05, 0x00, 0x01, 0xFF, 0x89, 0x99, 0x3D, 0x1D, 0x00, 0x00,
  0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

PdfExportService _service(List<String> loaded) {
  final regular = pw.Font.ttf(
    File(
      'assets/fonts/Roboto-Regular.ttf',
    ).readAsBytesSync().buffer.asByteData(),
  );
  final bold = pw.Font.ttf(
    File('assets/fonts/Roboto-Bold.ttf').readAsBytesSync().buffer.asByteData(),
  );
  return PdfExportService(
    theme: pw.ThemeData.withFont(base: regular, bold: bold),
    loadImage: (url) async {
      loaded.add(url);
      return url.contains('broken') ? null : pw.MemoryImage(_png);
    },
  );
}

final _cards = [
  const PrintCard(
    question: 'Most common site of MRSA abscess in neonates?',
    answer:
        '**Correct answer: A.** Breast\n\n**Explanation**\n'
        '• The **breast** is the most common site.\n'
        '• P[sub]a[/sub]O[sub]2[/sub] and 10[sup]9[/sup]/L, [i]italic[/i], '
        '__underline__, [size=22]big[/size]\n'
        '[h2] Heading\n[quote] A quote\n[hr]\n'
        '| Lesion | Size |\n|---|---|\n| Pustule | <1 cm |\n| Abscess | ≥1 cm |\n'
        '![image](https://x/inline.png)',
    answerImageUrl: 'https://x/answer.png',
    packName: 'NICU Bank',
  ),
  const PrintCard(question: '{Surfactant} treats {RDS}', answer: ''),
  PrintCard(
    question: 'A very long card',
    answer: List.filled(1200, 'Long paragraph text goes on. ').join(),
    questionImageUrl: 'https://x/broken.png',
  ),
  PrintCard(
    question: 'Big table',
    answer: [
      '| Drug | Dose | Note |',
      '|---|---|---|',
      for (var i = 0; i < 150; i++) '| Drug $i | ${i}0 mg/kg | note $i |',
    ].join('\n'),
  ),
];

void main() {
  test('cloze cards print gaps, and the filled text as the answer', () {
    const card = PrintCard(question: '{Surfactant} treats {RDS}', answer: 'x');
    expect(card.isCloze, isTrue);
    expect(card.printedQuestion, '[ ... ] treats [ ... ]');
    expect(card.printedAnswer, '**Surfactant** treats **RDS**\n\nx');
    expect(_cards.first.pictureUrls, [
      'https://x/answer.png',
      'https://x/inline.png',
    ]);
    final fromServer = PrintCard.fromJson({
      'question': 'Q',
      'answer': 'A',
      'packName': 'P',
      'questionImageUrl': '',
    });
    expect(fromServer.packName, 'P');
    expect(fromServer.pictureUrls, isEmpty);
  });

  for (final atEnd in [false, true]) {
    test(
      'a set prints (answers ${atEnd ? 'at the end' : 'under each card'})',
      () async {
        final loaded = <String>[];
        final bytes = await _service(loaded).generateCardSetPdf(
          title: 'Thyroid set',
          cards: _cards,
          answersAtEnd: atEnd,
          hiddenCount: 2,
          date: DateTime(2026, 12, 24),
        );
        expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
        final out = Platform.environment['SET_PDF_OUT'];
        if (out != null) {
          File(
            '$out/set_${atEnd ? 'end' : 'inline'}.pdf',
          ).writeAsBytesSync(bytes);
        }
        final pages = RegExp(
          r'/Type\s*/Page\b',
        ).allMatches(String.fromCharCodes(bytes)).length;
        // The long card and the big table run over several pages.
        expect(pages, greaterThan(4));
        expect(loaded.toSet(), {
          'https://x/answer.png',
          'https://x/inline.png',
          'https://x/broken.png',
        });
      },
    );
  }

  test('without pictures nothing is downloaded', () async {
    final loaded = <String>[];
    final bytes = await _service(loaded).generateCardSetPdf(
      title: 'No pictures',
      cards: _cards,
      withPictures: false,
    );
    expect(bytes, isNotEmpty);
    expect(loaded, isEmpty);
  });
}
