import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../api/api_client.dart';
import '../api/endpoints.dart';
import '../api/frappe_client.dart';
import '../config/app_config.dart';
import '../debug/console_log.dart';
import 'app_version_info.dart';

/// Outcome of a server-side app-version check. Sealed so callers must handle
/// every case (see `AuthRepository.login`).
sealed class AppVersionCheckResult {
  const AppVersionCheckResult();
}

/// The installed app satisfies the server's minimum and latest version.
class AppVersionUpToDate extends AppVersionCheckResult {
  const AppVersionUpToDate();
}

/// A newer version exists but the current one is still allowed (optional update).
class AppVersionUpdateAvailable extends AppVersionCheckResult {
  const AppVersionUpdateAvailable([this.latestVersionLabel = '']);
  final String latestVersionLabel;
}

/// The installed version is below the server's enforced minimum — the app is
/// blocked until the user updates. [minVersionLabel] is shown to the user.
class AppVersionUpdateRequired extends AppVersionCheckResult {
  const AppVersionUpdateRequired(this.minVersionLabel);
  final String minVersionLabel;
}

/// The version policy could not be fetched and none was cached.
class AppVersionCheckFailed extends AppVersionCheckResult {
  const AppVersionCheckFailed();
}

/// Version policy set by admins in Frappe Spice Settings and served by
/// `spice_next_core.api.controls.get_controls` (LEAP-258; read with
/// [fromControls]). The server only reports min/latest build codes; the
/// comparison against the installed build happens here, in [evaluate].
/// [fromJson] / [toJson] are the on-device cache format.
@immutable
class AppVersionPolicy {
  const AppVersionPolicy({
    required this.minAppVersionCode,
    required this.minAppVersionLabel,
    required this.latestAppVersionCode,
    required this.latestAppVersionLabel,
    this.versionCheckExempt = false,
  });

  final int minAppVersionCode;
  final String minAppVersionLabel;
  final int latestAppVersionCode;
  final String latestAppVersionLabel;

  /// Kept for policies cached before LEAP-258. Frappe exempts a user by
  /// lowering their minimum code in User App Control instead, so a policy
  /// read with [fromControls] never sets this.
  final bool versionCheckExempt;

  /// Parses the `get_controls` response: codes in `minAppVersionCode` /
  /// `latestAppVersionCode`, names in `minAppVersion` / `latestAppVersion`.
  /// A code of 0 means the admin hasn't set it — nobody is blocked or
  /// prompted. Returns null when the minimum code is missing (a backend
  /// without LEAP-258), so the caller falls back to the cached policy.
  static AppVersionPolicy? fromControls(Object? json) {
    if (json is! Map) return null;
    final minCode = _asInt(json['minAppVersionCode']);
    if (minCode == null) return null;
    return AppVersionPolicy(
      minAppVersionCode: minCode,
      minAppVersionLabel: json['minAppVersion']?.toString() ?? '',
      latestAppVersionCode: _asInt(json['latestAppVersionCode']) ?? 0,
      latestAppVersionLabel: json['latestAppVersion']?.toString() ?? '',
    );
  }

  /// Parses the endpoint body (or a cached copy). Returns null when the
  /// minimum code is missing — a policy we can't read must never lock anyone
  /// out.
  static AppVersionPolicy? fromJson(Object? json) {
    if (json is! Map) return null;
    final minCode = _asInt(json['minAppVersionCode']);
    if (minCode == null) return null;
    return AppVersionPolicy(
      minAppVersionCode: minCode,
      minAppVersionLabel: json['minAppVersionLabel']?.toString() ?? '',
      latestAppVersionCode: _asInt(json['latestAppVersionCode']) ?? minCode,
      latestAppVersionLabel: json['latestAppVersionLabel']?.toString() ?? '',
      versionCheckExempt: json['versionCheckExempt'] == true,
    );
  }

  Map<String, Object?> toJson() => {
    'minAppVersionCode': minAppVersionCode,
    'minAppVersionLabel': minAppVersionLabel,
    'latestAppVersionCode': latestAppVersionCode,
    'latestAppVersionLabel': latestAppVersionLabel,
    'versionCheckExempt': versionCheckExempt,
  };

