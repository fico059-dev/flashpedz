import 'package:flashcards/bloc/profile/profile_reader/profile_reader_cubit.dart';
import 'package:flashcards/bloc/profile/profile_reader/profile_reader_state.dart';
import 'package:flashcards/data/services/ai/study_assistant_api.dart';
import 'package:flashcards/data/services/app_update/app_update_service.dart';
import 'package:flashcards/domain/models/profile/profile.dart';
import 'package:flashcards/ui/theme/theme_extensions.dart';
import 'package:flashcards/utils/firebase_error_mapper.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:provider/provider.dart';

/// Whether the AI assistant is open to every signed-in user, as the admins
/// set it (admins may always use it). Read from the server now and then.
class StudyAssistantAccess {
  StudyAssistantAccess._();

  static final forEveryone = ValueNotifier<bool>(false);
  static DateTime? _readAt;

  /// Reads the setting again when it is older than a few minutes.
  static Future<void> refresh({bool force = false}) async {
    final at = _readAt;
    if (!force &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 5)) {
      return;
    }
    _readAt = DateTime.now();
    try {
      forEveryone.value = await AppUpdateService.assistantForEveryone();
    } catch (_) {
      _readAt = null;
    }
  }
}

/// Whether this user may use the AI assistant: admins always, others when
/// it is open to everyone ([StudyAssistantAccess]).
bool canUseStudyAssistant(BuildContext context, {bool listen = true}) {
  StudyAssistantAccess.refresh();
  bool isAdmin;
  try {
    if (listen) {
      isAdmin = context.select<ProfileReaderCubit, bool>((cubit) {
        final state = cubit.state;
        return state is ProfileReaderIsLoaded && state.profile.isAdmin;
      });
    } else {
      final state = context.read<ProfileReaderCubit>().state;
      isAdmin = state is ProfileReaderIsLoaded && state.profile.isAdmin;
    }
  } on ProviderNotFoundException {
    isAdmin = false;
  }
  return isAdmin || StudyAssistantAccess.forEveryone.value;
}

/// Opens the assistant. With [cardId] it explains that card, starting
/// with [question] when given.
Future<void> openStudyAssistant(
  BuildContext context, {
  String? cardId,
  String? question,
  void Function(SavedExam exam)? onExamSaved,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => StudyAssistantPage(
        cardId: cardId,
        initialQuestion: question,
        onExamSaved: onExamSaved,
      ),
    ),
  );
}

/// Chat with the AI study assistant: builds exams from the card bank and
/// explains cards.
class StudyAssistantPage extends StatefulWidget {
  /// The card being studied, to explain.
  final String? cardId;

  /// Sent as soon as the page opens.
  final String? initialQuestion;

  /// Called after an exam is saved (e.g. to open it), once the page has
  /// closed. Without it the page stays open and says where the exam is.
  final void Function(SavedExam exam)? onExamSaved;

  final StudyAssistantApi api;

  const StudyAssistantPage({
    super.key,
    this.cardId,
    this.initialQuestion,
    this.onExamSaved,
    this.api = const StudyAssistantApi(),
  });

  @override
  State<StudyAssistantPage> createState() => _StudyAssistantPageState();
}

class _StudyAssistantPageState extends State<StudyAssistantPage> {
  final _messages = <AssistantMessage>[];
  final _input = TextEditingController();
  final _scroll = ScrollController();
  bool _waiting = false;
  String? _error;
  bool _saving = false;
  int? _used;
  int? _limit;

  bool get _aboutCard => widget.cardId != null;

  @override
  void initState() {
    super.initState();
    final question = widget.initialQuestion;
    if (question != null && question.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _send(question));
    }
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _send(String text) async {
    final question = text.trim();
    if (question.isEmpty || _waiting) return;
    setState(() {
      _messages.add(AssistantMessage(fromUser: true, text: question));
      _input.clear();
      _error = null;
      _waiting = true;
    });
    _scrollDown();
    await _ask();
  }

  Future<void> _ask() async {
    try {
      final answer = await widget.api.ask(
        List.of(_messages),
        cardId: widget.cardId,
      );
      if (!mounted) return;
      setState(() {
        _messages.add(
          AssistantMessage(
            fromUser: false,
            text: answer.reply,
            proposal: answer.proposal,
          ),
        );
        _used = answer.used;
        _limit = answer.limit;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = extractErrorMessage(error));
    } finally {
      if (mounted) setState(() => _waiting = false);
    }
    _scrollDown();
  }

  void _retry() {
    setState(() {
      _error = null;
      _waiting = true;
    });
    _ask();
  }

  void _scrollDown() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _start(ExamProposal proposal) async {
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final exam = await widget.api.createExam(proposal);
      if (!mounted) return;
      final onSaved = widget.onExamSaved;
      if (onSaved == null) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              'Saved "${exam.name}" (${exam.cardCount} cards) in your exams',
            ),
          ),
        );
        return;
      }
      Navigator.of(context).pop();
      onSaved(exam);
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text("Couldn't save: ${extractErrorMessage(error)}")),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final used = _used;
    final limit = _limit;
    return Scaffold(
      appBar: AppBar(
        title: Text(_aboutCard ? 'Explain with AI' : 'AI study assistant'),
        bottom: used != null && limit != null && limit > 0
            ? PreferredSize(
                preferredSize: const Size.fromHeight(20),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    '$used of $limit questions used today',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              )
            : null,
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: _messages.isEmpty && !_waiting
                  ? _Intro(aboutCard: _aboutCard, onPick: _send)
                  : ListView(
                      controller: _scroll,
                      padding: const EdgeInsets.all(12),
                      children: [
                        for (final message in _messages)
                          _Bubble(
                            message: message,
                            saving: _saving,
                            onStart: _start,
                          ),
                        if (_waiting) const _Thinking(),
                        if (_error != null)
                          _ErrorBox(message: _error!, onRetry: _retry),
                      ],
                    ),
            ),
            _InputBar(
              controller: _input,
              enabled: !_waiting,
              hint: _aboutCard
                  ? 'Ask about this card…'
                  : 'e.g. Make an exam on thyroid disorders',
              onSend: () => _send(_input.text),
            ),
          ],
        ),
      ),
    );
  }
}

