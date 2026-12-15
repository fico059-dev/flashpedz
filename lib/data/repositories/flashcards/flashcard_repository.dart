import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart'
    show FirebaseFunctionsException;
import 'package:flashcards/data/services/api/dto/flashcards/custom_session/flashcard_ids/flashcard_ids_patch/flashcard_ids_patch_dto.dart';
import 'package:flashcards/data/services/api/dto/flashcards/fcp_data/fcp_data_dto.dart';
import 'package:flashcards/data/remote/cloud_function_service.dart';
import 'package:flashcards/data/services/anki/anki_import_models.dart';
import 'package:flashcards/data/services/anki/anki_occlusion.dart';
import 'package:flashcards/data/services/anki/anki_tags.dart';
import 'package:flashcards/data/services/api/dto/flashcards/pack/pack_dto.dart';
import 'package:flashcards/data/services/api/dto/flashcards/tag/tag_dto.dart';
import 'package:flashcards/data/utils/image_compression.dart';
import 'package:flashcards/data/services/api/exceptions/document_doesnt_exist_exception.dart';
import 'package:flashcards/data/services/api/flashcards/fcp_service.dart';
import 'package:flashcards/data/services/api/users/auth_service.dart';
import 'package:flashcards/data/utils/data_utils.dart';
import 'package:flashcards/data/repositories/utils/cache/data_cache/data_cache.dart';
import 'package:flashcards/data/repositories/utils/cache/page_cache/cached_page_pagination.dart';
import 'package:flashcards/data/repositories/utils/cache/page_cache/page_cache.dart';
import 'package:flashcards/data/repositories/utils/cache/page_cache/page_cache_map.dart';
import 'package:flashcards/data/services/api/dto/flashcards/flashcard/flashcard_dto.dart';
import 'package:flashcards/data/services/api/dto/flashcards/flashcard/update_flashcard/update_flashcard_dto.dart';
import 'package:flashcards/data/services/api/dto/flashcards/pack/update_pack/update_pack_dto.dart';
import 'package:flashcards/data/services/api/flashcards/flashcard_service.dart';
import 'package:flashcards/data/services/api/flashcards/pack_service.dart';
import 'package:flashcards/data/services/api/flashcards/tag_service.dart';
import 'package:flashcards/domain/models/core/image_data_wrapper.dart';
import 'package:flashcards/domain/models/core/picked_image.dart';
import 'package:flashcards/domain/models/flashcards/admin_pack/admin_pack.dart';
import 'package:flashcards/domain/models/flashcards/card_markup/card_markup.dart';
import 'package:flashcards/domain/models/flashcards/flashcard/flashcard.dart';
import 'package:flashcards/domain/models/flashcards/flashcard_review/flashcard_review.dart';
import 'package:flashcards/domain/models/flashcards/pack/pack.dart';
import 'package:flashcards/domain/models/flashcards/simple_pack/simple_pack.dart';
import 'package:flashcards/domain/models/flashcards/stat_record/stat_record.dart';
import 'package:flashcards/domain/models/flashcards/tag/tag.dart';
import 'package:flashcards/utils/result.dart';
import 'package:flashcards/utils/util_functions.dart';
import 'package:fsrs/fsrs.dart';

class FlashcardImportSummary {
  /// New cards added to the pack.
  final int imported;

  /// Cards already in the pack that were changed in the deck and updated.
  final int updated;

  /// Cards already in the pack with no changes.
  final int skippedDuplicates;
  final int failedImages;

  /// Changed cards that couldn't be updated (shown so they can be retried).
  final int failedUpdates;
  final Exception? error;

  const FlashcardImportSummary({
    this.imported = 0,
    this.updated = 0,
    this.skippedDuplicates = 0,
    this.failedImages = 0,
    this.failedUpdates = 0,
    this.error,
  });
}

/// What importing one card will do to the pack.
enum ImportAction { add, update, link, unchanged }

/// Decides how an imported card relates to a card already in the pack.
/// [existing] is the matching card, or null.
ImportAction decideImportAction(
  AnkiCard card,
  Flashcard? existing, {
  required bool importTags,
  Tag? topic,
}) {
  if (existing == null) return ImportAction.add;
  final plan = ImportImagePlan.of(card, existing);
  final tagsChanged = !_sameSet(
    existing.tags.map((t) => t.id),
    importedCardTags(
      card,
      existing,
      importTags: importTags,
      topic: topic,
    ).map((t) => t.id),
  );
  if (existing.question != card.question ||
      existing.answer != card.answer ||
      tagsChanged ||
      plan.changesAnything) {
    return ImportAction.update;
  }
  if ((card.sourceKey != null && existing.sourceKey != card.sourceKey) ||
      existing.sourceImages != card.imagesKey) {
    return ImportAction.link;
  }
  return ImportAction.unchanged;
}

/// The address of the picture an existing card already shows for an
/// imported image-occlusion card, when the deck still uses the same picture.
/// Then it isn't uploaded again.
String? reusableOcclusionUrl(AnkiCard card, Flashcard existing) {
  if (!card.isOcclusion || existing.sourceImages != card.imagesKey) {
    return null;
  }
  for (final block in parseCardMarkup(existing.question)) {
    if (block is OcclusionBlock && block.url != ankiOcclusionImageUrl) {
      return block.url;
    }
  }
  return null;
}

/// The tags an imported card gets: the deck's tags (or else the ones it
/// already has), and the [topic] chosen for the import in place of any
/// other topic.
List<Tag> importedCardTags(
  AnkiCard card,
  Flashcard? existing, {
  required bool importTags,
  Tag? topic,
}) {
  final tags = importTags
      ? ankiTagsToTags(card.tags)
      : existing?.tags ?? const <Tag>[];
  if (topic == null) return tags;
  return [...tags.where((t) => !t.isTopic), topic];
}

