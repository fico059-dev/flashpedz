import 'package:flashcards/data/services/offline/offline_downloads.dart';
import 'package:flashcards/utils/firebase_error_mapper.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// Downloads a pack or exam for offline study, with a progress dialog,
/// then says what was saved.
Future<OfflineItem?> downloadForOffline(
  BuildContext context, {
  required String name,
  required Future<OfflineItem> Function(
    OfflineDownloads downloads,
    DownloadProgress onProgress,
  )
  download,
}) async {
  final downloads = context.read<OfflineDownloads>();
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context, rootNavigator: true);
  final progress = ValueNotifier<(String, int, int)>(('Cards', 0, 0));
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text('Downloading "$name"'),
        content: ValueListenableBuilder<(String, int, int)>(
          valueListenable: progress,
          builder: (context, value, _) {
            final (step, done, total) = value;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                LinearProgressIndicator(
                  value: total == 0 ? null : done / total,
                ),
                Text(total == 0 ? '$step…' : '$step: $done of $total'),
              ],
            );
          },
        ),
      ),
    ),
  );
  OfflineItem? item;
  Object? error;
  try {
    item = await download(
      downloads,
      (step, done, total) => progress.value = (step, done, total),
    );
  } catch (e) {
    error = e;
  }
  navigator.pop();
  progress.dispose();
  messenger.showSnackBar(
    SnackBar(
      content: Text(
        item != null
            ? 'Saved for offline: ${item.cards} cards'
                  '${item.pictures > 0 ? ', ${item.pictures} pictures' : ''}. '
                  'Study it without internet; answers sync when you are '
                  'back online.'
            : "Couldn't download: ${extractErrorMessage(error!)}",
      ),
      duration: const Duration(seconds: 6),
    ),
  );
  return item;
}
