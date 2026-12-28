import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../api/api_client.dart';
import '../api/endpoints.dart';
import '../config/app_config.dart';
import '../db/health_facility_dao.dart';
import '../db/ss_linked_village_dao.dart';
import '../analytics/analytics.dart';
import 'auth_repository.dart';
import 'household_consent.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Models — all fields nullable-safe; fromJson handles missing/wrong types.
// ─────────────────────────────────────────────────────────────────────────────

/// SS worker (Shasthya Shebika) assigned under the logged-in SK.
class SsWorker {
  const SsWorker({
    required this.id,
    required this.name,
    this.phoneNumber,
    this.ssId,
    this.subVillages = const [],
  });

  final String id;
  final String name;
  final String? phoneNumber;
  final String? ssId;

  /// Sub-villages explicitly assigned to this SS (from nested `subVillages`).
  final List<SubVillageRef> subVillages;

  factory SsWorker.fromJson(Map<String, dynamic> json) {
    String? str(String k) {
      final v = json[k];
      if (v == null) return null;
      final s = v.toString().trim();
      return s.isEmpty ? null : s;
    }

    final svRaw = json['subVillages'];
    final subVillages = (svRaw is List)
        ? svRaw
            .whereType<Map>()
            .map((m) => SubVillageRef.fromJson(Map<String, dynamic>.from(m)))
            .toList()
        : <SubVillageRef>[];

    return SsWorker(
      id: (json['id'] ?? '').toString(),
      name: str('name') ?? str('firstName') ?? 'SS ${json['id']}',
      phoneNumber: str('phoneNumber'),
      ssId: str('ssId'),
      subVillages: subVillages,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        if (phoneNumber != null) 'phoneNumber': phoneNumber,
        if (ssId != null) 'ssId': ssId,
        'subVillages': subVillages.map((sv) => sv.toJson()).toList(),
      };
}

/// Sub-village reference — used both as a nested SS assignment and in the
/// top-level `subVillages` list from the static-data response.
class SubVillageRef {
  const SubVillageRef({
    required this.id,
    required this.name,
    this.villageId,
    this.code,
  });

  final String id;
  final String name;

  /// Parent village ID — used for village → sub-village cascade filtering.
  final String? villageId;
  final String? code;

  factory SubVillageRef.fromJson(Map<String, dynamic> json) {
    String? str(String k) {
      final v = json[k];
      if (v == null) return null;
      final s = v.toString().trim();
      return s.isEmpty ? null : s;
    }

    return SubVillageRef(
      id: (json['id'] ?? '').toString(),
      name: str('name') ?? (json['id'] ?? '').toString(),
      villageId: str('villageId'),
      code: str('code'),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        if (villageId != null) 'villageId': villageId,
        if (code != null) 'code': code,
      };
}

/// Village assigned to the SK — top-level entry from `villages[]` in the
/// static-data response. `id` maps to LINKED_VILLAGE_IDS for offline sync.
class VillageRef {
  const VillageRef({
    required this.id,
    required this.name,
    this.code,
  });

  final String id;
  final String name;
  final String? code;

  int? get idAsInt => int.tryParse(id);

  factory VillageRef.fromJson(Map<String, dynamic> json) {
    String? str(String k) {
      final v = json[k];
      if (v == null) return null;
      final s = v.toString().trim();
      return s.isEmpty ? null : s;
    }

    return VillageRef(
      id: (json['id'] ?? '').toString(),
      name: str('name') ?? str('villageName') ?? (json['id'] ?? '').toString(),
      code: str('code'),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        if (code != null) 'code': code,
      };
}

/// SK profile snapshot from `userProfile` in the static-data response.
class SkProfile {
  const SkProfile({
    required this.id,
    required this.name,
    this.phone,
    this.email,
    this.fhirId,
    this.supervisorId,
  });

  final String id;
  final String name;
  final String? phone;
  final String? email;
  final String? fhirId;

  /// `userProfile.supervisor.id` — the SK's peer supervisor. Spice sends it
  /// as every assessment's `peerSupervisorId` (0 when there is none).
  final int? supervisorId;