  /// Neither code is set (Frappe sends 0 for a blank field).
  bool get isUnset => minAppVersionCode <= 0 && latestAppVersionCode <= 0;

  /// Decision for an installed build. An unknown build code (`<= 0`, i.e.
  /// package info failed to load) is treated as up to date rather than
  /// blocking the app on our own read failure.
  AppVersionCheckResult evaluate(int installedVersionCode) {
    if (versionCheckExempt || installedVersionCode <= 0) {
      return const AppVersionUpToDate();
    }
    if (installedVersionCode < minAppVersionCode) {
      return AppVersionUpdateRequired(minAppVersionLabel);
    }
    if (installedVersionCode < latestAppVersionCode) {
      return AppVersionUpdateAvailable(latestAppVersionLabel);
    }
    return const AppVersionUpToDate();
  }

  static int? _asInt(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v.trim());
    return null;
  }
}

/// Persists the last policy the server returned so the force-update gate
/// still holds on PIN/biometric unlock while offline.
///
/// Kept per user: Frappe applies a User App Control override (e.g. a lower
/// minimum for an exempt QA login) to that user's response, so one user's
/// policy must not decide for the next user on a shared phone.
abstract interface class AppVersionPolicyStore {
  Future<AppVersionPolicy?> read(String? userName);
  Future<void> write(String? userName, AppVersionPolicy policy);
}

class SecureAppVersionPolicyStore implements AppVersionPolicyStore {
  const SecureAppVersionPolicyStore([
    this._storage = const FlutterSecureStorage(
      aOptions: AndroidOptions(encryptedSharedPreferences: true),
    ),
  ]);

  /// Device-wide policy cached by builds before LEAP-258 (LEAP-144 backend
  /// policy, never per user). Read only as a fallback, never written.
  static const String _legacyKey = 'app_version_policy_v1';
  static const String _keyPrefix = 'app_version_policy_v2:';
  final FlutterSecureStorage _storage;

  static String? _keyFor(String? userName) {
    final u = userName?.trim().toLowerCase() ?? '';
    return u.isEmpty ? null : '$_keyPrefix$u';
  }

  @override
  Future<AppVersionPolicy?> read(String? userName) async {
    try {
      final key = _keyFor(userName);
      final raw =
          (key == null ? null : await _storage.read(key: key)) ??
          await _storage.read(key: _legacyKey);
      if (raw == null || raw.isEmpty) return null;
      return AppVersionPolicy.fromJson(jsonDecode(raw));
    } catch (e) {
      debugPrint('[AppVersion] cached policy unreadable: $e');
      return null;
    }
  }

  @override
  Future<void> write(String? userName, AppVersionPolicy policy) async {
    final key = _keyFor(userName);
    if (key == null) return;
    try {
      await _storage.write(key: key, value: jsonEncode(policy.toJson()));
    } catch (e) {
      debugPrint('[AppVersion] could not cache policy: $e');
    }
  }
}

/// Checks the running app version against the backend's minimum/latest.
///
/// Flow (LEAP-144):
/// - [check] fetches the policy, caches it for that user, and evaluates it.
///   If the fetch fails it falls back to the user's cached policy, so a
///   device that has ever seen a minimum version keeps enforcing it offline.
///   A response with both codes unset (0) does not replace a cached policy:
///   an admin lifts a block by setting the minimum to 1, not by clearing it.
/// - [cachedResult] evaluates the cached policy only — used on unlock so the
///   gate never waits on the network.
/// - With neither a fresh nor a cached policy the result is
///   [AppVersionCheckFailed]; callers let the user through (fail-open) so an
///   unreachable backend can't lock health workers out of the app.
class AppVersionService {
  AppVersionService(
    ApiClient api, {
    AppVersionPolicyStore store = const SecureAppVersionPolicyStore(),
    Future<AppVersionPolicy?> Function()? fetchPolicy,
    FrappeClient? controlsClient,
    int Function()? installedVersionCode,
    Duration timeout = const Duration(seconds: 10),
  }) : _api = api,
       _controlsOverride = controlsClient,
       _store = store,
       _fetchOverride = fetchPolicy,
       _installedVersionCode =
           installedVersionCode ?? (() => AppVersionInfo.current.versionCode),
       _timeout = timeout;

