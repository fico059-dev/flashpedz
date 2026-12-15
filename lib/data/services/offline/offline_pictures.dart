import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';

/// Card pictures saved on the device, so downloaded packs and exams show
/// them without internet. (Not on the website.)
class OfflinePictures {
  OfflinePictures._();

  static final instance = OfflinePictures._();

  Directory? _dir;
  final _saved = <String>{};

  /// Finds the pictures saved before. Call once when the app starts.
  Future<void> init({Directory? directory}) async {
    if (kIsWeb) return;
    try {
      final dir =
          directory ??
          Directory(
            '${(await getApplicationSupportDirectory()).path}/'
            'offline_pictures',
          );
      await dir.create(recursive: true);
      _dir = dir;
      _saved
        ..clear()
        ..addAll(
          dir.listSync().whereType<File>().map((f) => f.uri.pathSegments.last),
        );
    } catch (_) {
      // Pictures then always come from the internet.
    }
  }

  /// A file name for a picture's address: two 32-bit FNV-1a hashes (works
  /// the same on phones; the website doesn't save pictures).
  static String fileName(String url) {
    int fnv(int seed) {
      var hash = seed;
      for (final unit in url.codeUnits) {
        hash = ((hash ^ unit) * 0x01000193) & 0xFFFFFFFF;
      }
      return hash;
    }

    String hex(int value) => value.toRadixString(16).padLeft(8, '0');
    return '${hex(fnv(0x811c9dc5))}${hex(fnv(0x9dc5811c))}.img';
  }

  bool isSaved(String url) => _saved.contains(fileName(url));

  File? _file(String url) {
    final dir = _dir;
    return dir == null ? null : File('${dir.path}/${fileName(url)}');
  }

  /// The picture: the saved copy when there is one, otherwise from the
  /// internet.
  ImageProvider provider(String url) {
    if (!kIsWeb && isSaved(url)) {
      final file = _file(url);
      if (file != null) return FileImage(file);
    }
    return NetworkImage(url);
  }

  /// Downloads and saves a picture. Returns whether it is saved.
  Future<bool> save(String url) async {
    if (kIsWeb || isSaved(url)) return isSaved(url);
    final file = _file(url);
    if (file == null) return false;
    final client = HttpClient();
    try {
      final request = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 30));
      final response = await request.close().timeout(
        const Duration(seconds: 60),
      );
      if (response.statusCode != 200) return false;
      final bytes = await consolidateHttpClientResponseBytes(response);
      final temp = File('${file.path}.part');
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(file.path);
      _saved.add(fileName(url));
      return true;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  /// Deletes saved pictures.
  Future<void> remove(Iterable<String> urls) async {
    for (final url in urls) {
      try {
        await _file(url)?.delete();
      } catch (_) {}
      _saved.remove(fileName(url));
    }
  }
}

/// A card picture: from the device when downloaded, else the internet.
ImageProvider cardPicture(String url) => OfflinePictures.instance.provider(url);
