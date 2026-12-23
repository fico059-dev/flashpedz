import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';

/// A pack an admin can tidy.
class TidyPack {
  final String id;
  final String name;

  const TidyPack({required this.id, required this.name});
}

/// One cleanup run of a pack.
class TidyJob {
  final String id;
  final String packName;

  /// running (the AI is working), collecting, ready (drafts to review).
  final String status;
  final int total;

  /// Drafts per state: ready, flagged, failed, skipped, applied, undone,
  /// changed.
  final Map<String, int> counts;
  final double estimateUsd;
  final DateTime? created;

  /// Cards the AI has finished (while running).
  final int? progress;

  /// 'rules' (free, no AI) or 'ai'.
  final String mode;

  const TidyJob({
    required this.id,
    required this.packName,
    required this.status,
    required this.total,
    required this.counts,
    required this.estimateUsd,
    this.created,
    this.progress,
    this.mode = 'ai',
  });

  int count(String state) => counts[state] ?? 0;

  bool get isRunning => status == 'running' || status == 'collecting';
  bool get isReady => status == 'ready';

  static TidyJob fromJson(Map json) {
    final counts = <String, int>{};
    final raw = json['counts'];
    if (raw is Map) {
      raw.forEach((k, v) {
        if (v is num) counts['$k'] = v.toInt();
      });
    }
    final created = json['createdMs'];
    return TidyJob(
      id: '${json['jobId']}',
      packName: '${json['packName'] ?? ''}',
      status: '${json['status'] ?? ''}',
      total: (json['total'] as num?)?.toInt() ?? 0,
      counts: counts,
      estimateUsd: (json['estimateUsd'] as num?)?.toDouble() ?? 0,
      created: created is num
          ? DateTime.fromMillisecondsSinceEpoch(created.toInt())
          : null,
      progress: (json['progress'] as num?)?.toInt(),
      mode: '${json['mode'] ?? 'ai'}',
    );
  }
}

/// How many cards of a pack would be tidied, and its runs.
class TidyOverview {
  final int total;
  final int toTidy;
  final double estimateUsd;
  final List<TidyJob> jobs;

  const TidyOverview({
    required this.total,
    required this.toTidy,
    required this.estimateUsd,
    required this.jobs,
  });
}

/// A card before and after tidying.
class TidyCard {
  final String id;
  final String question;
  final String before;
  final String after;
  final List<String> problems;
  final String state;

  const TidyCard({
    required this.id,
    required this.question,
    required this.before,
    required this.after,
    required this.problems,
    this.state = '',
  });

  static TidyCard fromJson(Map json) => TidyCard(
    id: '${json['id']}',
    question: '${json['question'] ?? ''}',
    before: '${json['before'] ?? ''}',
    after: '${json['after'] ?? ''}',
    problems: (json['problems'] as List? ?? const []).map((p) => '$p').toList(),
    state: '${json['state'] ?? ''}',
  );
}

/// A page of drafts.
class TidyPage {
  final List<TidyCard> cards;
  final String? next;

  const TidyPage({required this.cards, this.next});
}

/// Result of one apply/undo step.
class TidyStep {
  final int done;
  final int changed;
  final int remaining;

  const TidyStep({
    required this.done,
    required this.changed,
    required this.remaining,
  });
}

/// The admin "tidy explanations" functions on the server.
class TidyApi {
  final FirebaseFunctions? _functions;

  TidyApi({FirebaseFunctions? functions}) : _functions = functions;

  FirebaseFunctions get _fn => _functions ?? FirebaseFunctions.instance;

  Future<Map> _call(
    String name,
    Map<String, Object?> data, {
    Duration timeout = const Duration(minutes: 2),
  }) async {
    final result = await _fn
        .httpsCallable(name, options: HttpsCallableOptions(timeout: timeout))
        .call(data);
    final value = result.data;
    return value is Map ? value : const {};
  }

  Future<List<TidyPack>> packs() async {
    final snapshot = await FirebaseFirestore.instance.collection('packs').get();
    final packs = [
      for (final doc in snapshot.docs)
        TidyPack(id: doc.id, name: '${doc.data()['name'] ?? doc.id}'),
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return packs;
  }

  /// [ai]: the paid AI rewrite; otherwise the free cleanup (no AI).
  Future<TidyOverview> overview(
    String packId, {
    bool all = false,
    bool ai = false,
  }) async {
    final json = await _call('tidyOverview', {
      'packId': packId,
      'all': all,
      'mode': ai ? 'ai' : 'rules',
    });
    return TidyOverview(
      total: (json['total'] as num?)?.toInt() ?? 0,
      toTidy: (json['toTidy'] as num?)?.toInt() ?? 0,
      estimateUsd: (json['estimateUsd'] as num?)?.toDouble() ?? 0,
      jobs: [
        for (final job in json['jobs'] as List? ?? const [])
          if (job is Map) TidyJob.fromJson(job),
      ],
    );
  }

  Future<List<TidyCard>> preview(
    String packId, {
    bool all = false,
    bool ai = false,
    int count = 3,
  }) async {
    final json = await _call('previewTidy', {
      'packId': packId,
      'all': all,
      'count': count,
      'mode': ai ? 'ai' : 'rules',
    }, timeout: const Duration(minutes: 9));
    return [
      for (final card in json['cards'] as List? ?? const [])
        if (card is Map) TidyCard.fromJson(card),
    ];
  }

  Future<TidyJob> start(
    String packId, {
    bool all = false,
    bool ai = false,
  }) async => TidyJob.fromJson(
    await _call('startTidy', {
      'packId': packId,
      'all': all,
      'mode': ai ? 'ai' : 'rules',
    }, timeout: const Duration(minutes: 9)),
  );

  Future<TidyJob> check(String jobId) async => TidyJob.fromJson(
    await _call('checkTidy', {
      'jobId': jobId,
    }, timeout: const Duration(minutes: 9)),
  );

  Future<TidyPage> list(String jobId, String state, {String? after}) async {
    final json = await _call('listTidy', {
      'jobId': jobId,
      'state': state,
      if (after != null) 'after': after,
    });
    return TidyPage(
      cards: [
        for (final card in json['cards'] as List? ?? const [])
          if (card is Map) TidyCard.fromJson(card),
      ],
      next: json['next'] as String?,
    );
  }

  /// [state] is 'skipped' or 'ready' (use it).
  Future<void> setState(String jobId, String cardId, String state) =>
      _call('setTidyState', {'jobId': jobId, 'cardId': cardId, 'state': state});

  Future<TidyStep> apply(String jobId) async =>
      _step(await _call('applyTidy', {'jobId': jobId}, timeout: _long));

  Future<TidyStep> undo(String jobId) async =>
      _step(await _call('undoTidy', {'jobId': jobId}, timeout: _long));

  static const _long = Duration(minutes: 9);

  TidyStep _step(Map json) => TidyStep(
    done: (json['done'] as num?)?.toInt() ?? 0,
    changed: (json['changed'] as num?)?.toInt() ?? 0,
    remaining: (json['remaining'] as num?)?.toInt() ?? 0,
  );
}