bool _sameSet(Iterable<String> a, Iterable<String> b) {
  final left = a.toSet();
  final right = b.toSet();
  return left.length == right.length && left.containsAll(right);
}

/// Which images of an existing card to replace or remove when the deck is
/// imported again. Images added to the card by hand (cards imported before
/// image names were recorded) are never removed.
class ImportImagePlan {
  final bool uploadQuestion;
  final bool deleteQuestion;
  final bool uploadAnswer;
  final bool deleteAnswer;

  const ImportImagePlan({
    this.uploadQuestion = false,
    this.deleteQuestion = false,
    this.uploadAnswer = false,
    this.deleteAnswer = false,
  });

  bool get changesAnything =>
      uploadQuestion || deleteQuestion || uploadAnswer || deleteAnswer;

  static ImportImagePlan of(AnkiCard card, Flashcard existing) {
    final known = existing.sourceImages?.split('/');
    final knownQuestion = known == null ? null : known.first;
    final knownAnswer = known == null || known.length < 2 ? null : known[1];

    (bool, bool) side(AnkiImage? image, String? url, String? knownKey) {
      final hasUrl = url?.isNotEmpty ?? false;
      if (image != null) {
        // New picture, or the deck now uses different images.
        final upload = !hasUrl || (knownKey != null && knownKey != image.key);
        return (upload, false);
      }
      // Removed in the deck: only remove images that came from it.
      return (false, hasUrl && knownKey != null && knownKey.isNotEmpty);
    }

    final (uq, dq) = side(
      card.questionImage,
      existing.questionImageUrl,
      knownQuestion,
    );
    final (ua, da) = side(
      card.answerImage,
      existing.answerImageUrl,
      knownAnswer,
    );
    return ImportImagePlan(
      uploadQuestion: uq,
      deleteQuestion: dq,
      uploadAnswer: ua,
      deleteAnswer: da,
    );
  }
}

class FlashcardRepository {
  final FlashcardService _flashcardService;
  final PackService _packService;
  final FcpService _fcpService;
  final TagService _tagService;
  final AuthService _authService;
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final DataCache<Tag> _tagCache;
  final PageCache<Pack> _packsCache;
  final PageCache<AdminPack> _adminPacksCache;

  // It maps flashcard id to the cache pages. That is how it's used inside
  // manage pack flashcards view
  final PageCacheMap<Flashcard> _adminPageCache = PageCacheMap(
    cacheDuration: Duration(minutes: 20),
    getId: (item) => item.id,
  );

  FlashcardRepository({
    required FlashcardService flashcardService,
    required PackService packService,
    required FcpService fcpService,
    required TagService tagService,
    required AuthService authService,
    required DataCache<Tag> tagCache,
    required PageCache<Pack> packCache,
    required PageCache<AdminPack> adminPacksCache,
  }) : _flashcardService = flashcardService,
       _packService = packService,
       _tagCache = tagCache,
       _tagService = tagService,
       _adminPacksCache = adminPacksCache,
       _authService = authService,
       _fcpService = fcpService,
       _packsCache = packCache;

  /// Packs read for previews, kept a few minutes (their name and size
  /// rarely change), so previewing more cards is quicker.
  final _previewPacks = <String, (DateTime, PackDto)>{};

  Future<Result<PackDto>> _previewPack(String packId) async {
    final kept = _previewPacks[packId];
    if (kept != null &&
        DateTime.now().difference(kept.$1) < const Duration(minutes: 5)) {
      return Result.ok(kept.$2);
    }
    final result = await _packService.getDocument(packId);
    if (result case Ok<PackDto>(:final value)) {
      _previewPacks[packId] = (DateTime.now(), value);
    }
    return result;
  }

