import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../app/locale_provider.dart';
import '../../app/post_sync_refresher.dart';
import '../../app/theme.dart';
import '../../core/auth/auth_repository.dart';
import '../../core/auth/auth_state.dart';
import '../../core/sync/sync_connectivity_service.dart';
import '../../core/constants/app_strings.dart';
import '../../core/i18n/app_locale.dart';
import '../../core/db/encounter_dao.dart';
import '../../core/db/household_dao.dart';
import '../../core/db/assessment_dao.dart';
import '../../core/db/follow_up_dao.dart';
import '../../core/db/member_dao.dart';
import '../../core/db/local_dashboard_repository.dart';
import '../../core/models/dashboard_tier.dart';
import '../../core/models/mission_queue_item.dart';
import '../../core/models/programme.dart';
import '../search/member_search_repository.dart';
import '../search/scan_search_screen.dart';
import '../../core/rmnch/deceased_reason.dart';
import '../../core/widgets/patient_filter_panel.dart';
import 'widgets/dashboard_search_field.dart';
import '../visit/assessment_repository.dart';
import '../visit/visit_controller.dart';
import '../../core/db/patient_programmes_dao.dart';
import '../../core/mission/programme_reason.dart';
import '../../core/mission/visited_today.dart';
import '../visit/visit_start_helper.dart';
import '../visit/widgets/widgets.dart';
import 'dashboard_filter_state.dart';
import 'dashboard_repository.dart';
import 'mission_dashboard_repository.dart';
import '../household/enrollment/enrollment_entry_sheet.dart';
import '../cce/cce_alerts_drawer.dart';
import '../cce/cce_repository.dart';
import '../settings/settings_actions.dart';
import '../settings/settings_screen.dart';
import '../settings/widgets/settings_row.dart';
import 'sk_performance_screen.dart';
import '../../core/analytics/analytics.dart';
import '../../core/analytics/analytics_events.dart';

