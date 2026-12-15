import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flashcards/data/services/offline/offline_downloads.dart';
import 'package:flashcards/data/services/offline/offline_mode.dart';
import 'package:flashcards/data/services/offline/offline_pictures.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemoryPrefs implements SharedPreferencesAsync {
  final values = <String, String>{};
  @override
  Future<String?> getString(String key) async => values[key];
  @override
  Future<void> setString(String key, String value) async => values[key] = value;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<FakeFirebaseFirestore> _db() async {
  final db = FakeFirebaseFirestore();
  await db.collection('packs').doc('nicu').set({'name': 'NICU'});
  await db
      .collection('packs')
      .doc('nicu')
      .collection('flashcard_ids')
      .doc('all_ids')
      .set({
        'flashcardIds': ['a', 'b'],
      });
  await db.collection('flashcards').doc('a').set({
    'packId': 'nicu',
    'question': 'Q a ![cxr](https://img/a.png)',
    'answer': 'A',
    'tags': <String>[],
    'isPaid': false,
    'answerImageUrl': 'https://img/a-answer.jpg',
  });
  await db.collection('flashcards').doc('b').set({
    'packId': 'nicu',
    'question': 'Q b',
    'answer': 'B',
    'tags': <String>[],
    'isPaid': false,
  });
  await db.collection('flashcards').doc('other').set({
    'packId': 'cardio',
    'question': 'Other pack',
    'answer': 'X',
    'tags': <String>[],
    'isPaid': false,
  });
  await db.collection('custom_sessions').doc('exam1').set({
    'profileId': 'u1',
    'cardCount': 2,
  });
  await db
      .collection('custom_sessions')
      .doc('exam1')
      .collection('flashcard_ids')
      .doc('all_ids')
      .set({
        'flashcardIds': ['a', 'gone'],
      });
  return db;
}

void main() {
  test('a pack: its cards and pictures are downloaded and listed', () async {
    final db = await _db();
    final saved = <String>[];
    final prefs = _MemoryPrefs();
    final downloads = OfflineDownloads(
      db: () => db,
      uid: () => 'u1',
      prefs: prefs,
      savePicture: (url) async {
        saved.add(url);
        return !url.endsWith('.jpg'); // One fails: not counted.
      },
      removePictures: (_) async {},
    );
    final steps = <String>[];
    final item = await downloads.downloadPack(
      packId: 'nicu',
      name: 'NICU',
      onProgress: (step, done, total) => steps.add('$step $done/$total'),
    );
    expect(item.cards, 2);
    expect(item.pictures, 1);
    expect(saved.toSet(), {'https://img/a.png', 'https://img/a-answer.jpg'});
    expect(steps.last, 'Pictures 2/2');
    expect(downloads.item(OfflineKind.pack, 'nicu')?.name, 'NICU');

    // Remembered for next time.
    final again = OfflineDownloads(
      db: () => db,
      uid: () => 'u1',
      prefs: prefs,
      savePicture: (_) async => true,
      removePictures: (_) async {},
    );
    await again.load();
    expect(again.items.single.cards, 2);
  });

  test('an exam: its cards (missing ones skipped) and removing it', () async {
    final db = await _db();
    final removed = <String>[];
    final downloads = OfflineDownloads(
      db: () => db,
      uid: () => 'u1',
      prefs: _MemoryPrefs(),
      savePicture: (_) async => true,
      removePictures: (urls) async => removed.addAll(urls),
    );
    final item = await downloads.downloadExam(sessionId: 'exam1', name: 'NICU');
    expect(item.cards, 1);
    expect(item.pictures, 2);
    await downloads.remove(item);
    expect(downloads.items, isEmpty);
    expect(removed, hasLength(2));
  });

  test('saved pictures come from the device', () async {
    final dir = await Directory.systemTemp.createTemp('pics');
    addTearDown(() => dir.delete(recursive: true));
    const url = 'https://img/x.png';
    await File(
      '${dir.path}/${OfflinePictures.fileName(url)}',
    ).writeAsBytes([1, 2, 3]);
    await OfflinePictures.instance.init(directory: dir);
    expect(OfflinePictures.instance.isSaved(url), isTrue);
    expect(cardPicture(url), isA<FileImage>());
    expect(cardPicture('https://img/not-saved.png'), isA<NetworkImage>());
    expect(OfflinePictures.fileName(url), OfflinePictures.fileName(url));
    expect(
      OfflinePictures.fileName(url),
      isNot(OfflinePictures.fileName('https://img/y.png')),
    );
  });

  test('offline only when there is no connection at all', () {
    expect(OfflineMode.isOffline([ConnectivityResult.none]), isTrue);
    expect(OfflineMode.isOffline([]), isTrue);
    expect(OfflineMode.isOffline([ConnectivityResult.wifi]), isFalse);
    expect(
      OfflineMode.isOffline([ConnectivityResult.none, ConnectivityResult.vpn]),
      isFalse,
    );
  });
}