  /// The card with the student's progress and its pack, for the preview.
  /// With [packId] (known from the search list) everything is read at
  /// once instead of one after another.
  Future<Result<FlashcardReview>> getFlashcardReview(
    String flashcardId, {
    String? packId,
  }) async {
    if (packId != null && packId.isNotEmpty) {
      final reads = await Future.wait<Object>([
        _fcpService.getFcpDataDocument(
          profileId: _getUid(),
          flashcardId: flashcardId,
        ),
        _previewPack(packId),
        _flashcardService.getDocument(flashcardId),
      ]);
      final fcp = reads[0] as Result<FcpDataDto>;
      final packRead = reads[1] as Result<PackDto>;
      final cardRead = reads[2] as Result<FlashcardDto>;
      if (fcp case Error<FcpDataDto>(
        :final error,
      ) when error is! DocumentDoesntExistException) {
        return Result.error(error);
      }
      if (packRead case Error<PackDto>(:final error)) {
        return Result.error(error);
      }
      final pack = (packRead as Ok<PackDto>).value.toAdminPackDomain();
      final StatRecord record;
      if (fcp case Ok<FcpDataDto>(:final value)) {
        record = value.toStatRecordDomain();
      } else {
        if (cardRead case Error<FlashcardDto>(:final error)) {
          return Result.error(error);
        }
        record = StatRecord(
          isPaid: pack.isPaid,
          packId: pack.packId,
          flashcardId: flashcardId,
          card: Card(),
          flashcard: (cardRead as Ok<FlashcardDto>).value.toDomain(),
        );
      }
      return Result.ok(
        FlashcardReview(
          packName: pack.packName,
          packFlashcardsCount: pack.flashcardsCount,
          record: record,
        ),
      );
    }

    final fcpResult = await _fcpService.getFcpDataDocument(
      profileId: _getUid(),
      flashcardId: flashcardId,
    );
    switch (fcpResult) {
      case Error<FcpDataDto>(:final error):
        if (error is! DocumentDoesntExistException) {
          return Result.error(error);
        }

        // if the fcpData doc is not found, we need to fetch flashcard and pack
        // then combine that into stat record and then into fc review.
        final result = await _getFlashcardAndPack(flashcardId);
        switch (result) {
          case Error<(Flashcard, SimplePack)>(:final error):
            return Result.error(error);
          case Ok<(Flashcard, SimplePack)>():
        }
        final (flashcard, pack) = result.value;
        final record = StatRecord(
          isPaid: pack.isPaid,
          packId: pack.packId,
          flashcardId: flashcardId,
          card: Card(),
          flashcard: flashcard,
        );
        final review = FlashcardReview(
          packName: pack.packName,
          packFlashcardsCount: pack.flashcardsCount,
          record: record,
        );
        return Result.ok(review);
      case Ok<FcpDataDto>(:final value):
        // if the fcpData doc is found, it means we have fsrsData and fcSnapshot doc
        // then we only need to fetch the pack data.
        final record = value.toStatRecordDomain();
        final result = await _previewPack(record.packId);
        switch (result) {
          case Error<PackDto>(:final error):
            return Result.error(error);
          case Ok<PackDto>():
        }
        final pack = result.value.toAdminPackDomain();
        final review = FlashcardReview(
          packName: pack.packName,
          packFlashcardsCount: pack.flashcardsCount,
          record: record,
        );

        return Result.ok(review);
    }

    // final fcResult = await _flashcardService.getDocument(flashcardId);
    // switch (fcResult) {
    //   case Error<FlashcardDto>(:final error):
    //     return Result.error(error);
    //   case Ok<FlashcardDto>():
    // }
    // final flashcard = fcResult.value.toDomain();
    // final (fcpResult, packResult) =
    //     await (
    //       _fcpService.getFcpDataDocument(
    //         profileId: _getUid(),
    //         flashcardId: flashcardId,
    //       ),
    //       _packService.getDocument(flashcard.packId),
    //     ).wait;
    //
    // late final Card fsrsCard;
    // late final isBookmarked;
    // switch (fcpResult) {
    //   case Error<FcpDataDto>(:final error):
    //     if (error is DocumentDoesntExistException) {
    //       fsrsCard = Card();
    //       isBookmarked = false;
    //     } else {
    //       return Result.error(error);
    //     }
    //   case Ok<FcpDataDto>(:final value):
    //     final fcpData = value.toStatRecordDomain();
    //     fsrsCard = fcpData.card;
    //     isBookmarked = fcpData.hasBookmark;
    // }
    // switch (packResult) {
    //   case Error<PackDto>(:final error):
    //     return Result.error(error);
    //   case Ok<PackDto>():
    // }
    // final pack = packResult.value.toAdminPackDomain();
    //
    // final flashcardReview = FlashcardReview(
    //   flashcard: flashcard,
    //   fsrsCard: fsrsCard,
    //   packName: pack.packName,
    //   packFlashcardsCount: pack.flashcardsCount,
    //   isBookmarked: isBookmarked
    // );
    //
    // return Result.ok(flashcardReview);
  }

  Future<Result<(Flashcard, SimplePack)>> _getFlashcardAndPack(
    String flashcardId,
  ) async {
    final fcResult = await _flashcardService.getDocument(flashcardId);
    switch (fcResult) {
      case Error<FlashcardDto>(:final error):
        return Result.error(error);
      case Ok<FlashcardDto>():
    }
    final flashcard = fcResult.value.toDomain();

    final packResult = await _packService.getDocument(flashcard.packId);
    switch (packResult) {
      case Error<PackDto>(:final error):
        return Result.error(error);
      case Ok<PackDto>():
    }
    final pack = packResult.value.toAdminPackDomain();

    return Result.ok((flashcard, pack));
  }

  Future<Result<Flashcard>> getFlashcard(String flashcardId) async {
    final result = await _flashcardService.getDocument(flashcardId);
    switch (result) {
      case Error<FlashcardDto>(:final error):
        return Result.error(error);
      case Ok<FlashcardDto>():
    }
    final flashcard = result.value.toDomain();
    return Result.ok(flashcard);
  }

  /// The cards with these ids, in the same order. Deleted cards (and ones
  /// the student can't open) are left out.
  Future<List<Flashcard>> getFlashcardsByIds(List<String> ids) async {
    // Up to 25 reads at a time, a new one starting as soon as one ends.
    final results = List<Flashcard?>.filled(ids.length, null);
    var next = 0;
    Future<void> worker() async {
      while (next < ids.length) {
        final i = next++;
        final result = await getFlashcard(ids[i]);
        if (result is Ok<Flashcard>) results[i] = result.value;
      }
    }

    await Future.wait(List.generate(min(25, ids.length), (_) => worker()));
    return results.nonNulls.toList();
  }

  List<Flashcard>? getFlashcardPageFromCache({
    required String packId,
    required int pageIndex,
  }) {
    if (!_adminPageCache.isPageFresh(packId, pageIndex)) return null;

    return _adminPageCache.get(packId, pageIndex)!.data;
  }

  Future<Result<List<Flashcard>>> refreshFlashcardAndFetchFirstPage({
    required String packId,
    required int firstPageIndex,
    required int pageSize,
  }) {
    _adminPageCache.invalidate(packId);
    return getFlashcardPage(
      packId: packId,
      pageIndex: firstPageIndex,
      pageSize: pageSize,
    );
  }