  factory SkProfile.fromJson(Map<String, dynamic> json) {
    String? str(String k) {
      final v = json[k];
      if (v == null) return null;
      final s = v.toString().trim();
      return s.isEmpty ? null : s;
    }

    final first = str('firstName') ?? '';
    final last = str('lastName') ?? '';
    final fullName = [first, last].where((s) => s.isNotEmpty).join(' ');

    return SkProfile(
      id: (json['id'] ?? '').toString(),
      name: str('name') ?? (fullName.isNotEmpty ? fullName : 'SK ${json['id']}'),
      phone: str('phoneNumber'),
      email: str('email') ?? str('username'),
      fhirId: str('fhirId'),
      supervisorId: _supervisorId(json),
    );
  }

  static int? _supervisorId(Map<String, dynamic> json) {
    final supervisor = json['supervisor'];
    // Cached profiles store the flat id; the server nests it.
    final raw = supervisor is Map ? supervisor['id'] : json['supervisorId'];
    if (raw is num) return raw.toInt();
    return raw == null ? null : int.tryParse(raw.toString());
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        if (phone != null) 'phoneNumber': phone,
        if (email != null) 'email': email,
        if (fhirId != null) 'fhirId': fhirId,
        // Written even when null: a cached profile without the key predates
        // it, and [UserHierarchyService.loadForPush] re-downloads that one.
        'supervisorId': supervisorId,
      };
}

/// Health facility reference from `defaultHealthFacility` /
/// `userHealthFacilities[]` in the static-data response.
class HealthFacilityRef {
  const HealthFacilityRef({
    required this.id,
    required this.name,
    this.fhirId,
    this.tenantId,
  });

  final String id;
  final String name;
  final String? fhirId;
  final String? tenantId;

  factory HealthFacilityRef.fromJson(Map<String, dynamic> json) {
    String? str(String k) {
      final v = json[k];
      if (v == null) return null;
      final s = v.toString().trim();
      return s.isEmpty ? null : s;
    }

    return HealthFacilityRef(
      id: (json['id'] ?? '').toString(),
      name: str('name') ?? str('facilityName') ?? (json['id'] ?? '').toString(),
      fhirId: str('fhirId'),
      tenantId: str('tenantId'),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        if (fhirId != null) 'fhirId': fhirId,
        if (tenantId != null) 'tenantId': tenantId,
      };
}

// ─────────────────────────────────────────────────────────────────────────────
// Service
// ─────────────────────────────────────────────────────────────────────────────

/// Server-side feature flags fetched from `GET /ai-scribe/config` after login.
///
/// All flags default to the safe/off position so an unreachable server never
/// enables a half-baked feature on-device.
class FeatureFlags {
  const FeatureFlags({this.voiceSampleCollectionEnabled = false});

  factory FeatureFlags.fromJson(Map<String, dynamic> json) => FeatureFlags(
        voiceSampleCollectionEnabled:
            json['voice_sample_collection_enabled'] as bool? ?? false,
      );

  /// Whether raw audio should be staged for backend training analysis.
  final bool voiceSampleCollectionEnabled;

  static const FeatureFlags defaults = FeatureFlags();
}

/// Server-side kill-switch fetched from
/// `shukhee_integration.api.settings.get_controls` -- a DIFFERENT backend/
/// auth posture than [FeatureFlags] (POST + X-Auth-Token against
/// [AppConfig.shukheeApiBaseUrl], not an open GET against the ai-scribe
/// service), so kept as its own class rather than folded into FeatureFlags:
/// one service's unreachability must never blank out the other's
/// already-fetched value.
///
/// Defaults OFF so an unreachable server (or a backend whose gateway route
/// for shukhee_integration isn't live yet) never shows the teleconsult
/// feature. The mobile app ANDs this with the build-time
/// [AppConfig.teleconsultEnabled] flag -- see [isTeleconsultVisible].
class ShukheeControls {
  const ShukheeControls({this.teleconsultEnabled = false});

  factory ShukheeControls.fromJson(Map<String, dynamic> json) {
    final raw = json['teleconsultEnabled'];
    return ShukheeControls(teleconsultEnabled: raw is bool ? raw : false);
  }

  final bool teleconsultEnabled;

