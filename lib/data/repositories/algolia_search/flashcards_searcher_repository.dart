import 'package:flashcards/data/services/api/algolia_search/flashcards_searcher_service.dart';
import 'package:flashcards/data/services/api/algolia_search/local_search.dart';
import 'package:flashcards/domain/models/algolia/algolia_flashcard/algolia_flashcard.dart';
import 'package:flashcards/domain/models/algolia/pack_search_result/search_result_with_tags.dart';
import 'package:flashcards/domain/models/flashcards/flashcard/flashcard.dart';
import 'package:flashcards/domain/models/flashcards/tag/tag.dart';
import 'package:flashcards/utils/result.dart';

class FlashcardsSearcherRepository {
  final FlashcardsSearcherService _flashcardsSearcherService;

  /// After this long the server is asked whether cards changed (in the
  /// background; the cards already here are searched meanwhile).
  static const _checkAfter = Duration(minutes: 10);
  List<LocalSearchItem<AlgoliaFlashcard>>? _items;
  Map<String, AlgoliaFlashcard> _byId = const {};
  Map<String, CardImages> _images = const {};
  String? _version;
  DateTime? _checkedAt;
  Future<Result<void>>? _refreshing;

  FlashcardsSearcherRepository({
    required FlashcardsSearcherService flashcardsSearcherService,
  }) : _flashcardsSearcherService = flashcardsSearcherService;

  void _use(SearchCards cards) {
    _version = cards.version;
    _byId = {for (final card in cards.cards) card.objectID: card};
    _images = cards.images;
    _allTagIds = null;
    _lastSearch = null;
    _items = cards.cards
        .map(
          (card) => LocalSearchItem(
            item: card,
            text: '${card.question}\n${card.answer}',
            tagIds: card.tags,
          ),
        )
        .toList();
  }

  /// Asks the server for the cards, downloading them only when changed.
  Future<Result<void>> _refresh() => _refreshing ??= () async {
    try {
      final result = await _flashcardsSearcherService.getAllFlashcards(
        version: _items == null ? null : _version,
      );
      switch (result) {
        case Error<SearchCards?>(:final error):
          return Result<void>.error(error);
        case Ok<SearchCards?>(:final value):
          if (value != null) _use(value);
          _checkedAt = DateTime.now();
          return Result<void>.ok(null);
      }
    } finally {
      _refreshing = null;
    }
  }();

  /// Gets the cards ready before the first search: the copy kept on the
  /// device straight away, then the latest from the server.
  Future<Result<void>> preload() async {
    if (_items == null) {
      try {
        await _flashcardsSearcherService.forgetSavedOnWeb();
        final saved = await _flashcardsSearcherService.readSaved();
        if (saved != null && _items == null) _use(saved);
      } catch (_) {
        // Downloaded instead.
      }
    }
    final checkedAt = _checkedAt;
    final fresh =
        checkedAt != null && DateTime.now().difference(checkedAt) < _checkAfter;
    if (fresh) return Result.ok(null);
    final refresh = _refresh();
    // With cards to search already, don't wait for the server.
    if (_items != null) return Result.ok(null);
    return refresh;
  }

  /// The cards with these ids that the search list has (in the same
  /// order), so they can be shown without reading each from the server.
  /// Missing ones (e.g. not in the list yet) are left out.
  Future<List<Flashcard>> cardsByIds(Iterable<String> ids) async {
    if (_items == null) {
      await preload().timeout(
        const Duration(seconds: 6),
        onTimeout: () => Result.ok(null),
      );
    }
    // Older lists have no pictures: the cards are read instead.
    if (!(_version ?? '').startsWith('img-')) return const [];
    return [
      for (final id in ids)
        if (_byId[id] case final card?)
          Flashcard(
            id: id,
            packId: card.packId,
            question: card.question,
            answer: card.answer,
            isPaid: card.isPaid,
            tags: card.tags.map(Tag.fromId).toList(),
            questionImageUrl: _images[id]?.question,
            answerImageUrl: _images[id]?.answer,
          ),
    ];
  }

  /// The cards of a pack from the search list (already on the device), to
  /// show at once while the pack is read; null if the list isn't ready.
  List<Flashcard>? cardsInPackNow(String packId) {
    if (_items == null || !(_version ?? '').startsWith('img-')) return null;
    final ids = [
      for (final card in _byId.values)
        if (card.packId == packId) card.objectID,
    ];
    final cards = <Flashcard>[
      for (final id in ids)
        Flashcard(
          id: id,
          packId: packId,
          question: _byId[id]!.question,
          answer: _byId[id]!.answer,
          isPaid: _byId[id]!.isPaid,
          tags: _byId[id]!.tags.map(Tag.fromId).toList(),
          questionImageUrl: _images[id]?.question,
          answerImageUrl: _images[id]?.answer,
        ),
    ]..sort((a, b) => a.question.compareTo(b.question));
    return cards;
  }

  /// Searches flashcards by question, answer and tags.
  Future<Result<SearchResultWithTags<AlgoliaFlashcard>>> searchFlashcards({
    required String query,
    required List<Tag> tags,
    required int page,

    /// Only cards of these packs, when given.
    Set<String>? packIds,
  }) async {
    final ready = await preload();
    if (_items == null) {
      return switch (ready) {
        Error<void>(:final error) => Result.error(error),
        Ok<void>() => Result.error(Exception('No flashcards to search.')),
      };
    }

    final tagIds = tags.map((tag) => tag.id).toList()..sort();
    final scope = packIds == null ? '*' : (packIds.toList()..sort()).join(',');
    final key = '$scope|${tagIds.join(',')}';
    final words = searchWords(query).join(' ');
    final last = _lastSearch;
    List<LocalSearchItem<AlgoliaFlashcard>> matches;
    if (last != null && last.items == _items && last.key == key) {
      if (last.words == words) {
        // Another page of the same search.
        matches = last.matches;
      } else if (words.startsWith(last.words)) {
        // Typing on: only the cards that matched so far can match.
        matches = matchItems(items: last.matches, query: query, tagIds: tagIds);
      } else {
        matches = _match(packIds, query, tagIds);
      }
    } else {
      matches = _match(packIds, query, tagIds);
    }
    _lastSearch = (items: _items!, key: key, words: words, matches: matches);
    return Result.ok(
      searchPage(
        matches: matches,
        allTagIds: _allTagIds ??= allTagIdsOf(_items!),
        page: page,
      ),
    );
  }

  List<LocalSearchItem<AlgoliaFlashcard>> _match(
    Set<String>? packIds,
    String query,
    List<String> tagIds,
  ) => matchItems(
    items: packIds == null
        ? _items!
        : _items!.where((i) => packIds.contains(i.item.packId)),
    query: query,
    tagIds: tagIds,
  );

  /// The last search, so its next pages and longer queries reuse it.
  ({
    List<LocalSearchItem<AlgoliaFlashcard>> items,
    String key,
    String words,
    List<LocalSearchItem<AlgoliaFlashcard>> matches,
  })?
  _lastSearch;
  Set<String>? _allTagIds;
}
