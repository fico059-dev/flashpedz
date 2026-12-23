import 'package:flashcards/data/services/ai/tidy_api.dart';
import 'package:flashcards/ui/pages/profile/admin_dashboard/tidy_explanations_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _before =
    'Correct answer: A. Breast\nTopic\nMRSA\nExplanation\nThe breast is the '
    'most common site.\nReasoning\nThe breast is the most common site.';
const _after =
    '**Correct answer: A.** Breast\n\n**Explanation**\n• The **breast** is '
    'the most common site.\n\n| Lesion | Size |\n|---|---|\n| Pustule | '
    '<1 cm |\n| Abscess | ≥1 cm |';

class _FakeApi extends TidyApi {
  final calls = <String>[];
  TidyJob? job;
  int applySteps = 0;
  final skipped = <String>[];

  TidyJob _job(String status, Map<String, int> counts, {String mode = 'ai'}) =>
      TidyJob(
        id: 'j1',
        packName: 'NICU Bank',
        status: status,
        total: 3,
        counts: counts,
        estimateUsd: 0.05,
        created: DateTime(2026, 12, 23),
        mode: mode,
      );

  @override
  Future<List<TidyPack>> packs() async => const [
    TidyPack(id: 'p1', name: 'NICU Bank'),
    TidyPack(id: 'p2', name: 'Past exams'),
  ];

  @override
  Future<TidyOverview> overview(
    String packId, {
    bool all = false,
    bool ai = false,
  }) async {
    calls.add('overview $packId all=$all ai=$ai');
    return TidyOverview(
      total: 4,
      toTidy: all ? 4 : 3,
      estimateUsd: ai ? 0.05 : 0,
      jobs: [?job],
    );
  }

  @override
  Future<List<TidyCard>> preview(
    String packId, {
    bool all = false,
    bool ai = false,
    int count = 3,
  }) async {
    calls.add('preview $packId ai=$ai');
    return const [
      TidyCard(
        id: 'c1',
        question: 'Most common site of MRSA abscess?',
        before: _before,
        after: _after,
        problems: [],
      ),
    ];
  }

  @override
  Future<TidyJob> start(
    String packId, {
    bool all = false,
    bool ai = false,
  }) async {
    calls.add('start $packId ai=$ai');
    job = ai
        ? _job('running', const {})
        : _job('ready', const {'ready': 2, 'flagged': 1}, mode: 'rules');
    return job!;
  }

  @override
  Future<TidyJob> check(String jobId) async {
    calls.add('check');
    job = _job('ready', const {'ready': 2, 'flagged': 1});
    return job!;
  }

  @override
  Future<TidyPage> list(String jobId, String state, {String? after}) async {
    calls.add('list $state');
    if (state == 'ready') {
      return const TidyPage(
        cards: [
          TidyCard(
            id: 'c1',
            question: 'Q1',
            before: _before,
            after: _after,
            problems: [],
          ),
        ],
      );
    }
    if (state == 'flagged') {
      return const TidyPage(
        cards: [
          TidyCard(
            id: 'c2',
            question: 'Q2',
            before: 'Dose 0.05 mg/kg',
            after: 'Dose mg/kg',
            problems: ['Numbers missing: 0.05'],
          ),
        ],
      );
    }
    return const TidyPage(cards: []);
  }

  @override
  Future<void> setState(String jobId, String cardId, String state) async {
    calls.add('set $cardId $state');
    if (state == 'skipped') skipped.add(cardId);
  }

  @override
  Future<TidyStep> apply(String jobId) async {
    calls.add('apply');
    applySteps++;
    if (applySteps == 1) {
      return const TidyStep(done: 250, changed: 0, remaining: 10);
    }
    job = _job('ready', const {'applied': 259, 'changed': 1});
    return const TidyStep(done: 9, changed: 1, remaining: 0);
  }

  @override
  Future<TidyStep> undo(String jobId) async {
    calls.add('undo');
    job = _job('ready', const {'undone': 259, 'changed': 1});
    return const TidyStep(done: 259, changed: 0, remaining: 0);
  }
}

