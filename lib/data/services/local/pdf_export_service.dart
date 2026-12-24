import 'dart:async';
import 'dart:typed_data';
import 'package:flashcards/domain/models/flashcards/card_markup/card_markup.dart';
import 'package:flashcards/domain/models/flashcards/flashcard/flashcard.dart';
import 'package:flashcards/domain/models/osce/osce.dart';
import 'package:flashcards/domain/models/osce/question/check/check.dart';
import 'package:flashcards/domain/models/osce/question/question.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:flutter/services.dart' show rootBundle;
import 'package:printing/printing.dart';

class PdfExportService {
  final pw.ThemeData _theme;

  /// Loads images for the PDF; returns null when one cannot be fetched.
  final Future<pw.ImageProvider?> Function(String url) _loadImage;

  PdfExportService({
    required pw.ThemeData theme,
    Future<pw.ImageProvider?> Function(String url)? loadImage,
  }) : _theme = theme,
       _loadImage = loadImage ?? _networkImageOrNull;

  static pw.Font? _regular;
  static pw.Font? _bold;
  static pw.Font? _arabic;
  static final _arabicLetters = RegExp(r'[\u0600-\u06FF\u0750-\u077F]');

  /// Uses the Roboto font built into the app (no download, so it is quick).
  /// Only when [text] has Arabic is an Arabic font downloaded (once). Falls
  /// back to the built-in PDF font if the fonts can't be loaded.
  static Future<PdfExportService> create({String? text}) async {
    try {
      _regular ??= pw.Font.ttf(
        await rootBundle.load('assets/fonts/Roboto-Regular.ttf'),
      );
      _bold ??= pw.Font.ttf(
        await rootBundle.load('assets/fonts/Roboto-Bold.ttf'),
      );
    } catch (_) {
      return PdfExportService(theme: pw.ThemeData.base());
    }
    if (_arabic == null && (text == null || _arabicLetters.hasMatch(text))) {
      try {
        _arabic = await PdfGoogleFonts.notoSansArabicRegular().timeout(
          const Duration(seconds: 8),
        );
      } catch (_) {
        // Without Arabic letters.
      }
    }
    return PdfExportService(
      theme: pw.ThemeData.withFont(
        base: _regular,
        bold: _bold,
        fontFallback: [?_arabic],
      ),
    );
  }

  static Future<pw.ImageProvider?> _networkImageOrNull(String url) async {
    try {
      return await networkImage(url).timeout(const Duration(seconds: 15));
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List> generateFlashcardsPdf(List<Flashcard> flashcards) async {
    final pdf = pw.Document(theme: _theme);

    pdf.addPage(
      pw.MultiPage(
        build: (context) => [
          pw.SizedBox(height: 16),
          ...flashcards.map(
            (card) => pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  "Question: ${card.question}",
                  style: const pw.TextStyle(fontSize: 16),
                ),
                pw.Text(
                  "Answer: ${card.answer}",
                  style: const pw.TextStyle(fontSize: 16),
                ),
                pw.SizedBox(height: 12),
                pw.Divider(),
              ],
            ),
          ),
        ],
      ),
    );