/// AI Mission Dashboard — the operational command center for the SK.
///
/// Answers four questions within 5 seconds:
/// 1. Who needs attention today?
/// 2. Who is at highest risk?
/// 3. What work is pending?
/// 4. What should I do next?
///
/// Spec: AI Mission Dashboard (Screen 2).
class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  UserProfileSummary? _summary;
  String? _villagesLine;

  // Mission data futures consumed by the HTML dashboard composition.
  Future<List<MissionQueueItem>>? _queueFuture;


  // Cached reference to mission repository for change listening.
  MissionDashboardRepository? _missionRepo;
  bool _missionListenerAdded = false;
  PostSyncRefresher? _postSyncRefresher;
  bool _postSyncListenerAdded = false;
  bool _postSyncRefreshing = false;
  
  // Flag to track if data needs refresh when widget becomes visible.
  bool _pendingRefresh = false;

  // Version counter for forcing FutureBuilder rebuilds.
  int _refreshVersion = 0;

  // Notification badge count — referral critical + active counts.
  int _notificationCount = 0;

  // Completed patient IDs for today — cards remain visible but non-navigable.
  Set<String> _completedIds = const {};

  // Inline village chip + need filter + inline search
  List<String> _inlineVillages = const [];
  Set<NeedFilter> _availableNeeds = const {};

  // User-selected filter state — lives above the router (see main.dart) so
  // it survives the context.go() round trip into the visit flow and back.
  late final DashboardFilterState _filterState;
  String? get _selectedVillageChipName => _filterState.selectedVillageChipName;
  Set<NeedFilter> get _selectedNeeds => _filterState.selectedNeeds;
  String get _searchQuery => _filterState.searchQuery;

  // Global member search (patients NOT in the priority queue).
  List<MemberHit> _globalSearchHits = const [];
  bool _globalSearchBusy = false;
  Timer? _globalSearchDebounce;

  // Full unfiltered queue — filter/search applied synchronously from this cache.
  List<MissionQueueItem> _baseQueue = const [];

  /// Today's actionable visit count for the ✦ AI sorted badge.
  /// Always derived from [_baseQueue] with upcoming dropped — never from the
  /// currently applied village/need/search filter (those only shrink the list).
  int _todayVisitCount = 0;
  bool _todayCountLoading = true;

  /// How many queue cards are currently painted. Grows on scroll (§ lazy load).
  /// Full clinical order stays in `_queueFuture` — we only window the widgets.
  static const int _kQueuePageSize = 15;
  int _queueRevealCount = _kQueuePageSize;

  @override
  void initState() {
    debugPrint('[_DashboardScreenState] initState');
    super.initState();
    _filterState = context.read<DashboardFilterState>();
    _reloadStats();
    // Start the queue load synchronously so the first paint can show a spinner
    // (or stale cache on return from a visit) instead of "No missions for today".
    _loadMissionData();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      // Push pending outbound work only — do not warm-pull patients on every
      // Home visit (shows "Downloading patients" on the nav strip for minutes).
      context.read<SyncConnectivityService>().syncIfSessionReady(
            includeWarmPull: false,
          );
      final auth = context.read<AuthState>();
      await _loadSummary(auth);
      await _loadVillagesLine();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Set up listener for mission data changes (e.g., after assessment completion).
    _missionRepo = context.read<MissionDashboardRepository>();
    if (!_missionListenerAdded) {
      _missionListenerAdded = true;
      _missionRepo!.changes.addListener(_onMissionChanges);
    }
    final postSync = context.read<PostSyncRefresher>();
    if (!_postSyncListenerAdded) {
      _postSyncListenerAdded = true;
      _postSyncRefresher = postSync;
      _postSyncRefreshing = postSync.isRefreshing.value;
      postSync.isRefreshing.addListener(_onPostSyncRefreshingChanged);
    }
    _refreshNotificationCount();
  }

  void _onPostSyncRefreshingChanged() {
    if (!mounted) return;
    final refreshing = _postSyncRefresher?.isRefreshing.value ?? false;
    if (_postSyncRefreshing == refreshing) return;
    setState(() => _postSyncRefreshing = refreshing);
  }

  Future<void> _refreshNotificationCount() async {
    try {
      // The bell opens the CCE drawer, so its badge must match the drawer's
      // "N actions needed" (breached + warning), not raw active count.
      final cce = CceRepository(
        followUps: context.read<FollowUpDao>(),
        members: context.read<MemberDao>(),
        assessments: context.read<AssessmentDao>(),
      );
      final alerts = await cce.loadAlerts();
      if (!mounted) return;
      setState(() => _notificationCount = cce.actionsNeededCount(alerts));
    } catch (_) {}
  }

  /// Open CCE alerts, then re-query the badge so a closed follow-up
  /// (wrong number / attempts exhausted) is reflected immediately.
  Future<void> _openCceAlerts({String source = AnalyticsValue.banner}) async {
    Analytics.event(AnalyticsEvent.referralAlertsOpened, {
      AnalyticsParam.source: source,
      AnalyticsParam.count: _notificationCount,
    });
    await CceAlertsDrawer.show(context);
    if (!mounted) return;
    await _refreshNotificationCount();
  }

  /// GA `filter_applied` (LEAP-152). [value] is a fixed key (programme
  /// filter name or `all`), never a village name.
  void _trackFilter(String filter, String action, String? value) =>
      Analytics.event(AnalyticsEvent.filterApplied, {
        AnalyticsParam.source: AnalyticsValue.home,
        AnalyticsParam.filter: filter,
        AnalyticsParam.action: action,
        AnalyticsParam.filterValue: value,
        AnalyticsParam.activeFilters: _selectedNeeds.length +
            (_selectedVillageChipName != null ? 1 : 0),
      });

  /// GA `patient_tapped` from Home (LEAP-152). [list] is `queue` or `search`;
  /// [position] is the 1-based place in the list, to see whether SKs follow
  /// the ranking. No patient id.
  void _trackPatientTap({
    required String list,
    required String target,
    required int position,
    Programme? programme,
    bool? completed,
  }) =>
      Analytics.event(AnalyticsEvent.patientTapped, {
        AnalyticsParam.source: AnalyticsValue.home,
        AnalyticsParam.list: list,
        AnalyticsParam.target: target,
        AnalyticsParam.position: position,
        AnalyticsParam.programme: programme?.name,
        AnalyticsParam.completed: completed,
      });

  /// Debounces GA `search_used` so a typed query logs once, not per key.
  Timer? _searchTrackTimer;
  int? _lastTrackedQueryLength;

  /// GA `search_used` from Home, ~1.5 s after the SK stops typing. Only the
  /// query's length and shape are sent — never the text (names, NID, phone).
  void _scheduleSearchTracking(String query) {
    _searchTrackTimer?.cancel();
    if (query.length < 2) {
      if (query.isEmpty) _lastTrackedQueryLength = null;
      return;
    }
    _searchTrackTimer = Timer(const Duration(milliseconds: 1500), () {
      if (query.length == _lastTrackedQueryLength) return;
      _lastTrackedQueryLength = query.length;
      final hasDigit = query.contains(RegExp(r'\d'));
      final hasLetter = query.contains(RegExp(r'[^\d\s]'));
      Analytics.event(AnalyticsEvent.searchUsed, {
        AnalyticsParam.source: AnalyticsValue.home,
        AnalyticsParam.queryLength: query.length,
        AnalyticsParam.queryType: hasDigit && hasLetter
            ? AnalyticsValue.mixed
            : (hasDigit ? AnalyticsValue.digits : AnalyticsValue.text),
      });
    });
  }

  @override
  void dispose() {
    debugPrint('[_DashboardScreenState] dispose');
    _searchTrackTimer?.cancel();
    _globalSearchDebounce?.cancel();
    _missionRepo?.changes.removeListener(_onMissionChanges);
    _postSyncRefresher?.isRefreshing.removeListener(_onPostSyncRefreshingChanged);
    super.dispose();
  }

  /// Called when mission dashboard data changes (e.g., after assessment).
  void _onMissionChanges() {
    if (!mounted) return;
    debugPrint('[Dashboard] Mission data changed, reloading...');
    // Load new data immediately
    _loadMissionData();
    // If widget is not visible (e.g., user on Tasks tab), the setState might
    // not trigger an immediate rebuild. Set flag so build() can retry.
    _pendingRefresh = true;
  }
  
  /// Check if refresh is pending and trigger reload.
  /// Called from build() to ensure data is fresh when tab becomes visible.
  void _checkPendingRefresh() {
    if (_pendingRefresh && mounted) {
      debugPrint('[Dashboard] Tab became visible with pending refresh');
      _pendingRefresh = false;
      // The FutureBuilder key (using _refreshVersion) will force it to
      // re-subscribe to the current _queueFuture. No need to reload again
      // since _loadMissionData was already called in _onMissionChanges.
    }
  }

  /// Build the header sub-text from the SK's own cached households so the
  /// dashboard never falls back to the generic "Serving your community"
  /// string once data has landed. Empty-result paths leave [_villagesLine]
  /// null so the existing fallback continues to show.
  Future<void> _loadVillagesLine() async {
    debugPrint('[_DashboardScreenState] _loadVillagesLine');
    if (!mounted) return;
    try {
      final hhDao = context.read<HouseholdDao>();
      final rows = await hhDao.getAll(limit: 50);
      final names = <String>{};
      for (final h in rows) {
        final v = h.village?.trim();
        if (v != null && v.isNotEmpty) names.add(v);
        if (names.length >= 3) break;
      }
      if (!mounted) return;
      if (names.isEmpty) return;
      final ordered = names.toList(growable: false);
      final shown = ordered.take(2).join(' · ');
      final remaining = ordered.length > 2 ? ordered.length - 2 : 0;
      setState(() {
        _villagesLine = remaining > 0 ? '$shown · +$remaining more' : shown;
      });
    } on Object catch (e) {
      debugPrint('[Dashboard] villages line failed: $e');
    }
  }

  Future<void> _loadSummary(AuthState auth) async {
    debugPrint('[_DashboardScreenState] _loadSummary');
    if (!mounted) return;
    final s = await auth.userProfileSummary();
    if (!mounted) return;
    setState(() => _summary = s);
  }

  void _reloadStats() {
    // Local-first household count cache for the auth repo.
    final localRepo = context.read<LocalDashboardRepository>();
    final apiRepo = context.read<DashboardRepository>();
    final authRepo = context.read<AuthRepository>();

    localRepo.householdAndMemberCount().then((local) async {
      final counts = local.households > 0
          ? local
          : await apiRepo.householdAndMemberCount();
      try {
        await authRepo.cacheHouseholdCount(counts.households);
      } catch (_) {}
    });
  }

  void _loadMissionData() {
    debugPrint('[_DashboardScreenState] _loadMissionData');
    if (!mounted) return;
    // Provider registers MissionDashboardRepository as non-nullable; reading
    // `T?` would silently return null on miss and strand the screen on its
    // empty state.
    final missionRepo = context.read<MissionDashboardRepository>();
    final encounterDao = context.read<EncounterDao>();
    
    setState(() {
      // Increment version to force FutureBuilder rebuild
      _refreshVersion++;
      _queueRevealCount = _kQueuePageSize;
      _todayCountLoading = true;
      debugPrint('[Dashboard] Loading mission data, version=$_refreshVersion');
      // Load completed patient IDs and filter queue to exclude them
      _queueFuture = _loadFilteredQueue(missionRepo, encounterDao);
    });
  }
  
  /// Load the mission queue, cache it, then apply active filters and return.
  Future<List<MissionQueueItem>> _loadFilteredQueue(
    MissionDashboardRepository missionRepo,
    EncounterDao encounterDao,
  ) async {
    final encounterCompletedIds =
        await encounterDao.completedTodayPatientIds();

    // Persist completed IDs so filtering + card "done" state use the same set.
    // Assign before loadQueue so any concurrent filter apply sees them;
    // setState after so the first paint also marks DONE correctly.
    _completedIds = encounterCompletedIds;

    final rawQueue = await missionRepo.loadQueue(limit: 500);
    // A visit saved on this phone is done today before its encounter syncs.
    final completedIds = {
      ...encounterCompletedIds,
      ...visitedTodayPatientIds(rawQueue),
    };
    _completedIds = completedIds;

    // Keep completed-today patients in the cache so programme filters can still
    // show them (done state) in clinical priority order. Unfiltered dashboard
    // drops them inside filterMissionQueue().
    final queue = rawQueue;

    // Cache full queue so filters can be re-applied synchronously
    // without a repository round-trip on every chip tap.
    final todayCount = _countTodaysActionable(queue, completedIds);
    _baseQueue = queue;

    // Extract distinct village labels for inline chips
    final allVillageLabels = queue
        .map((i) => i.village?.trim())
        .whereType<String>()
        .where((v) => v.isNotEmpty)
        .toSet()
        .toList()
      ..sort();

    final availableNeeds = computeAvailableNeeds(queue);
    if (mounted) {
      // ignore: use_build_context_synchronously
      setState(() {
        _inlineVillages = allVillageLabels;
        _availableNeeds = availableNeeds;
        _todayVisitCount = todayCount;
        _todayCountLoading = false;
      });
    }

    return _buildFilteredList(queue);
  }

  /// Visits that belong on the unfiltered "today" dashboard — not upcoming
  /// and not already completed today.
  static int _countTodaysActionable(
    List<MissionQueueItem> queue,
    Set<String> completedIds,
  ) {
    return queue
        .where(
          (i) =>
              i.tier != DashboardTier.upcoming &&
              (i.patientId == null || !completedIds.contains(i.patientId)),
        )
        .length;
  }

  /// Apply all active filters (village, need category, search query) to [queue]
  /// and return the matching subset. Pure — reads current filter state fields.
  List<MissionQueueItem> _buildFilteredList(List<MissionQueueItem> queue) {
    final scan = _filterState.scan;
    final filtered = filterMissionQueue(
      queue: queue,
      village: _selectedVillageChipName,
      selectedNeeds: _selectedNeeds,
      // A scanned code isn't matched as text: the scan's members are kept.
      searchQuery: scan == null ? _searchQuery : '',
      completedPatientIds: _completedIds,
    );
    if (scan == null) return filtered;
    final ids = {for (final h in scan.hits) h.id};
    return filtered.where((i) => ids.contains(i.patientId)).toList();
  }

  /// Search by an NID or QR card (LEAP-300): the scanned value goes in the
  /// search box, and its members show as a typed search's do.
  Future<void> _scanSearch() async {
    final result = await scanToSearch(context);
    if (result == null || !mounted) return;
    _globalSearchDebounce?.cancel();
    _filterState.setScan(result);
    setState(() {
      _globalSearchHits = const [];
      _globalSearchBusy = false;
    });
    _applyFilters();
  }

  void _clearFilters() {
    _filterState.clear();
    _queueRevealCount = _kQueuePageSize;
    _globalSearchHits = const [];
    _globalSearchDebounce?.cancel();
  }

  void _runGlobalSearch(String q) {
    _globalSearchDebounce?.cancel();
    if (q.trim().length < 2) {
      setState(() {
        _globalSearchHits = const [];
        _globalSearchBusy = false;
      });
      return;
    }
    setState(() => _globalSearchBusy = true);
    _globalSearchDebounce = Timer(const Duration(milliseconds: 400), () async {
      if (!mounted) return;
      try {
        final repo = context.read<MemberSearchRepository>();
        final result = await repo.search(query: q.trim());
        if (!mounted) return;
        final queueIds = _baseQueue
            .map((i) => i.patientId)
            .whereType<String>()
            .toSet();
        final hits = result.matches
            .where((h) => h.id != null && !queueIds.contains(h.id))
            .toList();
        debugPrint(
          '[Dashboard] global search "$q" → ${result.matches.length} total, '
          '${hits.length} not in queue',
        );
        setState(() {
          _globalSearchHits = hits;
          _globalSearchBusy = false;
        });
      } catch (e) {
        debugPrint('[Dashboard] global search error: $e');
        if (mounted) setState(() => _globalSearchBusy = false);
      }
    });
  }

  /// Re-apply current filters to the cached base queue synchronously.
  /// Use for chip toggles and search — avoids a repository round-trip when
  /// only the filter state changed.
  void _applyFilters() {
    if (!mounted) return;
    if (_baseQueue.isEmpty) {
      // Base queue not yet loaded — reload from repo, which populates _baseQueue
      // and then applies active filters at the end of _loadFilteredQueue().
      _loadMissionData();
      return;
    }
    setState(() {
      _refreshVersion++;
      _queueRevealCount = _kQueuePageSize;
      _queueFuture = Future.value(_buildFilteredList(_baseQueue));
    });
  }

  /// Expand the painted window when the SK scrolls near the end of the list.
  void _maybeRevealMore(int total) {
    if (!mounted || total <= _queueRevealCount) return;
    setState(() {
      _queueRevealCount =
          (_queueRevealCount + _kQueuePageSize).clamp(0, total);
    });
  }

  Future<void> _refresh() async {
    final missionRepo = context.read<MissionDashboardRepository>();
    await missionRepo.refresh();
    // refresh() fires _changes once → _onMissionChanges() → _loadMissionData().
    // No explicit call here; that would double-load.
    _reloadStats();
    await _refreshNotificationCount();
  }

  String _greeting() {
    final hour = DateTime.now().hour;
    final part = hour < 12
        ? DashboardStrings.goodMorning
        : (hour < 17
            ? DashboardStrings.goodAfternoon
            : DashboardStrings.goodEvening);
    final first = _summary?.firstName?.trim();
    if (first != null && first.isNotEmpty) {
      return DashboardStrings.greetingNamed(part, first);
    }
    final fallback = context.read<AuthState>().username;
    if (fallback == null || fallback.isEmpty) return part;
    final stub = fallback.split('.').first.split('@').first;
    final cap = stub.isEmpty
        ? ''
        : '${stub[0].toUpperCase()}${stub.substring(1)}';
    return DashboardStrings.greetingNamed(part, cap);
  }

  String? _locationLine() {
    final s = _summary;
    if (s != null) {
      final ward = s.ward;
      final upazila = s.upazila ?? s.area;
      if (ward != null && upazila != null) return '$ward · $upazila';
      if (ward != null) return ward;
      if (upazila != null) return upazila;
    }
    // Profile carries no ward / upazila (uhis-dev SKs are assigned via
    // sub-villages only) — fall back to the village names we already
    // synced into HouseholdDao so the header isn't stuck on the generic
    // "Serving your community" placeholder.
    return _villagesLine;
  }

  /// Begin a visit directly from the dashboard card. Matches the HTML
  /// prototype's "Visit now" — single tap drops the SK into triage.
  /// Falls back to opening the patient detail when the visit can't start.
  Future<void> _startVisitFromQueue(MissionQueueItem item) async {
    debugPrint('[_DashboardScreenState] _startVisitFromQueue patientId=${item.patientId} patientName=${item.patientName}');
    final patientId = item.patientId;
    if (patientId != null && _completedIds.contains(patientId)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            MissionDashboardStrings.completedVisitToast(item.patientName),
          ),
          duration: const Duration(seconds: 2),
        ),
      );
      return;
    }
    if (patientId == null || patientId.isEmpty) {
      if (item.referralId != null) {
        context.push('/referral/${item.referralId}');
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(MissionDashboardStrings.visitMissingPatient),
          ),
        );
      }
      return;
    }
    await _startVisitByPatientId(
      patientId: patientId,
      programme: item.badgePrimaryProgramme,
      patientName: item.patientName,
      patientAge: item.age,
      householdId: item.householdId,
      logPrefix: '[Dashboard]',
    );
  }

  Future<void> _startVisitFromHit(MemberHit hit) async {
    final patientId = hit.id;
    if (patientId == null || patientId.isEmpty) return;
    debugPrint(
      '[Dashboard] global search start visit: patientId=$patientId name=${hit.name}',
    );
    // Derive the correct programme from the patient's enrolled programmes
    // rather than hardcoding Programme.ncd.
    final progDao = context.read<PatientProgrammesDao>();
    final programmes = await progDao.programmesFor(patientId);
    final programme = primaryProgrammeOf(programmes);
    debugPrint('[Dashboard] global search programme resolved: ${programme.name}');
    await _startVisitByPatientId(
      patientId: patientId,
      programme: programme,
      patientName: hit.name,
      householdId: hit.householdId,
      logPrefix: '[Dashboard] global search',
    );
  }

  /// Shared visit-start implementation. Looks up the member record, calls
  /// [startOrResumeVisit], then navigates to the visit flow on success.
  Future<void> _startVisitByPatientId({
    required String patientId,
    required Programme programme,
    required String? patientName,
    required String? householdId,
    int? patientAge,
    String logPrefix = '[Dashboard]',
  }) async {
    final memberDao = context.read<MemberDao>();
    final controller = context.read<VisitController>();
    final member = await memberDao.getByPatientId(patientId);
    // Both id and referenceId are the local autoincrement PK.
    final householdMemberLocalId =
        int.tryParse(member?.referenceId ?? '') ??
        int.tryParse(member?.id ?? '') ??
        0;
    // Server-facing id — the encounter and the pregnancy snapshot are both
    // keyed by FHIR. Falls back to the local id for members not yet registered.
    final memberId = member?.fhirId?.isNotEmpty == true
        ? member!.fhirId
        : (member?.referenceId?.isNotEmpty == true
            ? member!.referenceId
            : member?.id);
    final householdFhirId = member?.householdFhirId?.isNotEmpty == true
        ? member!.householdFhirId
        : householdId;
    // Mirror Android: use sub-village ID for assessment scope so that Android's
    // member-assessment-history pull (scoped to [203, 204, 206]) can find
    // Flutter-submitted assessments. Parent villageId (34) is invisible to it.
    final villageId = member?.subVillageId ?? member?.villageId;
    debugPrint(
      '$logPrefix member lookup: patientId=$patientId '
      'referenceId=${member?.referenceId} memberId=$memberId '
      'villageId=$villageId → householdMemberLocalId=$householdMemberLocalId',
    );
    if (!mounted) return;
    final result = await startOrResumeVisit(
      context,
      controller: controller,
      patientId: patientId,
      programme: programme,
      patientName: patientName,
      patientAge: patientAge,
      householdId: householdId,
    );
    if (!mounted) return;
    if (result.succeeded) {
      final encounterId = result.encounterId!;
      debugPrint('$logPrefix visit started, navigating with origin=dashboard');
      context.go(
        '/patients/visit/$encounterId/flow?origin=dashboard',
        extra: {
          'patientId': patientId,
          'patientName': patientName,
          'patientGender': member?.gender,
          'householdId': householdFhirId,
          'patientAge': patientAge,
          'memberId': memberId,
          'householdMemberLocalId': householdMemberLocalId,
          'villageId': villageId,
        },
      );
      return;
    }
    if (result.messageAlreadyShown) return;
    debugPrint('$logPrefix visit start failed: ${controller.error}');
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          controller.error ?? MissionDashboardStrings.visitStartFailed,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Check if a refresh is pending (e.g., assessment completed while on another tab)
    _checkPendingRefresh();

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
      child: Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surfaceContainer,
      // Pink "+ Enrol new" FAB — fixed bottom-right per spec §2.1. Opens
      // QR enrolment flow when the route lands; for now surfaces a snackbar
      // so the SK gets clear feedback rather than silent taps.
      floatingActionButton: _CreateHouseholdFab(),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          children: [
            _DashboardHeader(
              greeting: _greeting(),
              locationLine: _locationLine(),
              onPerformance: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  // GA screen_view (LEAP-152)
                  settings:
                      const RouteSettings(name: AnalyticsScreen.skPerformance),
                  builder: (_) => const SkPerformanceScreen(),
                ),
              ),
              settingsMenu: const _SettingsMenu(),
              notificationCount: _notificationCount,
              onNotificationTap: () =>
                  _openCceAlerts(source: AnalyticsValue.bell),
              searchQuery: _searchQuery,
              scanned: _filterState.scan != null,
              onScan: _scanSearch,
              onSearchChanged: (q) {
                _filterState.setSearchQuery(q);
                _scheduleSearchTracking(q.trim());
                setState(() {
                  _queueRevealCount = _kQueuePageSize;
                });
                _applyFilters();
                _runGlobalSearch(q);
              },
            ),
            if (_postSyncRefreshing)
              Material(
                color: Theme.of(context).colorScheme.primaryContainer,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          SyncStrings.refreshing,
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            // Referral alert strip — sits between header/search and village tabs
            // so it reads as a system-level alert before the worklist.
            _ReferralAlertBanner(
              key: ValueKey('referral_banner_$_refreshVersion'),
              onTap: () => _openCceAlerts(source: AnalyticsValue.banner),
              count: _notificationCount,
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _refresh,
                child: FutureBuilder<List<MissionQueueItem>>(
                  key: ValueKey('queue_$_refreshVersion'),
                  future: _queueFuture,
                  builder: (context, snap) {
                    // While a fresh load is in flight, keep showing the last
                    // cached queue rather than an empty list — otherwise a
                    // reload after visit completion flashes "No missions for
                    // today" until loadQueue finishes (~2–3 s).
                    final queue = snap.hasData
                        ? snap.data!
                        : (_baseQueue.isNotEmpty
                            ? _buildFilteredList(_baseQueue)
                            : const <MissionQueueItem>[]);
                    final waiting = !snap.hasData &&
                        snap.connectionState != ConnectionState.done &&
                        queue.isEmpty;

                    // Headers: filter panel, spacer, visits title, spacer.
                    // Then empty-state OR a reveal-window of queue cards.
                    const headerCount = 4;
                    final hasFilters = _selectedNeeds.isNotEmpty ||
                        _selectedVillageChipName != null ||
                        _searchQuery.isNotEmpty;
                    final revealed = queue.isEmpty
                        ? 0
                        : (_queueRevealCount < queue.length
                            ? _queueRevealCount
                            : queue.length);
                    final hasMore = revealed < queue.length;
                    final bodyCount =
                        waiting || queue.isEmpty ? 1 : revealed;

                    // Global search section — patients not in today's queue.
                    // A scan lists its members not in the queue shown.
                    final scan = _filterState.scan;
                    final globalBusy = scan == null && _globalSearchBusy;
                    final List<MemberHit> globalHits;
                    if (scan != null) {
                      final shown = {for (final i in queue) i.patientId};
                      globalHits = [
                        for (final h in scan.hits)
                          if (!shown.contains(h.id)) h,
                      ];
                    } else {
                      globalHits = _searchQuery.length >= 2
                          ? _globalSearchHits
                          : const <MemberHit>[];
                    }
                    final showGlobalSection =
                        (scan != null || _searchQuery.length >= 2) &&
                            (globalBusy || globalHits.isNotEmpty);
                    final globalItemCount = showGlobalSection
                        ? (1 + (globalBusy ? 1 : globalHits.length))
                        : 0;

                    final itemCount = headerCount +
                        bodyCount +
                        (hasMore ? 1 : 0) +
                        globalItemCount;

                    return NotificationListener<ScrollNotification>(
                      onNotification: (n) {
                        if (n.metrics.pixels >=
                            n.metrics.maxScrollExtent - 240) {
                          _maybeRevealMore(queue.length);
                        }
                        return false;
                      },
                      child: ListView.builder(
                        physics: const AlwaysScrollableScrollPhysics(
                          parent: ClampingScrollPhysics(),
                        ),
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
                        itemCount: itemCount,
                        itemBuilder: (context, index) {
                          if (index == 0) {
                            return PatientFilterPanel(
                              villages: _inlineVillages
                                  .map((name) => (value: name, label: name))
                                  .toList(),
                              selectedVillageValue: _selectedVillageChipName,
                              onVillageSelected: (name) {
                                _filterState.setVillage(name);
                                // Village name is not sent — only that one
                                // was picked or cleared (LEAP-152).
                                _trackFilter(
                                  AnalyticsValue.village,
                                  name == null
                                      ? AnalyticsValue.clear
                                      : AnalyticsValue.select,
                                  name == null ? AnalyticsValue.all : null,
                                );
                                setState(() {
                                  _queueRevealCount = _kQueuePageSize;
                                });
                                _applyFilters();
                              },
                              availableNeeds: _availableNeeds,
                              selectedNeeds: _selectedNeeds,
                              onNeedToggled: (need) {
                                final updated =
                                    Set<NeedFilter>.from(_selectedNeeds);
                                final removing = updated.contains(need);
                                if (removing) {
                                  updated.remove(need);
                                } else {
                                  updated.add(need);
                                }
                                _filterState.setNeeds(updated);
                                _trackFilter(
                                  AnalyticsValue.programme,
                                  removing
                                      ? AnalyticsValue.remove
                                      : AnalyticsValue.add,
                                  need.name,
                                );
                                setState(() {
                                  _queueRevealCount = _kQueuePageSize;
                                });
                                _applyFilters();
                              },
                            );
                          }
                          if (index == 1) return const SizedBox(height: 6);
                          if (index == 2) {
                            return _TodaysVisitsHeader(
                              visitCount: _todayVisitCount,
                              loading: _todayCountLoading || waiting,
                            );
                          }
                          if (index == 3) return const SizedBox(height: 10);

                          // Global search items follow all queue items.
                          final totalQueueEnd = headerCount +
                              bodyCount +
                              (hasMore ? 1 : 0);
                          if (showGlobalSection && index >= totalQueueEnd) {
                            final globalIndex = index - totalQueueEnd;
                            if (globalIndex == 0) {
                              return Padding(
                                padding: const EdgeInsets.fromLTRB(0, 16, 0, 8),
                                child: Row(
                                  children: [
                                    const Icon(
                                      Icons.search,
                                      size: 16,
                                      color: Color(0xFF6B7280),
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      MissionDashboardStrings.searchResultsNotInQueue,
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: Color(0xFF6B7280),
                                      ),
                                    ),
                                    if (globalBusy) ...[
                                      const SizedBox(width: 8),
                                      const SizedBox(
                                        width: 12,
                                        height: 12,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 1.5,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              );
                            }
                            if (globalBusy) {
                              return const SizedBox.shrink();
                            }
                            final hit = globalHits[globalIndex - 1];
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: _GlobalSearchResultCard(
                                hit: hit,
                                onStartVisit: () {
                                  _trackPatientTap(
                                    list: AnalyticsValue.search,
                                    target: AnalyticsValue.visitButton,
                                    position: globalIndex,
                                  );
                                  _startVisitFromHit(hit);
                                },
                              ),
                            );
                          }

                          if (waiting) {
                            return const Padding(
                              padding: EdgeInsets.symmetric(vertical: 32),
                              child: Center(
                                child: SizedBox(
                                  width: 28,
                                  height: 28,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.5,
                                  ),
                                ),
                              ),
                            );
                          }

                          if (queue.isEmpty) {
                            if (globalHits.isNotEmpty || globalBusy) {
                              return const SizedBox.shrink();
                            }
                            if (hasFilters) {
                              return _FilterEmptyCard(
                                onClearFilters: () {
                                  setState(() {
                                    _clearFilters();
                                  });
                                  _applyFilters();
                                },
                              );
                            }
                            return _EmptyVisitsCard();
                          }

                          final queueIndex = index - headerCount;
                          if (queueIndex >= revealed) {
                            return const Padding(
                              padding: EdgeInsets.symmetric(vertical: 16),
                              child: Center(
                                child: SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              ),
                            );
                          }

                          final item = queue[queueIndex];
                          final done = item.patientId != null &&
                              _completedIds.contains(item.patientId);
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: MissionQueueCard(
                              item: item,
                              compact: true,
                              isCompleted: done,
                              onTap: () {
                                _trackPatientTap(
                                  list: AnalyticsValue.queue,
                                  target: AnalyticsValue.card,
                                  position: queueIndex + 1,
                                  programme: item.badgePrimaryProgramme,
                                  completed: done,
                                );
                                _startVisitFromQueue(item);
                              },
                              onAction: () {
                                _trackPatientTap(
                                  list: AnalyticsValue.queue,
                                  target: AnalyticsValue.visitButton,
                                  position: queueIndex + 1,
                                  programme: item.badgePrimaryProgramme,
                                  completed: done,
                                );
                                _startVisitFromQueue(item);
                              },
                            ),
                          );
                        },
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }


}

/// Settings popup menu in the app bar.
/// Settings popup menu in the app bar.
class _SettingsMenu extends StatelessWidget {
  const _SettingsMenu();

  @override
  Widget build(BuildContext context) {
    return Consumer<AuthState>(
      builder: (ctx, auth, _) => PopupMenuButton<String>(
        icon: const Icon(Icons.settings, color: Colors.white),
        iconSize: 21,
        padding: EdgeInsets.zero,
        // padding/iconSize alone don't shrink Material 3's hidden 48x48
        // minimum tap-target — this style override is what actually does.
        style: IconButton.styleFrom(
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        // GA (LEAP-152): ⚙ icon tapped, then which option was picked.
        onOpened: () => Analytics.event(AnalyticsEvent.settingsMenuOpened),
        onSelected: (v) async {
          Analytics.event(AnalyticsEvent.settingsOptionSelected, {
            AnalyticsParam.source: AnalyticsValue.menu,
            AnalyticsParam.option: v,
          });
          switch (v) {
            case 'settings':
              Navigator.of(ctx).push(
                MaterialPageRoute<void>(
                  // GA screen_view (LEAP-152)
                  settings: const RouteSettings(name: AnalyticsScreen.settings),
                  builder: (_) => const SettingsScreen()),
              );
              break;
            case 'language':
              final locale = ctx.read<LocaleProvider>();
              final chosen = await showOptionPicker<AppLanguage>(
                context: ctx,
                title: SettingsStrings.language,
                current: locale.language,
                options: [
                  (AppLanguage.english, SettingsStrings.english),
                  (AppLanguage.bangla, SettingsStrings.bangla),
                ],
              );
              if (chosen != null) await locale.setLanguage(chosen);
              break;
            case 'offline_sync':
              ctx.push('/offline-sync');
              break;
            case 'logout':
              final confirmLogout = await showDialog<bool>(
                context: ctx,
                builder: (dlgCtx) => AlertDialog(
                  title: Text(DashboardStrings.confirmSignOut),
                  content: Text(DashboardStrings.confirmSignOutBody),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(dlgCtx).pop(false),
                      child: Text(DashboardStrings.cancel),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.of(dlgCtx).pop(true),
                      child: Text(DashboardStrings.signOut),
                    ),
                  ],
                ),
              );
              if (confirmLogout != true) break;
              if (!ctx.mounted) break;

              final assessmentRepo = ctx.read<AssessmentRepository>();
              final pendingCount = await assessmentRepo.getPendingCount();
              debugPrint('[logout] pendingCount=$pendingCount');
              if (pendingCount > 0) {
                final offline = await auth.isDeviceOffline();
                debugPrint('[logout] pendingCount>0, offline=$offline');
                if (!ctx.mounted) break;
                if (!offline) {
                  unawaited(showDialog<void>(
                    context: ctx,
                    barrierDismissible: false,
                    builder: (_) => AlertDialog(
                      content: Row(
                        children: [
                          const CircularProgressIndicator(),
                          const SizedBox(width: 20),
                          Expanded(
                            child: Text(DashboardStrings.syncingBeforeSignOut),
                          ),
                        ],
                      ),
                    ),
                  ));
                  try {
                    final pushed = await assessmentRepo.syncPendingAssessments();
                    debugPrint('[logout] syncPendingAssessments pushed $pushed record(s)');
                  } catch (e) {
                    debugPrint('[logout] pending-assessment push failed: $e');
                  }
                  if (ctx.mounted) Navigator.of(ctx, rootNavigator: true).pop();
                } else {
                  debugPrint('[logout] offline with pending data — showing delete-warning dialog');
                  final confirmOffline = await showDialog<bool>(
                    context: ctx,
                    builder: (dlgCtx) => AlertDialog(
                      title: Text(DashboardStrings.signOutOfflineWarningTitle),
                      content: Text(
                        DashboardStrings.signOutOfflineWarningBody(pendingCount),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(dlgCtx).pop(false),
                          child: Text(DashboardStrings.cancel),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.of(dlgCtx).pop(true),
                          child: Text(DashboardStrings.signOutAnyway),
                        ),
                      ],
                    ),
                  );
                  if (confirmOffline != true) {
                    debugPrint('[logout] user cancelled offline sign-out — aborting logout');
                    break;
                  }
                  debugPrint('[logout] user confirmed sign-out anyway while offline — proceeding');
                }
              }

              if (!ctx.mounted) break;
              final offline = await auth.isDeviceOffline();
              await auth.logout(online: !offline);
              if (ctx.mounted) ctx.go('/login');
              break;
          }
        },
        itemBuilder: (_) => [
          PopupMenuItem(
            value: 'settings',
            child: SettingsRow(
              emoji: '⚙️',
              chipColor: AppColors.aiSurfaceStart,
              title: SettingsStrings.settings,
              subtitle: SettingsStrings.settingsSubtitle,
            ),
          ),
          PopupMenuItem(
            value: 'language',
            child: Consumer<LocaleProvider>(
              builder: (_, locale, _) => SettingsRow(
                emoji: '🌐',
                chipColor: AppColors.catHomeSurface,
                title: SettingsStrings.language,
                subtitle: locale.isBangla
                    ? SettingsStrings.bangla
                    : SettingsStrings.english,
              ),
            ),
          ),
          PopupMenuItem(
            value: 'offline_sync',
            child: SettingsRow(
              emoji: '☁️',
              chipColor: AppColors.ancSurface,
              title: SettingsStrings.offlineSync,
              subtitle: SettingsStrings.offlineSyncSubtitle,
            ),
          ),
          PopupMenuItem(
            value: 'logout',
            child: SettingsRow(
              emoji: '🚪',
              chipColor: AppColors.catHighriskSurface,
              title: DashboardStrings.signOut,
              titleColor: AppColors.statusCritical,
              showChevron: false,
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// HTML-composition widgets
// Match `Leapfrog .html` dashboard: navy header, stat card, referral banner,
// village tabs, category bubbles, priority-ordered patient cards.
// ─────────────────────────────────────────────────────────────────────────────

/// Pink "Add Household" compact pill FAB — Spice R.string.add_household.
class _CreateHouseholdFab extends StatelessWidget {
  const _CreateHouseholdFab();

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<WorklistCategoryColors>()!;
    return Semantics(
      button: true,
      label: MissionDashboardStrings.addHousehold,
      child: Container(
        key: const Key('dashboard_create_household_fab'),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppRadius.fabPill),
          boxShadow: [
            BoxShadow(
              color: tokens.fabShadow,
              blurRadius: 20,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Material(
          color: tokens.fabBackground,
          borderRadius: BorderRadius.circular(AppRadius.fabPill),
          child: InkWell(
            onTap: () {
              Analytics.event(AnalyticsEvent.addHouseholdTapped,
                  {AnalyticsParam.source: AnalyticsValue.fab});
              showEnrollmentEntrySheet(context, source: AnalyticsValue.fab);
            },
            borderRadius: BorderRadius.circular(AppRadius.fabPill),
            splashColor: Colors.white.withValues(alpha: 0.15),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.add_home_rounded, size: 16, color: Colors.white),
                  const SizedBox(width: 8),
                  Text(
                    MissionDashboardStrings.addHousehold,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DashboardHeader extends StatelessWidget {
  const _DashboardHeader({
    required this.greeting,
    required this.locationLine,
    required this.onPerformance,
    required this.settingsMenu,
    required this.notificationCount,
    required this.onNotificationTap,
    required this.searchQuery,
    required this.scanned,
    required this.onScan,
    required this.onSearchChanged,
  });

  final String greeting;
  final String? locationLine;
  final VoidCallback onPerformance;
  final Widget settingsMenu;
  final int notificationCount;
  final VoidCallback onNotificationTap;
  final String searchQuery;
  final bool scanned;
  final VoidCallback onScan;
  final ValueChanged<String> onSearchChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<LeapfrogColors>()!;
    final topPadding = MediaQuery.of(context).padding.top;
    return Container(
      color: tokens.brandNavy,
      padding: EdgeInsets.fromLTRB(20, topPadding, 20, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // .header-row: flex, space-between, align-items:center, margin-bottom:14px
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(greeting, style: AppTextStyles.headerTitle),
                    const SizedBox(height: 1), // .header-sub margin-top:1px
                    Text(
                      locationLine ?? DashboardStrings.communityAtAGlance,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.headerSub,
                    ),
                  ],
                ),
              ),
              // Icon order fixed per spec: Performance → Settings → Notifications.
              // Not an IconButton — Material 3's hidden 48x48 minimum tap-target
              // would defeat the spec's tight 14px inter-icon gap even with
              // padding/iconSize zeroed out.
              Tooltip(
                message: PerformanceStrings.iconTooltip,
                child: GestureDetector(
                  onTap: onPerformance,
                  child: const Icon(
                    Icons.leaderboard_rounded,
                    size: 21,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.xxl), // 14px per spec
              settingsMenu,
              const SizedBox(width: AppSpacing.xxl),
              _NotificationBell(
                count: notificationCount,
                onTap: onNotificationTap,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xxl), // .header-row margin-bottom:14px
          DashboardSearchField(
            initialValue: searchQuery,
            scanned: scanned,
            onScan: onScan,
            onChanged: onSearchChanged,
          ),
        ],
      ),
    );
  }
}

class _ReferralAlertBanner extends StatefulWidget {
  const _ReferralAlertBanner({
    super.key,
    required this.onTap,
    required this.count,
  });
  final VoidCallback onTap;

  /// Pre-computed CCE actions-needed count — keeps this banner in sync with
  /// the bell badge (both now use the same source: CceRepository).
  final int count;

  @override
  State<_ReferralAlertBanner> createState() => _ReferralAlertBannerState();
}

class _ReferralAlertBannerState extends State<_ReferralAlertBanner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;
  late final Animation<double> _pulseAnim;

  @override
  void initState() {
    debugPrint('[_ReferralAlertBannerState] initState');
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: AppAnimations.pulseSlow,
    )..repeat(reverse: true);
    _pulseAnim = Tween<double>(begin: 0.4, end: 1.0).animate(
      CurvedAnimation(parent: _pulseCtrl, curve: AppAnimations.gentle),
    );
  }

  @override
  void dispose() {
    debugPrint('[_ReferralAlertBannerState] dispose');
    _pulseCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.count;
    // Spec-exact #DC2626/#B91C1C — deliberately not tokens.statusCritical
    // (a different, more generic red), same rationale as the notification
    // badge's hardcoded pink below.
    final bannerColor = Theme.of(context).brightness == Brightness.dark
        ? AppColors.referralAlertBgDark
        : AppColors.referralAlertBg;
    return Semantics(
          button: true,
          label: MissionDashboardStrings.referralAlertsSemantic(total),
          child: Container(
            decoration: BoxDecoration(
              color: bannerColor,
              boxShadow: [
                BoxShadow(
                  color: bannerColor.withValues(alpha: 0.25),
                  offset: const Offset(0, 2),
                  blurRadius: 6,
                ),
              ],
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                key: const Key('dashboard_referral_banner_tap'),
                onTap: widget.onTap,
                splashColor: Colors.white.withValues(alpha: 0.15),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Row(
                    children: [
                      // Circle badge with count + yellow pulse dot
                      Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Container(
                            width: 16,
                            height: 16,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: Colors.white.withValues(alpha: 0.25),
                            ),
                            child: Center(
                              child: Text(
                                total > 99 ? '99+' : '$total',
                                style: const TextStyle(
                                  fontFamily: AppFonts.display,
                                  fontSize: 9,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                          Positioned(
                            top: -2,
                            right: -2,
                            child: AnimatedBuilder(
                              animation: _pulseAnim,
                              builder: (_, _) => Opacity(
                                opacity: _pulseAnim.value,
                                child: Container(
                                  width: 6,
                                  height: 6,
                                  decoration: const BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: AppColors.referralPulseDot,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          MissionDashboardStrings.referralAlertsLabel,
                          style: const TextStyle(
                            fontFamily: AppFonts.body,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: Colors.white.withValues(alpha: 0.85),
                        size: 13,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
  }
}

class _TodaysVisitsHeader extends StatelessWidget {
  const _TodaysVisitsHeader({
    required this.visitCount,
    required this.loading,
  });

  /// Unfiltered today's actionable visits (upcoming excluded). Independent of
  /// village / need / search chips so the badge stays honest while filtering.
  final int visitCount;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final aiTokens = Theme.of(context).extension<AiColors>()!;
    final dateLabel = DateFormat('EEE d MMM').format(DateTime.now());
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Text(
              MissionDashboardStrings.todaysVisits(dateLabel),
              style: AppTextStyles.worklistRowLabel,
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: aiTokens.surface,
              borderRadius: BorderRadius.circular(AppRadius.rxIcon),
            ),
            child: Text(
              loading
                  ? MissionDashboardStrings.aiSortedBadge
                  : MissionDashboardStrings.aiSortedVisitsToday(visitCount),
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: aiTokens.primary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Empty card shown when there are no visits for today.
class _EmptyVisitsCard extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<LeapfrogColors>()!;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 32, 20, 32),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(LeapfrogColors.radiusLg),
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: Column(
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: tokens.statusSuccess.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.check_circle_rounded,
              size: 36,
              color: tokens.statusSuccess,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            MissionDashboardStrings.noMissionsToday,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            MissionDashboardStrings.allCaughtUp,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}

/// Empty state shown when filters are active but no items match.
/// Apon Sushashthya V1 §2.7 — magnifying glass illustration + helpful text.
class _FilterEmptyCard extends StatelessWidget {
  const _FilterEmptyCard({required this.onClearFilters});

  final VoidCallback onClearFilters;

  @override
  Widget build(BuildContext context) {
    final aiTokens = Theme.of(context).extension<AiColors>()!;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 28, 20, 24),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(LeapfrogColors.radiusLg),
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: Column(
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: aiTokens.primary.withValues(alpha: 0.10),
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: const Text('🔍', style: TextStyle(fontSize: 30)),
          ),
          const SizedBox(height: 12),
          Text(
            MissionDashboardStrings.noVisitsMatchFilters,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            MissionDashboardStrings.noVisitsMatchFiltersHint,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: onClearFilters,
              icon: const Icon(Icons.cleaning_services_outlined, size: 16),
              label: Text(MissionDashboardStrings.clearNeedFilters),
              style: OutlinedButton.styleFrom(
                foregroundColor: aiTokens.primary,
                side: BorderSide(color: aiTokens.primary.withValues(alpha: 0.4)),
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                textStyle: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Notification bell ────────────────────────────────────────────────────────

class _NotificationBell extends StatefulWidget {
  const _NotificationBell({required this.count, required this.onTap});

  final int count;
  final VoidCallback onTap;

  @override
  State<_NotificationBell> createState() => _NotificationBellState();
}

class _NotificationBellState extends State<_NotificationBell>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;
  late final Animation<double> _pulse;

  @override
  void initState() {
    debugPrint('[_NotificationBellState] initState');
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: AppAnimations.badgePulse,
    )..repeat(reverse: true);
    _pulse = CurvedAnimation(parent: _pulseCtrl, curve: AppAnimations.gentle);
  }

  @override
  void dispose() {
    debugPrint('[_NotificationBellState] dispose');
    _pulseCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<LeapfrogColors>()!;
    final count = widget.count;
    return Semantics(
      label: count > 0
          ? MissionDashboardStrings.notificationsCountSemantic(count)
          : MissionDashboardStrings.notificationsTitle,
      button: true,
      child: GestureDetector(
        onTap: widget.onTap,
        child: Padding(
          padding: EdgeInsets.zero,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              const Icon(
                Icons.notifications_outlined,
                color: Colors.white,
                size: 22,
              ),
              if (count > 0)
                Positioned(
                  top: -4,
                  right: -4,
                  child: AnimatedBuilder(
                    animation: _pulse,
                    builder: (context, _) {
                      final t = _pulse.value;
                      return Transform.scale(
                        scale: 1 + 0.1 * t,
                        child: Container(
                          width: 16,
                          height: 16,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            // Spec-exact #E8356D, not tokens.brandPink — that
                            // token resolves to a different, brighter pink in
                            // dark theme, but the badge must pixel-match the
                            // spec regardless of theme mode.
                            color: const Color(0xFFE8356D),
                            border: Border.all(color: tokens.brandNavy, width: 2),
                            boxShadow: [
                              BoxShadow(
                                color: const Color(0xFFE8356D)
                                    .withValues(alpha: 0.5 * (1 - t)),
                                spreadRadius: 4 * t,
                              ),
                            ],
                          ),
                          child: Text(
                            count > 9 ? '9+' : '$count',
                            style: const TextStyle(
                              fontFamily: AppFonts.display,
                              fontSize: 9,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GlobalSearchResultCard extends StatelessWidget {
  const _GlobalSearchResultCard({
    required this.hit,
    required this.onStartVisit,
  });

  final MemberHit hit;
  final VoidCallback onStartVisit;

  @override
  Widget build(BuildContext context) {
    final deceased = !hit.isActive;
    return Container(
      decoration: BoxDecoration(
        color: deceased ? AppColors.progressTrack : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          CircleAvatar(
            radius: 20,
            backgroundColor: deceased
                ? AppColors.textMuted.withValues(alpha: 0.25)
                : const Color(0xFFEFF6FF),
            child: Text(
              hit.name?.isNotEmpty == true
                  ? hit.name![0].toUpperCase()
                  : '?',
              style: TextStyle(
                color: deceased
                    ? AppColors.textMuted
                    : const Color(0xFF1D4ED8),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  runSpacing: 3,
                  children: [
                    Text(
                      hit.name ?? PatientContextStrings.unknownMemberName,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                        color: deceased ? AppColors.textMuted : null,
                      ),
                    ),
                    if (deceased)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.progressTrack,
                          borderRadius: BorderRadius.circular(5),
                          border: Border.all(color: const Color(0xFFE5E7EB)),
                        ),
                        child: Text(
                          MemberDeceasedStrings.deceased,
                          style: const TextStyle(
                            fontFamily: AppFonts.body,
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textMuted,
                          ),
                        ),
                      ),
                  ],
                ),
                if (deceased)
                  Text(
                    '${MemberDeceasedStrings.reasonForDeath}: '
                    '${DeceasedReason.formatForDisplay(hit.deceasedReason)}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textMuted,
                    ),
                  )
                else if (hit.gender != null)
                  Text(
                    MissionDashboardStrings.genderLabel(hit.gender!),
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFF6B7280),
                    ),
                  ),
              ],
            ),
          ),
          if (!deceased)
            FilledButton.tonal(
              onPressed: onStartVisit,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                MissionDashboardStrings.startVisit,
                style: const TextStyle(fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }
}