class _Intro extends StatelessWidget {
  final bool aboutCard;
  final ValueChanged<String> onPick;

  const _Intro({required this.aboutCard, required this.onPick});

  @override
  Widget build(BuildContext context) {
    final examples = aboutCard
        ? const [
            'Explain this card',
            'Why are the other options wrong?',
            'Give me a way to remember this',
          ]
        : const [
            'Make an exam on thyroid disorders',
            'Make an exam of the sepsis cards I got wrong',
            'Make an exam of my due cards on neonatal jaundice',
            'Explain the difference between TTN and RDS',
          ];
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Icon(Icons.auto_awesome, size: 40, color: context.colors.primary),
        const SizedBox(height: 12),
        Text(
          aboutCard
              ? 'Ask anything about this card.'
              : 'Ask for an exam on any subject, or for an explanation.',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 6),
        Text(
          'AI can make mistakes. Check important facts.',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 20),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final example in examples)
              ActionChip(
                label: Text(example),
                onPressed: () => onPick(example),
              ),
          ],
        ),
      ],
    );
  }
}

class _Bubble extends StatelessWidget {
  final AssistantMessage message;
  final bool saving;
  final ValueChanged<ExamProposal> onStart;

  const _Bubble({
    required this.message,
    required this.saving,
    required this.onStart,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final mine = message.fromUser;
    final proposal = message.proposal;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.85,
        ),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 5),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: mine
                ? colors.primaryContainer
                : colors.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              GestureDetector(
                onLongPress: () {
                  Clipboard.setData(ClipboardData(text: message.text));
                  ScaffoldMessenger.of(
                    context,
                  ).showSnackBar(const SnackBar(content: Text('Copied')));
                },
                child: SelectableText.rich(
                  assistantText(
                    message.text,
                    Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: mine ? colors.onPrimaryContainer : null,
                    ),
                  ),
                ),
              ),
              if (proposal != null) ...[
                const SizedBox(height: 10),
                Card(
                  margin: EdgeInsets.zero,
                  child: ListTile(
                    leading: const Icon(Icons.quiz_outlined),
                    title: Text(proposal.name),
                    subtitle: Text(
                      '${proposal.cardIds.length} '
                      '${proposal.cardIds.length == 1 ? 'card' : 'cards'}',
                    ),
                    trailing: FilledButton(
                      onPressed: saving ? null : () => onStart(proposal),
                      child: saving
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Start'),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The assistant's text with its light formatting: **bold**, and lines
/// starting with "- " shown as bullets.
TextSpan assistantText(String text, TextStyle? style) {
  final spans = <InlineSpan>[];
  final lines = text.split('\n');
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i];
    final bullet = RegExp(r'^\s*[-*•]\s+').firstMatch(line);
    if (bullet != null) line = '•  ${line.substring(bullet.end)}';
    final heading = RegExp(r'^\s*#{1,6}\s+').firstMatch(line);
    if (heading != null) {
      spans.add(
        TextSpan(
          text: line.substring(heading.end).replaceAll('**', ''),
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
      );
    } else {
      final parts = line.split('**');
      // An odd number of "**": the last one is not a pair, shown as is.
      final unpaired = parts.length.isEven;
      for (var p = 0; p < parts.length; p++) {
        if (parts[p].isEmpty) continue;
        final last = p == parts.length - 1;
        final bold = p.isOdd && !(unpaired && last);
        spans.add(
          TextSpan(
            text: p.isOdd && !bold ? '**${parts[p]}' : parts[p],
            style: bold ? const TextStyle(fontWeight: FontWeight.bold) : null,
          ),
        );
      }
    }
    if (i < lines.length - 1) spans.add(const TextSpan(text: '\n'));
  }
  return TextSpan(style: style, children: spans);
}

class _Thinking extends StatelessWidget {
  const _Thinking();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          SizedBox(width: 10),
          Flexible(
            child: Text('Thinking… (building an exam can take a minute)'),
          ),
        ],
      ),
    );
  }
}

class _ErrorBox extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const _ErrorBox({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Card(
      color: context.colors.errorContainer,
      child: ListTile(
        leading: Icon(Icons.error_outline, color: context.colors.error),
        title: Text(message),
        trailing: TextButton(onPressed: onRetry, child: const Text('Retry')),
      ),
    );
  }
}

class _InputBar extends StatelessWidget {
  final TextEditingController controller;
  final bool enabled;
  final String hint;
  final VoidCallback onSend;

  const _InputBar({
    required this.controller,
    required this.enabled,
    required this.hint,
    required this.onSend,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 8, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              controller: controller,
              minLines: 1,
              maxLines: 5,
              textInputAction: TextInputAction.send,
              onSubmitted: enabled ? (_) => onSend() : null,
              decoration: InputDecoration(
                hintText: hint,
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton.filled(
            tooltip: 'Send',
            onPressed: enabled ? onSend : null,
            icon: const Icon(Icons.send),
          ),
        ],
      ),
    );
  }
}