    return pdf.save();
  }

  /// A printable copy of an OSCE. With [showResults] every check is marked as
  /// done or missed and the scores are shown, for reading after an attempt.
  Future<Uint8List> generateOscePdf(
    Osce osce, {
    bool showResults = true,
    DateTime? date,
  }) async {
    final urls = <String>{
      if (osce.scenarioImageUrl case final url?) url,
      for (final q in osce.questions)
        if (q.imageDownloadUrl case final url?) url,
    };
    final images = <String, pw.ImageProvider>{};
    await Future.wait(
      urls.map((url) async {
        final image = await _loadImage(url);
        if (image != null) images[url] = image;
      }),
    );

    const done = PdfColor.fromInt(0xFF2E7D32);
    const missed = PdfColor.fromInt(0xFFC62828);
    const muted = PdfColor.fromInt(0xFF616161);
    const panel = PdfColor.fromInt(0xFFF3F4F6);

    final maxScore = osce.getMaxScore();
    final achieved = osce.getAchievedScore();
    final percent = maxScore == 0 ? 0 : (achieved * 100 / maxScore).round();
    final day = date ?? DateTime.now();
    final dateText =
        '${day.day.toString().padLeft(2, '0')}/'
        '${day.month.toString().padLeft(2, '0')}/${day.year}';

    pw.Widget image(String? url) {
      final provider = url == null ? null : images[url];
      if (provider == null) return pw.SizedBox();
      return pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 8),
        child: pw.Center(
          child: pw.Image(provider, height: 180, fit: pw.BoxFit.contain),
        ),
      );
    }

    pw.Widget checkRow(Check check) {
      if (check.isTitle) {
        return pw.Padding(
          padding: const pw.EdgeInsets.only(top: 8, bottom: 3),
          child: pw.Text(
            check.text,
            style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
          ),
        );
      }
      final isChecked = check.isChecked;
      final score = check.score;
      return pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 2),
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Container(
              width: 9,
              height: 9,
              margin: const pw.EdgeInsets.only(top: 3, right: 8),
              decoration: pw.BoxDecoration(
                shape: pw.BoxShape.circle,
                color: showResults ? (isChecked ? done : missed) : null,
                border: showResults
                    ? null
                    : pw.Border.all(color: muted, width: 0.8),
              ),
            ),
            pw.Expanded(
              child: pw.Text(
                check.text,
                style: pw.TextStyle(
                  color: showResults && !isChecked ? missed : null,
                ),
              ),
            ),
            pw.SizedBox(width: 8),
            pw.Text(
              showResults ? '${isChecked ? score : 0}/$score' : '$score',
              style: const pw.TextStyle(color: muted),
            ),
          ],
        ),
      );
    }

    pw.Widget question(int index, Question q) {
      return pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.SizedBox(height: 14),
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                child: pw.Text(
                  'Question $index${q.text.trim().isEmpty ? '' : ': ${q.text}'}',
                  style: pw.TextStyle(
                    fontSize: 14,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
              ),
              if (showResults && q.getMaxScore() > 0)
                pw.Text(
                  '${q.getAchievedScore()}/${q.getMaxScore()}',
                  style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
                ),
            ],
          ),
          image(q.imageDownloadUrl),
          pw.SizedBox(height: 4),
          ...q.checks.map(checkRow),
        ],
      );
    }

    final pdf = pw.Document(theme: _theme, title: osce.name);
    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(36),
        footer: (context) => pw.Row(
          children: [
            pw.Text(
              'FlashPedz · $dateText',
              style: const pw.TextStyle(fontSize: 9, color: muted),
            ),
            pw.Spacer(),
            pw.Text(
              'Page ${context.pageNumber} of ${context.pagesCount}',
              style: const pw.TextStyle(fontSize: 9, color: muted),
            ),
          ],
        ),
        build: (context) => [
          pw.Text(
            osce.name,
            style: pw.TextStyle(fontSize: 22, fontWeight: pw.FontWeight.bold),
          ),
          if (showResults) ...[
            pw.SizedBox(height: 10),
            pw.Container(
              padding: const pw.EdgeInsets.all(12),
              decoration: const pw.BoxDecoration(
                color: panel,
                borderRadius: pw.BorderRadius.all(pw.Radius.circular(6)),
              ),
              child: pw.Row(
                children: [
                  pw.Text(
                    'Score: $achieved / $maxScore  ($percent%)',
                    style: pw.TextStyle(
                      fontSize: 14,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  pw.Spacer(),
                  _legendDot(done),
                  pw.Text('Done   '),
                  _legendDot(missed),
                  pw.Text('Missed'),
                ],
              ),
            ),
          ],
          if (osce.scenario.trim().isNotEmpty) ...[
            pw.SizedBox(height: 14),
            pw.Text(
              'Scenario',
              style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold),
            ),
            pw.SizedBox(height: 4),
            pw.Text(osce.scenario),
          ],
          image(osce.scenarioImageUrl),
          for (final (i, q) in osce.questions.indexed) question(i + 1, q),
        ],
      ),
    );

    return pdf.save();
  }

  static pw.Widget _legendDot(PdfColor color) => pw.Container(
    width: 8,
    height: 8,
    margin: const pw.EdgeInsets.only(right: 4),
    decoration: pw.BoxDecoration(shape: pw.BoxShape.circle, color: color),
  );

  /// Opens the share sheet on phones and downloads the file on the website.
  /// The student's highlights: one section per pack, each card's question
  /// with the passages highlighted on it.
  Future<Uint8List> generateHighlightsPdf({
    required String filterLabel,
    required List<HighlightPdfSection> sections,
    DateTime? date,
  }) async {
    final pdf = pw.Document(theme: _theme);
    const muted = PdfColor.fromInt(0xFF616161);
    const mark = PdfColor.fromInt(0xFFFFF3B0);
    const markEdge = PdfColor.fromInt(0xFFE0B400);
    final day = date ?? DateTime.now();
    final dateText =
        '${day.day.toString().padLeft(2, '0')}/'
        '${day.month.toString().padLeft(2, '0')}/${day.year}';
    final total = sections.fold<int>(
      0,
      (sum, s) => sum + s.cards.fold<int>(0, (n, c) => n + c.passages.length),
    );
    // The pictures, a few at a time; any that can't be downloaded are left
    // out.
    final urls = {
      for (final section in sections)
        for (final card in section.cards) ...card.pictureUrls,
    }.toList();
    final images = <String, pw.ImageProvider>{};
    for (var i = 0; i < urls.length; i += 6) {
      await Future.wait(
        urls.skip(i).take(6).map((url) async {
          final image = await _loadImage(url);
          if (image != null) images[url] = image;
        }),
      );
    }

    pdf.addPage(
      pw.MultiPage(
        margin: const pw.EdgeInsets.all(36),
        header: (context) => context.pageNumber == 1
            ? pw.SizedBox()
            : pw.Align(
                alignment: pw.Alignment.centerRight,
                child: pw.Text(
                  'FlashPedz highlights',
                  style: const pw.TextStyle(fontSize: 9, color: muted),
                ),
              ),
        footer: (context) => pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text(
            '${context.pageNumber} / ${context.pagesCount}',
            style: const pw.TextStyle(fontSize: 9, color: muted),
          ),
        ),
        build: (context) => [
          pw.Text(
            'My highlights',
            style: pw.TextStyle(fontSize: 24, fontWeight: pw.FontWeight.bold),
          ),
          pw.SizedBox(height: 4),
          pw.Text(
            '$filterLabel  ·  $total highlights  ·  $dateText',
            style: const pw.TextStyle(fontSize: 11, color: muted),
          ),
          pw.SizedBox(height: 16),
          for (final section in sections) ...[
            pw.Header(
              level: 1,
              text: section.title,
              textStyle: pw.TextStyle(
                fontSize: 16,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
            for (final card in section.cards)
              pw.Container(
                margin: const pw.EdgeInsets.only(bottom: 12),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      card.question,
                      style: const pw.TextStyle(fontSize: 10, color: muted),
                    ),
                    pw.SizedBox(height: 4),
                    for (final passage in card.passages)
                      pw.Container(
                        width: double.infinity,
                        margin: const pw.EdgeInsets.only(bottom: 4),
                        padding: const pw.EdgeInsets.fromLTRB(8, 5, 8, 5),
                        decoration: const pw.BoxDecoration(
                          color: mark,
                          border: pw.Border(
                            left: pw.BorderSide(color: markEdge, width: 3),
                          ),
                        ),
                        child: pw.Text(
                          passage,
                          style: const pw.TextStyle(fontSize: 12),
                        ),
                      ),
                    for (final url in card.pictureUrls)
                      if (images[url] case final image?)
                        pw.Container(
                          margin: const pw.EdgeInsets.only(top: 4, bottom: 6),
                          alignment: pw.Alignment.centerLeft,
                          constraints: const pw.BoxConstraints(
                            maxHeight: 240,
                            maxWidth: 420,
                          ),
                          child: pw.Image(image, fit: pw.BoxFit.contain),
                        ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
    return pdf.save();
  }

  /// A card set as a PDF. Each card's formatting (bold, headings, tables,
  /// sub/superscript...) and pictures are kept. With [answersAtEnd] the
  /// questions come first and the answers follow on their own pages (for
  /// testing yourself); otherwise each answer is under its question.
  Future<Uint8List> generateCardSetPdf({
    required String title,
    required List<PrintCard> cards,
    bool answersAtEnd = false,
    bool withPictures = true,
    int hiddenCount = 0,
    DateTime? date,
  }) async {
    final pdf = pw.Document(theme: _theme, title: title);
    const muted = PdfColor.fromInt(0xFF616161);
    const accent = PdfColor.fromInt(0xFF3F51B5);
    const answerTint = PdfColor.fromInt(0xFFF1F3FB);
    final day = date ?? DateTime.now();
    final dateText =
        '${day.day.toString().padLeft(2, '0')}/'
        '${day.month.toString().padLeft(2, '0')}/${day.year}';

    final images = <String, pw.ImageProvider>{};
    if (withPictures) {
      final urls = {for (final card in cards) ...card.pictureUrls}.toList();
      for (var i = 0; i < urls.length; i += 6) {
        await Future.wait(
          urls.skip(i).take(6).map((url) async {
            final image = await _loadImage(url);
            if (image != null) images[url] = image;
          }),
        );
      }
    }

    pw.Widget label(String text, PdfColor color) => pw.Padding(
      padding: const pw.EdgeInsets.only(top: 6, bottom: 3),
      child: pw.Text(
        text,
        style: pw.TextStyle(
          fontSize: 9,
          fontWeight: pw.FontWeight.bold,
          color: color,
          letterSpacing: 0.6,
        ),
      ),
    );

    pw.Widget cardHeader(int number, PrintCard card) => pw.Container(
      margin: const pw.EdgeInsets.only(top: 14),
      padding: const pw.EdgeInsets.only(bottom: 3),
      decoration: const pw.BoxDecoration(
        border: pw.Border(bottom: pw.BorderSide(color: accent, width: 1.2)),
      ),
      child: pw.Row(
        children: [
          pw.Text(
            'Card $number',
            style: pw.TextStyle(
              fontSize: 12,
              fontWeight: pw.FontWeight.bold,
              color: accent,
            ),
          ),
          pw.Spacer(),
          if (card.packName.isNotEmpty)
            pw.Text(
              card.packName,
              style: const pw.TextStyle(fontSize: 8, color: muted),
            ),
        ],
      ),
    );

    // A card's heading and label stay on the same page as the first thing
    // under them, when that is short (a long paragraph must stay free to run
    // over pages).
    List<pw.Widget> labelled(pw.Widget title, List<_Piece> body) => [
      if (body.isNotEmpty && body.first.small)
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [title, body.first.widget],
        )
      else
        title,
      for (final piece in body.skip(
        body.isNotEmpty && body.first.small ? 1 : 0,
      ))
        piece.widget,
    ];

    List<_Piece> question(PrintCard card) => [
      ..._markupPieces(card.printedQuestion, images, withPictures),
      if (withPictures && images[card.questionImageUrl] != null)
        _Piece(_picture(images[card.questionImageUrl]!)),
    ];

    List<_Piece> answer(PrintCard card) {
      final body = [
        ..._markupPieces(card.printedAnswer, images, withPictures),
        if (withPictures && images[card.answerImageUrl] != null)
          _Piece(_picture(images[card.answerImageUrl]!)),
      ];
      // The answer on a light background, still able to run over pages.
      return [
        for (final piece in body)
          _Piece(
            pw.Container(
              width: double.infinity,
              color: answerTint,
              padding: const pw.EdgeInsets.symmetric(horizontal: 8),
              child: piece.widget,
            ),
            small: piece.small,
          ),
      ];
    }

    pw.Widget titled(pw.Widget header, pw.Widget? label) => label == null
        ? header
        : pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [header, label],
          );

    pdf.addPage(
      pw.MultiPage(
        margin: const pw.EdgeInsets.fromLTRB(40, 36, 40, 36),
        header: (context) => context.pageNumber == 1
            ? pw.SizedBox()
            : pw.Align(
                alignment: pw.Alignment.centerRight,
                child: pw.Text(
                  'FlashPedz · $title',
                  style: const pw.TextStyle(fontSize: 8, color: muted),
                ),
              ),
        footer: (context) => pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text(
            '${context.pageNumber} / ${context.pagesCount}',
            style: const pw.TextStyle(fontSize: 8, color: muted),
          ),
        ),
        build: (context) => [
          pw.Text(
            title,
            style: pw.TextStyle(fontSize: 24, fontWeight: pw.FontWeight.bold),
          ),
          pw.SizedBox(height: 4),
          pw.Text(
            '${cards.length} cards  ·  $dateText'
            '${answersAtEnd ? '  ·  answers at the end' : ''}',
            style: const pw.TextStyle(fontSize: 10, color: muted),
          ),
          if (hiddenCount > 0)
            pw.Padding(
              padding: const pw.EdgeInsets.only(top: 4),
              child: pw.Text(
                '$hiddenCount premium cards are not included '
                '(they need a subscription).',
                style: const pw.TextStyle(fontSize: 9, color: muted),
              ),
            ),
          for (var i = 0; i < cards.length; i++) ...[
            ...labelled(
              titled(cardHeader(i + 1, cards[i]), label('QUESTION', muted)),
              question(cards[i]),
            ),
            if (!answersAtEnd)
              ...labelled(label('ANSWER', accent), answer(cards[i])),
          ],
          if (answersAtEnd) ...[
            pw.NewPage(),
            pw.Text(
              'Answers',
              style: pw.TextStyle(fontSize: 22, fontWeight: pw.FontWeight.bold),
            ),
            for (var i = 0; i < cards.length; i++)
              ...labelled(cardHeader(i + 1, cards[i]), answer(cards[i])),
          ],
        ],
      ),
    );
    return pdf.save();
  }

  pw.Widget _picture(pw.ImageProvider image) => pw.Container(
    margin: const pw.EdgeInsets.only(top: 4, bottom: 6),
    alignment: pw.Alignment.centerLeft,
    constraints: const pw.BoxConstraints(maxHeight: 260, maxWidth: 440),
    child: pw.Image(image, fit: pw.BoxFit.contain),
  );

  /// Card text with its formatting, as PDF pieces: one per line, table or
  /// picture, so long cards run over several pages and break between lines.
  List<_Piece> _markupPieces(
    String text,
    Map<String, pw.ImageProvider> images,
    bool withPictures, {
    double fontSize = 10.5,
  }) {
    if (text.trim().isEmpty) return const [];
    final widgets = <_Piece>[];
    for (final block in parseCardMarkup(text)) {
      switch (block) {
        case TextBlock(:final text, :final style):
          final size = switch (style) {
            LineStyle.h1 => fontSize * 1.6,
            LineStyle.h2 => fontSize * 1.4,
            LineStyle.h3 => fontSize * 1.2,
            _ => fontSize,
          };
          final heading =
              style == LineStyle.h1 ||
              style == LineStyle.h2 ||
              style == LineStyle.h3;
          final lines = _lines(text.runs);
          // No blank space at the start or end of a paragraph.
          while (lines.isNotEmpty && _blank(lines.first)) {
            lines.removeAt(0);
          }
          while (lines.isNotEmpty && _blank(lines.last)) {
            lines.removeLast();
          }
          for (final line in lines) {
            if (_blank(line)) {
              widgets.add(_Piece(pw.SizedBox(height: size * 0.6)));
              continue;
            }
            final paragraph = pw.RichText(
              overflow: pw.TextOverflow.span,
              textAlign: switch (style) {
                LineStyle.center => pw.TextAlign.center,
                LineStyle.right => pw.TextAlign.right,
                LineStyle.justify => pw.TextAlign.justify,
                _ => pw.TextAlign.left,
              },
              text: pw.TextSpan(
                style: pw.TextStyle(
                  fontSize: size,
                  lineSpacing: 1.5,
                  fontWeight: heading ? pw.FontWeight.bold : null,
                  fontStyle: style == LineStyle.quote
                      ? pw.FontStyle.italic
                      : null,
                ),
                children: [for (final run in line) _span(run, size)],
              ),
            );
            final length = line.fold<int>(0, (n, r) => n + r.text.length);
            widgets.add(
              _Piece(
                pw.Padding(
                  padding: const pw.EdgeInsets.only(bottom: 2),
                  child: style == LineStyle.quote
                      ? pw.Container(
                          padding: const pw.EdgeInsets.only(left: 6),
                          decoration: const pw.BoxDecoration(
                            border: pw.Border(
                              left: pw.BorderSide(
                                color: PdfColor.fromInt(0xFFBDBDBD),
                                width: 2,
                              ),
                            ),
                          ),
                          child: paragraph,
                        )
                      : paragraph,
                ),
                small: length < 700,
              ),
            );
          }
          widgets.add(_Piece(pw.SizedBox(height: 3)));
        case DividerBlock():
          widgets.add(_Piece(pw.Divider(height: 8, thickness: 0.5)));
        case ImageBlock(:final url):
          if (withPictures && images[url] != null) {
            widgets.add(_Piece(_picture(images[url]!)));
          }
        case OcclusionBlock(:final url):
          if (withPictures && images[url] != null) {
            widgets.add(_Piece(_picture(images[url]!)));
          }
        case TableBlock(:final rows, :final hasHeader):
          if (rows.isEmpty) break;
          final columns = rows.fold<int>(
            0,
            (n, r) => r.length > n ? r.length : n,
          );
          widgets.add(
            _Piece(
              small: rows.length <= 6,
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(vertical: 4),
                child: pw.Table(
                  border: pw.TableBorder.all(
                    color: const PdfColor.fromInt(0xFFBDBDBD),
                    width: 0.5,
                  ),
                  children: [
                    for (var r = 0; r < rows.length; r++)
                      pw.TableRow(
                        decoration: hasHeader && r == 0
                            ? const pw.BoxDecoration(
                                color: PdfColor.fromInt(0xFFE8EAF6),
                              )
                            : null,
                        repeat: hasHeader && r == 0,
                        children: [
                          for (var c = 0; c < columns; c++)
                            pw.Padding(
                              padding: const pw.EdgeInsets.all(4),
                              child: pw.RichText(
                                text: pw.TextSpan(
                                  style: pw.TextStyle(
                                    fontSize: fontSize - 1,
                                    fontWeight: hasHeader && r == 0
                                        ? pw.FontWeight.bold
                                        : null,
                                  ),
                                  children: [
                                    if (c < rows[r].length)
                                      for (final run in rows[r][c].runs)
                                        _span(run, fontSize - 1),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          );
      }
    }
    return widgets;
  }

  /// The runs of a paragraph split into its lines.
  static List<List<StyledRun>> _lines(List<StyledRun> runs) {
    final lines = <List<StyledRun>>[[]];
    for (final run in runs) {
      final parts = run.text.split('\n');
      for (var i = 0; i < parts.length; i++) {
        if (i > 0) lines.add([]);
        if (parts[i].isNotEmpty) lines.last.add(run.withText(parts[i]));
      }
    }
    return lines;
  }

  static bool _blank(List<StyledRun> line) =>
      line.every((run) => run.text.trim().isEmpty);

  /// One stretch of formatted text.
  pw.TextSpan _span(StyledRun run, double base) {
    final raised = run.script != Script.normal;
    final size = run.size != null ? base * run.size! / 16 : base;
    return pw.TextSpan(
      text: run.text,
      baseline: switch (run.script) {
        Script.superscript => size * 0.35,
        Script.subscript => -size * 0.15,
        Script.normal => 0,
      },
      style: pw.TextStyle(
        fontSize: raised ? size * 0.7 : size,
        fontWeight: run.bold ? pw.FontWeight.bold : null,
        fontStyle: run.italic ? pw.FontStyle.italic : null,
        decoration: run.underline
            ? pw.TextDecoration.underline
            : run.strike
            ? pw.TextDecoration.lineThrough
            : null,
        color: run.color != null ? PdfColor.fromInt(run.color!) : null,
        background: run.background != null
            ? pw.BoxDecoration(color: PdfColor.fromInt(run.background!))
            : null,
      ),
    );
  }

  Future<void> sharePdf(Uint8List pdfBytes, String filename) async {
    await Printing.sharePdf(bytes: pdfBytes, filename: '$filename.pdf');
  }

  Future<void> printPdf(Uint8List pdfBytes) async {
    await Printing.layoutPdf(onLayout: (format) async => pdfBytes);
  }
}

/// A safe file name from an OSCE name.
String pdfFileName(String name) {
  final cleaned = name
      .replaceAll(RegExp(r'[^\w\s-]', unicode: true), '')
      .trim()
      .replaceAll(RegExp(r'\s+'), '_');
  return cleaned.isEmpty ? 'OSCE' : cleaned;
}

/// A pack's (or another group's) part of the highlights PDF.
class HighlightPdfSection {
  final String title;
  final List<HighlightPdfCard> cards;

  const HighlightPdfSection(this.title, this.cards);
}

/// A card's question and the passages highlighted on it.
class HighlightPdfCard {
  final String question;
  final List<String> passages;

  /// The card's pictures and figures, shown under the passages when the
  /// student asked for them.
  final List<String> pictureUrls;

  const HighlightPdfCard(
    this.question,
    this.passages, {
    this.pictureUrls = const [],
  });
}

/// A card as it goes into a card set PDF.
class PrintCard {
  final String question;
  final String answer;
  final String questionImageUrl;
  final String answerImageUrl;
  final String packName;

  const PrintCard({
    required this.question,
    required this.answer,
    this.questionImageUrl = '',
    this.answerImageUrl = '',
    this.packName = '',
  });

  static final _cloze = RegExp(r'\{([^}]*)\}');

  bool get isCloze => _cloze.hasMatch(question);

  /// The question, with cloze gaps shown as [ ... ].
  String get printedQuestion =>
      question.replaceAllMapped(_cloze, (_) => '[ ... ]');

  /// The answer; for a cloze card, the question with the gaps filled in
  /// (in bold) and then any extra explanation.
  String get printedAnswer {
    if (!isCloze) return answer;
    final filled = question.replaceAllMapped(_cloze, (m) => '**${m[1]}**');
    return answer.trim().isEmpty ? filled : '$filled\n\n$answer';
  }

  /// Every picture: the card's own and those in its text.
  List<String> get pictureUrls => [
    if (questionImageUrl.isNotEmpty) questionImageUrl,
    if (answerImageUrl.isNotEmpty) answerImageUrl,
    for (final text in [question, answer])
      for (final block in parseCardMarkup(text))
        if (block case ImageBlock(:final url))
          url
        else if (block case OcclusionBlock(:final url))
          url,
  ];

  factory PrintCard.fromJson(Map json) => PrintCard(
    question: '${json['question'] ?? ''}',
    answer: '${json['answer'] ?? ''}',
    questionImageUrl: '${json['questionImageUrl'] ?? ''}',
    answerImageUrl: '${json['answerImageUrl'] ?? ''}',
    packName: '${json['packName'] ?? ''}',
  );
}

/// A part of a card in the PDF; [small] parts are kept on the same page as
/// the heading above them.
class _Piece {
  final pw.Widget widget;
  final bool small;

  const _Piece(this.widget, {this.small = true});
}
