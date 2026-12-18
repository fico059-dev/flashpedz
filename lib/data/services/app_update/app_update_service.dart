import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// The FlashPedz APK for Android devices without Google Play (e.g. Huawei),
/// used until an admin sets another link.
const defaultAndroidApkUrl =
    'https://github.com/fico059-dev/flashpedz/raw/android-apk/FlashPedz-1.1.4.apk';

/// Where to get the app, shown on the website (set by an admin).
class AppLinks {
  /// The App Store page (iPhone, iPad and Mac).
  final String? iosUrl;

  /// The Android app file (APK) to download and install.
  final String? androidApkUrl;

  const AppLinks({this.iosUrl, this.androidApkUrl});

  static AppLinks fromMap(Map<String, dynamic>? data) {
    String? text(String key) {
      final value = (data?[key] as String?)?.trim();
      return value == null || value.isEmpty ? null : value;
    }

    return AppLinks(
      iosUrl: text('iosUrl'),
      androidApkUrl: text('androidApkUrl'),
    );
  }

  Map<String, dynamic> toMap() => {
    'iosUrl': ?iosUrl,
    'androidApkUrl': ?androidApkUrl,
  };

  /// The APK link, or the default one.
  String get apkUrl => androidApkUrl ?? defaultAndroidApkUrl;
}

/// The update an admin announced: users of an older build are told about
/// it when they open the app.
class UpdateNotice {
  /// The version shown to users, e.g. "1.1.3".
  final String version;

  /// The build number of that version (e.g. 158). Apps with a lower build
  /// number see the notice.
  final int build;

  /// What's new, shown in the notice.
  final String message;

  /// The notice can't be put off: the app can't be used until updated.
  final bool required;

  final String? iosUrl;
  final String? androidUrl;

  /// The same notice with an Android link, when it has none.
  UpdateNotice withAndroidFallback(String url) => androidUrl != null
      ? this
      : UpdateNotice(
          version: version,
          build: build,
          message: message,
          required: required,
          iosUrl: iosUrl,
          androidUrl: url,
        );

  const UpdateNotice({
    required this.version,
    required this.build,
    required this.message,
    this.required = false,
    this.iosUrl,
    this.androidUrl,
  });

  static UpdateNotice? fromMap(Map<String, dynamic>? data) {
    final build = (data?['build'] as num?)?.toInt();
    if (data == null || build == null || build <= 0) return null;
    String? text(String key) {
      final value = (data[key] as String?)?.trim();
      return value == null || value.isEmpty ? null : value;
    }

    return UpdateNotice(
      version: text('version') ?? '',
      build: build,
      message: text('message') ?? '',
      required: data['required'] == true,
      iosUrl: text('iosUrl'),
      androidUrl: text('androidUrl'),
    );
  }

  Map<String, dynamic> toMap() => {
    'version': version,
    'build': build,
    'message': message,
    'required': required,
    'iosUrl': ?iosUrl,
    'androidUrl': ?androidUrl,
  };
}

/// This app's version and build number.
typedef InstalledVersion = ({String version, int build});

/// Reads and (for admins) saves the update notice and the app links,
/// through the server (getAppConfig / setAppConfig), or straight from the
/// database (app_config) if those aren't deployed.
class AppUpdateService {
  final Future<Map<String, dynamic>?> Function() _read;
  final Future<void> Function(Map<String, dynamic>? data) _write;
  final Future<Map<String, dynamic>?> Function() _readLinks;
  final Future<void> Function(Map<String, dynamic> data) _writeLinks;
  final Future<InstalledVersion> Function() _installed;

  AppUpdateService({
    Future<Map<String, dynamic>?> Function()? read,
    Future<void> Function(Map<String, dynamic>? data)? write,
    Future<Map<String, dynamic>?> Function()? readLinks,
    Future<void> Function(Map<String, dynamic> data)? writeLinks,
    Future<InstalledVersion> Function()? installed,
  }) : _read = read ?? (() async => (await _config())['update']),
       _write = write ?? ((data) => _save({'update': data})),
       _readLinks = readLinks ?? (() async => (await _config())['links']),
       _writeLinks = writeLinks ?? ((data) => _save({'links': data})),
       _installed = installed ?? _packageVersion;

  /// Both settings, read once a minute at most.
  static Future<Map<String, Map<String, dynamic>?>>? _configRead;
  static DateTime? _configAt;

  static Future<Map<String, Map<String, dynamic>?>> _config() {
    final at = _configAt;
    if (_configRead == null ||
        at == null ||
        DateTime.now().difference(at) > const Duration(minutes: 1)) {
      _configAt = DateTime.now();
      _configRead = _fetchConfig().catchError((Object error) {
        _configRead = null;
        throw error;
      });
    }
    return _configRead!;
  }

  static Map<String, dynamic>? _map(Object? value) =>
      value is Map ? Map<String, dynamic>.from(value) : null;

  static Future<Map<String, Map<String, dynamic>?>> _fetchConfig() async {
    try {
      final result = await FirebaseFunctions.instance
          .httpsCallable('getAppConfig')
          .call<Object?>();
      final data = _map(result.data) ?? const {};
      return {
        'update': _map(data['update']),
        'links': _map(data['links']),
        'assistant': _map(data['assistant']),
      };
    } on FirebaseFunctionsException catch (error) {
      if (error.code != 'not-found') rethrow;
      // Server not updated yet: straight from the database.
      final docs = FirebaseFirestore.instance.collection('app_config');
      final update = await docs.doc('update').get();
      final links = await docs.doc('links').get();
      return {'update': update.data(), 'links': links.data()};
      // (No assistant setting: the assistant's server isn't there either.)
    }
  }

  static Future<void> _save(Map<String, Object?> data) async {
    await FirebaseFunctions.instance.httpsCallable('setAppConfig').call(data);
    _configRead = null;
  }

  /// Whether every signed-in user may use the AI study assistant (else
  /// only admins). False when the server doesn't say.
  static Future<bool> assistantForEveryone() async =>
      (await _config())['assistant']?['everyone'] == true;

  /// Opens the AI study assistant to everyone, or limits it to admins.
  static Future<void> setAssistantForEveryone(bool everyone) => _save({
    'assistant': {'everyone': everyone},
  });

  /// Where to get the app (App Store and Android APK).
  Future<AppLinks> links() async => AppLinks.fromMap(await _readLinks());

  Future<void> saveLinks(AppLinks links) => _writeLinks(links.toMap());

  static Future<InstalledVersion> _packageVersion() async {
    final info = await PackageInfo.fromPlatform();
    return (version: info.version, build: int.tryParse(info.buildNumber) ?? 0);
  }

  Future<InstalledVersion> installed() => _installed();

  /// The announced update, whether or not this app has it.
  Future<UpdateNotice?> current() async => UpdateNotice.fromMap(await _read());

  /// The announced update if this app is older; null when up to date (or
  /// the build number can't be read).
  Future<UpdateNotice?> check() async {
    final notice = await current();
    if (notice == null) return null;
    final installed = await _installed();
    if (installed.build <= 0 || installed.build >= notice.build) return null;
    return notice;
  }

  Future<void> publish(UpdateNotice notice) => _write(notice.toMap());

  Future<void> turnOff() => _write(null);
}
