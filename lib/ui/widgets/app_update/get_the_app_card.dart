import 'package:flashcards/data/services/app_update/app_update_service.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

/// On the website: buttons to get FlashPedz on a phone or tablet (App Store
/// and Android APK), with the links an admin set.
class GetTheAppCard extends StatefulWidget {
  final AppUpdateService? service;

  /// Opens a link; replaced in tests.
  final Future<void> Function(String url)? onOpen;

  const GetTheAppCard({super.key, this.service, this.onOpen});

  @override
  State<GetTheAppCard> createState() => _GetTheAppCardState();
}

class _GetTheAppCardState extends State<GetTheAppCard> {
  late final Future<AppLinks> _links = () async {
    try {
      return await (widget.service ?? AppUpdateService()).links();
    } catch (_) {
      return const AppLinks();
    }
  }();

  Future<void> _open(String url) async {
    final open = widget.onOpen;
    if (open != null) return open(url);
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return FutureBuilder<AppLinks>(
      future: _links,
      builder: (context, snapshot) {
        final links = snapshot.data;
        if (links == null) return const SizedBox.shrink();
        return Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 10,
              children: [
                Row(
                  children: [
                    Icon(Icons.phone_iphone, color: theme.colorScheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Get FlashPedz on your phone or tablet',
                        style: theme.textTheme.titleSmall,
                      ),
                    ),
                  ],
                ),
                Text(
                  'Study anywhere with the app. Your progress stays in sync '
                  'with the website.',
                  style: theme.textTheme.bodySmall,
                ),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    if (links.iosUrl case final url?)
                      FilledButton.icon(
                        onPressed: () => _open(url),
                        icon: const Icon(Icons.apple),
                        label: const Text('iPhone & iPad (App Store)'),
                      ),
                    FilledButton.tonalIcon(
                      onPressed: () => _open(links.apkUrl),
                      icon: const Icon(Icons.android),
                      label: const Text('Android (APK)'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