  Future<Result<List<Flashcard>>> getFlashcardPage({
    required String packId,
    required int pageIndex,
    required int pageSize,
  }) async {
    if (_adminPageCache.isPageFresh(packId, pageIndex)) {
      return Result.ok(_adminPageCache.get(packId, pageSize)!.data);
    }

    final lastDoc = _adminPageCache.getLastDocFromPrevPage(packId, pageIndex);
    final result = await _flashcardService.getDocumentsByPackIdPagination(
      packId: packId,
      limit: pageSize,
      startAfter: lastDoc,
    );
    switch (result) {
      case Error<PaginatedDtoResult<FlashcardDto>>(:final error):
        return Result.error(error);
      case Ok<PaginatedDtoResult<FlashcardDto>>():
    }

    final domainList = result.value.items.map((dto) => dto.toDomain()).toList();
    final updatedList = _adminPageCache.removeDuplicatesFromManualCache(
      packId,
      domainList,
    );

    _adminPageCache.put(
      packId,
      pageIndex,
      CachedPagePagination(
        data: updatedList,
        fetchedAt: DateTime.now(),
        lastDocument: result.value.lastDocument,
      ),
    );

    return Result.ok(updatedList);
  }

  /// Reads every flashcard of the pack straight from the server, for export.
  /// The cards of each pack the editor loaded last, so opening it again
  /// shows them at once (and refreshes in the background).
  final _packCards = <String, List<Flashcard>>{};

  /// The cards of the pack the editor loaded last time, if any.
  List<Flashcard>? cachedPackCards(String packId) => _packCards[packId];

  /// Keeps the editor's current list of a pack's cards (after changes made
  /// in it) for the next time it opens.
  void rememberPackCards(String packId, List<Flashcard> cards) =>
      _packCards[packId] = List.of(cards);

  /// All the cards of a pack. [onPage] gets the cards read so far after
  /// each page, so the first ones can be shown while the rest load.
  Future<Result<List<Flashcard>>> getAllFlashcardsInPack(
    String packId, {
    void Function(List<Flashcard> soFar)? onPage,
  }) async {
    // The server reads the pack and sends it in one compressed package.
    try {
      final dtos = await _flashcardService
          .listPackCards(packId)
          .timeout(const Duration(seconds: 90));
      final cards = dtos.map((dto) => dto.toDomain()).toList();
      _packCards[packId] = List.of(cards);
      return Result.ok(cards);
    } catch (_) {
      // Server not updated, or it failed: read the pack page by page.
    }

    // A small first page shows quickly; then bigger ones.
    const firstPage = 300;
    const pageSize = 1000;
    final flashcards = <Flashcard>[];
    DocumentSnapshot? lastDoc;
    var limit = firstPage;
    while (true) {
      final result = await _flashcardService.getDocumentsByPackIdPagination(
        packId: packId,
        limit: limit,
        startAfter: lastDoc,
      );
      switch (result) {
        case Error<PaginatedDtoResult<FlashcardDto>>(:final error):
          return Result.error(error);
        case Ok<PaginatedDtoResult<FlashcardDto>>():
      }

      flashcards.addAll(result.value.items.map((dto) => dto.toDomain()));
      lastDoc = result.value.lastDocument;
      if (result.value.items.length < limit || lastDoc == null) break;
      onPage?.call(List.unmodifiable(flashcards));
      limit = pageSize;
    }
    _packCards[packId] = List.of(flashcards);
    return Result.ok(flashcards);
  }

  Future<Result<void>> deleteFlashcardEverywhere(Flashcard flashcard) async {
    final packId = flashcard.packId;
    final flashcardId = flashcard.id;
    final result = await _flashcardService.deleteFlashcardEverywhere(
      FlashcardDto.fromDomain(flashcard),
    );
    switch (result) {
      case Error<void>(:final error):
        return Result.error(error);
      case Ok<void>():
    }

    _handleFlashcardDeletedInCache(packId, flashcard.tags.toIdList());
    _adminPageCache.removeItem(packId, flashcardId);
    return Result.ok(null);
  }

  Future<Result<void>> updateFlashcardEverywhere({
    required String packId,
    required String flashcardId,
    required List<Tag> allAvailableTags,
    String? question,
    String? answer,
    List<Tag>? selectedTags,
    List<Tag>? oldTags,
    ImageDataWrapper questionImageData = const ImageDataWrapper(),
    ImageDataWrapper answerImageData = const ImageDataWrapper(),
  }) async {
    final (shouldDeleteQuestion, questionPickedImage) = questionImageData
        .getPickedImageAndDeletedFlag();
    final (shouldDeleteAnswer, answerPickedImage) = answerImageData
        .getPickedImageAndDeletedFlag();

    final updateDto = UpdateFlashcardDto(
      question: question,
      answer: answer,
      tags: selectedTags?.toIdList(),
    );

    final futures = [
      _flashcardService.updateFlashcardEverywhere(
        flashcardId: flashcardId,
        partialJson: updateDto.toJson(),
        shouldDeleteAnswer: shouldDeleteAnswer,
        shouldDeleteQuestion: shouldDeleteQuestion,
        questionImageBytes: await questionPickedImage?.getImageBytes(),
        answerImageBytes: await answerPickedImage?.getImageBytes(),
      ),
    ];

    if (selectedTags != null) {
      futures.add(
        _tagService.setDocuments(selectedTags.findNewTagsDto(allAvailableTags)),
      );
    }

    final results = await Future.wait(futures);
    final updateResult = results[0];

    switch (updateResult) {
      case Error<void>(:final error):
        return Result.error(error);
      case Ok<void>():
    }

    _adminPageCache.invalidate(flashcardId);

    if (selectedTags != null) {
      final setResult = results[1];
      switch (setResult) {
        case Error<void>(:final error):
          return Result.error(error);
        case Ok<void>():
      }
      _tagCache.insertAll(0, selectedTags.findNewTags(allAvailableTags));
      if (oldTags == null) {
        throw Exception("You need to specify old tags as well");
      }
      _handleFlashcardTagsUpdatedInCache(
        packId: packId,
        oldTags: oldTags.toIdList(),
        newTags: selectedTags.toIdList(),
      );
    }
    return Result.ok(null);
  }