  static const ShukheeControls defaults = ShukheeControls();
}

/// Both the build-time compiled flag AND the backend-driven kill-switch
/// must be true for the Shukhee teleconsult feature to be visible -- see
/// [ShukheeControls] and [AppConfig.teleconsultEnabled].
bool isTeleconsultVisible({required bool buildFlag, required bool backendFlag}) =>
    buildFlag && backendFlag;

/// Fetches and caches the full static-data hierarchy from
/// `POST /spice-service/static-data/user-data`.
///
/// One HTTP call returns:
///   - SK profile (`userProfile`)
///   - Assigned villages (`villages[]`) → persisted as LINKED_VILLAGE_IDS
///   - Assigned sub-villages (`subVillages[]`) — top-level flat list
///   - SS workers (`shasthyaShebikas[]`) — each with nested `subVillages`
///   - Assigned workflow IDs (`workflowIds[]`)
///   - Default health facility (`defaultHealthFacility`)
///
/// Session memory is the fast path; a durable snapshot is also written to
/// secure storage so cold start / offline PIN unlock can still populate
/// enrollment SS and Village dropdowns. Call [invalidate] after logout; the
/// disk copy is kept, tagged with its owner, and only read for that user.
///
/// [prefetch] is the preferred entry-point — call it once after login so all
/// downstream getters are guaranteed to return without a network round-trip.
class UserHierarchyService extends ChangeNotifier {
  UserHierarchyService(
    this._api,
    this._auth, {
    HealthFacilityDao? healthFacilities,
    SsLinkedVillageDao? ssLinkedVillages,
  })  : _healthFacilities = healthFacilities,
        _ssLinkedVillages = ssLinkedVillages {
    // Created at app start (main.dart initState), before any login can
    // overwrite the stored user id.
    _legacyAdopted = _adoptLegacyCache();
  }

  late final Future<void> _legacyAdopted;

  /// A network load has started saving a fresh disk copy this app run.
  bool _freshCacheSaved = false;

  /// One-time upgrade step: a disk copy saved before copies carried an owner
  /// has no owner key at all. Builds before that deleted the copy on every
  /// sign-out, so a copy left at app start belongs to the user whose id is
  /// still stored (the id is only replaced by the next login) — tag it with
  /// that id. Without it, an SK who updates and opens the app offline would
  /// have empty village / SS options until next online.
  Future<void> _adoptLegacyCache() async {
    try {
      final cache = await _auth.loadUserHierarchyCache();
      if (cache == null || cache.containsKey(_ownerKey)) return;
      final me = await _auth.userId();
      if (me == null) return; // no one to give it to; never read (untagged)
      // A network load may have saved a fresh copy while this one was being
      // read; writing the old copy now would overwrite it. Checked right
      // before the write, with no await in between.
      if (_freshCacheSaved) return;
      await _auth.saveUserHierarchyCache({...cache, _ownerKey: me});
    } on Object catch (e) {
      debugPrint('[UserHierarchyService] legacy copy not adopted: $e');
    }
  }

  final ApiClient _api;
  final AuthRepository _auth;
  final HealthFacilityDao? _healthFacilities;
  final SsLinkedVillageDao? _ssLinkedVillages;

  List<SsWorker>? _ssWorkers;
  List<VillageRef>? _villages;
  List<SubVillageRef>? _subVillages;
  SkProfile? _skProfile;
  List<int> _workflowIds = const [];
  HealthFacilityRef? _defaultFacility;
  HouseholdConsent _householdConsent = HouseholdConsent.none;
  FeatureFlags _featureFlags = FeatureFlags.defaults;
  ShukheeControls _shukheeControls = ShukheeControls.defaults;
  String? _error;
  bool _flagsFetched = false;

  // ── Loading model ────────────────────────────────────────────────────
  // Two sources produce the lists: the network (fresh) and this user's disk
  // copy (the last network result). Neither writes them directly — both
  // hand their data to [_publish], the only writer, which accepts it only
  // for the current [_session] and never lets disk data replace network
  // data. Sign-out ([invalidate]) starts a new session, cancels the running
  // request and clears the lists, so nothing from the old session can land.
  int _session = 0;
  _Source _source = _Source.none;

  /// This session's network load has finished: succeeded, or failed and
  /// fell back to the disk copy. [prefetch] then stops re-fetching.
  bool _settled = false;

  /// The published profile is a disk copy saved before `supervisorId` was
  /// kept, so it cannot tell "no supervisor" from "not recorded".
  bool _profileOutdated = false;

  CancelToken? _cancel;
  // This session's network load — callers that arrive while it runs share it.
  Future<void>? _inflightFetch;
  // The last load started, from any session. A new load starts after it, so
  // a cancelled load's last writes can never land after the new user's.
  Future<void> _lastFetch = Future<void>.value();