  final ApiClient _api;
  final FrappeClient? _controlsOverride;

  /// Frappe client on this app's session (X-Auth-Token + tenantId) — the
  /// check runs right after login, so the token is already there. Built on
  /// first use: a malformed base URL then fails the check (fail-open / cache)
  /// instead of throwing while the app starts.
  late final FrappeClient _controls =
      _controlsOverride ??
      buildFrappeAiClient(_api, baseUrl: AppConfig.spiceNextCoreApiBaseUrl);
  final AppVersionPolicyStore _store;
  final Future<AppVersionPolicy?> Function()? _fetchOverride;
  final int Function() _installedVersionCode;
  final Duration _timeout;

  static bool _optionalUpdatePending = false;
  static bool _optionalPromptShown = false;
  static String _optionalUpdateLabel = '';

  /// Whether a one-time optional-update prompt should be shown this session.
  static bool get needsOptionalPrompt =>
      _optionalUpdatePending && !_optionalPromptShown;

  /// Latest version label for the optional prompt.
  static String get optionalUpdateLabel => _optionalUpdateLabel;

  /// Records that the optional prompt was shown, so it appears once per session.
  static void markOptionalPromptShown() => _optionalPromptShown = true;

  /// Clears per-session prompt state on logout. The cached policy is kept on
  /// purpose — the force-update gate must survive a logout.
  static void invalidateSessionCache() {
    _optionalUpdatePending = false;
    _optionalPromptShown = false;
    _optionalUpdateLabel = '';
  }

  /// Full URL of the policy endpoint (Frappe `get_controls`).
  static String checkUrl() =>
      _join(AppConfig.spiceNextCoreApiBaseUrl, Endpoints.spiceNextCoreControls);

  static String _join(String base, String path) {
    final b = base.endsWith('/') ? base.substring(0, base.length - 1) : base;
    return '$b$path';
  }

  /// Fetches, caches and evaluates [userName]'s policy; falls back to their
  /// cached one.
  Future<AppVersionCheckResult> check({required String? userName}) async {
    final fresh = await _fetchSafely();
    AppVersionPolicy? policy;
    if (fresh != null && !fresh.isUnset) {
      await _store.write(userName, fresh);
      policy = fresh;
    } else {
      // Fetch failed, or both codes blank: keep enforcing what was saved.
      policy = await _store.read(userName) ?? fresh;
    }
    if (policy == null) {
      debugPrint(
        '[AppVersion] no policy available (fetch failed, none cached)',
      );
      return const AppVersionCheckFailed();
    }
    return _record(policy.evaluate(_installedVersionCode()));
  }

  /// Evaluates [userName]'s cached policy without touching the network.
  Future<AppVersionCheckResult> cachedResult({
    required String? userName,
  }) async {
    final policy = await _store.read(userName);
    if (policy == null) return const AppVersionUpToDate();
    return policy.evaluate(_installedVersionCode());
  }

  AppVersionCheckResult _record(AppVersionCheckResult result) {
    if (result is AppVersionUpdateAvailable) {
      _optionalUpdatePending = true;
      _optionalUpdateLabel = result.latestVersionLabel;
    } else {
      _optionalUpdatePending = false;
    }
    debugPrint(
      '[AppVersion] installed=${_installedVersionCode()} → '
      '${result.runtimeType}',
    );
    return result;
  }

  Future<AppVersionPolicy?> _fetchSafely() async {
    try {
      final fetch = _fetchOverride ?? _fetchFromServer;
      return await fetch().timeout(_timeout);
    } catch (e) {
      ConsoleLog.warn('[AppVersion] policy fetch failed: $e');
      return null;
    }
  }

  Future<AppVersionPolicy?> _fetchFromServer() async {
    ConsoleLog.banner('[PayloadDebug] app-version ${checkUrl()} {}');
    final body = await _controls.postJson(
      Endpoints.spiceNextCoreControls,
      const {},
      receiveTimeout: _timeout,
    );
    ConsoleLog.step(
      '[PayloadDebug] app-version → '
      'min=${body['minAppVersionCode']} latest=${body['latestAppVersionCode']}',
    );
    return AppVersionPolicy.fromControls(body);
  }
}