  /// Cards changed per request by [bulkUpdateTags].
  static const bulkChunk = 400;

  /// The cards the last import added to the pack, to undo it.
  Future<Result<LastImport>> lastImport(String packId) async {
    try {
      final data = await _flashcardService.lastImportedCards(packId);
      DateTime? time(Object? ms) =>
          ms is num ? DateTime.fromMillisecondsSinceEpoch(ms.toInt()) : null;
      return Result.ok(
        LastImport(
          ids: [for (final id in data['ids'] as List) id as String],
          from: time(data['from']),
          to: time(data['to']),
          examples: [for (final q in data['examples'] as List) q as String],
        ),
      );
    } on Exception catch (error) {
      return Result.error(error);
    }
  }

  /// Deletes cards with a few server requests (400 cards each) instead of
  /// one per card. Null when the server doesn't have the bulk delete yet
  /// (functions not deployed): delete the cards one by one instead.
  Future<({int deleted, int failed})?> bulkDeleteCards(
    List<String> ids, {
    void Function(int finished, int total)? onProgress,
  }) async {
    onProgress?.call(0, ids.length);
    var deleted = 0;
    var failed = 0;
    for (var i = 0; i < ids.length; i += bulkChunk) {
      final chunk = ids.skip(i).take(bulkChunk).toList();
      try {
        deleted += (await _flashcardService.bulkDeleteCards(chunk)).length;
      } on FirebaseFunctionsException catch (error) {
        if (error.code == 'not-found' && i == 0) return null;
        failed += chunk.length;
      } on Exception {
        failed += chunk.length;
      }
      onProgress?.call(min(i + chunk.length, ids.length), ids.length);
    }
    // Pack lists and counts changed: read them again.
    _adminPageCache.invalidateAll();
    _packsCache.invalidate();
    _adminPacksCache.invalidate();
    return (deleted: deleted, failed: failed);
  }

  /// Adds and removes tags on many cards with a few server requests (400
  /// cards each) instead of one per card. Null when the server doesn't
  /// have the bulk change yet (functions not deployed): change the cards
  /// one by one instead.
  Future<({int updated, int failed})?> bulkUpdateTags({
    required List<Flashcard> cards,
    List<Tag> add = const [],
    List<Tag> remove = const [],
    required List<Tag> allAvailableTags,
    void Function(int finished, int total)? onProgress,
  }) async {
    onProgress?.call(0, cards.length);
    if (cards.isEmpty) return (updated: 0, failed: 0);
    // A new tag is created once.
    final newTags = add.findNewTags(allAvailableTags);
    if (newTags.isNotEmpty) {
      final created = await _tagService.setDocuments(
        add.findNewTagsDto(allAvailableTags),
      );
      if (created case Error<void>()) {
        return (updated: 0, failed: cards.length);
      }
      _tagCache.insertAll(0, newTags);
    }

    final addIds = add.toIdList();
    final removeIds = remove.toIdList();
    var updated = 0;
    var failed = 0;
    var finished = 0;
    for (var i = 0; i < cards.length; i += bulkChunk) {
      final chunk = cards.skip(i).take(bulkChunk).toList();
      try {
        final changed = (await _flashcardService.bulkUpdateCardTags(
          flashcardIds: chunk.map((c) => c.id).toList(),
          addTags: addIds,
          removeTags: removeIds,
        )).toSet();
        updated += changed.length;
        for (final card in chunk) {
          if (!changed.contains(card.id)) continue;
          final before = card.tags.toIdList();
          final after = [
            for (final id in [...before, ...addIds])
              if (!removeIds.contains(id)) id,
          ].toSet().toList();
          try {
            _handleFlashcardTagsUpdatedInCache(
              packId: card.packId,
              oldTags: before,
              newTags: after,
            );
          } catch (_) {
            // The cached counts are refreshed with the pack.
          }
        }
        for (final packId in chunk.map((c) => c.packId).toSet()) {
          _adminPageCache.invalidate(packId);
        }
      } on FirebaseFunctionsException catch (error) {
        if (error.code == 'not-found' && i == 0) return null;
        failed += chunk.length;
      } on Exception {
        failed += chunk.length;
      }
      finished += chunk.length;
      onProgress?.call(finished, cards.length);
    }
    return (updated: updated, failed: failed);
  }