  static const _ownerKey = '_ownerUserId';

  List<SsWorker>? get ssWorkers => _ssWorkers;
  List<VillageRef>? get villages => _villages;
  List<SubVillageRef>? get subVillages => _subVillages;
  SkProfile? get skProfile => _skProfile;
  List<int> get workflowIds => _workflowIds;
  HealthFacilityRef? get defaultFacility => _defaultFacility;

  /// The household Terms and Conditions (LEAP-302), [HouseholdConsent.none]
  /// until user-data or this user's disk copy has loaded.
  HouseholdConsent get householdConsent => _householdConsent;
  FeatureFlags get featureFlags => _featureFlags;
  ShukheeControls get shukheeControls => _shukheeControls;
  bool get loading => _inflightFetch != null;
  String? get error => _error;

  /// Ensures data is loaded. Safe to call multiple times — only one attempt
  /// (network, with disk fallback) runs until [invalidate] or [forceRefresh].
  /// Fetch server-side feature flags immediately. Safe to call anytime —
  /// fire-and-forget, never throws. Called by main.dart on every sign-in.
  Future<void> refreshFeatureFlags() => _fetchFeatureFlags();

  /// Fetch the Shukhee teleconsult kill-switch immediately. Safe to call
  /// anytime — fire-and-forget, never throws. Called alongside
  /// [refreshFeatureFlags] wherever that's called from.
  Future<void> refreshShukheeControls() => _fetchShukheeControls();

  /// Make the village / sub-village lists available without touching the
  /// network: no-op when already loaded, else apply this user's disk copy.
  /// For save and push paths that must not wait on a request (an offline
  /// save would otherwise sit through the connect timeout and retries of
  /// [prefetch]). Safe while a network load runs: the disk copy is applied
  /// only if the network data has not landed by the time it is read.
  Future<void> loadCachedOnly() async {
    if (_settled || _source != _Source.none) return;
    final session = _session;
    final cache = await _readOwnCache();
    if (cache != null) _publishDisk(session, cache);
  }

  /// [loadCachedOnly] for push paths, plus one network load when the disk
  /// profile predates `supervisorId`. Otherwise an SK who stays signed in
  /// after the upgrade would send `peerSupervisorId` 0 until something else
  /// re-downloads the profile. A failed load settles on the disk copy, so
  /// this tries at most once per session. The push waits at most [maxWait]:
  /// on a slow network the load (with its retries) finishes in the
  /// background and the next push has the supervisor.
  Future<void> loadForPush({
    Duration maxWait = const Duration(seconds: 10),
  }) async {
    await loadCachedOnly();
    if (!_profileOutdated || _settled) return;
    await prefetch().timeout(maxWait, onTimeout: () {});
  }

  /// Publish a disk copy; a copy that fails to parse counts as no copy
  /// (callers are save paths and the load fallback, which must not throw).
  bool _publishDisk(int session, Map<String, dynamic> cache) {
    try {
      return _publish(session, cache, _Source.disk);
    } on Object catch (e) {
      debugPrint('[UserHierarchyService] disk copy unusable: $e');
      return false;
    }
  }

  /// The only writer of the hierarchy lists. Applies [entity] only if it was
  /// produced in the current [session] and is at least as fresh as what is
  /// held (network beats disk). Returns whether it was applied.
  bool _publish(int session, Map<String, dynamic> entity, _Source source) {
    if (session != _session || source.index < _source.index) return false;
    _applyEntity(entity);
    _source = source;
    final cachedProfile = entity['skProfile'];
    _profileOutdated = source == _Source.disk &&
        cachedProfile is Map &&
        !cachedProfile.containsKey('supervisorId');
    notifyListeners();
    return true;
  }

  /// The one reader of the disk copy, used by every path. Returns it only
  /// when it belongs to the signed-in user and holds at least one list;
  /// otherwise (none, another user's, untagged, empty, or unreadable) null.
  /// An untagged copy is nobody's (a copy from before owner tags was
  /// already tagged at app start by [_adoptLegacyCache]), so it is never
  /// shown — the next network load replaces it with a tagged one.
  Future<Map<String, dynamic>?> _readOwnCache() async {
    try {
      await _legacyAdopted;
      final cache = await _auth.loadUserHierarchyCache();
      if (cache == null) return null;
      final owner = cache[_ownerKey];
      final me = await _auth.userId();
      if (owner == null || me == null || '$owner' != '$me') return null;
      bool hasItems(String key) {
        final v = cache[key];
        return v is List && v.isNotEmpty;
      }

      if (!hasItems('ssWorkers') &&
          !hasItems('villages') &&
          !hasItems('subVillages')) {
        return null;
      }
      return cache;
    } on Object catch (e) {
      // Secure-storage / keystore failure or a damaged copy: no cache.
      debugPrint('[UserHierarchyService] disk copy unreadable: $e');
      return null;
    }
  }

