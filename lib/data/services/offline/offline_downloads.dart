import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flashcards/data/services/api/dto/flashcards/flashcard/flashcard_dto.dart';
import 'package:flashcards/data/services/offline/offline_pictures.dart';
import 'package:flashcards/domain/models/flashcards/flashcard/flashcard.dart';
import 'package:flashcards/ui/widgets/flashcard/picture_hint.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What can be downloaded for offline study.
enum OfflineKind { pack, exam }

/// A pack or exam downloaded for offline study.
class OfflineItem {
  final OfflineKind kind;
  final String id;
  final String name;
  final int cards;
  final int pictures;
  final DateTime downloadedAt;

  /// The pictures saved for it, removed with it.
  final List<String> pictureUrls;

  const OfflineItem({
    required this.kind,
    required this.id,
    required this.name,
    required this.cards,
    required this.pictures,
    required this.downloadedAt,
    this.pictureUrls = const [],
  });

  Map<String, dynamic> toJson() => {
    'kind': kind.name,
    'id': id,
    'name': name,
    'cards': cards,
    'pictures': pictures,
    'at': downloadedAt.millisecondsSinceEpoch,
    'urls': pictureUrls,
  };

  static OfflineItem? fromJson(Map<String, dynamic> json) {
    final kind = OfflineKind.values.asNameMap()[json['kind']];
    if (kind == null || json['id'] is! String) return null;
    return OfflineItem(
      kind: kind,
      id: json['id'] as String,
      name: json['name'] as String? ?? '',
      cards: (json['cards'] as num?)?.toInt() ?? 0,
      pictures: (json['pictures'] as num?)?.toInt() ?? 0,
      downloadedAt: DateTime.fromMillisecondsSinceEpoch(
        (json['at'] as num?)?.toInt() ?? 0,
      ),
      pictureUrls: [for (final url in json['urls'] as List? ?? []) '$url'],
    );
  }
}

/// How a download is going: [done] of [total] steps, and what it does.
typedef DownloadProgress = void Function(String step, int done, int total);

/// Downloads packs and exams so they can be studied without internet: the
/// cards, the student's progress on them and their pictures are kept on
/// the device. Answers given offline are saved on the device and sent when
/// the connection is back (the database does this by itself).
class OfflineDownloads extends ChangeNotifier {
  final FirebaseFirestore Function() _db;
  final String? Function() _uid;
  final Future<bool> Function(String url) _savePicture;
  final Future<void> Function(Iterable<String> urls) _removePictures;
  SharedPreferencesAsync? _prefsInstance;
  SharedPreferencesAsync get _prefs =>
      _prefsInstance ??= SharedPreferencesAsync();

  OfflineDownloads({
    FirebaseFirestore Function()? db,
    required String? Function() uid,
    Future<bool> Function(String url)? savePicture,
    Future<void> Function(Iterable<String> urls)? removePictures,
    SharedPreferencesAsync? prefs,
  }) : _db = db ?? (() => FirebaseFirestore.instance),
       _uid = uid,
       _savePicture = savePicture ?? OfflinePictures.instance.save,
       _removePictures = removePictures ?? OfflinePictures.instance.remove,
       _prefsInstance = prefs;

  List<OfflineItem> _items = const [];
  String? _loadedFor;

  /// Offline study needs the phone or tablet app.
  static bool get available => !kIsWeb;

  List<OfflineItem> get items => _items;

  OfflineItem? item(OfflineKind kind, String id) {
    for (final item in _items) {
      if (item.kind == kind && item.id == id) return item;
    }
    return null;
  }

  String get _key => 'offline_downloads_${_uid() ?? ''}';

  /// Reads the list of downloads (once per signed-in student).
  Future<void> load() async {
    final uid = _uid();
    if (uid == null || _loadedFor == uid) return;
    try {
      final saved = await _prefs.getString(_key);
      _items = saved == null
          ? const []
          : [
              for (final json in jsonDecode(saved) as List)
                ?OfflineItem.fromJson(Map<String, dynamic>.from(json as Map)),
            ];
    } catch (_) {
      _items = const [];
    }
    _loadedFor = uid;
    notifyListeners();
  }

  Future<void> _keep(OfflineItem item) async {
    _items = [
      item,
      for (final other in _items)
        if (other.kind != item.kind || other.id != item.id) other,
    ];
    notifyListeners();
    try {
      await _prefs.setString(
        _key,
        jsonEncode([for (final item in _items) item.toJson()]),
      );
    } catch (_) {}
  }