  Future<Result<void>> createFlashcardAndAssignToPack({
    required String packId,
    required String question,
    required String answer,
    PickedImage? questionImage,
    PickedImage? answerImage,
    required List<Tag> allAvailableTags,
    required List<Tag> selectedTags,
  }) async {
    final flashcardRef = _flashcardService.createDocumentReference();
    final packRef = _packService.getDocumentReference(packId);

    String? questionUrl, answerUrl;
    if (questionImage != null) {
      final questionResult = await _flashcardService
          .uploadQuestionImageAndGetUrl(
            flashcardId: flashcardRef.id,
            image: questionImage,
          );
      switch (questionResult) {
        case Error<String>(:final error):
          return Result.error(error);
        case Ok<String>(:final value):
          questionUrl = value;
      }
    }

    if (answerImage != null) {
      final questionResult = await _flashcardService.uploadAnswerImageAndGetUrl(
        flashcardId: flashcardRef.id,
        image: answerImage,
      );
      switch (questionResult) {
        case Error<String>(:final error):
          return Result.error(error);
        case Ok<String>(:final value):
          answerUrl = value;
      }
    }

    final newTags = selectedTags.findNewTagsDto(allAvailableTags);

    var flashcard = Flashcard(
      id: flashcardRef.id,
      packId: packId,
      question: question,
      answer: answer,
      tags: selectedTags,
      answerImageUrl: answerUrl,
      questionImageUrl: questionUrl,
    );
    try {
      await _db.runTransaction((transaction) async {
        final packDto = await _packService.getDocumentInTransaction(
          packRef,
          transaction,
        );
        final flashcardIdsDto = await _packService.getFlashcardIdsInTransaction(
          packId,
          transaction,
        );

        flashcard = flashcard.copyWith(isPaid: packDto.isPaid);

        _flashcardService.setDocumentInTransaction(
          documentReference: flashcardRef,
          dto: FlashcardDto.fromDomain(flashcard),
          transaction: transaction,
        );

        // insert flashcardId to the end of the flashcard_builder field 'flashcardIds'
        final newFlashcardIds = addElement(
          flashcardIdsDto.flashcardIds,
          flashcardRef.id,
        );

        final updatedTagCounts = addTagsToPackMap(
          packDto.tagCounts,
          selectedTags.toIdList(),
        );

        final updatePackDto = UpdatePackDto(
          flashcardIdsPatchDto: FlashcardIdsPatchDto(
            flashcardIds: newFlashcardIds,
          ),
          tagCounts: updatedTagCounts,
          tags: updatedTagCounts.keys.toList(),
          flashcardsCount: packDto.flashcardsCount + 1,
        );

        _packService.updateDocumentInTransaction(
          packRef: packRef,
          dto: updatePackDto,
          transaction: transaction,
        );

        _tagService.setDocumentsInTransaction(newTags, transaction);
      });

      _handleFlashcardAddedToPack(
        packId,
        flashcardRef.id,
        selectedTags.toIdList(),
      );
      _adminPageCache.insertAtStart(packId, flashcard);
      _tagCache.insertAll(0, selectedTags.findNewTags(allAvailableTags));
      return Result.ok(null);
    } on Exception catch (error) {
      return Result.error(error);
    }
  }