  Future<void> prefetch({bool forceRefresh = false}) async {
    if (!forceRefresh && _settled) {
      // Hierarchy data is cached — still fetch feature flags once per session.
      if (!_flagsFetched) {
        _flagsFetched = true;
        unawaited(_fetchFeatureFlags());
        unawaited(_fetchShukheeControls());
      }
      return;
    }
    final running = _inflightFetch;
    if (running != null) return running;
    final session = _session;
    final cancel = _cancel = CancelToken();
    final fetch = _lastFetch.then(
        (_) => _doFetch(session, cancel, forceRefresh: forceRefresh));
    _inflightFetch = fetch;
    // The chain only orders loads; it must never carry a failure forward,
    // or one bad load would block every later one until a restart.
    _lastFetch = fetch.then<void>((_) {}, onError: (Object _) {});
    notifyListeners();
    try {
      await fetch;
    } finally {
      if (identical(_inflightFetch, fetch)) {
        _inflightFetch = null;
        notifyListeners();
      }
    }
  }

  /// Returns the SS list, fetching if not yet loaded.
  Future<List<SsWorker>> getSsWorkers({bool forceRefresh = false}) async {
    await prefetch(forceRefresh: forceRefresh);
    return _ssWorkers ?? const [];
  }

  /// Returns top-level village list assigned to the SK.
  Future<List<VillageRef>> getVillages({bool forceRefresh = false}) async {
    await prefetch(forceRefresh: forceRefresh);
    return _villages ?? const [];
  }

  /// Returns top-level sub-village list assigned to the SK.
  Future<List<SubVillageRef>> getSubVillages({bool forceRefresh = false}) async {
    await prefetch(forceRefresh: forceRefresh);
    return _subVillages ?? const [];
  }

  /// One network load for [session]: produce the data, hand it to
  /// [_publish], then save it. Never throws. After every wait it checks the
  /// session, so a sign-out in between leaves no trace.
  Future<void> _doFetch(
    int session,
    CancelToken cancel, {
    bool forceRefresh = false,
  }) async {
    if (session != _session) return;
    _error = null;
    try {
      final resp =
          await _api.dio.post(Endpoints.staticUserData, cancelToken: cancel);
      final data = resp.data;

      // Response shape: { "entity": { ... } } or flat { ... }
      Map<String, dynamic> entity;
      if (data is Map && data['entity'] is Map) {
        entity = Map<String, dynamic>.from(data['entity'] as Map);
      } else if (data is Map) {
        entity = Map<String, dynamic>.from(data);
      } else {
        entity = const {};
      }

      if (!_publish(session, entity, _Source.network)) return;
      await _persistSideEffectsFromNetwork(session, entity);
      if (session != _session) return;
      await _persistHierarchyCache(session);
      if (session != _session) return;
      _settled = true;
      _flagsFetched = true;
      // Fire-and-forget: flags failure must never fail the hierarchy load.
      unawaited(_fetchFeatureFlags());
      unawaited(_fetchShukheeControls());

      debugPrint(
          '[UserHierarchyService] Loaded: ${_ssWorkers!.length} SS, '
          '${_villages!.length} villages, ${_subVillages!.length} sub-villages, '
          '${_workflowIds.length} workflows');
    } catch (e) {
      if (session != _session) return;
      _error = e.toString();
      debugPrint('[UserHierarchyService] Fetch failed: $e');
      // Network data already published this session (a save failed after
      // it) is the freshest there is; otherwise fall back to the disk copy.
      final hydrated =
          _source == _Source.network || await _hydrateFromDisk(session);
      if (session != _session) return;
      if (hydrated) {
        _settled = true;
        _error = null;
        debugPrint(
            '[UserHierarchyService] Hydrated from disk cache: '
            '${_ssWorkers?.length ?? 0} SS, '
            '${_villages?.length ?? 0} villages, '
            '${_subVillages?.length ?? 0} sub-villages');
      } else {
        // An explicit refresh that failed keeps what it had; otherwise stay
        // unsettled so a later prefetch retries (e.g. network returns after
        // a cold offline open).
        _settled = forceRefresh && _ssWorkers != null;
      }
    }
  }

