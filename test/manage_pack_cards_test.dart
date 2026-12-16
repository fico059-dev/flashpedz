import 'dart:async';

import 'package:flashcards/data/repositories/algolia_search/flashcards_searcher_repository.dart';
import 'package:flashcards/data/repositories/flashcards/flashcard_repository.dart';
import 'package:flashcards/data/repositories/flashcards/tag_repository.dart';
import 'package:flashcards/domain/models/flashcards/admin_pack/admin_pack.dart';
import 'package:flashcards/domain/models/flashcards/flashcard/flashcard.dart';
import 'package:flashcards/domain/models/flashcards/tag/tag.dart';
import 'package:flashcards/ui/pages/profile/admin_dashboard/flashcard_builder/manage_pack_flashcards_page.dart';
import 'package:flashcards/ui/theme/themes.dart';
import 'package:flashcards/utils/result.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'pack_card_filter_test.dart' show card;

class _Search implements FlashcardsSearcherRepository {
  @override
  List<Flashcard>? cardsInPackNow(String packId) => [
    card('s1', 'From the search list'),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeCards implements FlashcardRepository {
  List<Flashcard> cards;
  final updates = <String, List<String>>{};
  final deleted = <String>[];

  _FakeCards(this.cards);

  int packReads = 0;
  List<Flashcard>? remembered;

  /// When set, reading the pack waits for it (a slow connection).
  Completer<void>? slowRead;

  @override
  Future<Result<List<Flashcard>>> getAllFlashcardsInPack(
    String packId, {
    void Function(List<Flashcard> soFar)? onPage,
  }) async {
    packReads++;
    await slowRead?.future;
    return Result.ok(List.of(cards));
  }

  @override
  List<Flashcard>? cachedPackCards(String packId) => remembered;

  @override
  void rememberPackCards(String packId, List<Flashcard> cards) =>
      remembered = List.of(cards);

  @override
  Future<Result<Flashcard>> getFlashcard(String flashcardId) async =>
      Result.ok(cards.firstWhere((c) => c.id == flashcardId));

  @override
  Future<Result<void>> updateFlashcardEverywhere({
    required String packId,
    required String flashcardId,
    required List<Tag> allAvailableTags,
    String? question,
    String? answer,
    List<Tag>? selectedTags,
    List<Tag>? oldTags,
    dynamic questionImageData,
    dynamic answerImageData,
  }) async {
    updates[flashcardId] = selectedTags!.map((t) => t.id).toList();
    cards = [
      for (final c in cards)
        c.id == flashcardId ? c.copyWith(tags: selectedTags) : c,
    ];
    return Result.ok(null);
  }

  /// The fast way: all the cards in one request.
  @override
  Future<({int updated, int failed})?> bulkUpdateTags({
    required List<Flashcard> cards,
    List<Tag> add = const [],
    List<Tag> remove = const [],
    required List<Tag> allAvailableTags,
    void Function(int finished, int total)? onProgress,
  }) async {
    bulkRequests++;
    if (bulkFails) throw StateError('broken');
    final removeIds = remove.map((t) => t.id).toSet();
    for (final card in cards) {
      final tags = [
        for (final t in [...card.tags, ...add])
          if (!removeIds.contains(t.id)) t,
      ];
      await updateFlashcardEverywhere(
        packId: card.packId,
        flashcardId: card.id,
        allAvailableTags: allAvailableTags,
        selectedTags: {for (final t in tags) t.id: t}.values.toList(),
      );
    }
    onProgress?.call(cards.length, cards.length);
    return (updated: cards.length, failed: 0);
  }

  int bulkRequests = 0;
  bool bulkFails = false;
  int bulkDeletes = 0;

  /// What the server would say the last import added.
  LastImport lastImportFound = const LastImport(ids: []);

  @override
  Future<Result<LastImport>> lastImport(String packId) async =>
      Result.ok(lastImportFound);

  @override
  Future<({int deleted, int failed})?> bulkDeleteCards(
    List<String> ids, {
    void Function(int finished, int total)? onProgress,
  }) async {
    bulkDeletes++;
    deleted.addAll(ids);
    cards = cards.where((c) => !ids.contains(c.id)).toList();
    onProgress?.call(ids.length, ids.length);
    return (deleted: ids.length, failed: 0);
  }

  @override
  Future<Result<void>> deleteFlashcardEverywhere(Flashcard flashcard) async {
    deleted.add(flashcard.id);
    cards = cards.where((c) => c.id != flashcard.id).toList();
    return Result.ok(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeTags implements TagRepository {
  @override
  Future<Result<List<Tag>>> getAllTags() async =>
      Result.ok([Tag.fromName('neoreview'), Tag.fromName('2025')]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _FakeCards repo;

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    repo = _FakeCards([
      card('1', 'Neonatal jaundice causes', tags: ['neoreview', '2025']),
      card('2', 'Kawasaki disease criteria', tags: ['neoreview']),
      card('3', 'Asthma steps', tags: ['2025']),
      card('4', 'Croup management'),
    ]);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<FlashcardRepository>.value(value: repo),
          Provider<TagRepository>.value(value: _FakeTags()),
        ],
        child: MaterialApp(
          theme: lightThemeData,
          home: const ManagePackFlashcardsPage(
            pack: AdminPack(
              packId: 'p',
              packName: 'Pediatrics',
              flashcardsCount: 4,
              isPaid: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('search, select all shown, add a tag to them', (tester) async {
    await pump(tester);
    expect(find.text('4 cards'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, 'kawasaki');
    await tester.pumpAndSettle();
    expect(find.text('1 of 4 cards'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, '');
    await tester.pumpAndSettle();
    await tester.tap(find.text('No tags'));
    await tester.pumpAndSettle();
    expect(find.text('1 of 4 cards'), findsOneWidget);
    await tester.tap(find.text('No tags'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    expect(find.text('Select all'), findsOneWidget);
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    expect(find.text('4 selected'), findsOneWidget);

    // Unselect one card by tapping it while selecting.
    await tester.tap(find.text('Croup management'));
    await tester.pumpAndSettle();
    expect(find.text('3 selected'), findsOneWidget);

    await tester.tap(find.text('Add tag'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Board review');
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();

    expect(repo.updates.keys.toSet(), {'1', '2', '3'});
    // One request for all of them.
    expect(repo.bulkRequests, 1);
    // The list is updated in place, not read again.
    expect(repo.packReads, 1);
    expect(repo.updates['2'], contains(Tag.fromName('Board review').id));
    expect(find.textContaining('3 tagged'), findsOneWidget);
    expect(find.textContaining('#Board'), findsNWidgets(3));
  });

  testWidgets('delete selected cards after confirming', (tester) async {
    await pump(tester);
    await tester.longPress(find.text('Asthma steps'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Croup management'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();

    expect(repo.deleted.toSet(), {'3', '4'});
    // One request for both.
    expect(repo.bulkDeletes, 1);
    expect(repo.packReads, 1);
    expect(find.text('2 cards'), findsOneWidget);
  });

  testWidgets('undo the last import: shows it, then removes its cards', (
    tester,
  ) async {
    await pump(tester);
    repo.lastImportFound = LastImport(
      ids: ['3', '4'],
      from: DateTime(2026, 12, 6, 21, 0),
      to: DateTime(2026, 12, 6, 21, 20),
      examples: ['<b>Asthma</b> steps', 'Croup management'],
    );
    await tester.tap(find.byTooltip('Undo last import'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'The last import added 2 cards to Pediatrics on 6 Dec 2026, '
        '21:00–21:20.',
      ),
      findsOneWidget,
    );
    expect(find.text('•  Asthma steps'), findsOneWidget);

    // Cancel changes nothing.
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(repo.deleted, isEmpty);

    await tester.tap(find.byTooltip('Undo last import'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove 2 cards'));
    await tester.pumpAndSettle();
    expect(repo.deleted.toSet(), {'3', '4'});
    expect(find.textContaining('2 removed'), findsOneWidget);
    expect(find.text('2 cards'), findsOneWidget);
  });

  testWidgets('undo with no imported cards says so', (tester) async {
    await pump(tester);
    await tester.tap(find.byTooltip('Undo last import'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing to undo'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(repo.deleted, isEmpty);
  });

  testWidgets('bulk: set a topic, then add a reference', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add tag'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Topic'));
    await tester.pumpAndSettle();
    expect(find.text('Set topic of selected cards'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'Cardiology');
    await tester.tap(find.widgetWithText(FilledButton, 'Set topic'));
    await tester.pumpAndSettle();
    expect(repo.updates['1'], contains('topic--cardiology'));

    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add tag'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reference'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Nelson 22e');
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();
    expect(
      repo.updates['2'],
      containsAll(['topic--cardiology', 'ref--Nelson__22e']),
    );
  });

  testWidgets('a slow pack shows the search list copy at once', (tester) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    repo = _FakeCards([card('1', 'Fresh from the server')])
      ..slowRead = Completer<void>();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<FlashcardRepository>.value(value: repo),
          Provider<TagRepository>.value(value: _FakeTags()),
          Provider<FlashcardsSearcherRepository?>.value(value: _Search()),
        ],
        child: MaterialApp(
          theme: lightThemeData,
          home: const ManagePackFlashcardsPage(
            pack: AdminPack(
              packId: 'p',
              packName: 'Pediatrics',
              flashcardsCount: 1,
              isPaid: false,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('From the search list'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    repo.slowRead!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Fresh from the server'), findsOneWidget);
    expect(find.text('From the search list'), findsNothing);
  });

  testWidgets('an error never leaves the progress dialog stuck', (
    tester,
  ) async {
    await pump(tester);
    repo.bulkFails = true;
    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add tag'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Topic'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Genetic/Metabolic');
    await tester.tap(find.widgetWithText(FilledButton, 'Set topic'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Working on'), findsNothing);
    expect(find.textContaining("Couldn't finish"), findsOneWidget);
  });
}
