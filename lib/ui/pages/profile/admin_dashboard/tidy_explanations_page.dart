import 'dart:async';

import 'package:flashcards/data/services/ai/tidy_api.dart';
import 'package:flashcards/ui/widgets/flashcard/card_content.dart';
import 'package:flashcards/utils/firebase_error_mapper.dart';
import 'package:flutter/material.dart';

/// Admin: tidies card explanations with the AI. Preview a few cards, run a
/// whole pack (in the background, usually under an hour), review the
/// rewrites, apply them, and undo if needed.
class TidyExplanationsPage extends StatefulWidget {
  final TidyApi? api;

  const TidyExplanationsPage({super.key, this.api});

  @override
  State<TidyExplanationsPage> createState() => _TidyExplanationsPageState();
}

class _TidyExplanationsPageState extends State<TidyExplanationsPage> {
  late final TidyApi _api = widget.api ?? TidyApi();

  List<TidyPack>? _packs;
  TidyPack? _pack;
  bool _all = false;

  /// The paid AI rewrite instead of the free cleanup.
  bool _ai = false;
  TidyOverview? _overview;
  bool _busy = false;
  String? _busyText;
  String? _error;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadPacks());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _run(String text, Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _busyText = text;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _error = extractErrorMessage(error));
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyText = null;
        });
      }
    }
  }

  Future<void> _loadPacks() => _run('Loading packs…', () async {
    final packs = await _api.packs();
    if (mounted) setState(() => _packs = packs);
  });

  Future<void> _loadOverview({bool quiet = false}) async {
    final pack = _pack;
    if (pack == null) return;
    Future<void> load() async {
      final overview = await _api.overview(pack.id, all: _all, ai: _ai);
      if (!mounted || _pack?.id != pack.id) return;
      setState(() => _overview = overview);
      _schedulePoll();
    }

    if (quiet) {
      try {
        await load();
      } catch (_) {}
    } else {
      await _run('Counting cards…', load);
    }
  }

  /// While a run is going, its progress is checked every minute.
  void _schedulePoll() {
    _poll?.cancel();
    final running = _overview?.jobs.where((j) => j.isRunning).toList() ?? [];
    if (running.isEmpty) return;
    _poll = Timer.periodic(const Duration(minutes: 1), (_) async {
      for (final job in running) {
        try {
          await _api.check(job.id);
        } catch (_) {}
      }
      await _loadOverview(quiet: true);
    });
  }

  Future<void> _preview() =>
      _run(_ai ? 'The AI is tidying 3 cards…' : 'Tidying 3 cards…', () async {
        final cards = await _api.preview(_pack!.id, all: _all, ai: _ai);
        if (!mounted) return;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => _CardsPage(title: 'Preview', cards: cards),
          ),
        );
      });

  Future<void> _start() async {
    final overview = _overview!;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Tidy the whole pack?'),
        content: Text(
          _ai
              ? 'The AI will rewrite ${overview.toTidy} explanations in '
                    '"${_pack!.name}". It usually takes under an hour (at '
                    'most a day). Estimated cost: about '
                    '\$${overview.estimateUsd.toStringAsFixed(0)} on your '
                    'Claude API account.\n\nNothing changes on the cards '
                    'until you review the results and tap Apply.'
              : '${overview.toTidy} explanations in "${_pack!.name}" will '
                    'be tidied now (free, no AI). Nothing changes on the '
                    'cards until you review the results and tap Apply.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Start'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _run(
      _ai ? 'Sending the cards to the AI…' : 'Tidying the cards…',
      () async {
        await _api.start(_pack!.id, all: _all, ai: _ai);
        await _loadOverview(quiet: true);
      },
    );
  }

  Future<void> _check(TidyJob job) => _run('Checking…', () async {
    await _api.check(job.id);
    await _loadOverview(quiet: true);
  });

  Future<void> _repeat(
    TidyJob job,
    Future<TidyStep> Function(String) step,
    String verb,
  ) async {
    var done = 0;
    var changed = 0;
    await _run('$verb…', () async {
      while (true) {
        final result = await step(job.id);
        done += result.done;
        changed += result.changed;
        if (mounted) setState(() => _busyText = '$verb… $done cards');
        if (result.remaining == 0 || result.done + result.changed == 0) {
          break;
        }
      }
      await _loadOverview(quiet: true);
    });
    if (!mounted || _error != null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '$verb $done cards.'
          '${changed > 0 ? ' $changed were edited meanwhile and left as they are.' : ''}',
        ),
      ),
    );
  }

  Future<void> _apply(TidyJob job) async {
    final ok = await _confirm(
      'Apply ${job.count('ready')} tidied explanations?',
      'The cards (and the students\' copies) get the new text. The old text '
          'is kept, so you can undo this run later.',
    );
    if (ok) await _repeat(job, _api.apply, 'Applied');
  }

  Future<void> _undo(TidyJob job) async {
    final ok = await _confirm(
      'Undo this run?',
      'The ${job.count('applied')} cards it changed get their old '
          'explanation back. Cards edited since are left alone.',
    );
    if (ok) await _repeat(job, _api.undo, 'Restored');
  }

  Future<bool> _confirm(String title, String text) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(text),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Yes'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _review(TidyJob job) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _ReviewPage(api: _api, job: job),
      ),
    );
    await _loadOverview(quiet: true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final overview = _overview;
    final running = overview?.jobs.any((j) => j.isRunning) ?? false;
    return Scaffold(
      appBar: AppBar(title: const Text('Tidy explanations (AI)')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Reorganizes each explanation: removes repeated text and filler, '
            'puts it in a clear order (answer, explanation, why the others '
            'are wrong, key facts, source) with bold headings and bullets. '
            'Facts and numbers are kept; each card is checked before you '
            'apply it, and a run can be undone.',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 12),
          SegmentedButton<bool>(
            key: const Key('tidyMethod'),
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: false,
                icon: Icon(Icons.cleaning_services_outlined),
                label: Text('Free cleanup'),
              ),
              ButtonSegment(
                value: true,
                icon: Icon(Icons.auto_awesome_outlined),
                label: Text('AI rewrite (paid)'),
              ),
            ],
            selected: {_ai},
            onSelectionChanged: _busy
                ? null
                : (s) {
                    setState(() {
                      _ai = s.first;
                      _overview = null;
                    });
                    _loadOverview();
                  },
          ),
          const SizedBox(height: 6),
          Text(
            _ai
                ? 'Claude rewrites each card (also builds tables and lays out '
                      'equations). Paid on your Claude API account.'
                : 'Instant and free: works on the bank\'s AI layout (Topic, '
                      'Key clues, Reasoning, Official answer…). Doesn\'t '
                      'build new tables.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          if (_packs != null)
            DropdownMenu<TidyPack>(
              key: const Key('tidyPack'),
              expandedInsets: EdgeInsets.zero,
              label: const Text('Pack'),
              enableFilter: true,
              requestFocusOnTap: true,
              dropdownMenuEntries: [
                for (final pack in _packs!)
                  DropdownMenuEntry(value: pack, label: pack.name),
              ],
              onSelected: _busy
                  ? null
                  : (pack) {
                      setState(() {
                        _pack = pack;
                        _overview = null;
                      });
                      _loadOverview();
                    },
            ),
          if (_pack != null && _ai) ...[
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Only cards that need it'),
              subtitle: const Text(
                'AI layout with plain headings, repeated text or emoji. '
                'Turn off to tidy every card with an explanation.',
              ),
              value: !_all,
              onChanged: _busy
                  ? null
                  : (only) {
                      setState(() => _all = !only);
                      _loadOverview();
                    },
            ),
          ],
          if (overview != null) ...[
            const SizedBox(height: 8),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${overview.toTidy} of ${overview.total} cards to tidy',
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _ai
                          ? 'Estimated cost: about '
                                '\$${overview.estimateUsd.toStringAsFixed(overview.estimateUsd < 10 ? 2 : 0)} '
                                '(batch price).'
                          : 'Free (no AI).',
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          key: const Key('tidyPreview'),
                          onPressed: _busy || overview.toTidy == 0
                              ? null
                              : _preview,
                          icon: const Icon(Icons.visibility_outlined),
                          label: const Text('Preview 3 cards'),
                        ),
                        FilledButton.icon(
                          key: const Key('tidyStart'),
                          onPressed: _busy || overview.toTidy == 0 || running
                              ? null
                              : _start,
                          icon: const Icon(Icons.auto_awesome),
                          label: Text('Tidy ${overview.toTidy} cards'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (_busy) ...[
            const SizedBox(height: 16),
            const LinearProgressIndicator(),
            if (_busyText != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_busyText!),
              ),
          ],
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                _error!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          if (overview != null && overview.jobs.isNotEmpty) ...[
            const SizedBox(height: 20),
            Text('Runs', style: theme.textTheme.titleMedium),
            for (final job in overview.jobs)
              _JobCard(
                job: job,
                busy: _busy,
                onCheck: () => _check(job),
                onReview: () => _review(job),
                onApply: () => _apply(job),
                onUndo: () => _undo(job),
              ),
          ],
        ],
      ),
    );
  }
}