  /// Forgets a download and deletes its pictures (the cards stay in the
  /// device's copy until the database clears it).
  Future<void> remove(OfflineItem item) async {
    _items = [
      for (final other in _items)
        if (other.kind != item.kind || other.id != item.id) other,
    ];
    notifyListeners();
    final stillUsed = {for (final other in _items) ...other.pictureUrls};
    await _removePictures(
      item.pictureUrls.where((url) => !stillUsed.contains(url)),
    );
    try {
      await _prefs.setString(
        _key,
        jsonEncode([for (final item in _items) item.toJson()]),
      );
    } catch (_) {}
  }

  String _requireUid() {
    final uid = _uid();
    if (uid == null) throw Exception('Sign in to download.');
    return uid;
  }

  /// Downloads a pack (and its sub-packs): its card list, every card, the
  /// student's progress in it and the pictures.
  Future<OfflineItem> downloadPack({
    required String packId,
    required String name,
    List<String> subPackIds = const [],
    DownloadProgress? onProgress,
  }) async {
    final uid = _requireUid();
    final db = _db();
    final cards = <Flashcard>[];
    final packIds = {packId, ...subPackIds}.toList();
    for (var i = 0; i < packIds.length; i++) {
      final id = packIds[i];
      onProgress?.call('Cards', i, packIds.length);
      final pack = db.collection('packs').doc(id);
      await Future.wait([
        pack.get(),
        pack.collection('flashcard_ids').doc('all_ids').get(),
      ]);
      final snapshot = await db
          .collection('flashcards')
          .where('packId', isEqualTo: id)
          .get();
      for (final doc in snapshot.docs) {
        if (_card(doc.data(), doc.id) case final card?) cards.add(card);
      }
      await db
          .collection('fcp_data')
          .where('profileId', isEqualTo: uid)
          .where('flashcardSnapshot.packId', isEqualTo: id)
          .get();
    }
    final urls = await _savePictures(cards, onProgress);
    final item = OfflineItem(
      kind: OfflineKind.pack,
      id: packId,
      name: name,
      cards: cards.length,
      pictures: urls.length,
      downloadedAt: DateTime.now(),
      pictureUrls: urls,
    );
    await _keep(item);
    return item;
  }

  /// Downloads an exam: its card list, every card, the student's progress
  /// on each and the pictures.
  Future<OfflineItem> downloadExam({
    required String sessionId,
    required String name,
    DownloadProgress? onProgress,
  }) async {
    final uid = _requireUid();
    final db = _db();
    final session = db.collection('custom_sessions').doc(sessionId);
    final results = await Future.wait([
      session.get(),
      session.collection('flashcard_ids').doc('all_ids').get(),
    ]);
    final ids = [
      for (final id in (results[1].data()?['flashcardIds'] as List?) ?? [])
        '$id',
    ];
    final cards = <Flashcard>[];
    var done = 0;
    // A few cards at a time; a card's progress is read even when there is
    // none yet, so "not studied" is known offline too.
    for (var i = 0; i < ids.length; i += 20) {
      final chunk = ids.skip(i).take(20);
      await Future.wait(
        chunk.map((id) async {
          final read = await Future.wait([
            db.collection('flashcards').doc(id).get(),
            db.collection('fcp_data').doc('${uid}_$id').get(),
          ]);
          final card = read[0];
          if (card.exists) {
            if (_card(card.data()!, id) case final parsed?) cards.add(parsed);
          }
        }),
      );
      done += chunk.length;
      onProgress?.call('Cards', done, ids.length);
    }
    final urls = await _savePictures(cards, onProgress);
    final item = OfflineItem(
      kind: OfflineKind.exam,
      id: sessionId,
      name: name,
      cards: cards.length,
      pictures: urls.length,
      downloadedAt: DateTime.now(),
      pictureUrls: urls,
    );
    await _keep(item);
    return item;
  }

  /// A card from the database, or null if it can't be read (it is still
  /// kept on the device; only its pictures are missed).
  static Flashcard? _card(Map<String, dynamic> data, String id) {
    try {
      return FlashcardDto.fromJsonWithId(data, id).toDomain();
    } catch (_) {
      return null;
    }
  }

  Future<List<String>> _savePictures(
    List<Flashcard> cards,
    DownloadProgress? onProgress,
  ) async {
    final urls = {
      for (final card in cards) ...allCardPictureUrls(card),
    }.toList();
    final saved = <String>[];
    var done = 0;
    for (var i = 0; i < urls.length; i += 8) {
      final chunk = urls.skip(i).take(8).toList();
      final ok = await Future.wait(chunk.map(_savePicture));
      for (var j = 0; j < chunk.length; j++) {
        if (ok[j]) saved.add(chunk[j]);
      }
      done += chunk.length;
      onProgress?.call('Pictures', done, urls.length);
    }
    return saved;
  }
}