  /// Parse [entity] completely, then assign every field at once: if any
  /// part fails to parse this throws before anything changes, so the lists
  /// are never half one copy and half another.
  void _applyEntity(Map<String, dynamic> entity) {
    List<T> parseList<T>(Object? raw, T Function(Map<String, dynamic>) f) =>
        raw is List
            ? raw
                .whereType<Map>()
                .map((m) => f(Map<String, dynamic>.from(m)))
                .toList()
            : <T>[];

    final ssWorkers = parseList(
        entity['shasthyaShebikas'] ?? entity['ssWorkers'], SsWorker.fromJson);
    final villages = parseList(entity['villages'], VillageRef.fromJson);
    final subVillages =
        parseList(entity['subVillages'], SubVillageRef.fromJson);
    final profileRaw = entity['userProfile'] ?? entity['skProfile'];
    final skProfile = profileRaw is Map
        ? SkProfile.fromJson(Map<String, dynamic>.from(profileRaw))
        : null;
    final wfRaw = entity['workflowIds'];
    final workflowIds = (wfRaw is List)
        ? wfRaw.whereType<num>().map((n) => n.toInt()).toList()
        : const <int>[];
    final facRaw = entity['defaultHealthFacility'] ?? entity['defaultFacility'];
    final facility = facRaw is Map
        ? HealthFacilityRef.fromJson(Map<String, dynamic>.from(facRaw))
        : null;
    final consent = HouseholdConsent.fromJson(entity['consentForm']);

    _ssWorkers = ssWorkers;
    _villages = villages;
    _subVillages = subVillages;
    if (skProfile != null) _skProfile = skProfile;
    _workflowIds = workflowIds;
    if (facility != null) _defaultFacility = facility;
    _householdConsent = consent;
  }