class _JobCard extends StatelessWidget {
  final TidyJob job;
  final bool busy;
  final VoidCallback onCheck;
  final VoidCallback onReview;
  final VoidCallback onApply;
  final VoidCallback onUndo;

  const _JobCard({
    required this.job,
    required this.busy,
    required this.onCheck,
    required this.onReview,
    required this.onApply,
    required this.onUndo,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final date = job.created;
    final status = job.isRunning
        ? 'The AI is working'
              '${job.progress != null ? ' (${job.progress} of ${job.total} done)' : ''}'
              '. This page checks every minute.'
        : [
            if (job.count('ready') > 0) '${job.count('ready')} ready',
            if (job.count('flagged') > 0) '${job.count('flagged')} need a look',
            if (job.count('applied') > 0) '${job.count('applied')} applied',
            if (job.count('skipped') > 0) '${job.count('skipped')} skipped',
            if (job.count('failed') > 0) '${job.count('failed')} failed',
            if (job.count('undone') > 0) '${job.count('undone')} undone',
            if (job.count('changed') > 0)
              '${job.count('changed')} edited meanwhile',
          ].join(' · ');
    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${job.mode == 'rules' ? 'Free cleanup' : 'AI rewrite'} · '
              '${job.total} cards'
              '${date != null ? ' · ${date.day}/${date.month}/${date.year}' : ''}',
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 4),
            Text(status),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (job.isRunning)
                  OutlinedButton(
                    onPressed: busy ? null : onCheck,
                    child: const Text('Check now'),
                  ),
                if (job.isReady)
                  OutlinedButton.icon(
                    key: Key('tidyReview-${job.id}'),
                    onPressed: busy ? null : onReview,
                    icon: const Icon(Icons.rate_review_outlined),
                    label: const Text('Review'),
                  ),
                if (job.isReady && job.count('ready') > 0)
                  FilledButton(
                    key: Key('tidyApply-${job.id}'),
                    onPressed: busy ? null : onApply,
                    child: Text('Apply ${job.count('ready')} cards'),
                  ),
                if (job.isReady && job.count('applied') > 0)
                  TextButton.icon(
                    key: Key('tidyUndo-${job.id}'),
                    onPressed: busy ? null : onUndo,
                    icon: const Icon(Icons.undo),
                    label: const Text('Undo'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The drafts of a run, by state; each can be skipped or used.
class _ReviewPage extends StatefulWidget {
  final TidyApi api;
  final TidyJob job;

  const _ReviewPage({required this.api, required this.job});

  @override
  State<_ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends State<_ReviewPage> {
  static const _states = {
    'ready': 'Ready',
    'flagged': 'Need a look',
    'skipped': 'Skipped',
    'applied': 'Applied',
    'failed': 'Failed',
  };

  String _state = 'ready';
  final List<TidyCard> _cards = [];
  String? _next;
  bool _loading = false;
  bool _done = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.job.count('ready') == 0 && widget.job.count('flagged') > 0) {
      _state = 'flagged';
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load({bool more = false}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
      if (!more) {
        _cards.clear();
        _next = null;
        _done = false;
      }
    });
    try {
      final page = await widget.api.list(
        widget.job.id,
        _state,
        after: more ? _next : null,
      );
      if (!mounted) return;
      setState(() {
        _cards.addAll(page.cards);
        _next = page.next;
        _done = page.next == null;
      });
    } catch (error) {
      if (mounted) setState(() => _error = extractErrorMessage(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _set(TidyCard card, String state) async {
    try {
      await widget.api.setState(widget.job.id, card.id, state);
      if (mounted) setState(() => _cards.removeWhere((c) => c.id == card.id));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(extractErrorMessage(error))));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Review')),
      body: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(8),
            child: SegmentedButton<String>(
              showSelectedIcon: false,
              segments: [
                for (final e in _states.entries)
                  ButtonSegment(
                    value: e.key,
                    label: Text('${e.value} (${widget.job.count(e.key)})'),
                  ),
              ],
              selected: {_state},
              onSelectionChanged: (s) {
                setState(() => _state = s.first);
                _load();
              },
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          Expanded(
            child: NotificationListener<ScrollNotification>(
              onNotification: (n) {
                if (!_done && n.metrics.extentAfter < 600) _load(more: true);
                return false;
              },
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                itemCount: _cards.length + 1,
                itemBuilder: (context, i) {
                  if (i == _cards.length) {
                    return Padding(
                      padding: const EdgeInsets.all(24),
                      child: Center(
                        child: _loading
                            ? const CircularProgressIndicator()
                            : Text(_cards.isEmpty ? 'No cards here.' : ''),
                      ),
                    );
                  }
                  final card = _cards[i];
                  return _TidyCardView(
                    card: card,
                    actions: [
                      if (_state == 'ready')
                        TextButton.icon(
                          onPressed: () => _set(card, 'skipped'),
                          icon: const Icon(Icons.block),
                          label: const Text("Don't use"),
                        ),
                      if ((_state == 'flagged' || _state == 'skipped') &&
                          card.after.trim().isNotEmpty)
                        TextButton.icon(
                          onPressed: () => _set(card, 'ready'),
                          icon: const Icon(Icons.check),
                          label: const Text('Use it'),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Cards shown before/after, without actions (the preview).
class _CardsPage extends StatelessWidget {
  final String title;
  final List<TidyCard> cards;

  const _CardsPage({required this.title, required this.cards});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title)),
    body: ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Text(
          'Nothing was saved. Tap Before / After to compare.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        for (final card in cards) _TidyCardView(card: card),
      ],
    ),
  );
}

/// One card: its question, any warnings, and the explanation before or
/// after tidying.
class _TidyCardView extends StatefulWidget {
  final TidyCard card;
  final List<Widget> actions;

  const _TidyCardView({required this.card, this.actions = const []});

  @override
  State<_TidyCardView> createState() => _TidyCardViewState();
}

class _TidyCardViewState extends State<_TidyCardView> {
  bool _after = true;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final card = widget.card;
    final text = _after ? card.after : card.before;
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              card.question,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall,
            ),
            for (final problem in card.problems)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 18,
                      color: theme.colorScheme.error,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        problem,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            Row(
              children: [
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: false,
                      label: Text('Before (${card.before.length})'),
                    ),
                    ButtonSegment(
                      value: true,
                      label: Text('After (${card.after.length})'),
                    ),
                  ],
                  selected: {_after},
                  onSelectionChanged: (s) => setState(() => _after = s.first),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (text.trim().isEmpty)
              Text('(no rewrite)', style: theme.textTheme.bodySmall)
            else
              CardContent(text, style: theme.textTheme.bodyMedium),
            if (widget.actions.isNotEmpty)
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(children: widget.actions),
              ),
          ],
        ),
      ),
    );
  }
}
