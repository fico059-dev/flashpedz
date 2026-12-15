import 'package:flashcards/data/services/offline/offline_downloads.dart';
import 'package:flashcards/data/services/offline/offline_mode.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

/// The packs and exams downloaded for offline study.
class OfflineDownloadsPage extends StatefulWidget {
  const OfflineDownloadsPage({super.key});

  @override
  State<OfflineDownloadsPage> createState() => _OfflineDownloadsPageState();
}

class _OfflineDownloadsPageState extends State<OfflineDownloadsPage> {
  @override
  void initState() {
    super.initState();
    context.read<OfflineDownloads>().load();
  }

  @override
  Widget build(BuildContext context) {
    final downloads = context.watch<OfflineDownloads>();
    final theme = Theme.of(context);
    final items = downloads.items;
    return Scaffold(
      appBar: AppBar(title: const Text('Offline downloads')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Packs and exams you downloaded can be studied without internet. '
            'Your answers are saved on this device and sent when you are '
            'back online. To download, open a pack (Download for offline) or '
            'an exam\'s ⋮ menu.',
            style: theme.textTheme.bodyMedium,
          ),
          ValueListenableBuilder<bool>(
            valueListenable: OfflineMode.instance,
            builder: (context, offline, _) => offline
                ? Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      'You are offline now.',
                      style: theme.textTheme.titleSmall,
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          const SizedBox(height: 12),
          if (items.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 32),
              child: Center(child: Text('Nothing downloaded yet.')),
            ),
          for (final item in items)
            Card(
              child: ListTile(
                leading: Icon(
                  item.kind == OfflineKind.pack
                      ? Icons.folder_outlined
                      : Icons.quiz_outlined,
                ),
                title: Text(item.name),
                subtitle: Text(
                  '${item.kind == OfflineKind.pack ? 'Pack' : 'Exam'} · '
                  '${item.cards} cards'
                  '${item.pictures > 0 ? ' · ${item.pictures} pictures' : ''}'
                  ' · ${DateFormat('d MMM, HH:mm').format(item.downloadedAt)}',
                ),
                trailing: IconButton(
                  tooltip: 'Remove download',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => downloads.remove(item),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A strip saying the device is offline (phones and tablets).
class OfflineBanner extends StatelessWidget {
  const OfflineBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ValueListenableBuilder<bool>(
      valueListenable: OfflineMode.instance,
      builder: (context, offline, _) => AnimatedSize(
        duration: const Duration(milliseconds: 200),
        child: offline
            ? Material(
                color: colors.inverseSurface,
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 6,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.cloud_off,
                          size: 18,
                          color: colors.onInverseSurface,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Offline: downloaded packs and exams work; '
                            'answers sync when you are back online.',
                            style: TextStyle(color: colors.onInverseSurface),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            : const SizedBox(width: double.infinity),
      ),
    );
  }
}
