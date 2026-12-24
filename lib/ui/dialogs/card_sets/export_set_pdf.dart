import 'package:flashcards/data/repositories/card_sets/card_set_repository.dart';
import 'package:flashcards/data/services/local/pdf_export_service.dart';
import 'package:flashcards/utils/firebase_error_mapper.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// How a set is printed.
class SetPdfOptions {
  /// Questions first, answers on their own pages at the end.
  final bool answersAtEnd;
  final bool withPictures;

  const SetPdfOptions({this.answersAtEnd = false, this.withPictures = true});
}

/// Asks how to print the set, then makes the PDF and opens the share sheet
/// (downloads it on the website).
Future<void> exportSetPdf(BuildContext context, CardSet set) async {
  final repo = context.read<CardSetRepository>();
  final options = await showDialog<SetPdfOptions>(
    context: context,
    builder: (_) => _OptionsDialog(set: set),
  );
  if (options == null || !context.mounted) return;

  final messenger = ScaffoldMessenger.of(context);
  final progress = ValueNotifier<String>('Getting the cards…');
  final navigator = Navigator.of(context, rootNavigator: true);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(
          children: [
            const SizedBox.square(
              dimension: 28,
              child: CircularProgressIndicator(),
            ),
            const SizedBox(width: 20),
            Expanded(
              child: ValueListenableBuilder<String>(
                valueListenable: progress,
                builder: (_, text, _) => Text(text),
              ),
            ),
          ],
        ),
      ),
    ),
  );
  try {
    final data = await repo.printCards(set.id);
    if (data.cards.isEmpty) {
      throw Exception(
        data.hidden > 0
            ? 'The cards in this set need a subscription.'
            : 'This set has no cards yet.',
      );
    }
    progress.value = options.withPictures
        ? 'Making the PDF (with pictures)…'
        : 'Making the PDF…';
    final service = await PdfExportService.create(
      text: [
        for (final card in data.cards) ...[card.question, card.answer],
      ].join('\n'),
    );
    final bytes = await service.generateCardSetPdf(
      title: data.name,
      cards: data.cards,
      answersAtEnd: options.answersAtEnd,
      withPictures: options.withPictures,
      hiddenCount: data.hidden,
    );
    navigator.pop();
    await service.sharePdf(bytes, pdfFileName(data.name));
  } catch (error) {
    if (navigator.canPop()) navigator.pop();
    final message = error is Exception && '$error'.startsWith('Exception: ')
        ? '$error'.substring(11)
        : extractErrorMessage(error);
    messenger.showSnackBar(SnackBar(content: Text(message)));
  } finally {
    progress.dispose();
  }
}

class _OptionsDialog extends StatefulWidget {
  final CardSet set;

  const _OptionsDialog({required this.set});

  @override
  State<_OptionsDialog> createState() => _OptionsDialogState();
}

class _OptionsDialogState extends State<_OptionsDialog> {
  bool _answersAtEnd = false;
  bool _withPictures = true;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text('Export "${widget.set.name}" as PDF'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${widget.set.cardCount} cards, with their formatting.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            RadioGroup<bool>(
              groupValue: _answersAtEnd,
              onChanged: (v) => setState(() => _answersAtEnd = v ?? false),
              child: const Column(
                children: [
                  RadioListTile<bool>(
                    key: Key('setPdfInline'),
                    contentPadding: EdgeInsets.zero,
                    value: false,
                    title: Text('Answer under each question'),
                    subtitle: Text('For reading and revision'),
                  ),
                  RadioListTile<bool>(
                    key: Key('setPdfAtEnd'),
                    contentPadding: EdgeInsets.zero,
                    value: true,
                    title: Text('Answers at the end'),
                    subtitle: Text('Test yourself, then check'),
                  ),
                ],
              ),
            ),
            SwitchListTile(
              key: const Key('setPdfPictures'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Include pictures'),
              subtitle: const Text('Larger file, takes longer'),
              value: _withPictures,
              onChanged: (v) => setState(() => _withPictures = v),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          key: const Key('setPdfCreate'),
          onPressed: () => Navigator.of(context).pop(
            SetPdfOptions(
              answersAtEnd: _answersAtEnd,
              withPictures: _withPictures,
            ),
          ),
          icon: const Icon(Icons.picture_as_pdf_outlined),
          label: const Text('Create PDF'),
        ),
      ],
    );
  }
}