  /// Imports many flashcards (e.g. from an Anki deck) into a pack. Cards are
  /// saved in batches, so if something fails part way the cards saved before
  /// stay in the pack and [FlashcardImportSummary.error] is set.
  ///
  /// Cards whose question already exists in the pack are skipped, which makes
  /// it safe to run the same import again after a failure.
  Future<FlashcardImportSummary> importFlashcardsToPack({
    required String packId,
    required List<AnkiCard> cards,
    required bool importTags,
    required void Function(int processed, int total) onProgress,
    Tag? topic,
  }) async {
    const batchSize = 100;
    var imported = 0;
    var skipped = 0;
    var failedImages = 0;

    // Cards already in the pack: an imported card matches one by its Anki
    // note id, or (cards imported before ids were kept, or added by hand)
    // by the same question.
    final existingResult = await getAllFlashcardsInPack(packId);
    final List<Flashcard> existingCards;
    switch (existingResult) {
      case Error<List<Flashcard>>(:final error):
        return FlashcardImportSummary(error: error);
      case Ok<List<Flashcard>>(:final value):
        existingCards = value;
    }
    final bySource = {
      for (final card in existingCards)
        if (card.sourceKey != null) card.sourceKey!: card,
    };
    final byQuestion = <String, Flashcard>{};
    for (final card in existingCards) {
      byQuestion.putIfAbsent(card.question, () => card);
    }
    final claimed = <String>{};
    final seenInFile = <String>{};

    final toImport = <AnkiCard>[];
    final toUpdate = <(Flashcard, AnkiCard)>[];
    final toLink = <(Flashcard, AnkiCard)>[];
    for (var card in cards) {
      // The same card twice in the file.
      if (!seenInFile.add(card.sourceKey ?? 'q:${card.question}')) {
        skipped++;
        continue;
      }
      Flashcard? match = card.sourceKey == null
          ? null
          : bySource[card.sourceKey];
      if (match == null) {
        final sameQuestion = byQuestion[card.question];
        if (sameQuestion != null &&
            (sameQuestion.sourceKey == null ||
                card.sourceKey == null ||
                sameQuestion.sourceKey == card.sourceKey)) {
          match = sameQuestion;
        }
      }
      if (match != null && !claimed.add(match.id)) match = null;
      if (match != null) {
        final url = reusableOcclusionUrl(card, match);
        if (url != null) card = card.withOcclusionUrl(url);
      }

      switch (decideImportAction(
        card,
        match,
        importTags: importTags,
        topic: topic,
      )) {
        case ImportAction.add:
          toImport.add(card);
        case ImportAction.update:
          toUpdate.add((match!, card));
        case ImportAction.link:
          toLink.add((match!, card));
          skipped++;
        case ImportAction.unchanged:
          skipped++;
      }
    }
    final total = toImport.length + toUpdate.length;
    onProgress(0, total);

    // Image-occlusion cards share their note's picture: it is uploaded once.
    final occlusionUploads = <String, Future<String?>>{};
    Future<AnkiCard?> withOcclusionImage(AnkiCard card) async {
      if (!card.isOcclusion ||
          !'${card.question}${card.answer}'.contains(ankiOcclusionImageUrl)) {
        return card;
      }
      final image = card.occlusionImage!;
      final url = await occlusionUploads.putIfAbsent(
        image.key,
        () => _uploadOcclusionImage(image),
      );
      if (url == null) {
        failedImages++;
        return null;
      }
      return card.withOcclusionUrl(url);
    }

    final packRef = _packService.getDocumentReference(packId);
    // Every imported card's tags, used to update the cached tag counts.
    final importedTagIds = <String>[];

    for (var start = 0; start < toImport.length; start += batchSize) {
      final batch = toImport.skip(start).take(batchSize).toList();
      final flashcards = <Flashcard>[];

      // Upload a few images at a time
      const parallelUploads = 5;
      for (var i = 0; i < batch.length; i += parallelUploads) {
        final group = batch.skip(i).take(parallelUploads);
        final uploaded = await Future.wait(
          group.map((ankiCard) async {
            // Without its picture an occlusion card can't be shown.
            final card = await withOcclusionImage(ankiCard);
            if (card == null) return null;
            final ref = _flashcardService.createDocumentReference();
            final questionUrl = await _uploadImportedImage(
              ref.id,
              card.questionImage,
              isQuestion: true,
            );
            final answerUrl = await _uploadImportedImage(
              ref.id,
              card.answerImage,
              isQuestion: false,
            );
            if (card.questionImage != null && questionUrl == null) {
              failedImages++;
            }
            if (card.answerImage != null && answerUrl == null) {
              failedImages++;
            }
            return Flashcard(
              id: ref.id,
              packId: packId,
              question: card.question,
              answer: card.answer,
              tags: importedCardTags(
                card,
                null,
                importTags: importTags,
                topic: topic,
              ),
              questionImageUrl: questionUrl,
              answerImageUrl: answerUrl,
              sourceKey: card.sourceKey,
              sourceImages: card.imagesKey,
            );
          }),
        );
        flashcards.addAll(uploaded.nonNulls);
        onProgress(imported + i + group.length, total);
      }

      try {
        await _db.runTransaction((transaction) async {
          final packDto = await _packService.getDocumentInTransaction(
            packRef,
            transaction,
          );
          final flashcardIdsDto = await _packService
              .getFlashcardIdsInTransaction(packId, transaction);

          var tagCounts = packDto.tagCounts;
          final batchTags = <Tag>{};
          for (final flashcard in flashcards) {
            _flashcardService.setDocumentInTransaction(
              documentReference: _flashcardService.getDocumentReference(
                flashcard.id,
              ),
              dto: FlashcardDto.fromDomain(
                flashcard.copyWith(isPaid: packDto.isPaid),
              ),
              transaction: transaction,
            );
            tagCounts = addTagsToPackMap(tagCounts, flashcard.tags.toIdList());
            batchTags.addAll(flashcard.tags);
          }

          _packService.updateDocumentInTransaction(
            packRef: packRef,
            dto: UpdatePackDto(
              flashcardIdsPatchDto: FlashcardIdsPatchDto(
                flashcardIds: [
                  ...flashcardIdsDto.flashcardIds,
                  ...flashcards.map((f) => f.id),
                ],
              ),
              tagCounts: tagCounts,
              tags: tagCounts.keys.toList(),
              flashcardsCount: packDto.flashcardsCount + flashcards.length,
            ),
            transaction: transaction,
          );

          _tagService.setDocumentsInTransaction(
            batchTags.map(TagDto.fromTagDomain).toList(),
            transaction,
          );
        });
      } on Exception catch (error) {
        _handleFlashcardsImportedInCache(packId, imported, importedTagIds);
        return FlashcardImportSummary(
          imported: imported,
          skippedDuplicates: skipped,
          failedImages: failedImages,
          error: error,
        );
      }

      imported += flashcards.length;
      for (final flashcard in flashcards) {
        importedTagIds.addAll(flashcard.tags.toIdList());
      }
    }

    _handleFlashcardsImportedInCache(packId, imported, importedTagIds);

    // Changed cards are updated in place, so students keep their progress.
    var updated = 0;
    var failedUpdates = 0;
    if (toUpdate.isNotEmpty && (importTags || topic != null)) {
      final newTags = {
        for (final (existing, card) in toUpdate)
          ...importedCardTags(
            card,
            existing,
            importTags: importTags,
            topic: topic,
          ),
      };
      await _tagService.setDocuments(
        newTags.map(TagDto.fromTagDomain).toList(),
      );
    }
    const parallelUpdates = 5;
    for (var i = 0; i < toUpdate.length; i += parallelUpdates) {
      final group = toUpdate.skip(i).take(parallelUpdates);
      final results = await Future.wait(
        group.map((pair) async {
          final (existing, ankiCard) = pair;
          final card = await withOcclusionImage(ankiCard);
          if (card == null) return false;
          final plan = ImportImagePlan.of(card, existing);
          Uint8List? questionBytes;
          Uint8List? answerBytes;
          if (plan.uploadQuestion) {
            questionBytes = await importedImageBytes(card.questionImage!);
            if (questionBytes == null) failedImages++;
          }
          if (plan.uploadAnswer) {
            answerBytes = await importedImageBytes(card.answerImage!);
            if (answerBytes == null) failedImages++;
          }
          final result = await _flashcardService.updateFlashcardEverywhere(
            flashcardId: existing.id,
            partialJson: UpdateFlashcardDto(
              question: card.question,
              answer: card.answer,
              tags: importTags || topic != null
                  ? importedCardTags(
                      card,
                      existing,
                      importTags: importTags,
                      topic: topic,
                    ).toIdList()
                  : null,
            ).toJson(),
            shouldDeleteQuestion: plan.deleteQuestion,
            shouldDeleteAnswer: plan.deleteAnswer,
            questionImageBytes: questionBytes,
            answerImageBytes: answerBytes,
          );
          return result is Ok<void>;
        }),
      );
      updated += results.where((ok) => ok).length;
      failedUpdates += results.where((ok) => !ok).length;
      onProgress(imported + i + group.length, total);
    }

    // Remember which Anki note each card came from, for the next import.
    final linked = [
      for (final (existing, card) in [...toUpdate, ...toLink])
        (existing.id, card),
    ];
    for (var i = 0; i < linked.length; i += 400) {
      final batch = _db.batch();
      for (final (id, card) in linked.skip(i).take(400)) {
        batch.update(_flashcardService.getDocumentReference(id), {
          'sourceKey': ?card.sourceKey,
          'sourceImages': card.imagesKey,
        });
      }
      try {
        await batch.commit();
      } on Exception {
        // Only affects matching on the next import.
      }
    }

    if (updated > 0) {
      _packsCache.invalidate();
      _tagCache.invalidate();
      _adminPageCache.invalidate(packId);
    }
    return FlashcardImportSummary(
      imported: imported,
      updated: updated,
      skippedDuplicates: skipped,
      failedImages: failedImages,
      failedUpdates: failedUpdates,
    );
  }