  /// Save the side data from a network load (upazila, area, linked
  /// villages, SS ids, SS links, FHIR ids, facilities). The session is
  /// checked before every write, so a sign-out part-way through stops it
  /// and one user's values are never saved next to another's.
  Future<void> _persistSideEffectsFromNetwork(
    int session,
    Map<String, dynamic> entity,
  ) async {
    bool signedOut() => session != _session;
    String? upazilaName;
    final chiefsRaw = entity['chiefdoms'];
    debugPrint('[UserHierarchyService] chiefdoms raw: $chiefsRaw');
    if (chiefsRaw is List && chiefsRaw.isNotEmpty) {
      final first = chiefsRaw.first;
      if (first is Map) {
        final v = first['name'];
        if (v != null) upazilaName = v.toString().trim();
      }
    }
    debugPrint('[UserHierarchyService] upazila → $upazilaName');
    if (signedOut()) return;
    await _auth.saveUpazila(upazilaName);
    // GA (LEAP-152) union_area: the SK's unions are the user-data `villages`.
    final unionArea =
        Analytics.unionAreaLabel((_villages ?? const []).map((v) => v.name));
    if (signedOut()) return;
    await _auth.saveArea(unionArea);
    if (signedOut()) return;
    Analytics.setLocation(upazila: upazilaName, unionArea: unionArea);

    // ── Persist LINKED_VILLAGE_IDS for offline sync ──────────────────────
    // Mirror Android MetaRepository: use sub-villages nested within each
    // SS worker (shasthyaShebikas[].subVillages) as the primary scope —
    // these are the most specific IDs and match exactly what the server
    // used when it assigned data to this SK's caseload. Fall back to the
    // top-level `subVillages` list, then to `villages` only as a last
    // resort (village-level IDs return the entire village, not just this
    // SK's area, and produce oversized bundles).
    final ssSubIds = _ssWorkers!
        .expand((ss) => ss.subVillages)
        .map((sv) => int.tryParse(sv.id))
        .whereType<int>()
        .toList();
    final topSubIds = _subVillages!
        .map((sv) => int.tryParse(sv.id))
        .whereType<int>()
        .toList();
    final villageOnlyIds = _villages!
        .map((v) => v.idAsInt)
        .whereType<int>()
        .toList();
    final linkedIds = ssSubIds.isNotEmpty
        ? ssSubIds
        : (topSubIds.isNotEmpty ? topSubIds : villageOnlyIds);
    debugPrint(
        '[UserHierarchyService] villageId candidates: '
        'ssSubIds=${ssSubIds.length} topSubIds=${topSubIds.length} '
        'villageIds=${villageOnlyIds.length} → using ${linkedIds.length}');
    if (linkedIds.isNotEmpty) {
      if (signedOut()) return;
      await _auth.saveLinkedVillageIds(linkedIds);
    }

    // Persist SS worker IDs so OfflineSyncService can filter bundle
    // households by shasthyaShebikaId (mirrors Android caseload scoping).
    final ssIds = _ssWorkers!
        .map((ss) => int.tryParse(ss.id))
        .whereType<int>()
        .toList();
    if (ssIds.isNotEmpty) {
      if (signedOut()) return;
      await _auth.saveSsWorkerIds(ssIds);
    }
    debugPrint(
        '[UserHierarchyService] Saved ${ssIds.length} SS worker IDs: $ssIds');

    if (_ssLinkedVillages != null && _ssWorkers != null) {
      try {
        if (signedOut()) return;
        await _ssLinkedVillages!.replaceFromSsWorkers(_ssWorkers!);
      } on Object catch (e) {
        debugPrint('[UserHierarchyService] SS linked villages persist failed: $e');
      }
    }

    // Persist FHIR Practitioner ID and org FHIR ID so OfflineSyncService can
    // read them from AuthRepository without a second user-data call (P1).
    final userFhirId = _skProfile?.fhirId;
    if (userFhirId != null && userFhirId.isNotEmpty) {
      if (signedOut()) return;
      await _auth.saveUserFhirId(userFhirId);
      debugPrint('[UserHierarchyService] Saved userFhirId: $userFhirId');
    }
    final orgFhirId = _defaultFacility?.fhirId;
    if (orgFhirId != null && orgFhirId.isNotEmpty) {
      if (signedOut()) return;
      await _auth.saveOrganizationFhirId(orgFhirId);
      debugPrint('[UserHierarchyService] Saved orgFhirId: $orgFhirId');
    }

    // Android MetaRepository.saveHealthFacilityInDb — nearest + user sites
    // filtered by villages[].linkedVillages intersection, into SQLite.
    final facilitiesDao = _healthFacilities;
    if (facilitiesDao != null) {
      try {
        if (signedOut()) return;
        final n = await facilitiesDao.replaceFromUserDataEntity(entity);
        debugPrint(
          '[UserHierarchyService] Saved $n health facilities for referral spinner',
        );
      } on Object catch (e) {
        debugPrint('[UserHierarchyService] health facilities persist failed: $e');
      }
    }
  }

  /// Save the lists as this user's disk copy. The owner is read first and
  /// the session checked after, so a sign-out during that read can never
  /// save one user's lists tagged as the next user's. No user id, no copy.
  Future<void> _persistHierarchyCache(int session) async {
    final owner = await _auth.userId();
    if (owner == null || session != _session) return;
    final cache = <String, dynamic>{
      'ssWorkers': _ssWorkers!.map((s) => s.toJson()).toList(),
      'villages': _villages!.map((v) => v.toJson()).toList(),
      'subVillages': _subVillages!.map((sv) => sv.toJson()).toList(),
      'workflowIds': _workflowIds,
      if (_skProfile != null) 'skProfile': _skProfile!.toJson(),
      if (_defaultFacility != null)
        'defaultFacility': _defaultFacility!.toJson(),
      'consentForm': _householdConsent.toJson(),
      _ownerKey: owner,
    };
    _freshCacheSaved = true; // set before the write: see [_adoptLegacyCache]
    await _auth.saveUserHierarchyCache(cache);
  }

  /// Fallback after a failed network load: publish this user's disk copy.
  /// Returns true when the lists now hold it.
  Future<bool> _hydrateFromDisk(int session) async {
    final cache = await _readOwnCache();
    if (cache == null) return false;
    if (!_publishDisk(session, cache)) {
      return session == _session && _source != _Source.none;
    }
    // Re-fetch server-side feature flags on every app start (not just fresh
    // login).
    unawaited(_fetchFeatureFlags());
    unawaited(_fetchShukheeControls());
    return true;
  }

