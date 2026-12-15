import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

/// Whether the device has no connection. While offline the database
/// answers from what is on the device straight away (instead of waiting
/// for the server first), and answers given are saved on the device; when
/// the connection is back they are sent (synced) automatically.
class OfflineMode extends ValueNotifier<bool> {
  OfflineMode._() : super(false);

  static final instance = OfflineMode._();

  StreamSubscription<List<ConnectivityResult>>? _subscription;

  /// Starts following the connection (phones and tablets only).
  Future<void> start() async {
    if (kIsWeb || _subscription != null) return;
    try {
      final connectivity = Connectivity();
      _apply(await connectivity.checkConnectivity());
      _subscription = connectivity.onConnectivityChanged.listen(_apply);
    } catch (_) {
      // Unknown: stay online.
    }
  }

  static bool isOffline(List<ConnectivityResult> results) =>
      results.isEmpty || results.every((r) => r == ConnectivityResult.none);

  Future<void> _apply(List<ConnectivityResult> results) async {
    final offline = isOffline(results);
    if (offline == value) return;
    value = offline;
    try {
      final db = FirebaseFirestore.instance;
      await (offline ? db.disableNetwork() : db.enableNetwork());
    } catch (_) {}
  }
}
