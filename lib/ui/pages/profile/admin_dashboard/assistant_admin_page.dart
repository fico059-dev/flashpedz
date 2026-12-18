import 'package:flashcards/data/services/app_update/app_update_service.dart';
import 'package:flashcards/ui/pages/ai/study_assistant_page.dart';
import 'package:flashcards/utils/firebase_error_mapper.dart';
import 'package:flutter/material.dart';

/// Lets an admin open the AI study assistant to every user, or limit it to
/// admins (e.g. if it costs too much).
class AssistantAdminPage extends StatefulWidget {
  /// Reads and saves the setting (the server, unless replaced in tests).
  final Future<bool> Function() read;
  final Future<void> Function(bool everyone) save;

  const AssistantAdminPage({
    super.key,
    this.read = AppUpdateService.assistantForEveryone,
    this.save = AppUpdateService.setAssistantForEveryone,
  });

  @override
  State<AssistantAdminPage> createState() => _AssistantAdminPageState();
}

class _AssistantAdminPageState extends State<AssistantAdminPage> {
  bool? _everyone;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final everyone = await widget.read();
      if (mounted) setState(() => _everyone = everyone);
    } catch (error) {
      if (mounted) setState(() => _error = extractErrorMessage(error));
    }
  }

  Future<void> _set(bool everyone) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.save(everyone);
      StudyAssistantAccess.forEveryone.value = everyone;
      if (mounted) setState(() => _everyone = everyone);
    } catch (error) {
      if (mounted) setState(() => _error = extractErrorMessage(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final everyone = _everyone;
    return Scaffold(
      appBar: AppBar(title: const Text('AI study assistant')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (everyone == null && _error == null)
            const Center(child: CircularProgressIndicator())
          else
            SwitchListTile(
              title: const Text('Open to all users'),
              subtitle: Text(
                everyone == true
                    ? 'Every signed-in user can ask the AI.'
                    : 'Only admins can ask the AI.',
              ),
              value: everyone == true,
              onChanged: _saving || everyone == null ? null : _set,
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(
                _error!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          const SizedBox(height: 12),
          Text(
            'Each user can ask 20 questions a day. Users without a '
            'subscription only get free cards. Turning this off takes '
            'effect within a few minutes. See what it costs at '
            'platform.claude.com → Usage.',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}