  /// Fetches server-side feature flags from [Endpoints.aiScribeConfig].
  ///
  /// Non-fatal — any error is logged and the defaults (all flags off) remain.
  Future<void> _fetchFeatureFlags() async {
    try {
      // Use AI service base URL (not UHIS backend) — config lives on leapfrog-ai-services.
      final aiBase = AppConfig.scribeBaseUrl.replaceAll(RegExp(r'/+$'), '');
      // Strip /ai-scribe prefix when hitting the service directly (AI_SERVICE_URL set).
      const rawPath = Endpoints.aiScribeConfig;
      final configPath = AppConfig.aiServiceBaseUrl.isNotEmpty &&
              rawPath.startsWith('/ai-scribe')
          ? rawPath.substring('/ai-scribe'.length)
          : rawPath;
      debugPrint('[AudioSample] fetching feature flags from $aiBase$configPath');
      final tempDio = Dio(BaseOptions(
        baseUrl: aiBase,
        connectTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 5),
      ));
      final resp = await tempDio.get(configPath);
      final data = resp.data;
      if (data is Map) {
        _featureFlags = FeatureFlags.fromJson(Map<String, dynamic>.from(data));
        notifyListeners();
        debugPrint('[UserHierarchyService] FeatureFlags: '
            'voiceSampleCollection=${_featureFlags.voiceSampleCollectionEnabled}');
      }
    } catch (e) {
      debugPrint('[UserHierarchyService] _fetchFeatureFlags failed (non-fatal): $e');
    }
  }

  /// Fetches the server-side Shukhee teleconsult kill-switch from
  /// [Endpoints.shukheeGetControls] (against [AppConfig.shukheeApiBaseUrl],
  /// authenticated -- a different base/auth posture than [_fetchFeatureFlags]).
  ///
  /// Non-fatal — any error (including the "no gateway route yet" 404 some
  /// backends currently return) leaves [ShukheeControls.defaults]
  /// (`teleconsultEnabled: false`) in place, same posture as
  /// [_fetchFeatureFlags].
  Future<void> _fetchShukheeControls() async {
    try {
      final raw = _api.exportAuthToken();
      if (raw == null) return; // not authenticated yet
      const prefix = 'Bearer ';
      final token = raw.startsWith(prefix) ? raw.substring(prefix.length) : raw;
      final tempDio = Dio(BaseOptions(
        baseUrl: AppConfig.shukheeApiBaseUrl,
        connectTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 5),
      ));
      final headers = <String, String>{'X-Auth-Token': 'Bearer $token'};
      final tenantId = _api.tenantId;
      if (tenantId != null && tenantId.isNotEmpty) headers['tenantId'] = tenantId;
      final resp = await tempDio.post(
        Endpoints.shukheeGetControls,
        options: Options(headers: headers),
      );
      final data = resp.data;
      final message = data is Map && data['message'] is Map
          ? Map<String, dynamic>.from(data['message'] as Map)
          : (data is Map ? Map<String, dynamic>.from(data) : null);
      if (message != null) {
        _shukheeControls = ShukheeControls.fromJson(message);
        notifyListeners();
        debugPrint('[UserHierarchyService] ShukheeControls: '
            'teleconsultEnabled=${_shukheeControls.teleconsultEnabled}');
      }
    } catch (e) {
      debugPrint('[UserHierarchyService] _fetchShukheeControls failed (non-fatal): $e');
    }
  }

  void invalidate() {
    _ssWorkers = null;
    _villages = null;
    _subVillages = null;
    _skProfile = null;
    _workflowIds = const [];
    _defaultFacility = null;
    _householdConsent = HouseholdConsent.none;
    _featureFlags = FeatureFlags.defaults;
    _shukheeControls = ShukheeControls.defaults;
    _error = null;
    _source = _Source.none;
    _settled = false;
    _profileOutdated = false;
    // New session: the running load (if any) is cancelled and its result
    // dropped; the next prefetch starts fresh for the next user.
    _session++;
    _cancel?.cancel('signed out');
    _cancel = null;
    _flagsFetched = false;
    _inflightFetch = null;
    // The disk copy survives sign-out (UHIS parity) so the same SK can log
    // back in offline; it is tagged with its owner and never read for
    // another user ([_readOwnCache]).
    notifyListeners();
  }
}

/// Where the hierarchy lists currently came from, in order of freshness.
enum _Source { none, disk, network }