Future<void> _pickPack(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('tidyPack')));
  await tester.pumpAndSettle();
  await tester.tap(find.text('NICU Bank').last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('preview, run, review and apply a cleanup', (tester) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = _FakeApi();
    await tester.pumpWidget(MaterialApp(home: TidyExplanationsPage(api: api)));
    await tester.pumpAndSettle();

    await _pickPack(tester);
    expect(api.calls, contains('overview p1 all=false ai=false'));
    expect(find.text('Free (no AI).'), findsOneWidget);
    // The "only cards that need it" switch is for the AI rewrite.
    expect(find.text('Only cards that need it'), findsNothing);

    await tester.tap(find.text('AI rewrite (paid)'));
    await tester.pumpAndSettle();
    expect(api.calls, contains('overview p1 all=false ai=true'));
    expect(find.text('3 of 4 cards to tidy'), findsOneWidget);

    // Only messy cards → all cards.
    await tester.tap(find.text('Only cards that need it'));
    await tester.pumpAndSettle();
    expect(find.text('4 of 4 cards to tidy'), findsOneWidget);
    await tester.tap(find.text('Only cards that need it'));
    await tester.pumpAndSettle();

    // Preview shows the rewrite (with its table) and the original.
    await tester.tap(find.byKey(const Key('tidyPreview')));
    await tester.pumpAndSettle();
    expect(find.text('Preview'), findsOneWidget);
    expect(find.textContaining('Abscess'), findsOneWidget);
    await tester.tap(find.textContaining('Before ('));
    await tester.pumpAndSettle();
    expect(find.textContaining('Reasoning'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    // Start asks first.
    await tester.tap(find.byKey(const Key('tidyStart')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Nothing changes on the cards'), findsOneWidget);
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(api.calls, contains('start p1 ai=true'));
    expect(find.textContaining('The AI is working'), findsOneWidget);
    // A running pack can't be started again.
    expect(
      tester.widget<FilledButton>(find.byKey(const Key('tidyStart'))).onPressed,
      isNull,
    );

    await tester.tap(find.text('Check now'));
    await tester.pumpAndSettle();
    expect(find.textContaining('2 ready · 1 need a look'), findsOneWidget);

    // Review: skip a ready card, use a flagged one.
    await tester.tap(find.byKey(const Key('tidyReview-j1')));
    await tester.pumpAndSettle();
    expect(find.text('Q1'), findsOneWidget);
    await tester.tap(find.text("Don't use"));
    await tester.pumpAndSettle();
    expect(api.skipped, ['c1']);
    expect(find.text('Q1'), findsNothing);
    await tester.tap(find.textContaining('Need a look'));
    await tester.pumpAndSettle();
    expect(find.text('Numbers missing: 0.05'), findsOneWidget);
    await tester.tap(find.text('Use it'));
    await tester.pumpAndSettle();
    expect(api.calls, contains('set c2 ready'));
    await tester.pageBack();
    await tester.pumpAndSettle();

    // Apply runs until nothing is left.
    await tester.tap(find.byKey(const Key('tidyApply-j1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Yes'));
    await tester.pumpAndSettle();
    expect(api.calls.where((c) => c == 'apply').length, 2);
    expect(find.textContaining('Applied 259 cards'), findsOneWidget);
    expect(find.textContaining('259 applied'), findsOneWidget);

    await tester.tap(find.byKey(const Key('tidyUndo-j1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Yes'));
    await tester.pumpAndSettle();
    expect(api.calls, contains('undo'));
    expect(find.textContaining('259 undone'), findsOneWidget);
  });

  testWidgets('free cleanup is ready to review at once', (tester) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = _FakeApi();
    await tester.pumpWidget(MaterialApp(home: TidyExplanationsPage(api: api)));
    await tester.pumpAndSettle();
    await _pickPack(tester);

    await tester.tap(find.byKey(const Key('tidyPreview')));
    await tester.pumpAndSettle();
    expect(api.calls, contains('preview p1 ai=false'));
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('tidyStart')));
    await tester.pumpAndSettle();
    expect(find.textContaining('free, no AI'), findsOneWidget);
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(api.calls, contains('start p1 ai=false'));
    expect(find.textContaining('Free cleanup ·'), findsOneWidget);
    expect(find.textContaining('2 ready · 1 need a look'), findsOneWidget);
    expect(find.byKey(const Key('tidyApply-j1')), findsOneWidget);
  });

  test('a run reads the server answer', () {
    final job = TidyJob.fromJson({
      'jobId': 'j',
      'packName': 'P',
      'status': 'running',
      'total': 10,
      'counts': {'ready': 3, 'flagged': 1.0},
      'estimateUsd': 1.5,
      'createdMs': 0,
      'progress': 4,
      'mode': 'rules',
    });
    expect(job.mode, 'rules');
    expect(job.isRunning, isTrue);
    expect(job.count('flagged'), 1);
    expect(job.count('applied'), 0);
    expect(job.progress, 4);
    final card = TidyCard.fromJson({
      'id': 'c',
      'before': 'b',
      'after': 'a',
      'problems': ['x'],
    });
    expect(card.problems, ['x']);
    expect(card.question, '');
  });
}
