import 'package:flashcards/data/repositories/flashcards/flashcard_repository.dart';
import 'package:flashcards/data/repositories/flashcards/pack_card_bulk_actions.dart';
import 'package:flashcards/data/repositories/flashcards/tag_repository.dart';
import 'package:flashcards/domain/models/flashcards/flashcard/flashcard.dart';
import 'package:flashcards/domain/models/flashcards/tag/tag.dart';
import 'package:flashcards/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';

class _Tags implements TagRepository {
  @override
  Future<Result<List<Tag>>> getAllTags() async =>
      Result.ok([Tag.fromId('cardio')]);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Cards implements FlashcardRepository {
  /// False: the server doesn't have the bulk change (not deployed).
  final bool bulkAvailable;
  _Cards({this.bulkAvailable = true});

  final bulkCalls = <(List<String>, List<String>, List<String>)>[];
  final oneByOne = <String>[];

  @override
  Future<({int updated, int failed})?> bulkUpdateTags({
    required List<Flashcard> cards,
    List<Tag> add = const [],
    List<Tag> remove = const [],
    required List<Tag> allAvailableTags,
    void Function(int finished, int total)? onProgress,
  }) async {
    if (!bulkAvailable) return null;
    bulkCalls.add((
      cards.map((c) => c.id).toList(),
      add.toIdList(),
      remove.toIdList(),
    ));
    onProgress?.call(cards.length, cards.length);
    return (updated: cards.length, failed: 0);
  }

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
    oneByOne.add(flashcardId);
    return Result.ok(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Flashcard _card(String id, List<String> tags) => Flashcard(
  id: id,
  packId: 'p',
  question: 'Q',
  answer: 'A',
  tags: tags.map(Tag.fromId).toList(),
);

void main() {
  final cards = [
    _card('a', ['cardio']),
    _card('b', []),
    _card('c', ['dara']),
  ];

  test('adding a tag to many cards is one bulk change', () async {
    final repo = _Cards();
    final progress = <(int, int)>[];
    final outcome =
        await PackCardBulkActions(flashcardRepo: repo, tagRepo: _Tags()).addTag(
          cards,
          Tag.fromId('dara'),
          onProgress: (f, t) => progress.add((f, t)),
        );
    // c already has it.
    final (ids, add, remove) = repo.bulkCalls.single;
    expect(
      [ids, add, remove],
      [
        ['a', 'b'],
        ['dara'],
        isEmpty,
      ],
    );
    expect(repo.oneByOne, isEmpty);
    expect((outcome.done, outcome.skipped, outcome.failed), (2, 1, 0));
    expect(progress.last, (2, 2));
  });

  test('removing a tag only sends the cards that have it', () async {
    final repo = _Cards();
    final outcome = await PackCardBulkActions(
      flashcardRepo: repo,
      tagRepo: _Tags(),
    ).removeTag(cards, Tag.fromId('cardio'));
    final (ids, add, remove) = repo.bulkCalls.single;
    expect(
      [ids, add, remove],
      [
        ['a'],
        isEmpty,
        ['cardio'],
      ],
    );
    expect((outcome.done, outcome.skipped), (1, 2));
  });

  test('an older server: cards are changed one by one', () async {
    final repo = _Cards(bulkAvailable: false);
    final outcome = await PackCardBulkActions(
      flashcardRepo: repo,
      tagRepo: _Tags(),
    ).addTag(cards, Tag.fromId('dara'));
    expect(repo.oneByOne, ['a', 'b']);
    expect(outcome.done, 2);
  });

  test('a topic replaces the cards\' topic; references add up', () async {
    final repo = _Cards();
    final topicCards = [
      _card('a', ['topic--renal', 'dara']),
      _card('b', ['topic--cardiology']),
      _card('c', []),
    ];
    final outcome = await PackCardBulkActions(
      flashcardRepo: repo,
      tagRepo: _Tags(),
    ).addTag(topicCards, Tag.topic('Cardiology'));
    final (ids, add, remove) = repo.bulkCalls.single;
    // b already has it and no other topic: left alone.
    expect(
      [ids, add, remove],
      [
        ['a', 'c'],
        ['topic--cardiology'],
        ['topic--renal'],
      ],
    );
    expect(outcome.done, 2);
    expect(
      withTag([
        Tag.fromId('topic--renal'),
        Tag.fromId('dara'),
      ], Tag.topic('Cardiology')).map((t) => t.id),
      ['dara', 'topic--cardiology'],
    );
    expect(
      withTag([
        Tag.reference('AAP 2024'),
      ], Tag.reference('Nelson 22e')).map((t) => t.id),
      ['ref--AAP__2024', 'ref--Nelson__22e'],
    );
  });

  test('references are named and kept apart from tags and topics', () {
    final ref = Tag.reference('Nelson 22e');
    expect(ref.id, 'ref--Nelson__22e');
    expect(ref.name, 'Ref: Nelson 22e');
    expect(ref.referenceName, 'Nelson 22e');
    expect(ref.isReference, isTrue);
    expect(ref.isTopic || ref.isPlain, isFalse);
    expect(Tag.fromId('ref--Nelson__22e'), ref);
    expect(
      Tag.referenceIn([Tag.reference('AAP 2024')], 'aap  2024').name,
      'Ref: AAP 2024',
    );
    expect(Tag.topic('Renal').isReference, isFalse);
    expect(Tag.fromName('dara').isPlain, isTrue);
  });

  test('a "/" in a name is kept as a look-alike the database accepts', () {
    final topic = Tag.topic('Genetic/Metabolic');
    expect(topic.id, 'topic--genetic\u2215metabolic');
    expect(topic.id, isNot(contains('/')));
    expect(topic.name, 'Topic: Genetic\u2215Metabolic');
    expect(Tag.fromName('Cardio/Renal').id, 'cardio\u2215renal');
    // Made from the name or read back by id: the same tag.
    expect(Tag.fromName('Cardio/Renal'), Tag.fromId('cardio\u2215renal'));
    expect(Tag.topic('Genetic/Metabolic'), Tag.fromId(topic.id));
    expect(
      Tag.reference('Nelson 22e/ch 45').id,
      'ref--Nelson__22e\u2215ch__45',
    );
  });
}