  /// Uploads the picture of an imported image-occlusion card, like pictures
  /// placed in a card's text. Returns null if it failed.
  static Future<String?> _uploadOcclusionImage(AnkiImage image) async {
    final bytes = await importedImageBytes(image);
    if (bytes == null) return null;
    try {
      return await CloudFunctionService().uploadCardImage(base64Encode(bytes));
    } on Object {
      return null;
    }
  }

  /// Compresses and uploads an imported image. Returns null if it failed, in
  /// which case the card is imported without that image.
  Future<String?> _uploadImportedImage(
    String flashcardId,
    AnkiImage? image, {
    required bool isQuestion,
  }) async {
    if (image == null) return null;
    final bytes = await importedImageBytes(image);
    if (bytes == null) return null;

    final picked = PickedImage(bytes: bytes);
    final result = isQuestion
        ? await _flashcardService.uploadQuestionImageAndGetUrl(
            flashcardId: flashcardId,
            image: picked,
          )
        : await _flashcardService.uploadAnswerImageAndGetUrl(
            flashcardId: flashcardId,
            image: picked,
          );
    return switch (result) {
      Ok<String>(:final value) => value,
      Error<String>() => null,
    };
  }

  /// The picture to upload for an imported card side: several images are
  /// joined into one. Images come from files (phone app) or memory
  /// (website).
  static Future<Uint8List?> importedImageBytes(AnkiImage image) async {
    final inMemory = image.allBytes;
    if (inMemory.isNotEmpty) {
      if (inMemory.length > 1) {
        final joined = stackImageBytes(inMemory);
        if (joined != null) return joined;
      }
      return prepareJpeg(inMemory.first);
    }
    return image.count > 1
        ? await combineImagesVertically(image.paths) ??
              await compressImportedImage(image.path)
        : await compressImportedImage(image.path);
  }

  void _handleFlashcardsImportedInCache(
    String packId,
    int importedCount,
    List<String> tagIds,
  ) {
    if (importedCount == 0) return;
    _packsCache.invalidate();
    _tagCache.invalidate();
    _adminPageCache.invalidate(packId);
    _adminPacksCache.updateItem(
      id: packId,
      copyWith: (item) => item.copyWith(
        flashcardsCount: item.flashcardsCount + importedCount,
        tagCounts: addTagsToPackMap(item.tagCounts, tagIds),
      ),
    );
  }

  // pack cache operations
  void _handleFlashcardDeletedInCache(String packId, List<String> oldTags) {
    _packsCache.invalidate();

    _adminPacksCache.updateItem(
      id: packId,
      copyWith: (item) => item.copyWith(
        flashcardsCount: item.flashcardsCount - 1,
        tagCounts: updatePackTagCounts(item.tagCounts, oldTags, []),
      ),
    );
  }

  void _handleFlashcardTagsUpdatedInCache({
    required String packId,
    required List<String> oldTags,
    required List<String> newTags,
  }) {
    _packsCache.updateItem(
      id: packId,
      copyWith: (item) => item.copyWith(
        tagCounts: updatePackTagCounts(item.tagCounts, oldTags, newTags),
      ),
    );

    _adminPacksCache.updateItem(
      id: packId,
      copyWith: (item) => item.copyWith(
        tagCounts: updatePackTagCounts(item.tagCounts, oldTags, newTags),
      ),
    );
  }

  void _handleFlashcardAddedToPack(
    String packId,
    String flashcardId,
    List<String> newTags,
  ) {
    _packsCache.updateItem(
      id: packId,
      copyWith: (item) => item.copyWith(
        flashcardsCount: item.flashcardsCount + 1,
        newCount: item.newCount + 1,
        tagCounts: updatePackTagCounts(item.tagCounts, [], newTags),
      ),
    );

    _adminPacksCache.updateItem(
      id: packId,
      copyWith: (item) => item.copyWith(
        flashcardsCount: item.flashcardsCount + 1,
        tagCounts: updatePackTagCounts(item.tagCounts, [], newTags),
      ),
    );
  }

  String _getUid() {
    return getCurrentUserAndThrow(
      authService: _authService,
      repoName: "flashcard",
    ).uid;
  }
}

/// The cards an import added to a pack, found to undo it.
class LastImport {
  final List<String> ids;
  final DateTime? from;
  final DateTime? to;

  /// A few of their questions, to recognise the import.
  final List<String> examples;

  const LastImport({
    required this.ids,
    this.from,
    this.to,
    this.examples = const [],
  });
}
