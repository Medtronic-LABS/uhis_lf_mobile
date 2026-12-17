import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/theme.dart';
import '../../core/constants/app_strings.dart';
import '../../core/debug/console_log.dart';
import '../../core/models/dashboard_tier.dart';
import '../../core/time/calendar_day.dart';
import '../../core/widgets/header_icon_button.dart';
import '../../core/widgets/phi_screen.dart';
import '../../core/db/assessment_dao.dart';
import '../../core/db/local_assessment_dao.dart';
import '../../core/db/call_log_history_dao.dart';
import '../../core/db/teleconsult_prescription_dao.dart';
import '../teleconsult/document_download_button.dart';
import '../teleconsult/pdf_viewer_screen.dart';
import '../teleconsult/shukhee_client_factory.dart';
import '../../core/db/household_dao.dart';
import '../../core/db/immunisation_dao.dart';
import '../../core/db/member_dao.dart' show MemberDao, HouseholdMemberEntity;
import '../../core/db/patient_dao.dart';
import '../../core/db/patient_programmes_dao.dart';
import '../../core/sync/call_log_sync_service.dart';
import '../../core/sync/offline_sync_service.dart';
import 'teleconsult_history_section.dart';
import '../../core/clinical/anc_spice_labels.dart';
import '../../core/clinical/ai_context_fields.dart';
import '../../core/clinical/referral_facility_labels.dart';
import '../../core/clinical/assessment_raw_normalizer.dart';
import '../../core/clinical/briefing_rules/briefing_findings_aggregator.dart';
import '../../core/clinical/briefing_rules/clinical_finding.dart';
import '../../core/rmnch/deceased_reason.dart';
import '../../core/models/programme.dart';
import '../../core/models/risk.dart';
import '../../core/risk/clinical_vitals_from_history.dart';
import 'followup_repository.dart';
import 'member_detail_repository.dart';
import 'patient_actions_row.dart';
import 'patient_repository.dart';
import '../assistant/patient_ai_sheet.dart';
import 'contact_sheet.dart';
import '../../core/db/pregnancy_snapshot_dao.dart';
import '../../core/widgets/gestational_age_card.dart';
import '../../core/widgets/skeleton.dart';
import '../household/enrollment/enrollment_dob.dart';
import '../visit/forms/form_config.dart';
import '../visit/forms/rmnch_referral_facility.dart';
import '../household/member_assessment_lookup.dart';
import '../visit/triage/patient_context_builder.dart';
import '../visit/forms/anc_existing_illness.dart';
import '../visit/forms/delivery_facility_type.dart';
import '../visit/visit_controller.dart';
import '../visit/visit_start_helper.dart';
import 'referral_narrative.dart';
import 'vitals_repository.dart';
import '../../core/i18n/app_date_format.dart';
import '../../core/analytics/analytics_events.dart';
import '../../core/analytics/analytics.dart';
import '../../core/clinical/assessment_thresholds.dart';

/// Combined data type that can hold either a local patient or remote member.
class PatientOrMemberData {
  const PatientOrMemberData({
    this.localPatient,
    this.remoteMember,
    this.programmes = const {},
    this.remoteAssessments = const [],
    this.localAssessments = const [],
    this.recentVisits = const [],
    this.memberId,
    this.householdName,
    this.householdHeadPhone,
    this.vitalHistory = const [],
    this.pregnancySnapshot,
    this.enrolledAt,
    this.householdMemberLocalId,
    this.isActive = true,
    this.deceasedReason,
    this.mergedAssessments,
  });

  final PatientWithProgrammes? localPatient;
  final MemberHealthDetails? remoteMember;
  final String? householdName;
  final String? householdHeadPhone;
  final Set<Programme> programmes;
  final List<MemberAssessment> remoteAssessments;

  /// Per-visit vitals history from local SQLite (offline-first). Used for
  /// spark bar trend charts on the care threads profile card.
  final List<VisitVitals> vitalHistory;

  /// Pregnancy snapshot (LMP, EDD, risk flags) from local SQLite. Null when
  /// the patient has no pregnancy episode stored.
  final PregnancySnapshotRow? pregnancySnapshot;

  /// Locally-cached assessments — raw union of every synced AssessmentDao row
  /// and every LocalAssessmentDao draft regardless of sync status (there is
  /// no status filter here). Surfaces records even when the remote endpoint
  /// is unreachable (offline-first §3.1). A draft and its eventual synced
  /// counterpart are reconciled into one row later, in [assessments] below —
  /// by same-programme + [_visitMergeWindow] proximity, not by sync status —
  /// so a draft whose synced counterpart hasn't landed yet (or lands outside
  /// that window) still shows, just as two rows instead of one.
  final List<MemberAssessment> localAssessments;
  final List<PatientVisit> recentVisits;
  final String? memberId;
  /// When the member was first enrolled in the app (from local DB `created_at`).
  final DateTime? enrolledAt;

  /// Local autoincrement PK for visit/assessment identity (`members.id`).
  final int? householdMemberLocalId;

  /// False when the member has been marked deceased locally.
  final bool isActive;

  /// Encoded death reason from the household deceased flow, if recorded.
  final String? deceasedReason;

  /// Pre-merged care history — set once after load so [assessments] is not
  /// recomputed on every rebuild (O(n²) draft↔sync pairing).
  final List<MemberAssessment>? mergedAssessments;

  bool get isDeceased => !isActive;

  bool get hasData => localPatient != null || remoteMember != null;

  String? get name => localPatient?.patient.name ?? remoteMember?.name;
  String? get gender => localPatient?.patient.gender ?? remoteMember?.gender;
  String? get householdId =>
      localPatient?.patient.householdId ?? remoteMember?.householdId;
  String? get villageId =>
      localPatient?.patient.villageId ?? remoteMember?.villageId;
  String? get villageName => localPatient?.patient.villageName;
  String? get phoneNumber =>
      localPatient?.patient.phone ?? remoteMember?.phoneNumber;
  String? get patientId =>
      localPatient?.patient.patientId ?? remoteMember?.patientId;
  int? get age => localPatient?.patient.age ?? remoteMember?.age;
  bool get isPregnant =>
      pregnancySnapshot != null ||
      programmes.contains(Programme.anc) ||
      (remoteMember?.isPregnant ?? false);
  String? get nationalId =>
      localPatient?.patient.nationalId ?? remoteMember?.nationalId;
  String? get dateOfBirth =>
      localPatient?.patient.dob ?? remoteMember?.dateOfBirth;
  String? get maritalStatus => remoteMember?.maritalStatus;
  String? get disability => remoteMember?.disability;
  bool get isHouseholdHead => remoteMember?.isHouseholdHead ?? false;
  String? get shasthyaShebikaId => remoteMember?.shasthyaShebikaId;
  String? get guardianId => remoteMember?.guardianId;
  String? get guardianFhirId => remoteMember?.guardianFhirId;
  String? get motherReferenceId => remoteMember?.motherReferenceId;
  double? get latitude => remoteMember?.latitude;
  double? get longitude => remoteMember?.longitude;
  String? get idType => remoteMember?.idType;
  int? get riskScore => localPatient?.patient.riskScore;
  Band? get riskBand => localPatient?.patient.riskBand;
  Modifier? get riskModifier => localPatient?.patient.riskModifier;
  List<String> get riskReasons => localPatient?.patient.riskReasons ?? [];
  /// A local draft and the synced record of the same visit are treated as one
  /// visit when their timestamps fall inside this window. The device clock and
  /// the server `visitDate` rarely agree to the minute, and a visit saved late
  /// at night syncs back dated the next day.
  static const Duration _visitMergeWindow = Duration(hours: 48);

  /// True when the row came from [LocalAssessmentDao]. Only local drafts carry
  /// the on-device sync status; server-backed history rows never do.
  static bool _isLocalDraft(MemberAssessment a) =>
      a.rawJson.containsKey('syncStatus');

  /// Same clinical programme for draft↔synced pairing.
  ///
  /// Server history uses `PNC` while local drafts use `PNC_MOTHER` — string
  /// equality missed that pair and showed two "PNC Visit 1" rows (roja).
  /// Pregnancy outcome must not pair with PNC even though [Programme.fromString]
  /// maps both to [Programme.pnc].
  static bool _sameVisitProgramme(MemberAssessment a, MemberAssessment b) {
    final aOutcome = _isPregnancyOutcomeType(a.type);
    final bOutcome = _isPregnancyOutcomeType(b.type);
    if (aOutcome || bOutcome) return aOutcome && bOutcome;
    final pa = Programme.fromString(a.type);
    final pb = Programme.fromString(b.type);
    if (pa != Programme.unknown && pb != Programme.unknown) return pa == pb;
    return a.type.toUpperCase() == b.type.toUpperCase();
  }

  /// Merged Recent Visits feed — locally-cached first (always available
  /// even offline), then remote-only rows the device hasn't synced yet.
  /// Sorted DESC by date so newest sits at top of the section. Replaces the
  /// old remote-or-bust behavior that rendered "No assessments yet" whenever
  /// the API was offline / empty.
  ///
  /// One clinical visit reaches this list under two identities: the local
  /// draft keyed by its UUID and the synced record keyed by the server
  /// `encounterId`. Deduping on id alone left both in Care History, so a
  /// single NCD submit rendered as two "NCD Visit" rows. Same-programme rows
  /// inside [_visitMergeWindow] are therefore collapsed into one.
  List<MemberAssessment> get assessments {
    final cached = mergedAssessments;
    if (cached != null) return cached;
    return computeMergedAssessments();
  }

  /// Merged local + remote assessments (newest first). Expensive — call once
  /// per load via [withMergedAssessmentsCache].
  List<MemberAssessment> computeMergedAssessments() {
    final byId = <String, MemberAssessment>{};
    void addAll(List<MemberAssessment> src) {
      for (final a in src) {
        final existing = byId[a.id];
        if (existing == null || a.date.isAfter(existing.date)) {
          byId[a.id] = a;
        }
      }
    }
    addAll(localAssessments);
    addAll(remoteAssessments);
    addAll(remoteMember?.assessments ?? const []);

    // Sort before pairing so the result never depends on hash-map order.
    final rows = byId.values.toList()
      ..sort((a, b) => b.date.compareTo(a.date));

    final out = <MemberAssessment>[];
    final absorbed = <int>{};
    for (final a in rows) {
      // Pair with the closest unpaired counterpart, so two real visits of the
      // same programme inside the window each keep their own row.
      var bestIdx = -1;
      var bestDelta = _visitMergeWindow;
      for (var i = 0; i < out.length; i++) {
        if (absorbed.contains(i)) continue;
        final m = out[i];
        if (!_sameVisitProgramme(m, a)) continue;
        if (_isLocalDraft(m) == _isLocalDraft(a)) continue;
        final delta = m.date.difference(a.date).abs();
        if (delta <= bestDelta) {
          bestDelta = delta;
          bestIdx = i;
        }
      }
      if (bestIdx < 0) {
        out.add(a);
        continue;
      }
      final draft = _isLocalDraft(a) ? a : out[bestIdx];
      final synced = _isLocalDraft(a) ? out[bestIdx] : a;
      out[bestIdx] = _mergeVisit(synced: synced, draft: draft);
      absorbed.add(bestIdx);
    }
    out.sort((a, b) => b.date.compareTo(a.date));
    return out;
  }

  PatientOrMemberData withMergedAssessmentsCache() {
    if (mergedAssessments != null) return this;
    return copyWith(mergedAssessments: computeMergedAssessments());
  }

  /// Folds a local draft into the synced record of the same visit. The synced
  /// row owns the identity (server `encounterId` + `visitDate`); the draft
  /// contributes the referral decision and the full form payload, which the
  /// history response omits.
  static MemberAssessment _mergeVisit({
    required MemberAssessment synced,
    required MemberAssessment draft,
  }) {
    final draftRaw = draft.rawJson;
    return MemberAssessment(
      id: synced.id,
      type: synced.type,
      date: synced.date,
      visitNumber: synced.visitNumber ?? draft.visitNumber,
      status: synced.status,
      notes: synced.notes?.isNotEmpty == true ? synced.notes : draft.notes,
      rawJson: <String, dynamic>{
        ...synced.rawJson,
        if (draftRaw['assessmentDetails'] != null)
          'assessmentDetails': draftRaw['assessmentDetails'],
        if (draftRaw['customStatus'] != null)
          'customStatus': draftRaw['customStatus'],
        if (draftRaw['referralStatus'] != null)
          'referralStatus': draftRaw['referralStatus'],
        if (draftRaw['isReferred'] != null)
          'isReferred': draftRaw['isReferred'],
        // The synced row's own `id` becomes the merged identity (a
        // server-assigned encounterId, unrelated to the client-generated
        // visit UUID) -- but TeleconsultScreen saved the prescription under
        // that original client UUID, before this visit ever synced. Carry
        // it forward here so _visitIdForAssessment can still recover it
        // post-merge; without this line, once a visit's draft pairs with
        // its synced counterpart, the icon permanently disappears from the
        // timeline even though the row in teleconsult_prescriptions is
        // still there (confirmed live: visitId flips from a UUID to a
        // small numeric id the moment `member-assessment-history` re-syncs).
        if (draftRaw['encounterId'] != null)
          'encounterId': draftRaw['encounterId'],
      },
    );
  }
  
  /// Member reference for FHIR API calls (format: RelatedPerson/xxx).
  String? get memberReference {
    final id = memberId ?? remoteMember?.id;
    if (id == null) return null;
    if (id.startsWith('RelatedPerson/')) return id;
    return 'RelatedPerson/$id';
  }

  PatientOrMemberData copyWith({
    List<MemberAssessment>? remoteAssessments,
    List<PatientVisit>? recentVisits,
    String? householdName,
    String? householdHeadPhone,
    List<VisitVitals>? vitalHistory,
    PregnancySnapshotRow? pregnancySnapshot,
    int? householdMemberLocalId,
    bool? isActive,
    String? deceasedReason,
    List<MemberAssessment>? mergedAssessments,
  }) {
    return PatientOrMemberData(
      localPatient: localPatient,
      remoteMember: remoteMember,
      programmes: programmes,
      localAssessments: localAssessments,
      remoteAssessments: remoteAssessments ?? this.remoteAssessments,
      recentVisits: recentVisits ?? this.recentVisits,
      memberId: memberId,
      householdName: householdName ?? this.householdName,
      householdHeadPhone: householdHeadPhone ?? this.householdHeadPhone,
      vitalHistory: vitalHistory ?? this.vitalHistory,
      pregnancySnapshot: pregnancySnapshot ?? this.pregnancySnapshot,
      enrolledAt: enrolledAt,
      householdMemberLocalId:
          householdMemberLocalId ?? this.householdMemberLocalId,
      isActive: isActive ?? this.isActive,
      deceasedReason: deceasedReason ?? this.deceasedReason,
      mergedAssessments: mergedAssessments ?? this.mergedAssessments,
    );
  }
}

/// Resolves a [PatientContext] for [patientId] — local DB first, falling
/// back to whatever identity data [data] already carries (remote member /
/// pre-passed household data) when this device has no local `patients` row
/// yet. Shared by [_AiInsightCardState] and the patient-scoped AI assistant's
/// context builder so both compute clinical findings from the same source.
Future<PatientContext?> resolvePatientContext(
  BuildContext context,
  String patientId,
  PatientOrMemberData data,
) async {
  final builder = PatientContextBuilder(
    patientDao: context.read<PatientDao>(),
    programmesDao: context.read<PatientProgrammesDao>(),
    pregnancyDao: context.read<PregnancySnapshotDao>(),
    immunisationDao: context.read<ImmunisationDao>(),
    assessmentDao: context.read<AssessmentDao>(),
    localAssessmentDao: context.read<LocalAssessmentDao>(),
  );
  final patientCtx = await builder.build(patientId);
  return patientCtx ?? _fallbackPatientContextFor(patientId, data);
}

/// Minimal [PatientContext] built from whatever identity data this screen
/// already has (`remoteMember`/pre-passed household data) when this device
/// has no local `patients` row for this patient at all — the "online but
/// not yet locally synced" case. Returns null when even that's unavailable
/// (`data.hasData` false), which is the genuine no-data-anywhere case.
PatientContext? _fallbackPatientContextFor(
  String patientId,
  PatientOrMemberData data,
) {
  if (!data.hasData) return null;
  final ageYears = data.age;
  final gender = data.gender?.toUpperCase().trim();
  final sex = gender == 'M' || gender == 'MALE'
      ? Sex.male
      : gender == 'F' || gender == 'FEMALE'
          ? Sex.female
          : Sex.unknown;
  return PatientContext(
    patientId: patientId,
    ageMonths: ageYears != null ? ageYears * 12 : 0,
    ageKnown: ageYears != null,
    sex: sex,
    isPregnant: data.isPregnant,
    activeProgrammes: data.programmes,
  );
}

/// Patient/Member Context Screen — shows health details when tapping on a
/// patient from the worklist or a member from household details.
class PatientContextScreen extends PhiScreen {
  const PatientContextScreen({
    super.key,
    required this.patientId,
    this.memberData,
    this.origin,
  });

  final String patientId;
  /// Pre-populated member data passed from household detail.
  /// If provided, skips remote lookup when local patient not found.
  final Map<String, dynamic>? memberData;
  /// Origin screen for return navigation after visit ('dashboard' or 'tasks').
  final String? origin;

  @override
  PhiScreenState<PatientContextScreen> createState() =>
      _PatientContextScreenState();
}

class _PatientContextScreenState
    extends PhiScreenState<PatientContextScreen> {
  Future<PatientOrMemberData>? _future;
  bool _refreshing = false;
  // Bumped on every successful pull-to-refresh so _AiInsightCard's Key
  // changes, forcing it to recreate and recompute its rule-based summary
  // against whatever fresh data the refresh pulled in.
  int _aiInsightRefreshGen = 0;
  PatientOrMemberData? _localSnapshot;
  bool _remoteLoading = false;

  /// Assistant payload ([_aiContext] / [_clinicalContextExtras]) — built lazily
  /// on FAB tap only; cached here for a second tap in the same session.
  Future<PatientAiContext>? _aiContextFuture;
  /// Shared with [_AiInsightCard] — one clinical-findings pass per load.
  Future<_AiInsightResult>? _aiInsightSummaryFuture;
  // True only for the rare case the FAB is tapped before the prefetch above
  // finishes — shows a brief spinner on the FAB instead of nothing happening.
  bool _openingAssistant = false;

  @override
  void initState() {
    super.initState();
    debugPrint('[_PatientContextScreenState] initState patientId=${widget.patientId}');
    // Initialize directly without setState since widget isn't mounted yet
    _future = _fetchData();
    _prefetchAiInsight(_future!);
  }

  /// Prefetches only the on-screen AI Insight card — not assistant/FAB context.
  void _prefetchAiInsight(Future<PatientOrMemberData> dataFuture) {
    dataFuture.then((data) {
      if (!mounted || !data.hasData) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _aiInsightSummaryFuture = _computeAiInsightSummary(data);
        });
      });
    });
  }

  PatientOrMemberData _finalizeLoadedData(PatientOrMemberData data) =>
      data.withMergedAssessmentsCache();

  Future<_AiInsightResult> _computeAiInsightSummary(
    PatientOrMemberData data,
  ) async {
    try {
      final patientCtx = await resolvePatientContext(
        context,
        widget.patientId,
        data,
      );
      if (patientCtx == null) {
        return const _AiInsightResult(summary: '', patientKnown: false);
      }
      final findings = await BriefingFindingsAggregator.build(
        patientId: widget.patientId,
        patientCtx: patientCtx,
        selectedProgrammes: patientCtx.activeProgrammes,
        assessmentDao: context.read<LocalAssessmentDao>(),
        historyAssessmentDao: context.read<AssessmentDao>(),
        followUpRepo: context.read<FollowUpRepository>(),
        patientDao: context.read<PatientDao>(),
        immunisationDao: context.read<ImmunisationDao>(),
        memberDao: context.read<MemberDao>(),
        remoteAssessments: data.assessments,
      );
      return _AiInsightResult(
        summary: clinicalFindingsSummary(findings),
        patientKnown: true,
      );
    } on Object catch (e, st) {
      debugPrint('[PatientContext] AI insight summary failed: $e');
      debugPrint('$st');
      return const _AiInsightResult(summary: '', patientKnown: false);
    }
  }

  void _load() {
    debugPrint('[_PatientContextScreenState] _load');
    final future = _fetchData();
    setState(() {
      _future = future;
    });
    _aiContextFuture = null;
    _prefetchAiInsight(future);
  }

  /// Looks up household name from the local DB. Returns null if not found.
  Future<({String? name, String? headPhone})> _householdInfo(
      String? householdId) async {
    if (householdId == null || householdId.isEmpty) {
      return (name: null, headPhone: null);
    }
    try {
      final dao = context.read<HouseholdDao>();
      final entity = await dao.getById(householdId);
      final name =
          entity?.name?.trim().isNotEmpty == true ? entity!.name : null;
      final headPhone =
          entity?.headPhoneNumber?.trim().isNotEmpty == true
              ? entity!.headPhoneNumber
              : null;
      return (name: name, headPhone: headPhone);
    } on Object {
      return (name: null, headPhone: null);
    }
  }

  /// Derives enrolled programmes from locally-cached assessment rows.
  Set<Programme> _programmesFromAssessments(List<MemberAssessment> assessments) {
    final progs = <Programme>{};
    for (final a in assessments) {
      final p = Programme.fromString(a.type);
      if (p != Programme.unknown) progs.add(p);
    }
    return progs;
  }

  /// All patient/member id keys that may have synced assessment rows in SQLite.
  Future<Set<String>> _assessmentLookupKeys(String patientId) async {
    try {
      return await assessmentLookupKeysForRoute(
        routePatientId: patientId,
        memberDao: context.read<MemberDao>(),
        patientDao: context.read<PatientDao>(),
        navigationExtra: widget.memberData,
      );
    } on Object catch (e) {
      // ignore: avoid_print
      print('[PatientContextScreen] assessment lookup keys failed: $e');
      return {stripPatientRouteId(patientId)};
    }
  }

  /// Build the local-first Recent Visits feed from three on-device sources.
  /// Spec: dashboard-prioritization-impl §Patient Detail; matches the
  /// offline-first contract (architecture.md §3.1). Returns deduped list
  /// sorted DESC by date.
  Future<List<MemberAssessment>> _localAssessmentsFor(String patientId) async {
    // Capture before any await — this runs inside Future.wait during _fetchData
    // and the screen may pop before parallel work finishes.
    final memberDao = context.read<MemberDao>();
    final assessments = context.read<AssessmentDao>();
    final localDrafts = context.read<LocalAssessmentDao>();
    final lookupKeys = await _assessmentLookupKeys(patientId);

    final out = <MemberAssessment>[];
    final seenSyncedIds = <String>{};

    // Source 1: server-synced records from member-assessment-history.
    // These are the canonical care history entries after a sync completes.
    try {
      final asMap = await assessments.forMany(lookupKeys.toList());
      for (final key in lookupKeys) {
        for (final row in asMap[key] ?? const []) {
        if (!seenSyncedIds.add(row.id)) continue;
        final date = row.occurredAt == null
            ? DateTime.now()
            : DateTime.fromMillisecondsSinceEpoch(row.occurredAt!);
        final prog = Programme.fromString(row.kind ?? '');
        // Keep the wire kind (PREGNANCYOUTCOME, PNC_MOTHER, …). Collapsing to
        // [Programme.wireTag] made outcomes look like plain PNC visits.
        final rawKind = (row.kind ?? '').trim();
        final typeLabel = rawKind.isNotEmpty
            ? rawKind.toUpperCase()
            : (prog == Programme.unknown
                ? PatientContextStrings.genericAssessmentLabel.toUpperCase()
                : prog.wireTag);
        out.add(MemberAssessment(
          id: row.id,
          type: typeLabel,
          date: date,
          rawJson: <String, dynamic>{'kind': row.kind, 'raw': row.rawJson},
        ));
        }
      }
    } on Object catch (e) {
      // ignore: avoid_print
      print('[PatientContextScreen] local assessments fetch failed: $e');
    }

    // Source 2: local assessments, emitted as-is regardless of sync status.
    // They always carry assessmentDetails, which the timeline sheet reads
    // LMP/gravida/etc. from and which Source 1 usually omits. Pairing a draft
    // with the synced record of the same visit happens once, in
    // [PatientOrMemberData.assessments], so that it also covers records that
    // only came back over the network.
    try {
      await localDrafts.ensurePatientIdsFromMemberLinks();

      final draftsById = <String, LocalAssessmentEntity>{};
      void absorb(Iterable<LocalAssessmentEntity> rows) {
        for (final d in rows) {
          draftsById[d.id] = d;
        }
      }

      absorb(await localDrafts.getByPatientIds(lookupKeys.toList()));

      // PW/ANC saves after member sync: visit flow passes FHIR memberId, so
      // householdMemberLocalId was 0 and patient_id could be null/wrong until
      // identity resolution is fixed — still find rows by local member PK.
      for (final key in lookupKeys) {
        final member = await memberDao.getById(key) ??
            await memberDao.getByPatientId(key) ??
            await memberDao.getByFhirId(key);
        if (member == null) continue;
        final localPk = int.tryParse(member.id);
        if (localPk != null && localPk > 0) {
          absorb(await localDrafts.getByHouseholdMemberId(localPk));
        }
        final fhir = member.fhirId?.trim();
        if (fhir != null && fhir.isNotEmpty) {
          absorb(await localDrafts.getByMemberId(fhir));
        }
      }

      final drafts = draftsById.values.toList();
      debugPrint(
          '[PatientContextScreen] localDrafts lookupKeys=$lookupKeys count=${drafts.length}');
      for (final d in drafts) {
        Map<String, dynamic> details = const {};
        try {
          final decoded = jsonDecode(d.assessmentDetails);
          if (decoded is Map<String, dynamic>) {
            details = decoded;
          } else if (decoded is Map) {
            details = Map<String, dynamic>.from(decoded);
          }
        } catch (_) {}

        dynamic customStatus;
        final csRaw = d.customStatus;
        if (csRaw != null && csRaw.isNotEmpty) {
          try {
            customStatus = jsonDecode(csRaw);
          } catch (_) {
            customStatus = csRaw;
          }
        }

        // otherDetails stashes the visit/encounter id (see
        // AssessmentRepository's enrichedOtherDetails) -- surfacing it here
        // lets _visitIdForAssessment resolve the real visit id for a draft
        // that hasn't synced yet (its own MemberAssessment.id is only this
        // draft row's local UUID, not the visit id).
        String? encounterId;
        final odRaw = d.otherDetails;
        if (odRaw != null && odRaw.isNotEmpty) {
          try {
            final decoded = jsonDecode(odRaw);
            if (decoded is Map) encounterId = decoded['encounterId'] as String?;
          } catch (_) {}
        }

        final localRaw = <String, dynamic>{
          'isReferred': d.isReferred,
          'referralStatus': d.referralStatus,
          'syncStatus': d.syncStatus.name,
          'assessmentDetails': details,
          if (customStatus != null) 'customStatus': customStatus,
          if (encounterId != null) 'encounterId': encounterId,
        };

        out.add(MemberAssessment(
          id: d.id,
          type: d.assessmentType.toUpperCase(),
          date: d.createdAt ?? DateTime.now(),
          status: d.referralStatus?.trim().isNotEmpty == true
              ? d.referralStatus
              : null,
          notes: d.referredReasons,
          rawJson: localRaw,
        ));
      }
    } on Object catch (e) {
      // ignore: avoid_print
      print('[PatientContextScreen] local drafts fetch failed: $e');
    }

    out.sort((a, b) => b.date.compareTo(a.date));
    // ignore: avoid_print
    print('[PatientContextScreen] localAssessmentsFor total=${out.length}');
    return out;
  }

  /// Resolves the server-facing member id the FHIR mapper needs for
  /// `encounter.memberId`.
  ///
  /// Priority:
  ///   1. members.fhir_id — the only id the mapper can resolve to a Patient.
  ///   2. The local PK, for members not registered server-side yet. The push
  ///      guard holds those assessments back until the member syncs.
  ///   3. Explicit referenceId passed in navigation extras.
  ///   4. Fallback to extras['id'] or widget.patientId.
  Future<String> _resolveEncounterMemberId() async {
    final memberDao = context.read<MemberDao>();
    final entity = await memberDao.getById(widget.patientId) ??
        await memberDao.getByPatientId(widget.patientId) ??
        await memberDao.getByFhirId(widget.patientId);

    if (entity != null) {
      if (entity.fhirId?.isNotEmpty == true) {
        debugPrint(
            '[PatientContext] memberId resolved via entity.fhirId: ${entity.fhirId}');
        return entity.fhirId!;
      }
      if (entity.referenceId?.isNotEmpty == true) {
        debugPrint('[PatientContext] memberId resolved via entity.referenceId: ${entity.referenceId}');
        return entity.referenceId!;
      }
      if (int.tryParse(entity.id) != null) {
        debugPrint('[PatientContext] memberId resolved via entity.id (numeric): ${entity.id}');
        return entity.id;
      }
    }

    final fromExtras = widget.memberData?['referenceId'] as String?;
    if (fromExtras != null && fromExtras.isNotEmpty) {
      debugPrint('[PatientContext] memberId resolved from extras referenceId: $fromExtras');
      return fromExtras;
    }

    final fallback = widget.memberData?['id'] as String? ?? widget.patientId;
    debugPrint('[PatientContext] memberId fallback: $fallback');
    return fallback;
  }

  /// Local autoincrement PK for [LocalAssessmentEntity.householdMemberLocalId].
  Future<int?> _resolveHouseholdMemberLocalId() async {
    final entity = await _resolveMemberEntity(context.read<MemberDao>());
    if (entity == null) {
      final fromExtras = widget.memberData?['id']?.toString();
      if (fromExtras != null) {
        return int.tryParse(fromExtras);
      }
      return int.tryParse(widget.patientId);
    }
    return int.tryParse(entity.id);
  }

  Future<HouseholdMemberEntity?> _resolveMemberEntity(MemberDao memberDao) async {
    return await memberDao.getById(widget.patientId) ??
        await memberDao.getByPatientId(widget.patientId) ??
        await memberDao.getByFhirId(widget.patientId);
  }

  PatientOrMemberData _applyMemberStatus(
    PatientOrMemberData data,
    HouseholdMemberEntity? member,
  ) {
    if (member != null) {
      return data.copyWith(
        isActive: member.isActive,
        deceasedReason: member.deceasedReason,
      );
    }
    if (data.localPatient?.patient.isActive == false) {
      return data.copyWith(isActive: false);
    }
    return data;
  }

  /// Pregnancy snapshots are stored under the local member PK — see
  /// `OfflineSyncService._persistBundle`, which maps every incoming member
  /// alias to that PK before writing. This screen can be opened with
  /// `members.patient_id` instead, which for server-synced members holds the
  /// server's program patient id, so a direct lookup misses and the episode
  /// renders as though the patient had never been registered. Retry through
  /// the member's other ids before giving up.
  Future<PregnancySnapshotRow?> _loadPregnancySnapshot(
    PregnancySnapshotDao dao,
    MemberDao memberDao,
  ) async {
    final direct = await dao.byPatient(widget.patientId);
    if (direct != null) return direct;

    final member = await memberDao.getById(widget.patientId) ??
        await memberDao.getByPatientId(widget.patientId);
    if (member == null) return null;

    for (final alias in <String?>[
      member.id,
      member.patientId,
      member.fhirId,
      member.referenceId,
    ]) {
      if (alias == null || alias.isEmpty || alias == widget.patientId) continue;
      final row = await dao.byPatient(alias);
      if (row != null) {
        debugPrint('[PatientContext] pregnancy snapshot found under alias '
            '$alias (route id ${widget.patientId})');
        return row;
      }
    }
    return null;
  }

  Future<PatientOrMemberData> _fetchData() async {
    debugPrint('[_PatientContextScreenState] _fetchData');
    // ignore: avoid_print
    print('[PatientContextScreen] _fetchData for patientId: ${widget.patientId}');

    // Capture context-bound objects synchronously before any await to avoid
    // use_build_context_synchronously linter warnings.
    final memberRepo = context.read<MemberDetailRepository>();
    final patientRepo = context.read<PatientRepository>();
    final syncSvc = context.read<OfflineSyncService>();
    final vitalsRepo = context.read<VitalsRepository>();
    final pregnancyDao = context.read<PregnancySnapshotDao>();
    final memberDao = context.read<MemberDao>();

    final t0 = Stopwatch()..start();
    // Phase 1: all local reads in parallel — returns instantly from SQLite.
    final phase1 = await Future.wait([
      _resolveEncounterMemberId(),
      _resolveHouseholdMemberLocalId(),
      patientRepo.byId(widget.patientId),
      _localAssessmentsFor(widget.patientId),
      syncSvc.lastSyncedAt(),
      vitalsRepo.recentByVisit(widget.patientId).catchError((_) => <VisitVitals>[]),
      _loadPregnancySnapshot(pregnancyDao, memberDao).catchError((_) => null),
      memberRepo.enrolledAtFor(widget.patientId).catchError((_) => null),
      _resolveMemberEntity(memberDao),
    ]);
    final resolvedMemberId = phase1[0] as String?;
    final resolvedHouseholdMemberLocalId = phase1[1] as int?;
    final localPatient = phase1[2] as PatientWithProgrammes?;
    final localAssessments = phase1[3] as List<MemberAssessment>;
    final lastSync = phase1[4] as DateTime?;
    final vitalHistory = phase1[5] as List<VisitVitals>;
    final pregnancySnapshot = phase1[6] as PregnancySnapshotRow?;
    final enrolledAt = phase1[7] as DateTime?;
    final memberEntity = phase1[8] as HouseholdMemberEntity?;
    debugPrint('⏱ [PatientContext] phase1 total=${t0.elapsedMilliseconds}ms'
        ' vitals=${vitalHistory.length} pregnancy=${pregnancySnapshot != null}');
    final syncAge = lastSync != null ? DateTime.now().difference(lastSync) : null;
    ConsoleLog.banner('[PatientCtx] phase1 local=${t0.elapsedMilliseconds}ms'
        ' localPatient=${localPatient != null} localAssessments=${localAssessments.length}'
        ' syncAge=${syncAge?.inMinutes ?? '?'}min (local-only — no per-patient API)');

    if (localPatient != null) {
      // ignore: avoid_print
      print('[PatientContextScreen] Found local patient: ${localPatient.patient.name}');
      assert(() {
        final p = localPatient.patient;
        final band = p.riskBand ?? Band.band4;
        final modifier = p.riskModifier ?? Modifier.none;
        final code = '${band.wireTag.replaceFirst('band', '')}'
            '${modifier == Modifier.none ? '' : modifier.wireTag}';
        final progs = localPatient.programmes.map((pr) => pr.name).join(',');
        final now = DateTime.now();
        final overdueDays = p.nextDueAt != null
            ? CalendarDay
                .daysBetween(
                  DateTime.fromMillisecondsSinceEpoch(p.nextDueAt!),
                  now,
                )
                .clamp(0, 999)
            : null;
        final tier = p.nextDueAt != null
            ? DashboardTier.fromDueAt(
                DateTime.fromMillisecondsSinceEpoch(p.nextDueAt!),
                now: now,
              )
            : DashboardTier.upcoming;
        final overdueTag =
            (overdueDays != null && overdueDays > 0) ? ' | overdue: ${overdueDays}d' : '';
        final pregnant = localPatient.programmes.contains(Programme.anc);
        ConsoleLog.banner(
          '[Patient opened] [$code] ${p.name ?? widget.patientId}'
          ' | prog: $progs | tier: ${tier.name}'
          '${pregnant ? " | pregnant" : ""}'
          '$overdueTag'
          ' | sortRank: ${sortRankFor(band, modifier)}',
        );
        if (p.riskReasons.isNotEmpty) {
          ConsoleLog.banner('  Why $code:');
          for (final r in p.riskReasons) {
            ConsoleLog.banner('    • $r');
          }
        } else {
          ConsoleLog.banner('  Why $code: (no clinical reasons stored)');
        }
        return true;
      }());

      // Local-only: assessment history is populated by login / warmSync; the
      // cloud icon on this screen triggers warmSync before re-reading SQLite.
      final localOnly = PatientOrMemberData(
        localPatient: localPatient,
        programmes: localPatient.programmes,
        localAssessments: localAssessments,
        memberId: resolvedMemberId,
        vitalHistory: vitalHistory,
        pregnancySnapshot: pregnancySnapshot,
        enrolledAt: enrolledAt,
        householdMemberLocalId: resolvedHouseholdMemberLocalId,
      );
      final info = await _householdInfo(localPatient.patient.householdId);
      ConsoleLog.banner('[PatientCtx] load done=${t0.elapsedMilliseconds}ms'
          ' localAssessments=${localAssessments.length}');
      return _finalizeLoadedData(
        _applyMemberStatus(
          localOnly.copyWith(
            householdName: info.name,
            householdHeadPhone: info.headPhone,
          ),
          memberEntity,
        ),
      );
    }

    // ignore: avoid_print
    print('[PatientContextScreen] No local patient, trying local member lookup');

    // If not found locally as a patient, try the member row from SQLite.
    final member = await memberRepo.getMemberById(widget.patientId);
    if (member != null) {
      // ignore: avoid_print
      print('[PatientContextScreen] Found local member: ${member.name}');
      final progs = localPatient?.programmes ??
          _programmesFromAssessments(localAssessments);
      final memberHouseholdInfo = await _householdInfo(member.householdId);
      return _finalizeLoadedData(
        _applyMemberStatus(
          PatientOrMemberData(
            remoteMember: member,
            programmes: progs,
            localAssessments: localAssessments,
            memberId: resolvedMemberId,
            householdName: memberHouseholdInfo.name,
            householdHeadPhone: memberHouseholdInfo.headPhone,
            vitalHistory: vitalHistory,
            pregnancySnapshot: pregnancySnapshot,
            enrolledAt: enrolledAt,
            householdMemberLocalId: resolvedHouseholdMemberLocalId,
          ),
          memberEntity,
        ),
      );
    }

    // If we have pre-passed member data from household detail, use it
    if (widget.memberData != null) {
      // ignore: avoid_print
      print('[PatientContextScreen] Using pre-passed member data from household');
      final data = widget.memberData!;
      // Use the FHIR ID (member.id) only for resource references, not for encounter.memberId.
      final memberId = data['id']?.toString() ?? widget.patientId;

      final progs = localPatient?.programmes ??
          _programmesFromAssessments(localAssessments);
      final prePassedHouseholdInfo =
          await _householdInfo(data['householdId']?.toString());
      return _finalizeLoadedData(
        _applyMemberStatus(
          PatientOrMemberData(
            remoteMember: MemberHealthDetails(
              id: memberId,
              name: data['name'] as String? ??
                  PatientContextStrings.unknownMemberName,
              gender: data['gender'] as String?,
              age: data['age'] as int?,
              dateOfBirth: data['dateOfBirth'] as String?,
              phoneNumber: data['phoneNumber'] as String?,
              householdId: data['householdId']?.toString(),
              isPregnant: data['isPregnant'] as bool? ?? false,
              patientId: data['patientId'] as String?,
            ),
            programmes: progs,
            localAssessments: localAssessments,
            memberId: resolvedMemberId,
            householdName: prePassedHouseholdInfo.name,
            householdHeadPhone: prePassedHouseholdInfo.headPhone,
            vitalHistory: vitalHistory,
            pregnancySnapshot: pregnancySnapshot,
            enrolledAt: enrolledAt,
            householdMemberLocalId: resolvedHouseholdMemberLocalId,
            isActive: data['isActive'] as bool? ?? true,
            deceasedReason: data['deceasedReason'] as String?,
          ),
          memberEntity,
        ),
      );
    }

    // ignore: avoid_print
    print('[PatientContextScreen] No member found either');
    return const PatientOrMemberData();
  }

  Future<void> _refresh() async {
    setState(() {
      _refreshing = true;
      _remoteLoading = false;
    });
    try {
      final syncSvc = context.read<OfflineSyncService>();
      final report = await syncSvc.warmSync(trigger: AnalyticsValue.pullRefresh);
      if (!mounted) return;
      if (report.errors.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(PatientContextStrings.refreshFailed)),
        );
        return;
      }
      // Best-effort, like the rest of this manual refresh action -- "refresh
      // this patient" also picks up any brand-new Shukhee calls, independent
      // of the household/patient bundle sync above.
      try {
        await context.read<CallLogSyncService>().pull();
      } catch (e) {
        debugPrint('[PatientContextScreen] call-log history pull failed: $e');
      }
      if (!mounted) return;
      final data = await _fetchData();
      if (!mounted) return;
      setState(() {
        _future = Future.value(data);
        _aiInsightRefreshGen++;
        _aiContextFuture = null;
        _aiInsightSummaryFuture =
            data.hasData ? _computeAiInsightSummary(data) : null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(PatientContextStrings.refreshDone)),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(PatientContextStrings.refreshFailed)),
      );
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  // Purple-header screens (this screen's real header, and its loading
  // skeleton which mirrors it) need a transparent, light-icon status bar so
  // the header color paints through it. The canvas-background "not found"
  // state needs the opposite (dark icons) or its icons would be invisible.
  static const _lightStatusBar = SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    statusBarBrightness: Brightness.dark,
  );
  static const _darkStatusBar = SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.dark,
    statusBarBrightness: Brightness.light,
  );

  /// Build the patient-scoped AI context (chip line, 2-line summary, and the
  /// structured payload the assistant answers from) out of the loaded data.
  /// Includes the same clinical-findings/vitals/follow-up history the AI
  /// Visit Briefing sends (see [_clinicalContextExtras]) so the assistant can
  /// answer questions about the patient's history, not just demographics.
  Future<PatientAiContext> _aiContext(PatientOrMemberData data) async {
    final progs = data.programmes.toList();

    final band = data.riskBand;
    final bandLabel = band == null ? null : PatientDetailStrings.band(band.index + 1);
    final reasons = data.riskReasons;

    final chip = <String>[
      if (data.age != null) '${data.age}y',
      if (data.gender != null) data.gender!,
    ].join(' · ');

    final summary = StringBuffer()
      ..write('${data.age != null ? '${data.age}y' : '—'}'
          '${data.gender != null ? ', ${data.gender}' : ''}');
    if (data.isPregnant) summary.write('  ·  ${PatientDetailStrings.pregnantSuffix}');

    final extras = await _clinicalContextExtras(data);

    return PatientAiContext(
      patientId: data.patientId ?? widget.patientId,
      patientName: data.name ?? 'Patient',
      patientAge: data.age,
      patientGender: data.gender,
      phone: data.phoneNumber,
      householdId: data.householdId,
      villageId: data.villageId,
      memberId: data.memberId,
      programmes: progs,
      diagnosisLabel: reasons.isNotEmpty ? reasons.first : null,
      isDeceased: data.isDeceased,
      chipLine: chip,
      summary: summary.toString(),
      apiContext: <String, dynamic>{
        'patientId': data.patientId ?? widget.patientId,
        'patientName': data.name,
        'ageYears': data.age,
        'gender': data.gender,
        'dateOfBirth': data.dateOfBirth,
        'activeProgrammes': progs.map((p) => p.name).toList(),
        'riskBand': bandLabel,
        'riskReasons': reasons,
        'isPregnant': data.isPregnant,
        'isDeceased': data.isDeceased,
        'villageName': data.villageName,
        if (data.enrolledAt != null)
          'registrationDate': data.enrolledAt!.toIso8601String().split('T').first,
        if (data.pregnancySnapshot?.eddDate != null)
          'expectedDeliveryDate': DateTime.fromMillisecondsSinceEpoch(
            data.pregnancySnapshot!.eddDate!,
          ).toIso8601String().split('T').first,
        if (data.pregnancySnapshot?.gestationalWeeksFromLmp != null)
          'gestationalWeeks': data.pregnancySnapshot!.gestationalWeeksFromLmp,
        ...extras,
      },
    );
  }

  /// Extracts key clinical fields from one assessment's rawJson for the
  /// AI assistant context — same fields [_TimelineEventSheet] renders.
  static Map<String, dynamic> _encounterSummary(MemberAssessment a) {
    final raw = normalizeAssessmentRaw(a.rawJson);
    String? str(String key) {
      final v = raw[key];
      if (v == null) return null;
      final s = v.toString().trim();
      return s.isEmpty ? null : s;
    }

    return {
      'date': a.date.toIso8601String().split('T').first,
      'type': a.type,
      if (a.status != null) 'status': a.status,
      // Vitals
      if (str('bp') != null) 'bp': str('bp'),
      if (str('bg') != null) 'bloodGlucose': str('bg'),
      if (str('bgType') != null) 'glucoseType': str('bgType'),
      if (str('hemoglobin') != null) 'hemoglobin': str('hemoglobin'),
      if (str('weight') != null) 'weight': str('weight'),
      if (str('bmi') != null) 'bmi': str('bmi'),
      // ANC / PW obstetric
      if (str('ancVisitNumber') != null) 'ancVisitNumber': str('ancVisitNumber'),
      if (str('pncVisitNumber') != null) 'pncVisitNumber': str('pncVisitNumber'),
      if (str('fundalHeight') != null) 'fundalHeight': str('fundalHeight'),
      if (str('dangerSignsDuringPregnancy') != null)
        'dangerSigns': str('dangerSignsDuringPregnancy'),
      if (str('highRiskPregnantWoman') != null) 'highRisk': str('highRiskPregnantWoman'),
      // NCD
      if (str('confirmDiagnosis') != null) 'diagnosis': str('confirmDiagnosis'),
      if (str('ncdSymptoms') != null) 'symptoms': str('ncdSymptoms'),
      if (str('referralFacilityType') != null) 'referredTo': str('referralFacilityType'),
      if (str('followUpVisit') != null) 'followUpDate': str('followUpVisit'),
    };
  }

  /// Clinical-findings/vitals/encounter-history for the assistant's
  /// `patientContext` payload. Deliberately bypasses [VitalsRepository] —
  /// that repository reads `encounters.vitals_json`, a column nothing in the
  /// current unified visit-form flow writes to anymore (only the unreachable
  /// legacy `visit_form_screen.dart` ever wrote it), so it's always empty for
  /// patients assessed through the live flow. Instead this reads the same
  /// local/history assessment rows [BriefingFindingsAggregator] (below) and
  /// the risk-scoring engine already read correctly, via
  /// [ClinicalVitalsFromHistory] — the proven adapter `WorklistRepository`
  /// uses for risk banding — rather than re-deriving that parsing here.
  /// Degrades gracefully to an empty map on any failure so the assistant
  /// still gets the base demographic context above.
  Future<Map<String, dynamic>> _clinicalContextExtras(
    PatientOrMemberData data,
  ) async {
    try {
      final patientId = data.patientId ?? widget.patientId;
      final patientCtx = await resolvePatientContext(context, patientId, data);
      if (patientCtx == null) return const {};

      final followUpRepo = context.read<FollowUpRepository>();
      final localAssessmentDao = context.read<LocalAssessmentDao>();
      final historyAssessmentDao = context.read<AssessmentDao>();

      final followUps = await followUpRepo.openForPatientLocal(patientId);
      final findings = await BriefingFindingsAggregator.build(
        patientId: patientId,
        patientCtx: patientCtx,
        selectedProgrammes: patientCtx.activeProgrammes,
        assessmentDao: localAssessmentDao,
        historyAssessmentDao: historyAssessmentDao,
        followUpRepo: followUpRepo,
        patientDao: context.read<PatientDao>(),
        immunisationDao: context.read<ImmunisationDao>(),
        memberDao: context.read<MemberDao>(),
        remoteAssessments: data.assessments,
      );

      // Encounter history + last-visit summary — from the merged local+remote
      // assessment list already loaded on this screen (PatientOrMemberData
      // .assessments, newest-first), not a fresh fetch.
      final encounters = data.assessments;
      final lastVisit = encounters.isNotEmpty ? encounters.first : null;
      final recentEncounters = encounters
          .take(5)
          .map((a) => _encounterSummary(a))
          .toList();

      // Primary: parse vitals from assessment JSON rows (same path as risk scoring).
      // Fallback: pre-loaded vitalHistory spark data (already in memory, never fails).
      final vitalsSummary = await _mostRecentVitalsSummary(
        patientId: patientId,
        localAssessmentDao: localAssessmentDao,
        historyAssessmentDao: historyAssessmentDao,
        remoteAssessments: data.assessments,
      ) ?? buildRecentVitalsSummary(data.vitalHistory);

      return {
        'visitCount': encounters.length,
        if (lastVisit != null)
          'lastVisitDate': lastVisit.date.toIso8601String().split('T').first,
        if (lastVisit != null) 'lastVisitProgramme': lastVisit.type,
        if (recentEncounters.isNotEmpty) 'recentEncounters': recentEncounters,
        if (vitalsSummary != null) 'recentVitals': vitalsSummary,
        'openFollowUps': buildFollowUpSummaries(followUps),
        'clinicalFindings': findings.map((f) => f.toJson()).toList(),
        if (patientCtx.gestationalWeeks != null)
          'gestationalWeeks': patientCtx.gestationalWeeks,
      };
    } on Object catch (e, st) {
      ConsoleLog.warn('[PatientAiContext] clinical context extras failed: $e');
      debugPrint('$st');
      return const {};
    }
  }

  /// Most recent parseable vitals (BP / Hb / fasting glucose) for
  /// [patientId] — checked newest-first across local drafts, then synced
  /// history, then the pre-passed remote fallback. Each source is already
  /// ordered newest-first by its own query/getter, so the first parseable
  /// row found (via [ClinicalVitalsFromHistory]) is the latest encounter
  /// with usable vitals. Returns null when none of the three sources has
  /// anything parseable.
  Future<Map<String, dynamic>?> _mostRecentVitalsSummary({
    required String patientId,
    required LocalAssessmentDao localAssessmentDao,
    required AssessmentDao historyAssessmentDao,
    required List<MemberAssessment> remoteAssessments,
  }) async {
    final localRows = await localAssessmentDao.getByPatientId(patientId);
    for (final row in localRows) {
      final vitals = ClinicalVitalsFromHistory.fromRawJson(
        row.assessmentDetails,
        assessmentType: row.assessmentType,
      );
      if (vitals != null) return _vitalsSummaryMap(vitals);
    }

    final byPatient = await historyAssessmentDao.forMany([patientId]);
    final historyRows = byPatient[patientId] ?? const <AssessmentRow>[];
    for (final row in historyRows) {
      final vitals = ClinicalVitalsFromHistory.fromRawJson(
        row.rawJson,
        assessmentType: row.kind,
      );
      if (vitals != null) return _vitalsSummaryMap(vitals);
    }

    for (final a in remoteAssessments) {
      final vitals =
          ClinicalVitalsFromHistory.fromMap(a.rawJson, assessmentType: a.type);
      if (vitals != null) return _vitalsSummaryMap(vitals);
    }

    return null;
  }

  Map<String, dynamic>? _vitalsSummaryMap(ClinicalVitals v) {
    final map = <String, dynamic>{
      if (v.systolicBp != null) 'bloodPressureSystolic': v.systolicBp,
      if (v.diastolicBp != null) 'bloodPressureDiastolic': v.diastolicBp,
      if (v.hemoglobin != null) 'hemoglobin': v.hemoglobin,
      if (v.fastingGlucoseMmolL != null)
        'fastingGlucoseMmolL': v.fastingGlucoseMmolL,
    };
    return map.isEmpty ? null : map;
  }

  /// Opens the assistant sheet — [_aiContext] (incl. [_clinicalContextExtras])
  /// runs here, not at timeline load. Cached in [_aiContextFuture] after first open.
  Future<void> _openAssistant(PatientOrMemberData data) async {
    if (_openingAssistant) return;
    Analytics.event(AnalyticsEvent.aiAssistantOpened,
        {AnalyticsParam.source: AnalyticsValue.patientProfile});
    setState(() => _openingAssistant = true);
    try {
      _aiContextFuture ??= _aiContext(data);
      final ctx = await _aiContextFuture!;
      if (!mounted) return;
      await PatientAiSheet.show(context, ctx);
    } finally {
      if (mounted) setState(() => _openingAssistant = false);
    }
  }

  /// Go-router-aware back navigation. `Navigator.of(context).maybePop()`
  /// looks wrong here: when this screen is reached via `context.push(...)`
  /// from a route outside its own shell branch (e.g. tapping the patient
  /// name in the visit flow's header, itself a root-level route), the
  /// nearest raw Flutter Navigator can have nothing to pop even though
  /// go_router's own location stack does — silently no-opping the back
  /// arrow. `context.pop()` operates on that router-level stack instead,
  /// matching the pattern already used elsewhere in this app (e.g.
  /// `add_household_member_screen.dart`).
  void _handleBack(BuildContext context) {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/home');
    }
  }

  Widget buildPhi(BuildContext context) {
    final tokens = Theme.of(context).extension<LeapfrogColors>()!;
    return Scaffold(
      backgroundColor: tokens.canvas,
      floatingActionButton: FutureBuilder<PatientOrMemberData>(
        future: _future,
        builder: (context, snap) {
          final d = snap.data;
          if (d == null || !d.hasData) return const SizedBox.shrink();
          return FloatingActionButton(
            heroTag: 'patient-ai-fab',
            tooltip: PatientAiStrings.fabTooltip,
            onPressed: _openingAssistant ? null : () => _openAssistant(d),
            child: _openingAssistant
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.auto_awesome),
          );
        },
      ),
      body: FutureBuilder<PatientOrMemberData>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            final local = _localSnapshot;
            if (local != null && local.hasData) {
              // Local DB data is ready — render immediately; remote still loading.
              return _buildContent(local, remoteLoading: _remoteLoading);
            }
            return AnnotatedRegion<SystemUiOverlayStyle>(
              value: _lightStatusBar,
              child: SafeArea(
                top: false,
                child: SkeletonPatientDetail(
                  name: widget.memberData?['name'] as String?,
                  onBack: () => _handleBack(context),
                ),
              ),
            );
          }
          final data = snap.data;
          if (data == null || !data.hasData) {
            return AnnotatedRegion<SystemUiOverlayStyle>(
              value: _darkStatusBar,
              child: SafeArea(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.person_search_outlined,
                          size: 64,
                          color: AppColors.textMuted,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          PatientContextStrings.notFound,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 15, color: AppColors.textPrimary),
                        ),
                        const SizedBox(height: 24),
                        FilledButton.tonal(
                          onPressed: _load,
                          child: Text(CommonStrings.retry),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }
          return _buildContent(data, remoteLoading: false);
        },
      ),
    );
  }
  Widget _buildContent(PatientOrMemberData data, {required bool remoteLoading}) {
    final t0 = Stopwatch()..start();

    final threads = _deriveThreads(data);

    // ANC / PW pregnancy snapshot (non-null only for active pregnancy)
    final snap = data.pregnancySnapshot;
    final isAnc = data.programmes.contains(Programme.anc);

    // Latest ANC assessment — visit number + gravida/parity for pregnancy bar
    final latestAncVisit = data.assessments
        .where((a) => Programme.fromString(a.type) == Programme.anc)
        .firstOrNull;
    final ancRaw = latestAncVisit != null
        ? _normalizeRaw(latestAncVisit.rawJson)
        : const <String, dynamic>{};
    // Multi-path lookup mirrors LocalAssessmentDao._extractVisitNumber for ANC.
    final ancCount = data.assessments
        .where((a) => Programme.fromString(a.type) == Programme.anc)
        .length;
    final ancVisitNum = ancRaw['ancVisitNumber']?.toString()
        ?? ancRaw['visitNo']?.toString()
        ?? (ancRaw['medicalHistoryPhysicalExamination'] is Map
            ? (ancRaw['medicalHistoryPhysicalExamination'] as Map)['ancVisitNumber']?.toString()
            : null)
        ?? (ancRaw['anc'] is Map
            ? (ancRaw['anc'] as Map)['ancVisitNumber']?.toString()
            : null)
        // Fallback: count of ANC assessments when no explicit visit number field.
        ?? (ancCount > 0 ? '$ancCount' : null);
    final gravida = ancRaw['gravida']?.toString();
    final parity = ancRaw['parity']?.toString();

    // Status badge — overdue takes priority over risk band
    final pendingEntry = _derivePendingEntry(data);
    String? statusLabel;
    Color statusBg = Colors.transparent;
    Color statusFg = Colors.white;
    if (!data.isDeceased && pendingEntry != null) {
      statusLabel = PatientDetailStrings.overdue;
      statusBg = AppColors.statusCritical;
    } else if (!data.isDeceased && data.riskBand == Band.band1) {
      statusLabel = PatientDetailStrings.critical;
      statusBg = AppColors.statusCritical;
    } else if (!data.isDeceased && data.riskBand == Band.band2) {
      statusLabel = PatientDetailStrings.highRiskBadge;
      statusBg = AppColors.statusWarning;
    } else if (!data.isDeceased && data.riskBand == Band.band3) {
      statusLabel = PatientDetailStrings.monitoring;
      statusBg = AppColors.navy;
    }

    debugPrint('⏱ [PatientContext] _buildContent setup in ${t0.elapsedMilliseconds}ms'
        ' threads=${threads.length} snap=${snap != null}');

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: _lightStatusBar,
      child: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          children: [
            _PatientDetailHeader(
              data: data,
              refreshing: _refreshing,
              onBack: () => _handleBack(context),
              onRefresh: _refreshing ? null : _refresh,
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _refresh,
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(14, 14, 14, AppSpacing.stickyBarClearance),
                  children: [
                    if (data.isDeceased) ...[
                      _DeceasedMemberBanner(deceasedReason: data.deceasedReason),
                      const SizedBox(height: 10),
                    ],
                    // ── AI Insight card ───────────────────────────────────
                    _AiInsightCard(
                      key: ValueKey('ai-insight-$_aiInsightRefreshGen'),
                      patientId: widget.patientId,
                      data: data,
                      summaryFuture: _aiInsightSummaryFuture,
                      statusLabel: statusLabel,
                      statusBg: statusBg,
                      statusFg: statusFg,
                      riskReasons: data.riskReasons,
                      lastAssessedDate: data.assessments.isNotEmpty ? data.assessments.first.date : null,
                    ),
                    const SizedBox(height: 10),

                    // ── Active care threads ───────────────────────────────
                    _CareThreadChipRow(threads: threads),
                    const SizedBox(height: 12),

                    // ── Pregnancy LMP/EDD card (active pregnancy only) ────
                    if (isAnc &&
                        snap != null &&
                        snap.deliveryDateMillis == null &&
                        !snap.facts.isPostpartumWindow &&
                        (snap.lmpDate != null || snap.eddDate != null)) ...[
                      GestationalAgeCard(
                        lmpDate: snap.lmpDate != null
                            ? DateTime.fromMillisecondsSinceEpoch(snap.lmpDate!)
                            : null,
                        eddDate: snap.eddDate != null
                            ? DateTime.fromMillisecondsSinceEpoch(snap.eddDate!)
                            : null,
                        ancVisitNumber: ancVisitNum,
                      ),
                      const SizedBox(height: 12),
                    ],
                    // ── Combined health history ───────────────────────────
                    _CombinedTimeline(
                      entries: _buildTimelineEntries(data),
                      isLoading: remoteLoading,
                      pregnancySnapshot: snap,
                    ),

                    // ── Teleconsult history (synced from Frappe) ──────────
                    TeleconsultHistorySection(patientId: widget.patientId),

                    // ── Action row ────────────────────────────────────────
                    PatientActionsRow(
                      patientId: widget.patientId,
                      patientName: data.name,
                      patientAge: data.age,
                      patientGender: data.gender,
                      householdId: data.householdId,
                      villageId: data.villageId,
                      memberId: data.memberId,
                      householdMemberLocalId: data.householdMemberLocalId,
                      programmes: data.programmes,
                      origin: widget.origin,
                      isDeceased: data.isDeceased,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Care Thread model ─────────────────────────────────────────────────────

/// One active clinical pathway shown as a chip + stats card on the context screen.
class _CareThread {
  _CareThread({
    required this.programme,
    required this.label,
    required this.bg,
    required this.textColor,
    this.icon = '',
    this.stats = const {},
    this.checkupDate,
  });

  final Programme programme;
  final String label;
  final Color bg;
  final Color textColor;
  final String icon;
  final Map<String, String> stats;
  /// Date of the latest assessment for this thread's programme.
  final DateTime? checkupDate;
}

// ─── Timeline Entry model ──────────────────────────────────────────────────

/// A display-ready timeline entry derived from a [MemberAssessment] or a
/// rule-based synthesis (pending action, enrollment, past illness, etc.).
class _TimelineEntry {
  const _TimelineEntry({
    required this.emoji,
    required this.title,
    required this.relativeDate,
    required this.category,
    required this.date,
    required this.dotColor,
    this.description,
    this.badge,
    this.badgeColor,
    this.badgeFgColor,
    this.isPending = false,
    this.programme,
    this.source,
    this.sources,
  });

  final String emoji;
  final String title;
  final String relativeDate;
  final String category;
  final DateTime date;
  final Color dotColor;
  final String? description;
  final String? badge;
  final Color? badgeColor;
  final Color? badgeFgColor;
  final bool isPending;
  final Programme? programme;
  /// Original assessment for tap-to-detail; null for synthetic entries.
  final MemberAssessment? source;

  /// All assessments folded into this visit-day row (same calendar day).
  /// When null/empty, [source] alone is used.
  final List<MemberAssessment>? sources;

  List<MemberAssessment> get tapSources {
    if (sources != null && sources!.isNotEmpty) return sources!;
    if (source != null) return [source!];
    return const [];
  }

  _TimelineEntry copyWith({String? title}) => _TimelineEntry(
        emoji: emoji,
        title: title ?? this.title,
        relativeDate: relativeDate,
        category: category,
        date: date,
        dotColor: dotColor,
        description: description,
        badge: badge,
        badgeColor: badgeColor,
        badgeFgColor: badgeFgColor,
        isPending: isPending,
        programme: programme,
        source: source,
        sources: sources,
      );
}

// ─── Timeline synthesis helpers ────────────────────────────────────────────

/// Human-readable relative date from [date] to now.
///
/// Uses calendar days (local midnight), not `Duration.inDays` — elapsed-hour
/// math skips "Yesterday" (e.g. yesterday 10pm → today 8am is still 0 days).
String _relativeDate(DateTime date, [DateTime? now]) {
  final days = CalendarDay.daysBetween(date, now ?? DateTime.now());
  if (days <= 0) return MissionDashboardStrings.today;
  if (days == 1) return MissionDashboardStrings.yesterday;
  if (days < 7) return MissionDashboardStrings.daysAgo(days);
  // Longer spans still use day counts so BN doesn't fall back to English.
  return MissionDashboardStrings.daysAgo(days);
}

// ── Timeline colour palette ──────────────────────────────────────────────────

const _kDotCritical = Color(0xFFEF4444); // red-500
const _kDotHigh     = Color(0xFFBE185D); // rose-700
const _kDotModerate = Color(0xFFD97706); // amber-600
const _kDotOk       = Color(0xFF059669); // emerald-600
const _kDotAnc      = Color(0xFF9D174D); // rose-800
const _kDotPnc      = Color(0xFF9D174D); // rose-800
const _kDotEpi      = Color(0xFF1D4ED8); // blue-700
const _kDotTb       = Color(0xFF059669); // emerald-600
const _kDotImci     = Color(0xFFDC2626); // red-600
const _kDotFp       = Color(0xFF7C3AED); // violet-600
const _kDotGeneral     = Color(0xFF6B7280); // gray-500
const _kDotPending     = Color(0xFFEF4444); // red-500
const _kDotEnrollment  = Color(0xFF0891B2); // cyan-600

const _kBadgeCriticalBg = Color(0xFFFEE2E2);
const _kBadgeCriticalFg = Color(0xFFDC2626);
const _kBadgeHighBg     = Color(0xFFFCE7F3);
const _kBadgeHighFg     = Color(0xFF9D174D);
const _kBadgeAmberBg    = Color(0xFFFEF3C7);
const _kBadgeAmberFg    = Color(0xFFB45309);
const _kBadgeGreenBg    = Color(0xFFECFDF5);
const _kBadgeGreenFg    = Color(0xFF065F46);
const _kBadgeGrayBg     = Color(0xFFF3F4F6);
const _kBadgeGrayFg     = Color(0xFF374151);

// ── BP parse helpers ─────────────────────────────────────────────────────────

int _sys(String bp) => int.tryParse(bp.split('/').firstOrNull ?? '') ?? 0;
int _dia(String bp) => int.tryParse(bp.split('/').lastOrNull ?? '') ?? 0;

Map<String, dynamic> _normalizeRaw(Map<String, dynamic> rawJson) =>
    normalizeAssessmentRaw(rawJson);

/// Routine ANC timeline vitals line — mirrors NCD detail when values are in range.
String _ancRoutineVitalsDescription({
  required String bp,
  required double bg,
  required String? bgType,
}) {
  final parts = <String>[];
  if (bp.isNotEmpty) {
    parts.add('${PatientDetailStrings.bp}: $bp mmHg');
  }
  if (bg > 0) {
    final type = bgType ?? 'FBS';
    parts.add('${PatientDetailStrings.bloodSugarWithType(type)}: $bg mg/dL');
  }
  return parts.isEmpty
      ? PatientContextStrings.timelineRoutineAnc
      : parts.join(' · ');
}

/// Convert a single [MemberAssessment] into a display [_TimelineEntry].
/// Builds a clinical narrative that combines referral reason tokens WITH actual
/// vitals from [raw]. Each condition is checked from two directions:
///   1. Does the reason string mention it? (backend clinical decision)
///   2. Does the raw vital value exceed a clinical threshold?
/// Actual values are injected when available and within plausible ranges.
/// Implausible test values (e.g. Hb 43 g/dL) are silently ignored.
String _buildReferralNarrative(String? reasons, Map<String, dynamic> raw) =>
    buildReferralNarrative(reasons, raw);

/// Short human-readable label for a single referral reason token.
/// Used in the detail sheet where space is tighter than the full narrative.
String _shortReasonLabel(String reason) => localizeReferralReasonPhrase(reason);

bool _isClinicalReferralStatus(String? status) {
  if (status == null || status.trim().isEmpty) return false;
  final key = status.toLowerCase().replaceAll(RegExp(r'[\s_]+'), '');
  const syncOrInternal = {
    'pending',
    'synced',
    'networkerror',
    'inprogress',
    'failed',
  };
  return !syncOrInternal.contains(key);
}

/// True when [type] is a delivery / pregnancy-outcome assessment (not a PNC visit).
bool _isPregnancyOutcomeType(String type) {
  final t = type.toUpperCase().replaceAll('_', '');
  return t.contains('PREGNANCYOUTCOME') || t == 'OUTCOME';
}

/// ANC visit number stamped on the assessment (several payload shapes).
String? _ancVisitNumberFrom(MemberAssessment a, Map<String, dynamic> raw) {
  final anc = raw['anc'];
  final medHx = raw['medicalHistoryPhysicalExamination'];
  final candidates = <dynamic>[
    raw['ancVisitNumber'],
    raw['visitNo'],
    a.visitNumber,
    if (anc is Map) anc['ancVisitNumber'],
    if (anc is Map) anc['visitNo'],
    if (medHx is Map) medHx['ancVisitNumber'],
  ];
  for (final c in candidates) {
    final s = c?.toString().trim();
    if (s != null && s.isNotEmpty) return s;
  }
  return null;
}

/// PNC mother visit number stamped on the assessment.
String? _pncVisitNumberFrom(MemberAssessment a, Map<String, dynamic> raw) {
  final pnc = raw['pncMother'] ?? raw['pnc'];
  final candidates = <dynamic>[
    raw['pncVisitNumber'],
    raw['visitNo'],
    a.visitNumber,
    if (pnc is Map) pnc['pncVisitNumber'],
    if (pnc is Map) pnc['visitNo'],
  ];
  for (final c in candidates) {
    final s = c?.toString().trim();
    if (s != null && s.isNotEmpty) return s;
  }
  return null;
}

/// RMNCH and family-planning services omit referral status from history
/// summaries — mirrors Spice `MemberAssessmentHistoryAdapterUtil.shouldShowReferralStatus`.
bool _shouldShowReferralStatus(Programme prog) =>
    prog != Programme.familyPlanning;

/// The visit/encounter id for [a], for looking up a
/// [TeleconsultPrescriptionDao] row. For a server-synced assessment,
/// `MemberAssessment.id` already *is* the encounter id (see
/// `OfflineSyncService`'s sync-time write). For a local draft it's only
/// this draft row's own UUID -- the real encounter id is stashed in
/// `rawJson['encounterId']` instead (see the local-drafts fetch above).
/// Falls back to [MemberAssessment.id] when absent, which simply won't
/// match any teleconsult record (no false positives, just a miss).
String? _visitIdForAssessment(MemberAssessment a) =>
    a.rawJson['encounterId'] as String? ?? a.id;

_TimelineEntry _assessmentToEntry(MemberAssessment a, {bool showAsReferral = true}) {
  final raw = _normalizeRaw(a.rawJson);
  final prog = Programme.fromString(a.type);
  final relDate = _relativeDate(a.date);
  final typeCompact =
      a.type.toUpperCase().replaceAll('_', '').replaceAll(' ', '');

  final dx = (raw['confirmDiagnosis'] as String? ?? '').toLowerCase();
  final notesLower = (a.notes ?? '').toLowerCase();
  final combined = '$dx $notesLower';

  // Backend referral status is the primary clinical signal — more reliable than
  // re-deriving from raw vitals, which may be missing or contain test data.
  final rawStatus = (raw['referralStatus'] as String? ?? a.status ?? '').toLowerCase().trim();
  // a.notes is null for local-DB assessments; fall back to raw['referralReason']
  // which _normalizeRaw surfaces even when the field is nested under observations.
  final referralReasons = a.notes?.isNotEmpty == true
      ? a.notes!
      : (raw['referralReason'] as String?)?.trim().isNotEmpty == true
          ? (raw['referralReason'] as String).trim()
          : null;

  String emoji;
  String title;
  String category;
  String? description;
  String? badge;
  Color? badgeColor;
  Color? badgeFgColor;
  Color dotColor;

  // UHIS serviceProvided="enrollment" is NCD programme enrollment (history,
  // lifestyle flags), not household registration in Apon Sushashthya.
  if (typeCompact == 'ENROLLMENT') {
    emoji = '❤️';
    title = PatientProfileStrings.ncdEnrollment;
    category = PatientProfileStrings.ncdEnrollmentCategory;
    dotColor = _kDotOk;
    description = PatientContextStrings.timelineNcdEnrollmentRecorded;
    return _TimelineEntry(
      emoji: emoji,
      title: title,
      relativeDate: relDate,
      category: category,
      date: a.date,
      dotColor: dotColor,
      description: description,
      badge: badge,
      badgeColor: badgeColor,
      badgeFgColor: badgeFgColor,
      programme: Programme.ncd,
      source: a,
    );
  }

  switch (prog) {
    // ─── ANC / Antenatal ──────────────────────────────────────────────────
    case Programme.anc:
    case Programme.pw:
      emoji = '🤰';
      if (prog == Programme.pw) {
        // PWPROFILE is the pregnancy registration form, not a clinical visit.
        title = PatientProfileStrings.pregnancyRegistered;
        category = PatientProfileStrings.pregnancyRegistrationCategory;
        dotColor = _kDotAnc;
        description = PatientContextStrings.timelinePwProfileCreated;
        break;
      }
      final vn = _ancVisitNumberFrom(a, raw);
      title = vn != null
          ? PatientContextStrings.timelineAncVisitN(vn)
          : PatientContextStrings.ancCheckupTitle;
      category = PatientContextStrings.antenatalCareCategory;

      final bpANC = raw['bp']?.toString() ?? '';
      final sysANC = _sys(bpANC);
      final diaANC = _dia(bpANC);
      final hbRaw = raw['hemoglobin']?.toString() ?? '';
      final hbANC = double.tryParse(hbRaw) ?? 0;
      final bgANC = double.tryParse(raw['bg']?.toString() ?? '') ?? 0;
      final bgTypeANC = normalizeGlucoseTypeLabel(raw['bgType']?.toString());
      final bpHighANC = sysANC >= 140 || diaANC >= 90;
      final bpCriticalANC = sysANC >= 160 || diaANC >= 110;
      final bgHighANC = isGlucoseElevated(bgANC, bgTypeANC, anc: true);

      if (bpCriticalANC) {
        dotColor = _kDotCritical;
        badge = PatientContextStrings.dangerHighBpBadge;
        badgeColor = _kBadgeCriticalBg;
        badgeFgColor = _kBadgeCriticalFg;
        description = ReferralStrings.bpDangerouslyElevated(bpANC);
      } else if (hbANC > 0 && hbANC < 7) {
        dotColor = _kDotCritical;
        badge = PatientContextStrings.severeAnemiaBadge;
        badgeColor = _kBadgeCriticalBg;
        badgeFgColor = _kBadgeCriticalFg;
        description = PatientContextStrings.timelineHbSevereAnemia(hbANC);
      } else if (bpHighANC && bgHighANC) {
        dotColor = _kDotCritical;
        badge = PatientContextStrings.ncdHighRiskBadge;
        badgeColor = _kBadgeCriticalBg;
        badgeFgColor = _kBadgeCriticalFg;
        description = ClinicalFindingStrings.ncdBpAndGlucoseCombined;
      } else if (bpHighANC) {
        dotColor = _kDotHigh;
        badge = CareThreadStrings.highrisk;
        badgeColor = _kBadgeHighBg;
        badgeFgColor = _kBadgeHighFg;
        final dp = <String>[];
        if (bpANC.isNotEmpty) {
          dp.add(PatientContextStrings.timelineBpAboveTarget(bpANC));
        }
        if (hbANC > 0 && hbANC < 10) {
          dp.add(PatientContextStrings.timelineAnemiaHb(hbANC));
        }
        description = dp.isEmpty
            ? PatientContextStrings.timelineHighBpDetected
            : dp.join(' · ');
      } else if (bgHighANC) {
        dotColor = _kDotModerate;
        badge = PatientContextStrings.highBloodSugarBadge;
        badgeColor = _kBadgeAmberBg;
        badgeFgColor = _kBadgeAmberFg;
        description = bgTypeANC != null
            ? ReferralStrings.bloodSugarElevated(
                bgANC.toStringAsFixed(1),
                bgTypeANC,
              )
            : ClinicalFindingStrings.ncdBloodSugarElevated;
      } else if (hbANC > 0 && hbANC < 10) {
        dotColor = _kDotModerate;
        badge = PatientContextStrings.anemiaBadge;
        badgeColor = _kBadgeAmberBg;
        badgeFgColor = _kBadgeAmberFg;
        description = PatientContextStrings.timelineHbAnemiaReviewIron(hbANC);
      } else if (hbANC >= 10 && hbANC < 11) {
        dotColor = _kDotModerate;
        badge = PatientContextStrings.mildAnemiaBadge;
        badgeColor = _kBadgeAmberBg;
        badgeFgColor = _kBadgeAmberFg;
        description = PatientContextStrings.timelineHbMildAnemia(hbANC);
      } else {
        dotColor = _kDotAnc;
        description = _ancRoutineVitalsDescription(
          bp: bpANC,
          bg: bgANC,
          bgType: bgTypeANC,
        );
      }

    // ─── PNC / Delivery ───────────────────────────────────────────────────
    case Programme.pnc:
      final delivery = raw['modeOfDelivery']?.toString() ?? '';
      final pncVN = _pncVisitNumberFrom(a, raw) ?? '';
      // Prefer assessment type; fall back to delivery-only rows that are not
      // PNC_MOTHER / plain PNC (legacy payloads).
      final typeUpper = a.type.toUpperCase();
      final isPncMotherLike = typeUpper.contains('PNC_MOTHER') ||
          typeUpper == 'PNC' ||
          typeUpper == 'POSTNATAL';
      final isOutcome = _isPregnancyOutcomeType(a.type) ||
          (delivery.isNotEmpty && pncVN.isEmpty && !isPncMotherLike);

      if (isOutcome) {
        // Delivery / pregnancy outcome — never label as a PNC visit.
        emoji = '🏥';
        title = PatientContextStrings.pregnancyOutcomeTitle;
        category = PatientContextStrings.deliveryCategory;

        final allVals = raw.values.map((v) => v.toString().toLowerCase()).join(' ');
        if (allVals.contains('stillbirth') || allVals.contains('neonatal death')) {
          dotColor = _kDotCritical;
          badge = PatientContextStrings.stillbirthNeonatalDeathBadge;
          badgeColor = _kBadgeCriticalBg;
          badgeFgColor = _kBadgeCriticalFg;
          description = PatientContextStrings.timelineStillbirthNeonatalDeath;
        } else if (allVals.contains('abortion') || allVals.contains('miscarriage')) {
          dotColor = _kDotHigh;
          badge = PatientContextStrings.pregnancyLossBadge;
          badgeColor = _kBadgeCriticalBg;
          badgeFgColor = _kBadgeCriticalFg;
          description = PatientContextStrings.timelinePregnancyLoss;
        } else {
          final isCs = delivery.toLowerCase().contains('caesar') ||
              delivery.toLowerCase().contains('c-section') ||
              delivery.toLowerCase().contains('section');
          dotColor = isCs ? _kDotHigh : _kDotOk;
          badge = delivery.isEmpty
              ? PatientContextStrings.deliveryCategory
              : (isCs ? CareThreadStrings.csection : PatientContextStrings.normalDeliveryBadge);
          badgeColor = isCs ? _kBadgeHighBg : _kBadgeGreenBg;
          badgeFgColor = isCs ? _kBadgeHighFg : _kBadgeGreenFg;
          final babyWt = raw['babyBirthWeight']?.toString() ?? raw['birthWeight']?.toString();
          if (delivery.isEmpty) {
            description = PatientContextStrings.timelinePregnancyOutcomeRecorded;
          } else {
            final baby = (babyWt != null && babyWt.isNotEmpty)
                ? ' ${PatientContextStrings.timelineBabyWeight(babyWt)}'
                : '';
            description =
                '${PatientContextStrings.timelineHealthyDelivery}$baby';
          }
        }
      } else {
        // PNC follow-up
        emoji = '🤱';
        title = pncVN.isNotEmpty
            ? PatientContextStrings.timelinePncVisitN(pncVN)
            : PatientContextStrings.pncVisitLabel;
        category = PatientContextStrings.postnatalCareCategory;

        final dSign = raw['dangerSigns']?.toString() ?? raw['dangerSign']?.toString() ?? '';
        final bpPNC = raw['bp']?.toString() ?? '';
        final sysPNC = _sys(bpPNC);
        final diaPNC = _dia(bpPNC);
        final hbPNC = double.tryParse(raw['hemoglobin']?.toString() ?? '') ?? 0;
        final fpMethod = raw['familyPlanningMethods']?.toString() ?? raw['currentFpMethod']?.toString() ?? '';
        final rawTemp = double.tryParse(raw['temperature']?.toString() ?? '') ?? 0;
        // temperature stored as °C (≥38.9) or °F (≥102); detect by magnitude
        final tempHighC = rawTemp >= 50 ? rawTemp >= 102 : rawTemp >= 38.9;
        final pulse = int.tryParse(raw['pulse']?.toString() ?? raw['heartRate']?.toString() ?? '') ?? 0;
        final pulseHigh = pulse > 90;
        final pulseLow = pulse > 0 && pulse < 60;
        final bpHighPNC = sysPNC >= 140 || diaPNC >= 90;

        if (dSign.isNotEmpty && !['none', 'no', 'false', ''].contains(dSign.trim().toLowerCase())) {
          dotColor = _kDotCritical;
          badge = PatientContextStrings.dangerSignBadge;
          badgeColor = _kBadgeCriticalBg;
          badgeFgColor = _kBadgeCriticalFg;
          description = PatientContextStrings.timelineDangerSignReported(dSign);
        } else if (bpHighPNC || tempHighC || pulseHigh || pulseLow) {
          dotColor = _kDotCritical;
          badge = PatientContextStrings.urgentPncBadge;
          badgeColor = _kBadgeCriticalBg;
          badgeFgColor = _kBadgeCriticalFg;
          final urgentParts = <String>[];
          if (bpHighPNC) {
            urgentParts.add(PatientContextStrings.timelineBpIsAboveTarget(bpPNC));
          }
          if (tempHighC) {
            urgentParts.add(PatientContextStrings.timelineTemperatureElevated);
          }
          if (pulseHigh) {
            urgentParts.add(PatientContextStrings.timelinePulseAboveNormal(pulse));
          }
          if (pulseLow) {
            urgentParts.add(PatientContextStrings.timelinePulseBelowNormal(pulse));
          }
          description = PatientContextStrings.timelinePartsUrgentAttention(
            urgentParts.join(', '),
          );
        } else if (hbPNC > 0 && hbPNC < 8) {
          dotColor = _kDotHigh;
          badge = PatientContextStrings.severeAnemiaBadge;
          badgeColor = _kBadgeAmberBg;
          badgeFgColor = _kBadgeAmberFg;
          description = PatientContextStrings.timelineSevereAnemiaHb(hbPNC);
        } else if (fpMethod.isEmpty || ['none', 'no method', 'not using'].contains(fpMethod.trim().toLowerCase())) {
          dotColor = _kDotPnc;
          description = PatientContextStrings.timelineNoContraception;
        } else {
          dotColor = _kDotOk;
          description = PatientContextStrings.timelineRecoveringWellPnc;
        }
      }

    // ─── NCD ──────────────────────────────────────────────────────────────
    case Programme.ncd:
      emoji = '❤️';
      // ncdmedicalreview / medicalReview → "NCD Follow Up"; plain NCD stays visit.
      final isNcdMedicalReview = typeCompact.contains('NCDMEDICALREVIEW') ||
          typeCompact == 'MEDICALREVIEW';
      title = isNcdMedicalReview
          ? PatientProfileStrings.ncdFollowUp
          : PatientContextStrings.ncdVisitTitle;
      category = PatientProfileStrings.ncdFollowUpCategory;

      final bpNCD = raw['bp']?.toString() ?? '';
      final sysNCD = _sys(bpNCD);
      final diaNCD = _dia(bpNCD);
      final bgNCD = double.tryParse(raw['bg']?.toString() ?? '') ?? 0;
      final bgTypeNCD = normalizeGlucoseTypeLabel(raw['bgType']?.toString()) ?? 'RBS';
      final bpHighNCD = sysNCD >= 140 || diaNCD >= 90;
      final bgHighNCD = isGlucoseElevated(bgNCD, bgTypeNCD, anc: false);

      if (bpHighNCD && bgHighNCD) {
        dotColor = _kDotCritical;
        badge = PatientContextStrings.ncdHighRiskBadge;
        badgeColor = _kBadgeCriticalBg;
        badgeFgColor = _kBadgeCriticalFg;
        description = ClinicalFindingStrings.ncdBpAndGlucoseCombined;
      } else if (bpHighNCD) {
        dotColor = _kDotHigh;
        badge = PatientContextStrings.highBpBadge;
        badgeColor = _kBadgeHighBg;
        badgeFgColor = _kBadgeHighFg;
        description = ClinicalFindingStrings.ncdBpAboveNormal;
      } else if (bgHighNCD) {
        dotColor = _kDotModerate;
        badge = PatientContextStrings.highBloodSugarBadge;
        badgeColor = _kBadgeAmberBg;
        badgeFgColor = _kBadgeAmberFg;
        description = ClinicalFindingStrings.ncdBloodSugarElevated;
      } else {
        dotColor = _kDotOk;
        description = ClinicalFindingStrings.ncdWithinTarget;
      }

    // ─── EPI / Vaccination ────────────────────────────────────────────────
    case Programme.epi:
      emoji = '💉';
      title = EpiStrings.screenTitle;
      category = CareThreadStrings.imm;
      dotColor = _kDotEpi;
      final vacName = raw['vaccineName']?.toString() ?? raw['vaccine']?.toString() ?? '';
      final dose = raw['dose']?.toString() ?? '';
      description = vacName.isNotEmpty
          ? (dose.isNotEmpty
              ? PatientContextStrings.timelineVaccineDoseAdministered(
                  vacName,
                  dose,
                )
              : PatientContextStrings.timelineVaccineAdministered(vacName))
          : ClinicalFindingStrings.childImmunizationOnSchedule;

    // ─── IMCI ─────────────────────────────────────────────────────────────
    case Programme.imci:
      emoji = '👶';
      title = PatientContextStrings.childHealthVisitTitle;
      category = PatientContextStrings.imciChildCareCategory;
      dotColor = _kDotImci;
      final dSignImci = raw['dangerSigns']?.toString() ?? '';
      if (dSignImci.isNotEmpty && dSignImci.toLowerCase() != 'none') {
        badge = PatientContextStrings.dangerSignBadge;
        badgeColor = _kBadgeCriticalBg;
        badgeFgColor = _kBadgeCriticalFg;
        dotColor = _kDotCritical;
        description =
            PatientContextStrings.timelineDangerSignUrgentReferral(dSignImci);
      } else {
        final wtImci = raw['weight']?.toString();
        final vaccines = raw['receivedVaccine']?.toString() ?? '';
        final imciParts = <String>[
          if (wtImci != null) PatientContextStrings.timelineWeightKg(wtImci),
          if (vaccines.isNotEmpty)
            PatientContextStrings.timelineVaccinesList(vaccines),
        ];
        description = imciParts.isEmpty ? null : imciParts.join(' · ');
      }

    // ─── TB ───────────────────────────────────────────────────────────────
    case Programme.tb:
      emoji = '🫁';
      title = PatientContextStrings.tbFollowUpTitle;
      category = PatientContextStrings.tbProgrammeCategory;
      dotColor = _kDotTb;
      description = dx.isNotEmpty
          ? PatientContextStrings.timelineStatusDx(dx)
          : null;

    // ─── Family Planning ──────────────────────────────────────────────────
    case Programme.familyPlanning:
      emoji = '🌸';
      title = PatientContextStrings.familyPlanningLabel;
      category = PatientContextStrings.familyPlanningLabel;
      dotColor = _kDotFp;
      final fpM = _rawStr(raw['familyPlanningMethods']) ?? '';
      description = fpM.isNotEmpty
          ? PatientContextStrings.timelineMethodFp(fpM)
          : null;

    // ─── General / Unknown ────────────────────────────────────────────────
    default:
      dotColor = _kDotGeneral;
      if (combined.contains('malaria')) {
        emoji = '🦟';
        title = PatientContextStrings.malariaTreatedTitle;
        category = CareThreadStrings.illness;
        badge = CareThreadStrings.illness;
        badgeColor = _kBadgeGrayBg;
        badgeFgColor = _kBadgeGrayFg;
        description = PatientContextStrings.timelineMalariaTreated;
      } else if (combined.contains('diarrhea') || combined.contains('diarrhoea') || combined.contains('vomit')) {
        emoji = '🤢';
        title = PatientContextStrings.severeDiarrheaVomitingTreatedTitle;
        category = CareThreadStrings.illness;
        badge = CareThreadStrings.illness;
        badgeColor = _kBadgeGrayBg;
        badgeFgColor = _kBadgeGrayFg;
        description = PatientContextStrings.timelineOrsAntibioticsRecovered;
      } else if (combined.contains('fever')) {
        emoji = '🌡️';
        title = PatientContextStrings.feverTreatedTitle;
        category = CareThreadStrings.illness;
        badge = CareThreadStrings.illness;
        badgeColor = _kBadgeGrayBg;
        badgeFgColor = _kBadgeGrayFg;
        description = dx.isNotEmpty ? dx : null;
      } else {
        emoji = '📝';
        title = prog == Programme.unknown
            ? PatientContextStrings.generalVisitTitle
            : ProgrammeLabels.of(prog);
        category = PatientContextStrings.generalCategory;
        description = a.notes?.isNotEmpty == true ? a.notes : null;
      }
  }

  // Post-switch: referral status overrides vitals-derived severity.
  // Vitals may be absent or junk in test data; the backend already encoded
  // the clinical decision in referralStatus + referralReason.
  // showAsReferral is false for older referred assessments — only the most
  // recent referral entry gets the badge and narrative (see _buildTimelineEntries).
  if (showAsReferral &&
      _shouldShowReferralStatus(prog) &&
      rawStatus == 'referred') {
    dotColor = _kDotCritical;
    badge = PatientContextStrings.referredBadge;
    badgeColor = _kBadgeCriticalBg;
    badgeFgColor = _kBadgeCriticalFg;
    description = _buildReferralNarrative(referralReasons, raw);
  } else if (showAsReferral &&
      _shouldShowReferralStatus(prog) &&
      rawStatus == 'ontreatment') {
    dotColor = _kDotHigh;
    badge = PatientContextStrings.onTreatmentBadge;
    badgeColor = _kBadgeHighBg;
    badgeFgColor = _kBadgeHighFg;
    description = _buildReferralNarrative(referralReasons, raw);
  }

  return _TimelineEntry(
    emoji: emoji,
    title: title,
    relativeDate: relDate,
    category: category,
    date: a.date,
    dotColor: dotColor,
    description: description,
    badge: badge,
    badgeColor: badgeColor,
    badgeFgColor: badgeFgColor,
    programme: prog,
    source: a,
  );
}

/// Derives an optional rule-based "today" pending entry to pin at top of timeline.
/// Rules evaluated (in priority order):
///   1. ANC: rising systolic (>5 mmHg from prior visit) or systolic ≥ 130 → BP recheck
///   2. IMCI: no assessment in last 60 days → "Child visit overdue"
///   3. NCD: no assessment in last 30 days → "Follow-up overdue"
_TimelineEntry? _derivePendingEntry(PatientOrMemberData data) {
  final ancVisits = data.assessments
      .where((a) => Programme.fromString(a.type) == Programme.anc)
      .toList();

  if (ancVisits.isNotEmpty) {
    final latestRaw = _normalizeRaw(ancVisits.first.rawJson);
    final bpStr = latestRaw['bp']?.toString() ?? '';
    final sysStr = bpStr.split('/').firstOrNull ?? '';
    final sys = int.tryParse(sysStr);

    bool rising = false;
    if (ancVisits.length >= 2) {
      final prevRaw = _normalizeRaw(ancVisits[1].rawJson);
      final prevBp = prevRaw['bp']?.toString() ?? '';
      final prevSys = int.tryParse(prevBp.split('/').firstOrNull ?? '');
      if (sys != null && prevSys != null) rising = sys - prevSys > 5;
    }

    if (sys != null && (sys >= 130 || rising)) {
      return _TimelineEntry(
        emoji: '🔔',
        title: PatientContextStrings.timelineBpRecheckDue,
        relativeDate: MissionDashboardStrings.today,
        category: PatientContextStrings.timelinePreEclampsiaWatch,
        date: DateTime.now(),
        dotColor: _kDotPending,
        description: PatientContextStrings.timelineRisingTrendFlagged,
        isPending: true,
        programme: Programme.anc,
      );
    }
  }

  final imciVisits = data.assessments
      .where((a) => Programme.fromString(a.type) == Programme.imci)
      .toList();
  if (imciVisits.isNotEmpty) {
    final daysSince = DateTime.now().difference(imciVisits.first.date).inDays;
    if (daysSince >= 60) {
      return _TimelineEntry(
        emoji: '🔔',
        title: PatientContextStrings.timelineChildVisitOverdue,
        relativeDate: MissionDashboardStrings.today,
        category: PatientContextStrings.timelineImciChildCare,
        date: DateTime.now(),
        dotColor: _kDotPending,
        description:
            PatientContextStrings.timelineLastChildVisitDaysAgo(daysSince),
        isPending: true,
        programme: Programme.imci,
      );
    }
  }

  final ncdVisits = data.assessments
      .where((a) => Programme.fromString(a.type) == Programme.ncd)
      .toList();
  if (ncdVisits.isNotEmpty) {
    final daysSince = DateTime.now().difference(ncdVisits.first.date).inDays;
    if (daysSince >= 30) {
      return _TimelineEntry(
        emoji: '🔔',
        title: PatientContextStrings.timelineFollowUpOverdue,
        relativeDate: MissionDashboardStrings.today,
        category: PatientProfileStrings.ncdFollowUpCategory,
        date: DateTime.now(),
        dotColor: _kDotPending,
        description: PatientContextStrings.timelineNcdFollowUpDue(daysSince),
        isPending: true,
        programme: Programme.ncd,
      );
    }
  }

  return null;
}

/// One-shot Care History vs snapshot diagnostics (avoids rebuild spam).
final Set<String> _visitCounterDiagLogged = <String>{};

/// Logs snapshot counters vs each assessment's stamped visit number / timeline
/// title so we can see why Care History diverges (e.g. patient "roja").
void _logVisitCounterDiagnostics(
  PatientOrMemberData data,
  List<_TimelineEntry> entries,
) {
  final key = '${data.name ?? ''}|${data.patientId ?? data.memberId ?? ''}';
  // Always re-log after hot restart; skip only identical rebuild spam.
  if (key.trim().isEmpty) return;
  if (_visitCounterDiagLogged.contains(key)) return;
  _visitCounterDiagLogged.add(key);

  final snap = data.pregnancySnapshot;
  final buf = StringBuffer()
    ..writeln('[VisitCounterDiag] patient="${data.name}" '
        'patientId=${data.patientId} memberId=${data.memberId} '
        'localPk=${data.localPatient?.patient.id}')
    ..writeln('[VisitCounterDiag] snapshot ancVisitNo=${snap?.ancVisitNo} '
        'pncVisitNo=${snap?.pncVisitNo} snapPatientId=${snap?.patientId}')
    ..writeln('[VisitCounterDiag] assessment sources: '
        'local=${data.localAssessments.length} '
        'remote=${data.remoteAssessments.length} '
        'merged=${data.assessments.length}');

  for (final a in data.assessments) {
    final prog = Programme.fromString(a.type);
    if (prog != Programme.anc &&
        prog != Programme.pnc &&
        prog != Programme.pw) {
      continue;
    }
    final raw = _normalizeRaw(a.rawJson);
    final ancVn = raw['ancVisitNumber']?.toString() ??
        raw['visitNo']?.toString() ??
        (raw['anc'] is Map
            ? (raw['anc'] as Map)['visitNo']?.toString() ??
                (raw['anc'] as Map)['ancVisitNumber']?.toString()
            : null);
    final pncVn = raw['pncVisitNumber']?.toString() ??
        (raw['pncMother'] is Map
            ? (raw['pncMother'] as Map)['visitNo']?.toString() ??
                (raw['pncMother'] as Map)['pncVisitNumber']?.toString()
            : null);
    buf.writeln(
      '[VisitCounterDiag] assess id=${a.id} type=${a.type} '
      'date=${a.date.toIso8601String()} colVisitNo=${a.visitNumber} '
      'raw.ancVisitNumber=${raw['ancVisitNumber']} raw.visitNo=${raw['visitNo']} '
      'raw.pncVisitNumber=${raw['pncVisitNumber']} '
      'resolvedAnc=$ancVn resolvedPnc=$pncVn '
      'syncStatus=${raw['syncStatus']} draft=${a.rawJson.containsKey('syncStatus')}',
    );
  }

  for (final e in entries) {
    if (e.title.contains('ANC') ||
        e.title.contains('PNC') ||
        e.title.contains('Pregnancy')) {
      buf.writeln(
        '[VisitCounterDiag] timeline "${e.title}" '
        'date=${e.date.toIso8601String()} cat=${e.category}',
      );
    }
  }

  final text = buf.toString();
  debugPrint(text);
  ConsoleLog.banner(text);
}

/// Builds the full display timeline from [data.assessments] + rule-based entries.
/// Returns newest-first (pending entry at index 0, oldest at end).
List<_TimelineEntry> _buildTimelineEntries(PatientOrMemberData data) {
  final entries = <_TimelineEntry>[];

  // Chronological ordinals for unnumbered rows only. PW registration must NOT
  // count toward ANC (it inflated "ANC Visit 4" for roja). Outcome is not PNC.
  Map<String, int> ordinalsFor(
    bool Function(MemberAssessment a) keep,
  ) {
    final rows = data.assessments.where(keep).toList()
      ..sort((a, b) => a.date.compareTo(b.date));
    return {
      for (var i = 0; i < rows.length; i++) rows[i].id: i + 1,
    };
  }

  final ancOrdinal = ordinalsFor(
    (a) => Programme.fromString(a.type) == Programme.anc,
  );
  final pncOrdinal = ordinalsFor(
    (a) =>
        Programme.fromString(a.type) == Programme.pnc &&
        !_isPregnancyOutcomeType(a.type),
  );
  // CHILD_IMMUNIZATION / EPI rows — visit N by visitDate (oldest = 1).
  final epiOrdinal = ordinalsFor(
    (a) => Programme.fromString(a.type) == Programme.epi,
  );

  // data.assessments is newest-first. Find the most recent assessment with
  // a referral status so only that entry shows the referral badge + narrative.
  final latestReferredId = data.assessments
      .where((a) {
        final tc =
            a.type.toUpperCase().replaceAll('_', '').replaceAll(' ', '');
        if (tc == 'MEDICALREVIEWVISIT') return false;
        final s = (_normalizeRaw(a.rawJson)['referralStatus'] as String? ?? a.status ?? '')
            .toLowerCase()
            .trim();
        return s == 'referred' || s == 'ontreatment';
      })
      .firstOrNull
      ?.id;

  for (final a in data.assessments) {
    // Android MEDICAL_REVIEW_VISIT_SERVICE — not a care-history visit.
    final typeCompact =
        a.type.toUpperCase().replaceAll('_', '').replaceAll(' ', '');
    if (typeCompact == 'MEDICALREVIEWVISIT') continue;

    final showAsReferral = latestReferredId == null || a.id == latestReferredId;
    final entry = _assessmentToEntry(a, showAsReferral: showAsReferral);
    if (entry.title == PatientContextStrings.ancCheckupTitle &&
        ancOrdinal[a.id] != null) {
      entries.add(
        entry.copyWith(
          title: PatientContextStrings.timelineAncVisitN(ancOrdinal[a.id]!),
        ),
      );
    } else if (entry.title == PatientContextStrings.pncVisitLabel &&
        pncOrdinal[a.id] != null) {
      entries.add(
        entry.copyWith(
          title: PatientContextStrings.timelinePncVisitN(pncOrdinal[a.id]!),
        ),
      );
    } else if (entry.title == EpiStrings.screenTitle &&
        epiOrdinal[a.id] != null) {
      entries.add(
        entry.copyWith(
          title: PatientContextStrings.timelineVaccinationVisitN(
            epiOrdinal[a.id]!,
          ),
        ),
      );
    } else {
      entries.add(entry);
    }
  }

  // One Care History row per calendar visit day — ANC+NCD(+…) same day
  // collapse into a single visit card (titles joined).
  final grouped = _groupTimelineEntriesByVisitDay(entries);
  entries
    ..clear()
    ..addAll(grouped);

  // Registration milestone — pinned at bottom (oldest event in the patient's history).
  if (data.enrolledAt != null) {
    entries.add(_TimelineEntry(
      emoji: '📋',
      title: PatientProfileStrings.enrolledInApp,
      relativeDate: _relativeDate(data.enrolledAt!),
      category: PatientProfileStrings.enrollmentMilestone,
      date: data.enrolledAt!,
      dotColor: _kDotEnrollment,
      description: PatientProfileStrings.enrolledInAppDescription,
    ));
  }

  // Two care flows stay separate: PW+ANC, and pregnancy-outcome+PNC.
  // Do not globally stack ANC above PNC above PW above outcome.
  _sortTimelineEntries(entries);

  _logVisitCounterDiagnostics(data, entries);
  return entries;
}

/// Local YYYYmmdd so UTC vs local stamps on the same care day still tie.
int _timelineDayKey(DateTime d) {
  final l = d.toLocal();
  return l.year * 10000 + l.month * 100 + l.day;
}

/// Collapse assessment rows that share a calendar day into one visit card.
/// Synthetic rows (pending / no [source]) are left untouched.
List<_TimelineEntry> _groupTimelineEntriesByVisitDay(
  List<_TimelineEntry> entries,
) {
  final passthrough = <_TimelineEntry>[];
  final byDay = <int, List<_TimelineEntry>>{};
  for (final e in entries) {
    if (e.source == null || e.isPending) {
      passthrough.add(e);
      continue;
    }
    byDay.putIfAbsent(_timelineDayKey(e.date), () => []).add(e);
  }

  final grouped = <_TimelineEntry>[
    for (final dayEntries in byDay.values)
      if (dayEntries.length == 1)
        dayEntries.first
      else
        _mergeVisitDayEntries(dayEntries),
  ];
  return [...passthrough, ...grouped];
}

/// Merge same-day assessment cards into one row (title = "A · B · C").
_TimelineEntry _mergeVisitDayEntries(List<_TimelineEntry> dayEntries) {
  final ordered = _sortTimelineDay(List<_TimelineEntry>.from(dayEntries));
  // Prefer a referred / on-treatment row as the tap primary when present.
  final primary = ordered.firstWhere(
    (e) =>
        (e.badge ?? '') == PatientContextStrings.referredBadge ||
        (e.badge ?? '') == PatientContextStrings.onTreatmentBadge ||
        (e.badge ?? '').toLowerCase() == 'referred' ||
        (e.badge ?? '').toLowerCase() == 'on treatment',
    orElse: () => ordered.first,
  );
  final titles = <String>[];
  for (final e in ordered) {
    if (e.title.isNotEmpty && !titles.contains(e.title)) titles.add(e.title);
  }
  final descriptions = ordered
      .map((e) => e.description?.trim())
      .whereType<String>()
      .where((d) => d.isNotEmpty)
      .toList();
  final sources = ordered
      .map((e) => e.source)
      .whereType<MemberAssessment>()
      .toList();
  final newest = ordered
      .map((e) => e.date)
      .reduce((a, b) => a.isAfter(b) ? a : b);

  return _TimelineEntry(
    emoji: primary.emoji,
    title: titles.join(' · '),
    relativeDate: _relativeDate(newest),
    category: titles.length > 1 ? PatientDetailStrings.visits : primary.category,
    date: newest,
    dotColor: primary.dotColor,
    description: descriptions.isEmpty ? null : descriptions.join(' · '),
    badge: primary.badge,
    badgeColor: primary.badgeColor,
    badgeFgColor: primary.badgeFgColor,
    programme: primary.programme,
    source: primary.source,
    sources: sources,
  );
}

/// Care-flow buckets for same-day ordering (not a global programme ranking).
enum _TimelineFlow { antenatal, postnatal, other }

_TimelineFlow _timelineFlow(_TimelineEntry e) {
  final type = e.source?.type.toUpperCase() ?? '';
  final title = e.title;
  final category = e.category;

  if (_isPregnancyOutcomeType(type) ||
      title == PatientContextStrings.pregnancyOutcomeTitle ||
      category == PatientContextStrings.deliveryCategory) {
    return _TimelineFlow.postnatal;
  }
  if (e.programme == Programme.pw ||
      type.contains('PWPROFILE') ||
      title == PatientProfileStrings.pregnancyRegistered ||
      category == PatientProfileStrings.pregnancyRegistrationCategory ||
      e.programme == Programme.anc ||
      Programme.fromString(type) == Programme.anc ||
      title.startsWith('ANC') ||
      category == PatientContextStrings.antenatalCareCategory) {
    return _TimelineFlow.antenatal;
  }
  if (e.programme == Programme.pnc ||
      Programme.fromString(type) == Programme.pnc ||
      title.startsWith('PNC') ||
      category == PatientContextStrings.postnatalCareCategory) {
    return _TimelineFlow.postnatal;
  }
  return _TimelineFlow.other;
}

/// Within antenatal: ANC above PW. Within postnatal: PNC above outcome.
/// Lower value sorts higher in the newest-first list.
int _timelineFlowRank(_TimelineEntry e) {
  final type = e.source?.type.toUpperCase() ?? '';
  final title = e.title;
  final category = e.category;

  if (_isPregnancyOutcomeType(type) ||
      title == PatientContextStrings.pregnancyOutcomeTitle ||
      category == PatientContextStrings.deliveryCategory) {
    return 1; // below PNC
  }
  if (e.programme == Programme.pw ||
      type.contains('PWPROFILE') ||
      title == PatientProfileStrings.pregnancyRegistered ||
      category == PatientProfileStrings.pregnancyRegistrationCategory) {
    return 1; // below ANC
  }
  return 0; // ANC / PNC / other
}

/// Newest day first. Same day: each flow is ordered on its own (PW+ANC, PO+PNC),
/// then flows are ordered by that flow's newest timestamp — never a mixed
/// ANC→PNC→PW→outcome stack.
void _sortTimelineEntries(List<_TimelineEntry> entries) {
  final byDay = <int, List<_TimelineEntry>>{};
  for (final e in entries) {
    byDay.putIfAbsent(_timelineDayKey(e.date), () => []).add(e);
  }
  final dayKeys = byDay.keys.toList()..sort((a, b) => b.compareTo(a));
  entries
    ..clear()
    ..addAll([
      for (final day in dayKeys) ..._sortTimelineDay(byDay[day]!),
    ]);
}

List<_TimelineEntry> _sortTimelineDay(List<_TimelineEntry> dayEntries) {
  final byFlow = <_TimelineFlow, List<_TimelineEntry>>{};
  for (final e in dayEntries) {
    byFlow.putIfAbsent(_timelineFlow(e), () => []).add(e);
  }

  for (final list in byFlow.values) {
    list.sort((a, b) {
      final byRank = _timelineFlowRank(a).compareTo(_timelineFlowRank(b));
      if (byRank != 0) return byRank;
      return b.date.compareTo(a.date);
    });
  }

  final flows = byFlow.entries.toList()
    ..sort((a, b) {
      DateTime newestOf(List<_TimelineEntry> list) =>
          list.map((e) => e.date).reduce((x, y) => x.isAfter(y) ? x : y);
      final byNewest = newestOf(b.value).compareTo(newestOf(a.value));
      if (byNewest != 0) return byNewest;
      // Stable tie-break: antenatal before postnatal before other when tied.
      return a.key.index.compareTo(b.key.index);
    });

  return [for (final f in flows) ...f.value];
}

/// Safely coerce a dynamic map value to String?.
/// JSON-parsed numbers (int/double) are converted via toString(); null stays null.
String? _rawStr(dynamic v) {
  if (v == null) return null;
  if (v is String) return v;
  // Multi-select answers arrive as lists (familyPlanningMethods, ncdSymptoms,
  // complicationsDuringDelivery); join them rather than showing "[a, b]".
  if (v is List) {
    return v
        .map((e) => e?.toString().trim() ?? '')
        .where((e) => e.isNotEmpty)
        .join(', ');
  }
  return v.toString();
}

/// Parse LMP/EDD from ISO strings, epoch millis, or DateTime.
DateTime? _parseFlexibleDate(dynamic v) {
  if (v == null) return null;
  if (v is DateTime) return v;
  if (v is int) {
    // Distinguishes epoch-ms from tiny ints (e.g. gravida).
    if (v < 1e11) return null;
    return DateTime.fromMillisecondsSinceEpoch(v);
  }
  if (v is num) {
    final n = v.toInt();
    if (n < 1e11) return null;
    return DateTime.fromMillisecondsSinceEpoch(n);
  }
  final s = v.toString().trim();
  if (s.isEmpty) return null;
  final asInt = int.tryParse(s);
  if (asInt != null && asInt >= 1e11) {
    return DateTime.fromMillisecondsSinceEpoch(asInt);
  }
  return DateTime.tryParse(s);
}

/// Derives the ordered list of active care threads from local data.
/// Reads only what is already in [data] — no async calls, no new endpoints.
/// Debug timing is emitted to console so per-thread cost is visible in logs.
List<_CareThread> _deriveThreads(PatientOrMemberData data) {
  final sw = Stopwatch()..start();
  final threads = <_CareThread>[];

  MemberAssessment? latestOf(Programme prog) => data.assessments
      .where((a) => Programme.fromString(a.type) == prog)
      .firstOrNull;

  // ANC / Pregnancy
  if (data.programmes.contains(Programme.anc)) {
    final latest = latestOf(Programme.anc);
    final raw = latest != null ? _normalizeRaw(latest.rawJson) : const <String, dynamic>{};
    final stats = <String, String>{};
    final snap = data.pregnancySnapshot;

    // EDD/weeks-to-go shown in GestationalAgeCard above — omit here to avoid duplication.
    final visitNum = _rawStr(raw['ancVisitNumber']);
    if (visitNum != null && visitNum.isNotEmpty) stats[PatientProfileStrings.visitsCompleted] = visitNum;
    final ancBp = _rawStr(raw['bp']);
    if (ancBp != null && ancBp.isNotEmpty) {
      stats[PatientDetailStrings.lastBp] = '$ancBp mmHg';
    }
    final hb = _rawStr(raw['hemoglobin']);
    if (hb != null && hb.isNotEmpty) {
      stats[PatientDetailStrings.haemoglobin] = '$hb g/dL';
    }
    final ancWeight = _rawStr(raw['weight']);
    if (ancWeight != null && ancWeight.isNotEmpty) {
      stats[PatientDetailStrings.weight] = '$ancWeight kg';
    }
    final g = _rawStr(raw['gravida']);
    final p = _rawStr(raw['parity']);
    if (g != null && g.isNotEmpty && p != null && p.isNotEmpty) {
      stats[PatientDetailStrings.gravidaParity] = 'G$g P$p';
    }
    final ancTotal =
        data.assessments.where((a) => Programme.fromString(a.type) == Programme.anc).length;
    if (ancTotal > 0) stats[PatientDetailStrings.ancVisits] = '$ancTotal';

    threads.add(_CareThread(
      programme: Programme.anc,
      label: CareThreadStrings.anc,
      icon: '🤰',
      bg: AppColors.ancSurface,
      textColor: AppColors.ancText,
      stats: stats,
      checkupDate: latest?.date,
    ));

    final ancBg = _rawStr(raw['bg']);
    if (ancBg != null && ancBg.isNotEmpty) {
      final bgType = normalizeGlucoseTypeLabel(_rawStr(raw['bgType']));
      final bgLabel = bgType != null
          ? PatientDetailStrings.bloodSugarWithType(bgType)
          : PatientDetailStrings.bloodSugar;
      threads.add(_CareThread(
        programme: Programme.anc,
        label: CareThreadStrings.sugar,
        icon: '🩸',
        bg: AppColors.statusInfoSurface,
        textColor: AppColors.threadInfoText,
        stats: {bgLabel: '$ancBg mg/dL'},
      ));
    }
  }

  // NCD — HTN + optional blood-sugar thread
  if (data.programmes.contains(Programme.ncd)) {
    final latest = latestOf(Programme.ncd);
    final raw = latest != null ? _normalizeRaw(latest.rawJson) : const <String, dynamic>{};
    final bp = _rawStr(raw['bp']);
    final dx = _rawStr(raw['confirmDiagnosis'])?.trim();
    final ncdTotal = data.assessments.where((a) => Programme.fromString(a.type) == Programme.ncd).length;

    threads.add(_CareThread(
      programme: Programme.ncd,
      label: CareThreadStrings.htn,
      icon: '❤️',
      bg: AppColors.ncdSurface,
      textColor: AppColors.ncdText,
      stats: {
        if (bp != null && bp.isNotEmpty) PatientDetailStrings.lastBp: '$bp mmHg',
        if (ncdTotal > 0) PatientDetailStrings.ncdVisits: '$ncdTotal',
        if (dx != null && dx.isNotEmpty)
          PatientDetailStrings.diagnosis: ClinicalStatusStrings.labelDiagnosis(dx),
      },
      checkupDate: latest?.date,
    ));

    final bg = _rawStr(raw['bg']);
    if (bg != null && bg.isNotEmpty) {
      final bgType = normalizeGlucoseTypeLabel(_rawStr(raw['bgType']));
      final bgLabel = bgType != null
          ? PatientDetailStrings.bloodSugarWithType(bgType)
          : PatientDetailStrings.bloodSugar;
      threads.add(_CareThread(
        programme: Programme.ncd,
        label: CareThreadStrings.sugar,
        icon: '🩸',
        bg: AppColors.statusInfoSurface,
        textColor: AppColors.threadInfoText,
        stats: {bgLabel: '$bg mg/dL'},
      ));
    }
  }

  // PNC — postnatal recovery
  if (data.programmes.contains(Programme.pnc)) {
    final latest = latestOf(Programme.pnc);
    final raw = latest != null ? _normalizeRaw(latest.rawJson) : const <String, dynamic>{};
    final pncVisit = _rawStr(raw['pncVisitNumber']);
    final deliveryMode = _rawStr(raw['modeOfDelivery']);
    final complications = _rawStr(raw['anyComplicationsDuringDelivery']);
    final livingChildren = _rawStr(raw['numberOfLivingChildren']);
    threads.add(_CareThread(
      programme: Programme.pnc,
      label: CareThreadStrings.pnc,
      icon: '🤱',
      bg: AppColors.pncSurface,
      textColor: AppColors.pncText,
      stats: {
        if (pncVisit != null) PatientDetailStrings.pncVisits: pncVisit,
        if (deliveryMode != null)
          PatientDetailStrings.delivery:
              fieldOptionDisplayLabel('modeOfDelivery', deliveryMode),
        if (complications?.toLowerCase() == 'yes')
          PatientDetailStrings.complications: PatientDetailStrings.yes,
        if (livingChildren != null)
          PatientDetailStrings.livingChildren: livingChildren,
      },
      checkupDate: latest?.date,
    ));
  }

  // IMCI — immunization + growth monitoring
  if (data.programmes.contains(Programme.imci)) {
    final latest = latestOf(Programme.imci);
    final raw = latest != null ? _normalizeRaw(latest.rawJson) : const <String, dynamic>{};
    final weight = _rawStr(raw['weight']);
    final imciTotal = data.assessments.where((a) => Programme.fromString(a.type) == Programme.imci).length;
    threads.add(_CareThread(
      programme: Programme.imci,
      label: CareThreadStrings.imm,
      icon: '💉',
      bg: AppColors.threadImmBg,
      textColor: AppColors.tbText,
      stats: {
        if (weight != null) PatientDetailStrings.lastWeight: '$weight kg',
        if (imciTotal > 0) PatientDetailStrings.imciVisits: '$imciTotal',
      },
      checkupDate: latest?.date,
    ));
    threads.add(_CareThread(
      programme: Programme.imci,
      label: CareThreadStrings.growth,
      icon: '📈',
      bg: AppColors.pncSurface,
      textColor: AppColors.aiPurpleDark,
    ));
  }

  // TB — with latest assessment stats
  if (data.programmes.contains(Programme.tb)) {
    final latest = latestOf(Programme.tb);
    final raw = latest != null ? _normalizeRaw(latest.rawJson) : const <String, dynamic>{};
    final dx = _rawStr(raw['confirmDiagnosis'])?.trim();
    final tbTotal =
        data.assessments.where((a) => Programme.fromString(a.type) == Programme.tb).length;
    threads.add(_CareThread(
      programme: Programme.tb,
      label: CareThreadStrings.general,
      icon: '🫁',
      bg: AppColors.tbSurface,
      textColor: AppColors.tbText,
      stats: {
        if (dx != null && dx.isNotEmpty)
          PatientDetailStrings.diagnosis: ClinicalStatusStrings.labelDiagnosis(dx),
        if (tbTotal > 0) PatientDetailStrings.tbVisits: '$tbTotal',
      },
      checkupDate: latest?.date,
    ));
  }

  // Fallback when no programme is active
  if (threads.isEmpty) {
    threads.add(_CareThread(
      programme: Programme.unknown,
      label: CareThreadStrings.general,
      icon: '🏥',
      bg: AppColors.threadGeneralBg,
      textColor: AppColors.textMid,
    ));
  }

  debugPrint(
    '⏱ [PatientContext] _deriveThreads ${threads.length} threads in ${sw.elapsedMilliseconds}ms',
  );
  return threads;
}

// ─── Care Thread Chip Row ──────────────────────────────────────────────────

/// Wrapping row of thread chips — one pill per active clinical pathway.
/// Display-only; programme edits are not offered from this row.
class _CareThreadChipRow extends StatelessWidget {
  const _CareThreadChipRow({required this.threads});

  final List<_CareThread> threads;

  @override
  Widget build(BuildContext context) {
    final sw = Stopwatch()..start();
    final result = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            PatientProfileStrings.activeCareThreads,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppColors.textMid,
              letterSpacing: 0.2,
            ),
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: threads.map((t) {
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              decoration: BoxDecoration(
                color: t.textColor,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                t.label.toUpperCase(),
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: AppColors.cardSurface,
                  letterSpacing: 0.6,
                  height: 1.2,
                ),
              ),
            );
          }).toList(),
        ),
      ],
    );
    debugPrint('⏱ [PatientContext] _CareThreadChipRow build in ${sw.elapsedMilliseconds}ms'
        ' (${threads.length} chips)');
    return result;
  }
}

// ─── AI Insight Card ───────────────────────────────────────────────────────

/// Joins deterministically rule-computed [ClinicalFinding]s (same programme
/// rule tables used by the "Before You Knock" visit briefing —
/// `lib/core/clinical/briefing_rules/`) into one flowing-prose summary.
/// Every rule message already ends in its own period, so a plain space-join
/// reads as normal prose without any extra punctuation logic. Empty input
/// returns `""`, which the card renders as the muted "unavailable" message.
String clinicalFindingsSummary(List<ClinicalFinding> findings) =>
    findings.map((f) => f.message).join(' ');

/// Inline card showing a rule-computed patient clinical summary — purely
/// clinical content (no age/gender/risk-band text), built by running this
/// patient's active programmes through the same deterministic rule engine
/// used by the AI visit briefing. Falls back to a muted unavailable message
/// when no rule fires (or the computation fails) for this patient.
///
/// The status badge and "WHY" risk-reasons block in the expanded detail
/// view are unchanged — still driven by [statusLabel]/[riskReasons], which
/// stay app/worklist-computed exactly as before. Band/modifier are never
/// shown to the SK at all (see the CLINICAL PRIORITY block's removal
/// upstream) — only the summary text itself is rule-based here.
class _AiInsightCard extends StatefulWidget {
  const _AiInsightCard({
    super.key,
    required this.patientId,
    required this.data,
    this.summaryFuture,
    this.statusLabel,
    this.statusBg = Colors.transparent,
    this.statusFg = Colors.white,
    this.riskReasons = const [],
    this.lastAssessedDate,
  });

  final String patientId;
  /// Carries the `remoteMember`/merged-assessments fallback this screen
  /// already has for a patient not yet synced to this device's local DB.
  final PatientOrMemberData data;
  /// When set, reuses the screen-level prefetch instead of duplicating DB work.
  final Future<_AiInsightResult>? summaryFuture;
  final String? statusLabel;
  final Color statusBg;
  final Color statusFg;
  final List<String> riskReasons;
  final DateTime? lastAssessedDate;

  @override
  State<_AiInsightCard> createState() => _AiInsightCardState();
}

/// [summary] is the joined clinical-findings text (may be empty).
/// [patientKnown] distinguishes *why* it's empty: false means we couldn't
/// establish even basic identity/context for this patient (no local
/// `patients` row and no pre-passed remote data) — almost always because
/// the device hasn't synced this patient's record yet, not a computation
/// failure — so the card should say so instead of the generic "unavailable"
/// message.
class _AiInsightResult {
  const _AiInsightResult({required this.summary, required this.patientKnown});
  final String summary;
  final bool patientKnown;
}

class _AiInsightCardState extends State<_AiInsightCard> {
  late Future<_AiInsightResult> _summaryFuture;

  @override
  void initState() {
    super.initState();
    _summaryFuture = widget.summaryFuture ?? _emptyInsightFuture();
  }

  @override
  void didUpdateWidget(covariant _AiInsightCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.summaryFuture;
    if (next != null && !identical(next, _summaryFuture)) {
      _summaryFuture = next;
    }
  }

  static Future<_AiInsightResult> _emptyInsightFuture() =>
      Future.value(const _AiInsightResult(summary: '', patientKnown: false));

  void _showDetail(BuildContext context, String summary, {bool patientKnown = true}) {
    final isEmpty = summary.trim().isEmpty;
    // GA (LEAP-152): only whether an AI summary was there — never its text.
    Analytics.event(AnalyticsEvent.aiInsightOpened, {
      AnalyticsParam.source: AnalyticsValue.patientProfile,
      AnalyticsParam.hasSummary: !isEmpty,
    });
    final riskReasons = widget.riskReasons;
    final lastAssessedDate = widget.lastAssessedDate;

    _showCardDetail(
      context,
      title: PatientProfileStrings.aiInsight,
      icon: Icons.auto_awesome_rounded,
      iconColor: AppColors.aiPurpleDark,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (riskReasons.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              PatientProfileStrings.whyHeader,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: AppColors.textMuted,
                letterSpacing: 0.8,
              ),
            ),
            const SizedBox(height: 8),
            ...riskReasons.map((r) => Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        margin: const EdgeInsets.only(top: 6, right: 8),
                        width: 5,
                        height: 5,
                        decoration: BoxDecoration(
                          color: AppColors.textMid,
                          shape: BoxShape.circle,
                        ),
                      ),
                      Expanded(
                        child: Text(r,
                            style: const TextStyle(
                                fontSize: 13, height: 1.5, color: AppColors.textStrong)),
                      ),
                      if (lastAssessedDate != null) ...[
                        const SizedBox(width: 8),
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(
                            _relativeDate(lastAssessedDate!),
                            style: const TextStyle(
                                fontSize: 11, color: AppColors.textMuted, height: 1.5),
                          ),
                        ),
                      ],
                    ],
                  ),
                )),
            const SizedBox(height: 16),
            const Divider(height: 1),
            const SizedBox(height: 16),
          ],
          // ── AI summary ───────────────────────────────────────────────────
          if (isEmpty)
            _unavailableText(
              patientKnown: patientKnown,
              style: const TextStyle(
                fontSize: 14,
                height: 1.6,
                color: AppColors.textMuted,
                fontStyle: FontStyle.italic,
              ),
            )
          else
            Text(
              summary,
              style: const TextStyle(fontSize: 14, height: 1.6, color: AppColors.textStrong),
            ),
        ],
      ),
    );
  }

  Widget _headerRow() => Row(
        children: [
          const Icon(Icons.auto_awesome_rounded, size: 14, color: AppColors.aiPurpleDark),
          const SizedBox(width: 6),
          Text(
            PatientProfileStrings.aiInsight,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppColors.aiPurpleDark,
              letterSpacing: 0.3,
            ),
          ),
          const Spacer(),
          if (widget.statusLabel != null) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
              decoration: BoxDecoration(
                color: widget.statusBg,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                widget.statusLabel!,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  color: widget.statusFg,
                  letterSpacing: 0.5,
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
          const Icon(Icons.chevron_right_rounded, size: 16, color: AppColors.aiPurpleDark),
        ],
      );

  BoxDecoration get _cardDecoration => BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.aiSurfaceStart, AppColors.aiSurfaceEnd],
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.aiBorder, width: 1),
      );

  Widget _buildLoadingCard() => Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
        decoration: _cardDecoration,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _headerRow(),
            const SizedBox(height: 8),
            SkeletonAnimation(
              builder: (context, shimmerValue) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SkeletonBox(shimmerValue: shimmerValue, height: 12, width: double.infinity),
                  const SizedBox(height: 6),
                  SkeletonBox(shimmerValue: shimmerValue, height: 12, width: 180),
                ],
              ),
            ),
          ],
        ),
      );

  /// The empty-state message, prefixed with a wifi-off glyph when the reason
  /// is specifically "not synced" (as opposed to a generic unavailable) —
  /// makes the offline cause visually obvious, not just stated in text.
  Widget _unavailableText({
    required bool patientKnown,
    required TextStyle style,
    int? maxLines,
  }) {
    final message = patientKnown
        ? PatientProfileStrings.aiInsightUnavailable
        : PatientProfileStrings.aiInsightNotSynced;
    if (patientKnown) {
      return Text(message, maxLines: maxLines, overflow: TextOverflow.ellipsis, style: style);
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.wifi_off_rounded, size: style.fontSize, color: AppColors.textMuted),
        const SizedBox(width: 6),
        Expanded(
          child: Text(message, maxLines: maxLines, overflow: TextOverflow.ellipsis, style: style),
        ),
      ],
    );
  }

  Widget _buildLoadedCard(BuildContext context, _AiInsightResult result) {
    final sw = Stopwatch()..start();
    final summary = result.summary;
    final isEmpty = summary.trim().isEmpty;
    final card = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _showDetail(context, summary, patientKnown: result.patientKnown),
      child: Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          decoration: _cardDecoration,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _headerRow(),
              const SizedBox(height: 8),
              if (isEmpty)
                _unavailableText(
                  patientKnown: result.patientKnown,
                  maxLines: 3,
                  style: const TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: AppColors.textMuted,
                    fontStyle: FontStyle.italic,
                  ),
                )
              else
                Text(
                  summary,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13, height: 1.5, color: AppColors.textStrong),
                ),
            ],
          ),
        ),
    );
    debugPrint('⏱ [PatientContext] _AiInsightCard build in ${sw.elapsedMilliseconds}ms');
    return card;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_AiInsightResult>(
      future: _summaryFuture,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return _buildLoadingCard();
        }
        return _buildLoadedCard(
          context,
          snap.data ?? const _AiInsightResult(summary: '', patientKnown: true),
        );
      },
    );
  }
}

// ─── Pregnancy Progress Section ────────────────────────────────────────────

/// Pregnancy progress bar + key stats for ANC / PW patients.
/// Shown only when [snapshot] is non-null (patient has an active pregnancy episode).
class _PregnancyProgressSection extends StatelessWidget {
  const _PregnancyProgressSection({
    required this.snapshot,
    required this.ancVisitNumber,
    this.gravida,
    this.parity,
  });

  final PregnancySnapshotRow snapshot;
  final String? ancVisitNumber;
  final String? gravida;
  final String? parity;

  // Bangladesh national ANC protocol: 4 focused visits
  static const _totalAncVisits = 4;

  // Trimester bar segment colors — visual rendering only
  static const _colorT1 = Color(0xFFBFB0F5); // lavender  (T1: 0–13 wks)
  static const _colorT2 = Color(0xFFF4B8C8); // pink/mauve (T2: 14–27 wks)
  static const _colorT3 = Color(0xFFFFD97D); // amber/gold  (T3: 28–40 wks)

  @override
  Widget build(BuildContext context) {
    final sw = Stopwatch()..start();

    final now = DateTime.now();
    final lmpDate = snapshot.lmpDate != null
        ? DateTime.fromMillisecondsSinceEpoch(snapshot.lmpDate!)
        : null;
    final eddDate = snapshot.eddDate != null
        ? DateTime.fromMillisecondsSinceEpoch(snapshot.eddDate!)
        : null;

    // Derive LMP from EDD (EDD − 280 days) when lmpDate is absent but eddDate is set.
    final effectiveLmp = lmpDate ?? (eddDate?.subtract(const Duration(days: 280)));
    final gaWeeks = effectiveLmp != null ? now.difference(effectiveLmp).inDays ~/ 7 : null;
    final weeksLeft = eddDate != null ? eddDate.difference(now).inDays ~/ 7 : null;
    final progress = gaWeeks != null ? (gaWeeks / 40.0).clamp(0.0, 1.0) : 0.0;
    final visitsDone = int.tryParse(ancVisitNumber ?? '0') ?? 0;

    final dateFormat = AppDateFormat.dayMonthYearFmt;

    final card = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _showCardDetail(
        context,
        title: PatientProfileStrings.pregnancyProgress,
        icon: Icons.favorite_border_rounded,
        iconColor: AppColors.ancText,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (effectiveLmp != null)
              _DetailRow(
                label: PatientDetailStrings.lmp,
                value: dateFormat.format(effectiveLmp),
              ),
            if (eddDate != null)
              _DetailRow(
                label: PatientDetailStrings.edd,
                value: dateFormat.format(eddDate),
              ),
            if (gaWeeks != null)
              _DetailRow(
                label: PatientContextStrings.gestationalAgeLabel,
                value: PatientDetailStrings.weeksValue(gaWeeks),
              ),
            if (weeksLeft != null)
              _DetailRow(
                label: PatientDetailStrings.weeksRemaining,
                value: PatientDetailStrings.weeksValue(weeksLeft),
              ),
            _DetailRow(
              label: PatientProfileStrings.visitsCompleted,
              value: '$visitsDone / $_totalAncVisits',
            ),
            if (snapshot.facts.highRiskPregnantWoman)
              _DetailRow(
                label: PatientDetailStrings.risk,
                value: PatientContextStrings.highRiskElevatedBp,
              ),
            if (snapshot.facts.hasGapsInAnc)
              _DetailRow(
                label: PatientContextStrings.ancGapsLabel,
                value: PatientDetailStrings.missedVisitsDetected,
              ),
            if (snapshot.facts.isNearTermAnc)
              _DetailRow(
                label: PatientDetailStrings.nearTerm,
                value: PatientContextStrings.approachingEdd,
              ),
          ],
        ),
      ),
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
        decoration: BoxDecoration(
          color: AppColors.cardSurface,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
              color: AppColors.navy.withValues(alpha: 0.07),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // "~X weeks to go" headline
            if (weeksLeft != null && weeksLeft > 0)
              Text(
                '~$weeksLeft ${PatientProfileStrings.weeksToGo}',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
            // Space for floating Wk pill above bar
            const SizedBox(height: 28),
            // Three-color trimester bar with floating week pill + tick
            LayoutBuilder(
              builder: (_, bc) {
                final tickX = (bc.maxWidth * progress).clamp(2.0, bc.maxWidth - 2.0);
                const pillW = 56.0;
                final pillLeft = (tickX - pillW / 2).clamp(0.0, bc.maxWidth - pillW);

                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    // Segmented bar — explicit width so Expanded children get bounded width
                    SizedBox(
                      width: bc.maxWidth,
                      height: 12,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: Row(
                          children: [
                            // T1: 0–13 wks (13/40)
                            Expanded(flex: 13, child: Container(color: _colorT1)),
                            // T2: 14–27 wks (14/40)
                            Expanded(flex: 14, child: Container(color: _colorT2)),
                            // T3: 28–40 wks (13/40)
                            Expanded(flex: 13, child: Container(color: _colorT3)),
                          ],
                        ),
                      ),
                    ),
                    // Vertical tick at current week
                    Positioned(
                      left: tickX - 1,
                      top: -4,
                      child: Container(
                        width: 2,
                        height: 20,
                        decoration: BoxDecoration(
                          color: AppColors.navy,
                          borderRadius: BorderRadius.circular(1),
                        ),
                      ),
                    ),
                    // Floating "Wk X" pill above bar
                    if (gaWeeks != null)
                      Positioned(
                        left: pillLeft,
                        top: -28,
                        child: Container(
                          width: pillW,
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                          decoration: BoxDecoration(
                            color: AppColors.navy,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            PatientProfileStrings.gestationalWeekBadge(gaWeeks),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textOnNavy,
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
            const SizedBox(height: 12),
            // LMP (left) / EDD (right) label+date pairs
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                if (effectiveLmp != null)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        PatientProfileStrings.lmpLabel,
                        style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        dateFormat.format(effectiveLmp),
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ],
                  )
                else
                  const SizedBox.shrink(),
                if (eddDate != null)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        PatientProfileStrings.eddLabel,
                        style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        dateFormat.format(eddDate),
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ],
        ),
      ),
    );

    debugPrint('⏱ [PatientContext] _PregnancyProgressSection build in ${sw.elapsedMilliseconds}ms'
        ' gaWeeks=$gaWeeks weeksLeft=$weeksLeft visitsDone=$visitsDone');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          PatientProfileStrings.pregnancySnapshotHeader,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: AppColors.textMuted,
            letterSpacing: 0.8,
          ),
        ),
        const SizedBox(height: 8),
        card,
      ],
    );
  }
}


// ─── Stats Grid ────────────────────────────────────────────────────────────

/// 2-column grid of clinical stat tiles for the currently selected care thread.
/// Used by NCD (BP, blood sugar), IMCI (doses, weight), and PNC (visit, delivery).
/// Shows [noDataLabel] when [stats] is empty.
/// "AT A GLANCE" section — 2-column grid of neutral stat cards.
/// Collects stats from ALL active threads so clinicians see the full snapshot
/// without having to switch thread chips.
class _StatsGrid extends StatelessWidget {
  const _StatsGrid({
    required this.threads,
    required this.assessments,
    required this.noDataLabel,
  });

  final List<_CareThread> threads;
  final List<MemberAssessment> assessments;
  final String noDataLabel;

  static bool _isBloodSugarLabel(String label) =>
      label.startsWith(PatientDetailStrings.bloodSugar) ||
      label.startsWith('Blood sugar');

  static (IconData, Color) _iconFor(String label) {
    if (_isBloodSugarLabel(label)) {
      return (Icons.bloodtype_outlined, const Color(0xFFE65100));
    }
    if (label == PatientDetailStrings.lastBp || label == 'Last BP') {
      return (Icons.favorite_rounded, const Color(0xFFD32F2F));
    }
    if (label == PatientDetailStrings.haemoglobin || label == 'Haemoglobin') {
      return (Icons.water_drop_rounded, const Color(0xFFD32F2F));
    }
    if (label == PatientDetailStrings.weight ||
        label == PatientDetailStrings.lastWeight ||
        label == 'Weight' ||
        label == 'Last weight') {
      return (Icons.monitor_weight_outlined, const Color(0xFF1565C0));
    }
    if (label == PatientProfileStrings.visitsCompleted ||
        label == 'Visits completed') {
      return (Icons.assignment_turned_in_outlined, const Color(0xFF2E7D32));
    }
    if (label == PatientDetailStrings.visits || label == 'Visits') {
      return (Icons.event_note_outlined, AppColors.navy);
    }
    if (label == PatientDetailStrings.ancVisits || label == 'ANC visits') {
      return (Icons.pregnant_woman_outlined, const Color(0xFF7B1FA2));
    }
    if (label == PatientDetailStrings.diagnosis || label == 'Diagnosis') {
      return (Icons.local_hospital_outlined, const Color(0xFF7B1FA2));
    }
    if (label == PatientDetailStrings.delivery || label == 'Delivery') {
      return (Icons.child_care_outlined, const Color(0xFFAD1457));
    }
    if (label == PatientDetailStrings.pncVisits || label == 'PNC visits') {
      return (Icons.baby_changing_station_outlined, const Color(0xFF00695C));
    }
    if (label == PatientDetailStrings.livingChildren ||
        label == 'Living children') {
      return (Icons.people_outline_rounded, const Color(0xFF2E7D32));
    }
    if (label == PatientDetailStrings.gravidaParity ||
        label == 'Gravida / Parity') {
      return (Icons.pregnant_woman_outlined, const Color(0xFF7B1FA2));
    }
    return (Icons.bar_chart_rounded, AppColors.navy);
  }

  // Maps a stat label to the rawJson field name + display unit.
  static Map<String, (String field, String suffix)> get _fieldMap => {
        PatientDetailStrings.lastBp: ('bp', ' mmHg'),
        'Last BP': ('bp', ' mmHg'),
        PatientDetailStrings.haemoglobin: ('hemoglobin', ' g/dL'),
        'Haemoglobin': ('hemoglobin', ' g/dL'),
        PatientDetailStrings.weight: ('weight', ' kg'),
        'Weight': ('weight', ' kg'),
        PatientDetailStrings.lastWeight: ('weight', ' kg'),
        'Last weight': ('weight', ' kg'),
        PatientDetailStrings.diagnosis: ('confirmDiagnosis', ''),
        'Diagnosis': ('confirmDiagnosis', ''),
        PatientDetailStrings.delivery: ('modeOfDelivery', ''),
        'Delivery': ('modeOfDelivery', ''),
        PatientDetailStrings.pncVisits: ('pncVisitNumber', ''),
        'PNC visits': ('pncVisitNumber', ''),
        PatientDetailStrings.livingChildren: ('numberOfLivingChildren', ''),
        'Living children': ('numberOfLivingChildren', ''),
        PatientProfileStrings.visitsCompleted: ('ancVisitNumber', ''),
        'Visits completed': ('ancVisitNumber', ''),
        PatientDetailStrings.gravidaParity: ('_gravida_parity', ''),
        'Gravida / Parity': ('_gravida_parity', ''),
      };

  static bool _isVisitCountLabel(String key) =>
      key == PatientDetailStrings.ancVisits ||
      key == PatientDetailStrings.ncdVisits ||
      key == PatientDetailStrings.pncVisits ||
      key == PatientDetailStrings.imciVisits ||
      key == PatientDetailStrings.tbVisits ||
      key.endsWith(' visits');

  static String? _programmeKeyFromVisitStatLabel(String key) {
    if (key == PatientDetailStrings.ancVisits || key == 'ANC visits') {
      return 'anc';
    }
    if (key == PatientDetailStrings.ncdVisits || key == 'NCD visits') {
      return 'ncd';
    }
    if (key == PatientDetailStrings.pncVisits || key == 'PNC visits') {
      return 'pnc';
    }
    if (key == PatientDetailStrings.imciVisits || key == 'IMCI visits') {
      return 'imci';
    }
    if (key == PatientDetailStrings.tbVisits || key == 'TB visits') {
      return 'tb';
    }
    final stripped = key.replaceAll(' visits', '').toLowerCase();
    if (const {'anc', 'ncd', 'pnc', 'imci', 'tb'}.contains(stripped)) {
      return stripped;
    }
    return null;
  }

  List<(DateTime date, String display, MemberAssessment assessment)> _extractHistory(
      String label) {
    final fieldEntry = _isBloodSugarLabel(label)
        ? ('bg', ' mg/dL')
        : _fieldMap[label];
    if (fieldEntry == null) return const [];

    final (field, suffix) = fieldEntry;
    final result = <(DateTime, String, MemberAssessment)>[];

    for (final a in assessments) {
      final raw = _normalizeRaw(a.rawJson);
      if (field == '_gravida_parity') {
        final g = _rawStr(raw['gravida']);
        final p = _rawStr(raw['parity']);
        if (g != null && p != null && g.isNotEmpty && p.isNotEmpty) {
          result.add((a.date, 'G$g P$p', a));
        }
      } else {
        final v = _rawStr(raw[field]);
        if (v != null && v.isNotEmpty) {
          final display = field == 'confirmDiagnosis'
              ? ClinicalStatusStrings.labelDiagnosis(v)
              : '$v$suffix';
          result.add((a.date, display, a));
        }
      }
    }
    return result;
  }

  List<(DateTime date, String display, MemberAssessment assessment)>
      _extractVisitHistory(List<MapEntry<String, String>> visitEntries) {
    final progNames = visitEntries
        .map((e) => _programmeKeyFromVisitStatLabel(e.key))
        .whereType<String>()
        .toSet();
    final entries = <(DateTime, String, MemberAssessment)>[];
    for (final a in assessments) {
      final progName = Programme.fromString(a.type).name.toLowerCase();
      if (progNames.contains(progName)) {
        final raw = _normalizeRaw(a.rawJson);
        final visitNum =
            _rawStr(raw['ancVisitNumber']) ?? _rawStr(raw['pncVisitNumber']);
        final progLabel = a.type.toUpperCase();
        final suffix = visitNum != null ? '  #$visitNum' : '';
        entries.add((a.date, '$progLabel$suffix', a));
      }
    }
    return entries;
  }

  void _showStatHistory(
    BuildContext context,
    String label,
    List<(DateTime date, String display, MemberAssessment assessment)> history,
  ) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.55,
        minChildSize: 0.3,
        maxChildSize: 0.9,
        builder: (_, scrollCtrl) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: AppColors.navy,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    PatientContextStrings.recordsTapToOpen(history.length),
                    style:
                        const TextStyle(fontSize: 12, color: AppColors.textMuted),
                  ),
                  const SizedBox(height: 12),
                ],
              ),
            ),
            Expanded(
              child: ListView.separated(
                controller: scrollCtrl,
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
                itemCount: history.length,
                separatorBuilder: (_, __) =>
                    const Divider(height: 1, indent: 48),
                itemBuilder: (_, i) {
                  final (date, display, assessment) = history[i];
                  final rel = _relativeDate(date);
                  final full =
                      '${date.day} ${_monthAbbr(date.month)} ${date.year}';
                  final prog = Programme.fromString(assessment.type);
                  final (progBg, progFg) = _progBadgeColors(prog);
                  return InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => _TimelineEventSheet.show(sheetCtx, assessment,
                        source: AnalyticsValue.history),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Text(full,
                                        style: const TextStyle(
                                            fontSize: 12,
                                            color: AppColors.textMuted)),
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: progBg,
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        assessment.type.toUpperCase(),
                                        style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w700,
                                            color: progFg,
                                            letterSpacing: 0.4),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(display,
                                    style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: AppColors.navy,
                                    )),
                              ],
                            ),
                          ),
                          Text(rel,
                              style: const TextStyle(
                                  fontSize: 12, color: AppColors.textMuted)),
                          const SizedBox(width: 4),
                          const Icon(Icons.chevron_right_rounded,
                              size: 18, color: AppColors.textMuted),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showCheckupHistory(BuildContext context) {
    final withDates = threads.where((t) => t.checkupDate != null).toList()
      ..sort((a, b) => b.checkupDate!.compareTo(a.checkupDate!));
    if (withDates.isEmpty) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.45,
        minChildSize: 0.3,
        maxChildSize: 0.9,
        builder: (_, ctrl) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
              child: Text(
                PatientProfileStrings.checkupHistoryTitle,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: AppColors.navy,
                ),
              ),
            ),
            Expanded(
              child: ListView.separated(
                controller: ctrl,
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
                itemCount: withDates.length,
                separatorBuilder: (_, __) =>
                    const Divider(height: 1, indent: 48),
                itemBuilder: (_, i) {
                  final t = withDates[i];
                  final rel = _relativeDate(t.checkupDate!);
                  final fullDate =
                      '${t.checkupDate!.day} ${_monthAbbr(t.checkupDate!.month)} ${t.checkupDate!.year}';
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Row(
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: t.bg,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          alignment: Alignment.center,
                          child:
                              Text(t.icon, style: const TextStyle(fontSize: 18)),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(t.label,
                                  style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.textStrong)),
                              Text(fullDate,
                                  style: const TextStyle(
                                      fontSize: 12, color: AppColors.textMuted)),
                            ],
                          ),
                        ),
                        Text(rel,
                            style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: AppColors.navy)),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sw = Stopwatch()..start();
    final raw = <MapEntry<String, String>>[];
    for (final t in threads) {
      raw.addAll(t.stats.entries);
    }

    // Derive single last-check-up entry from threads (newest across all programmes).
    final threadsWithDate = threads.where((t) => t.checkupDate != null).toList()
      ..sort((a, b) => b.checkupDate!.compareTo(a.checkupDate!));
    final latestThread = threadsWithDate.isNotEmpty ? threadsWithDate.first : null;

    // Merge all visit-count keys into one combined tile.
    final visitEntries =
        raw.where((e) => _isVisitCountLabel(e.key)).toList();
    final displayStats =
        raw.where((e) => !_isVisitCountLabel(e.key)).toList();
    if (visitEntries.isNotEmpty) {
      final combinedValue = visitEntries.map((e) {
        return '${e.key}  ${e.value}';
      }).join('\n');
      displayStats.add(MapEntry(PatientDetailStrings.visits, combinedValue));
    }

    final hasStats = displayStats.isNotEmpty || latestThread != null;
    if (!hasStats) {
      debugPrint('⏱ [PatientContext] _StatsGrid 0ms (no stats)');
      return const SizedBox.shrink();
    }

    final result = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          PatientProfileStrings.atAGlanceHeader,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: AppColors.textMuted,
            letterSpacing: 0.8,
          ),
        ),
        const SizedBox(height: 8),
        Builder(builder: (context) {
          final tiles = <Widget>[];
          for (final e in displayStats) {
            final (icon, iconColor) = _iconFor(e.key);
            if (e.key == PatientDetailStrings.visits || e.key == 'Visits') {
              final hist = _extractVisitHistory(visitEntries);
              tiles.add(GestureDetector(
                onTap: hist.isNotEmpty
                    ? () => _showStatHistory(context, PatientContextStrings.visitHistoryTitle, hist)
                    : null,
                child: _StatTile(
                  label: e.key,
                  value: e.value,
                  icon: icon,
                  iconColor: iconColor,
                  hasHistory: hist.isNotEmpty,
                ),
              ));
            } else {
              final hist = _extractHistory(e.key);
              tiles.add(GestureDetector(
                onTap: hist.isNotEmpty
                    ? () => _showStatHistory(context, e.key, hist)
                    : null,
                child: _StatTile(
                  label: e.key,
                  value: e.value,
                  icon: icon,
                  iconColor: iconColor,
                  hasHistory: hist.isNotEmpty,
                ),
              ));
            }
          }
          if (latestThread != null) {
            tiles.add(GestureDetector(
              onTap: () => _showCheckupHistory(context),
              child: _LastCheckupTile(
                thread: latestThread,
                hasHistory: threadsWithDate.length > 1,
              ),
            ));
          }
          return Column(
            children: [
              for (int i = 0; i < tiles.length; i++) ...[
                if (i > 0) const SizedBox(height: 6),
                tiles[i],
              ],
            ],
          );
        }),
      ],
    );
    debugPrint('⏱ [PatientContext] _StatsGrid ${sw.elapsedMilliseconds}ms stats=${displayStats.length}');
    return result;
  }
}

/// Full-width stat row: colored icon + label + large value.
/// Icon conveys meaning for low-literacy users without reading the label.
class _StatTile extends StatelessWidget {
  const _StatTile({
    required this.label,
    required this.value,
    required this.icon,
    required this.iconColor,
    this.hasHistory = false,
  });

  final String label;
  final String value;
  final IconData icon;
  final Color iconColor;
  final bool hasHistory;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.cardSurface,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: AppColors.navy.withValues(alpha: 0.06),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: iconColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            alignment: Alignment.center,
            child: Icon(icon, size: 18, color: iconColor),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textMuted,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: value.contains('\n') ? 14 : 17,
                    fontWeight: FontWeight.w700,
                    color: AppColors.navy,
                    height: value.contains('\n') ? 1.5 : 1.2,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          if (hasHistory)
            const Icon(Icons.chevron_right_rounded, size: 16, color: AppColors.textMuted),
        ],
      ),
    );
  }
}

/// Tappable last-check-up row — programme emoji icon + relative date.
class _LastCheckupTile extends StatelessWidget {
  const _LastCheckupTile({required this.thread, required this.hasHistory});

  final _CareThread thread;
  final bool hasHistory;

  @override
  Widget build(BuildContext context) {
    final rel = _relativeDate(thread.checkupDate!);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      decoration: BoxDecoration(
        color: AppColors.cardSurface,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: AppColors.navy.withValues(alpha: 0.06),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: thread.bg,
              borderRadius: BorderRadius.circular(12),
            ),
            alignment: Alignment.center,
            child: Text(thread.icon, style: const TextStyle(fontSize: 18)),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  PatientProfileStrings.lastCheckupLabel,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textMuted,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  rel,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: AppColors.navy,
                    height: 1.2,
                  ),
                ),
                Text(
                  thread.label,
                  style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
                ),
              ],
            ),
          ),
          if (hasHistory)
            const Icon(Icons.chevron_right_rounded, size: 18, color: AppColors.textMuted),
        ],
      ),
    );
  }
}

/// Returns (background, foreground) colors for a programme badge pill.
(Color, Color) _progBadgeColors(Programme prog) => switch (prog) {
      Programme.anc => (AppColors.ancSurface, AppColors.ancText),
      Programme.ncd => (AppColors.ncdSurface, AppColors.ncdText),
      Programme.pnc => (AppColors.pncSurface, AppColors.pncText),
      Programme.tb => (AppColors.tbSurface, AppColors.tbText),
      Programme.imci => (AppColors.threadImmBg, AppColors.tbText),
      _ => (const Color(0xFFF3F4F6), AppColors.textMid),
    };

String _monthAbbr(int month) => DateFormatStrings.monthAbbrev(month);

// ─── Shared card-detail helpers ────────────────────────────────────────────

/// Shows a titled bottom sheet with arbitrary [body] content.
/// Used by AI insight, pregnancy section, stat tiles, and vital chart.
void _showCardDetail(
  BuildContext context, {
  required String title,
  IconData? icon,
  Color? iconColor,
  required Widget body,
}) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => DraggableScrollableSheet(
      initialChildSize: 0.55,
      minChildSize: 0.35,
      maxChildSize: 0.9,
      expand: false,
      builder: (ctx, ctrl) => Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          children: [
            const SizedBox(height: 12),
            Container(width: 40, height: 4,
                decoration: BoxDecoration(color: const Color(0xFFE5E7EB), borderRadius: BorderRadius.circular(2))),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(children: [
                if (icon != null) ...[
                  Icon(icon, size: 18, color: iconColor ?? AppColors.textStrong),
                  const SizedBox(width: 8),
                ],
                Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: AppColors.textStrong)),
              ]),
            ),
            const SizedBox(height: 12),
            const Divider(height: 1),
            Expanded(
              child: SingleChildScrollView(
                controller: ctrl,
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
                child: body,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Labelled row used inside card detail sheets.
class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 140,
            child: Text(label, style: const TextStyle(fontSize: 13, color: AppColors.textMuted, fontWeight: FontWeight.w600)),
          ),
          Expanded(
            child: Text(value, style: const TextStyle(fontSize: 13, color: AppColors.textStrong, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }
}

// ─── Combined Timeline ─────────────────────────────────────────────────────

/// A visit's prescription/invoice from either source available for it --
/// [local] (this device's own live call, actual bytes already on disk via
/// `TeleconsultPrescriptionDao`) and/or [remote] (any device's call, synced in
/// from Frappe via `CallLogHistoryDao` -- only a presence flag + `encounter_id`
/// / `fhir_encounter_id`, bytes fetched live on demand).
///
/// [local] is local-only and has no sync-back path, so after a full data wipe
/// or on a different device it is always null even for a visit that really
/// does have a saved document -- [remote] is what survives that, since its
/// `fhir_encounter_id` link is durable (see `ShukheeEncounterAttachService`).
/// Prefer [local] when present (already-downloaded bytes, no network call);
/// fall back to [remote] otherwise (see `DocumentDownloadButton`'s live-fetch
/// pattern, reused here).
class _PrescriptionRef {
  const _PrescriptionRef({this.local, this.remote});

  final TeleconsultPrescriptionRow? local;
  final CallLogHistoryRow? remote;

  bool get hasAnyDocument =>
      (local?.hasAnyDocument ?? false) ||
      (remote?.hasPrescription ?? false) ||
      (remote?.hasInvoice ?? false);

  String? get doctorName => local?.doctorName ?? remote?.doctorName;
}

// _BpLineChart removed
/// [entries] are newest-first (pending at top, oldest at bottom).
class _CombinedTimeline extends StatefulWidget {
  const _CombinedTimeline({
    required this.entries,
    required this.isLoading,
    this.pregnancySnapshot,
  });

  final List<_TimelineEntry> entries;
  final bool isLoading;
  final PregnancySnapshotRow? pregnancySnapshot;

  @override
  State<_CombinedTimeline> createState() => _CombinedTimelineState();
}

class _CombinedTimelineState extends State<_CombinedTimeline> {
  static const _kInitialCount = 3;
  bool _expanded = false;

  /// Visit id → prescription (local bytes and/or a durable remote link), for
  /// every visit among [widget.entries] that has one. Fetched once per
  /// entry-list change (not per row) — follows the `...ForMany` batched-lookup
  /// convention already used elsewhere on this screen (see
  /// `AssessmentDao.forMany`) rather than a query per row.
  Map<String, _PrescriptionRef> _prescriptions = const {};

  @override
  void initState() {
    super.initState();
    _loadPrescriptions();
  }

  @override
  void didUpdateWidget(covariant _CombinedTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.entries, widget.entries)) {
      _loadPrescriptions();
    }
  }

  Future<void> _loadPrescriptions() async {
    final visitIds = <String>{
      for (final entry in widget.entries)
        for (final a in entry.tapSources)
          if (_visitIdForAssessment(a) case final id?) id,
    }.toList();
    if (visitIds.isEmpty) {
      if (_prescriptions.isNotEmpty && mounted) setState(() => _prescriptions = const {});
      return;
    }
    final localDao = context.read<TeleconsultPrescriptionDao>();
    final callLogDao = context.read<CallLogHistoryDao>();
    final localResult = await localDao.getForVisits(visitIds);
    // getForEncounters matches each row by encounter_id OR fhir_encounter_id
    // (see CallLogHistoryDao) -- attribute each returned row back to
    // whichever of visitIds it actually matched, since the two ids on the
    // same row can differ (client UUID vs the server FHIR id once synced).
    final remoteRows = await callLogDao.getForEncounters(visitIds);
    final remoteByVisitId = <String, CallLogHistoryRow>{};
    for (final id in visitIds) {
      for (final row in remoteRows) {
        if (row.encounterId == id || row.fhirEncounterId == id) {
          remoteByVisitId[id] = row;
          break;
        }
      }
    }

    final combined = <String, _PrescriptionRef>{};
    for (final id in visitIds) {
      final ref = _PrescriptionRef(local: localResult[id], remote: remoteByVisitId[id]);
      if (ref.hasAnyDocument) combined[id] = ref;
    }

    ConsoleLog.step('[TeleconsultPrescription] timeline lookup: checked ${visitIds.length} '
        'visit id(s), found ${combined.length} with a saved prescription/invoice '
        '(local=${localResult.length} remote=${remoteByVisitId.length}). '
        'checked=$visitIds matched=${combined.keys.toList()}');
    if (combined.isNotEmpty) {
      // Which visible row(s) each matched visit id resolves from -- more
      // than one row per id here is exactly what would render as a
      // "duplicate" prescription (see _prescriptionFor's claiming logic,
      // which is the presentation-layer guard against it).
      for (final matchedId in combined.keys) {
        final rowTitles = [
          for (final entry in widget.entries)
            if (entry.tapSources.any((a) => _visitIdForAssessment(a) == matchedId)) entry.title,
        ];
        ConsoleLog.step('[TeleconsultPrescription]   visitId=$matchedId appears on '
            '${rowTitles.length} timeline row(s): $rowTitles');
      }
    }
    if (mounted) setState(() => _prescriptions = combined);
  }

  /// Whether the row for [entry] should show a prescription icon at all --
  /// true if *any* of its [tapSources] has one, since a visit-day row can
  /// fold in more than one distinct visit (each with its own encounter id)
  /// and only one of them may actually have gone through a teleconsult call.
  /// This only decides whether the icon appears; it never decides *which*
  /// document is shown -- that's always resolved per the specific assessment
  /// actually opened (see [_openVisitDayDetail]'s use of [_prescriptions]
  /// directly), never blanket-applied to every visit folded into the row.
  ///
  /// [claimedVisitIds] additionally guards against the same visit surfacing
  /// as more than one *top-level* row (a synced/local pairing gap elsewhere
  /// on this screen can leave one visit's draft and synced copies
  /// unmerged) -- without this, the same visit's icon would light up two
  /// separate rows. Only the first (most recent, since [widget.entries] is
  /// date-sorted) row claims a given visit id; later rows with the same id
  /// don't show the icon again.
  bool _rowHasPrescription(_TimelineEntry entry, Set<String> claimedVisitIds) {
    for (final a in entry.tapSources) {
      final visitId = _visitIdForAssessment(a);
      if (visitId == null || claimedVisitIds.contains(visitId)) continue;
      final row = _prescriptions[visitId];
      if (row != null && row.hasAnyDocument) {
        claimedVisitIds.add(visitId);
        return true;
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final sw = Stopwatch()..start();

    late final Widget body;
    if (widget.entries.isEmpty && widget.isLoading) {
      body = const _TimelineShimmer();
    } else if (widget.entries.isEmpty) {
      body = Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Text(
          PatientProfileStrings.noVitalsYet,
          style: const TextStyle(fontSize: 13, color: AppColors.textMuted, fontStyle: FontStyle.italic),
        ),
      );
    } else {
      final hasMore = widget.entries.length > _kInitialCount;
      final visible = (_expanded || !hasMore)
          ? widget.entries
          : widget.entries.take(_kInitialCount).toList();
      final entryRows = <Widget>[];
      final claimedVisitIds = <String>{};
      for (int i = 0; i < visible.length; i++) {
        entryRows.add(_TimelineEntryRow(
          entry: visible[i],
          isLast: i == visible.length - 1 && (!hasMore || _expanded),
          pregnancySnapshot: widget.pregnancySnapshot,
          showPrescriptionIcon: _rowHasPrescription(visible[i], claimedVisitIds),
          prescriptions: _prescriptions,
        ));
      }
      Widget? showMoreBtn;
      if (hasMore) {
        final remaining = widget.entries.length - _kInitialCount;
        showMoreBtn = Padding(
          padding: const EdgeInsets.only(top: 4),
          child: TextButton.icon(
            onPressed: () => setState(() => _expanded = !_expanded),
            icon: Icon(_expanded ? Icons.expand_less : Icons.expand_more, size: 16),
            label: Text(_expanded
                ? PatientProfileStrings.showLess
                : PatientProfileStrings.showMoreEntries(remaining)),
            style: TextButton.styleFrom(
              foregroundColor: _expanded ? AppColors.textMuted : AppColors.aiPurple,
              padding: EdgeInsets.zero,
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
        );
      }
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              boxShadow: const [BoxShadow(color: Color(0x0D000000), blurRadius: 6, offset: Offset(0, 1))],
            ),
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 2),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: entryRows),
          ),
          if (showMoreBtn != null) showMoreBtn,
        ],
      );
    }

    final result = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          PatientProfileStrings.careHistoryHeader,
          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.textMuted, letterSpacing: 0.8),
        ),
        const SizedBox(height: 8),
        body,
      ],
    );
    debugPrint('⏱ [PatientContext] _CombinedTimeline build in ${sw.elapsedMilliseconds}ms'
        ' total=${widget.entries.length} loading=${widget.isLoading}');
    return result;
  }
}


/// Single row in the combined timeline — solid colour dot + connector + flat content.
class _TimelineEntryRow extends StatelessWidget {
  const _TimelineEntryRow({
    required this.entry,
    required this.isLast,
    this.pregnancySnapshot,
    this.showPrescriptionIcon = false,
    this.prescriptions = const {},
  });

  final _TimelineEntry entry;
  final bool isLast;
  final PregnancySnapshotRow? pregnancySnapshot;

  /// Whether *any* visit folded into this row has a saved prescription --
  /// governs only whether the icon appears, never which document it opens.
  final bool showPrescriptionIcon;

  /// Visit id → prescription, for resolving exactly which document belongs
  /// to whichever specific assessment ends up opened (a multi-visit day can
  /// fold together visits that are NOT the same encounter, so the row-level
  /// icon must never imply every one of them shares the same prescription).
  final Map<String, _PrescriptionRef> prescriptions;

  static const _dotSize = 24.0;
  static const _lineWidth = 1.5;

  @override
  Widget build(BuildContext context) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Solid dot + vertical connector
          SizedBox(
            width: 26,
            child: Column(
              children: [
                Container(
                  width: _dotSize,
                  height: _dotSize,
                  decoration: BoxDecoration(
                    color: entry.dotColor.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: Center(
                    child: Text(entry.emoji, style: const TextStyle(fontSize: 16)),
                  ),
                ),
                if (!isLast)
                  Expanded(
                    child: Center(
                      child: Container(
                        width: _lineWidth,
                        color: const Color(0xFFE5E7EB),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 14, top: 6),
              child: _TimelineEntryCard(
                entry: entry,
                pregnancySnapshot: pregnancySnapshot,
                showPrescriptionIcon: showPrescriptionIcon,
                prescriptions: prescriptions,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Flat content block for a single [_TimelineEntry]: title + date + badge + narrative.
/// No card border — text sits directly to the right of the dot.
class _TimelineEntryCard extends StatelessWidget {
  const _TimelineEntryCard({
    required this.entry,
    this.pregnancySnapshot,
    this.showPrescriptionIcon = false,
    this.prescriptions = const {},
  });

  final _TimelineEntry entry;
  final PregnancySnapshotRow? pregnancySnapshot;
  final bool showPrescriptionIcon;

  /// Visit id → prescription (see `TeleconsultScreen._savePrescriptionToVisit`).
  /// Looked up per specific assessment, never blanket-applied to the whole
  /// row -- a visit-day row can fold together visits that are NOT the same
  /// encounter, so only the one that actually has a saved document should
  /// ever open it.
  final Map<String, _PrescriptionRef> prescriptions;

  /// The first tapSource (and its prescription) that actually has a saved
  /// document, or null if none do. Used both to decide what the icon opens
  /// directly and, for a single-source row, what the whole-card tap opens.
  (MemberAssessment, _PrescriptionRef)? get _matchingSource {
    for (final a in entry.tapSources) {
      final visitId = _visitIdForAssessment(a);
      final ref = visitId == null ? null : prescriptions[visitId];
      if (ref != null && ref.hasAnyDocument) return (a, ref);
    }
    return null;
  }

  Future<void> _openPrescription(BuildContext context) async {
    final match = _matchingSource;
    if (match == null) return;
    final ref = match.$2;
    final local = ref.local;
    if (local != null && (local.prescriptionBytes != null || local.invoiceBytes != null)) {
      final bytes = local.prescriptionBytes ?? local.invoiceBytes!;
      final title = local.prescriptionBytes != null
          ? TeleconsultStrings.viewPrescription
          : TeleconsultStrings.viewInvoice;
      _openPrescriptionDocument(context, title: title, bytes: bytes);
      return;
    }
    final remote = ref.remote;
    if (remote != null && (remote.hasPrescription || remote.hasInvoice)) {
      await _fetchAndOpenRemoteDocument(context, remote);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isPending = entry.isPending;
    final tapSources = entry.tapSources;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: tapSources.isEmpty
          ? null
          : () => _openVisitDayDetail(
                context,
                entry: entry,
                pregnancySnapshot: pregnancySnapshot,
                prescriptions: prescriptions,
              ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Title · badge (inline) + date pushed right + tap chevron
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        entry.title,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: isPending ? AppColors.statusWarningDark : AppColors.textPrimary,
                        ),
                      ),
                    ),
                    if (entry.badge != null) ...[
                      const SizedBox(width: 5),
                      _TimelineBadge(
                        label: entry.badge!,
                        bg: entry.badgeColor ?? _kBadgeGrayBg,
                        fg: entry.badgeFgColor ?? _kBadgeGrayFg,
                      ),
                    ],
                  ],
                ),
              ),
              if (showPrescriptionIcon) ...[
                const SizedBox(width: 4),
                Tooltip(
                  message: (_matchingSource?.$2.local?.prescriptionBytes != null ||
                          _matchingSource?.$2.remote?.hasPrescription == true)
                      ? TeleconsultStrings.viewPrescription
                      : TeleconsultStrings.viewInvoice,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => _openPrescription(context),
                    child: const Padding(
                      padding: EdgeInsets.all(2),
                      child: Icon(
                        Icons.medication_liquid_outlined,
                        size: 15,
                        color: AppColors.aiPurple,
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 4),
              Text(
                entry.relativeDate,
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textMuted,
                ),
              ),
              if (tapSources.isNotEmpty) ...[
                const SizedBox(width: 2),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 14,
                  color: AppColors.textMuted.withValues(alpha: 0.45),
                ),
              ],
            ],
          ),
          // Clinical narrative
          if (entry.description != null && entry.description!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              entry.description!,
              style: const TextStyle(
                fontSize: 11.5,
                height: 1.4,
                color: AppColors.textMid,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Small coloured pill badge — risk level, delivery mode, illness type.
class _TimelineBadge extends StatelessWidget {
  const _TimelineBadge({
    required this.label,
    required this.bg,
    required this.fg,
  });

  final String label;
  final Color bg;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 9,
          fontWeight: FontWeight.w700,
          color: fg,
        ),
      ),
    );
  }
}



/// Maps a wire referral-status string (e.g. "Referred", "OnTreatment",
/// "Recovered") to its translated display label. Mirrors [Programme.fromString]'s
/// normalize-then-map pattern for wire-string → label lookups; falls back to
/// the raw value for statuses not in the known set.
String _referralStatusLabel(String status) {
  final key = status.toLowerCase().replaceAll(' ', '');
  switch (key) {
    case 'referred':
      return PatientContextStrings.referredBadge;
    case 'ontreatment':
      return PatientContextStrings.onTreatmentBadge;
    case 'recovered':
      return PatientContextStrings.recoveredBadge;
    default:
      return status;
  }
}

/// Small coloured status chip (Referred / OnTreatment / Recovered).
class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.status});

  final String status;

  static const _colors = <String, Color>{
    'referred': AppColors.statusCritical,
    'ontreatment': AppColors.statusWarning,
    'recovered': AppColors.statusSuccess,
  };

  static const _bgColors = <String, Color>{
    'referred': AppColors.statusCriticalSurface,
    'ontreatment': AppColors.statusWarningSurface,
    'recovered': AppColors.statusSuccessSurface,
  };

  @override
  Widget build(BuildContext context) {
    final key = status.toLowerCase().replaceAll(' ', '');
    final color = _colors[key] ?? AppColors.textMuted;
    final bg = _bgColors[key] ?? AppColors.border;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        _referralStatusLabel(status),
        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: color),
      ),
    );
  }
}

/// Shimmer placeholder shown while timeline data is loading.
class _TimelineShimmer extends StatelessWidget {
  const _TimelineShimmer();

  @override
  Widget build(BuildContext context) {
    return Column(
      children: List.generate(3, (i) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Container(
          height: 58,
          decoration: BoxDecoration(
            color: AppColors.border,
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      )),
    );
  }
}

/// Opens assessment detail for a Care History row. Same-day multi-programme
/// visits prompt which assessment to open; a single source opens directly.
/// Resolves the prescription for one specific assessment (never for a whole
/// visit-day row) -- a multi-source day can fold together visits that are
/// NOT the same encounter, so this must key off [a]'s own visit id, not
/// "does anything in this row have one".
_PrescriptionRef? _prescriptionForAssessment(
  MemberAssessment a,
  Map<String, _PrescriptionRef> prescriptions,
) {
  final visitId = _visitIdForAssessment(a);
  if (visitId == null) return null;
  final ref = prescriptions[visitId];
  return (ref != null && ref.hasAnyDocument) ? ref : null;
}

Future<void> _openVisitDayDetail(
  BuildContext context, {
  required _TimelineEntry entry,
  PregnancySnapshotRow? pregnancySnapshot,
  Map<String, _PrescriptionRef> prescriptions = const {},
}) async {
  final sources = entry.tapSources;
  if (sources.isEmpty) return;
  if (sources.length == 1) {
    _TimelineEventSheet.show(
      context,
      sources.first,
      pregnancySnapshot: pregnancySnapshot,
      prescription: _prescriptionForAssessment(sources.first, prescriptions),
    );
    return;
  }

  // Row labels come straight from each assessment's own type + time, not
  // from splitting entry.title -- that title's own parts are deduplicated
  // when two same-day assessments share a display name (e.g. two Eye Care
  // visits), so titleParts.length can be shorter than sources.length, and
  // zipping them by index silently mislabels or blanks out later rows.
  final chosen = await showModalBottomSheet<MemberAssessment>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(ctx).size.height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Text(
                PatientDetailStrings.assessmentsThisVisit,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: sources.length,
                itemBuilder: (context, i) {
                  final a = sources[i];
                  final label = ProgrammeLabels.of(Programme.fromString(a.type));
                  return ListTile(
                    title: Text(
                      '$label — ${DateFormat.jm().format(a.date)}',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded, size: 20),
                    onTap: () => Navigator.of(ctx).pop(a),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    ),
  );
  if (chosen == null || !context.mounted) return;
  _TimelineEventSheet.show(
    context,
    chosen,
    pregnancySnapshot: pregnancySnapshot,
    // Resolved from `chosen` specifically -- a multi-source day can fold
    // together visits that are NOT the same encounter, so only the one the
    // SK actually picked should ever show a prescription, never whichever
    // sibling visit that day happened to have one.
    prescription: _prescriptionForAssessment(chosen, prescriptions),
  );
}

void _openPrescriptionDocument(
  BuildContext context, {
  required String title,
  required Uint8List bytes,
}) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(
        settings: const RouteSettings(name: AnalyticsScreen.pdfViewer),
        builder: (_) => PdfViewerScreen(title: title, bytes: bytes)),
  );
}

/// Fetches a historical call's prescription/invoice live, on tap -- same
/// idiom as [DocumentDownloadButton] (used for this same document in
/// `TeleconsultCallDetailScreen`), reused here for the timeline icon's
/// tap-to-view where a button widget doesn't fit the UI. Prescription is
/// preferred over invoice when a call happens to have both, matching the
/// icon's own tooltip preference.
Future<void> _fetchAndOpenRemoteDocument(
  BuildContext context,
  CallLogHistoryRow remote,
) async {
  final docType = remote.hasPrescription ? 'prescription' : 'invoice';
  final title = remote.hasPrescription
      ? TeleconsultStrings.viewPrescription
      : TeleconsultStrings.viewInvoice;
  try {
    final client = buildShukheeClient(context);
    final result = await client.downloadDocument(callLog: remote.id, docType: docType);
    if (!context.mounted) return;
    _openPrescriptionDocument(
      context,
      title: title,
      bytes: Uint8List.fromList(result.bytes),
    );
  } catch (_) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(TeleconsultStrings.documentOpenFailed)),
    );
  }
}

// ─── Timeline Event Sheet ──────────────────────────────────────────────────

/// Bottom sheet expanding a care-thread timeline event into full clinical detail.
/// Unpacks the rawJson envelope via [normalizeAssessmentRaw] to surface clinical fields.
class _TimelineEventSheet extends StatelessWidget {
  const _TimelineEventSheet({
    required this.assessment,
    this.pregnancySnapshot,
    this.prescription,
  });

  final MemberAssessment assessment;
  final PregnancySnapshotRow? pregnancySnapshot;

  /// This visit's saved teleconsult prescription/invoice, if any -- local
  /// bytes (see `TeleconsultScreen._savePrescriptionToVisit`) and/or a durable
  /// remote link (see `_CombinedTimelineState._loadPrescriptions`).
  final _PrescriptionRef? prescription;

  static void show(
    BuildContext context,
    MemberAssessment assessment, {
    PregnancySnapshotRow? pregnancySnapshot,
    _PrescriptionRef? prescription,
    String source = AnalyticsValue.timeline,
  }) {
    // GA (LEAP-152): which programme's visit was opened — no ids or values.
    Analytics.screen(AnalyticsScreen.visitDetails);
    Analytics.event(AnalyticsEvent.visitDetailsViewed, {
      AnalyticsParam.source: source,
      AnalyticsParam.programme: Programme.fromString(assessment.type).name,
    });
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => _TimelineEventSheet(
        assessment: assessment,
        pregnancySnapshot: pregnancySnapshot,
        prescription: prescription,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sw = Stopwatch()..start();
    final raw = _normalizeRaw(assessment.rawJson);
    final dateFormat = AppDateFormat.dayMonthNameYearTimeFmt;
    final progColors = Theme.of(context).extension<ProgrammeColors>()!;
    final prog = Programme.fromString(assessment.type);
    final typeColor = progColors.of(prog);

    final entries = <MapEntry<String, String>>[];
    final snap = pregnancySnapshot;
    // [valueMapper] localizes coded values (e.g. referralStatus 'Referred').
    void addIfPresent(String key, String label,
        {String Function(String)? valueMapper}) {
      final v = _rawStr(raw[key]);
      if (v != null && v.isNotEmpty) {
        entries.add(MapEntry(label, valueMapper?.call(v) ?? v));
      }
    }

    // Assessment history summaries carry only a subset of what the SK
    // captured, so for obstetric answers the pregnancy snapshot is often the
    // only surviving copy. Payload still wins when it has the field.
    void addWithFallback(String key, String label, Object? fallback) {
      final v = _rawStr(raw[key]) ?? _rawStr(fallback);
      if (v != null && v.isNotEmpty) {
        entries.add(MapEntry(label, v));
      }
    }

    void addSnapshotList(String? encoded, String label) {
      final decoded = PregnancySnapshotRow.decodeJsonList(encoded);
      if (decoded == null || decoded.isEmpty) return;
      entries.add(MapEntry(label, decoded.join(', ')));
    }

    void addSnapshotDate(int? millis, String label) {
      if (millis == null) return;
      entries.add(MapEntry(
        label,
        AppDateFormat.dayMonthYearFmt
            .format(DateTime.fromMillisecondsSinceEpoch(millis)),
      ));
    }

    // ── PW registration dating (LMP stored; EDD/GA derived) ────────────────
    // Prefer assessment payload; fall back to pregnancy snapshot when the
    // history summary omitted LMP (common after sync).
    var lmpDate = _parseFlexibleDate(
      raw['lmp'] ??
          raw['lmpDate'] ??
          raw['lastMenstrualPeriod'] ??
          raw['lastMenstrualPeriodDate'],
    );
    var eddDate = _parseFlexibleDate(
      raw['edd'] ?? raw['eddDate'] ?? raw['estimatedDeliveryDate'],
    );
    if (lmpDate == null && snap?.lmpDate != null) {
      lmpDate = DateTime.fromMillisecondsSinceEpoch(snap!.lmpDate!);
    }
    if (eddDate == null && snap?.eddDate != null) {
      eddDate = DateTime.fromMillisecondsSinceEpoch(snap!.eddDate!);
    }
    if (lmpDate == null && eddDate != null) {
      lmpDate = eddDate.subtract(const Duration(days: 280));
    }
    if (lmpDate != null) {
      final shortDate = AppDateFormat.dayMonthYearFmt;
      entries.add(MapEntry(PatientDetailStrings.lmp, shortDate.format(lmpDate)));
      eddDate ??= lmpDate.add(const Duration(days: 280));
      entries.add(MapEntry(PatientDetailStrings.edd, shortDate.format(eddDate)));
      final totalDays = DateTime.now().difference(lmpDate).inDays;
      if (totalDays >= 0) {
        final weeks = totalDays ~/ 7;
        final days = totalDays % 7;
        entries.add(MapEntry(
          PatientDetailStrings.gestationalAge,
          days > 0
              ? PatientDetailStrings.gestationalWeeksDays(
                  '$weeks', '$days', oneDay: days == 1)
              : PatientDetailStrings.gestationalWeeksOnly(
                  '$weeks', oneWeek: weeks == 1),
        ));
      }
    } else if (prog == Programme.pw) {
      debugPrint(
        '[PW Sheet] LMP missing — rawKeys=${raw.keys.toList()} '
        'snapLmp=${snap?.lmpDate} snapEdd=${snap?.eddDate}',
      );
    }

    // ── Vitals (all programmes) ────────────────────────────────────────────
    addIfPresent('bp', PatientDetailStrings.bp);
    addIfPresent('bg', PatientDetailStrings.bloodGlucose);
    addIfPresent(
      'bgType',
      PatientDetailStrings.glucoseType,
      valueMapper: ClinicalStatusStrings.label,
    );
    addIfPresent('bmi', PatientDetailStrings.bmi);
    addIfPresent('cvdRisk', PatientDetailStrings.cvdRisk);
    addIfPresent('weight', PatientDetailStrings.weightKg);
    addIfPresent('height', PatientDetailStrings.heightCm);

    // ── NCD ────────────────────────────────────────────────────────────────
    addIfPresent(
      'confirmDiagnosis',
      PatientDetailStrings.diagnosis,
      valueMapper: ClinicalStatusStrings.labelDiagnosis,
    );
    addIfPresent(
      'ncdSymptoms',
      PatientDetailStrings.symptoms,
      valueMapper: (v) => fieldOptionDisplayLabel('ncdSymptoms', v),
    );
    addIfPresent(
      'ncdSymptomsMedication',
      PatientDetailStrings.takingMedication,
      valueMapper: ClinicalStatusStrings.label,
    );
    addIfPresent(
      'heartAttack',
      PatientDetailStrings.heartAttackHistory,
      valueMapper: ClinicalStatusStrings.label,
    );
    addIfPresent(
      'stroke',
      PatientDetailStrings.strokeHistory,
      valueMapper: ClinicalStatusStrings.label,
    );
    addIfPresent(
      'kidneyDisease',
      PatientDetailStrings.kidneyDisease,
      valueMapper: ClinicalStatusStrings.label,
    );
    addIfPresent(
      'copd',
      PatientDetailStrings.copd,
      valueMapper: ClinicalStatusStrings.label,
    );
    addIfPresent(
      'referralFacilityType',
      PatientDetailStrings.referredTo,
      valueMapper: RmnchReferralFacility.resolveReferredToLabel,
    );

    // ── ANC / PW obstetric ─────────────────────────────────────────────────
    addIfPresent('hemoglobin', PatientDetailStrings.hb);
    addIfPresent('fundalHeight', PatientDetailStrings.fundalHeight);
    addWithFallback('gravida', PatientDetailStrings.gravida, snap?.gravida);
    addWithFallback('parity', PatientDetailStrings.parity, snap?.parity);
    addWithFallback(
      'livingChildren',
      PatientDetailStrings.livingChildren,
      snap?.livingChildren,
    );
    // Pregnancy test is a PW-form field (GA ≤ 16 weeks) — not ANC/PNC.
    if (prog == Programme.pw) {
      addWithFallback(
        'pregnancyTest',
        PatientDetailStrings.pregnancyTest,
        snap?.pregnancyTest,
      );
    }
    // ageOfLastChild is stored as DOB on the wire — show formatted if parseable.
    final ageOfLastChild = _parseFlexibleDate(
      raw['ageOfLastChild'] ?? snap?.ageOfLastChild,
    );
    if (ageOfLastChild != null) {
      entries.add(MapEntry(
        PatientDetailStrings.ageOfLastChildDob,
        AppDateFormat.dayMonthYearFmt.format(ageOfLastChild),
      ));
    } else {
      addWithFallback(
        'ageOfLastChild',
        PatientDetailStrings.ageOfLastChild,
        snap?.ageOfLastChild,
      );
    }
    // Visit counters belong on the visit that produced them, not PW registration
    // (snapshot often holds 0 / a later count from a different encounter).
    if (prog == Programme.anc) {
      addWithFallback(
        'ancVisitNumber',
        PatientDetailStrings.ancVisitNo,
        snap?.ancVisitNo,
      );
    }
    // Spice "English::Bengali" labels: the app language's half each.
    // Urgent and non-urgent stay apart, as Spice shows them.
    final highRisk = AncSpiceLabels.highRiskText(raw['highRiskPregnantWoman']);
    final gaps = AncSpiceLabels.displayText(raw['gapsInAnc']);
    for (final (label, text) in [
      (PatientDetailStrings.emergencyReferral, highRisk.urgent),
      (PatientDetailStrings.nonEmergencyReferral, highRisk.nonUrgent),
      (PatientDetailStrings.ancGaps, gaps),
    ]) {
      if (text != null) entries.add(MapEntry(label, text));
    }
    addIfPresent('dangerSignsDuringPregnancy', PatientDetailStrings.dangerSigns);
    addIfPresent(
      'referralFacility',
      PatientDetailStrings.referredTo,
      valueMapper: RmnchReferralFacility.resolveReferredToLabel,
    );
    addIfPresent('followUpVisit', PatientDetailStrings.followUpVisit);

    // ── PNC ────────────────────────────────────────────────────────────────
    if (prog == Programme.pnc) {
      addWithFallback(
        'pncVisitNumber',
        PatientDetailStrings.pncVisitNo,
        snap?.pncVisitNo,
      );
    }
    addIfPresent(
      'modeOfDelivery',
      PatientDetailStrings.modeOfDelivery,
      valueMapper: (v) => fieldOptionDisplayLabel('modeOfDelivery', v),
    );
    addIfPresent(
      'anyComplicationsDuringDelivery',
      PatientDetailStrings.complications,
      valueMapper: (v) =>
          fieldOptionDisplayLabel('anyComplicationsDuringDelivery', v),
    );
    addIfPresent(
      'complicationsDuringDelivery',
      PatientDetailStrings.complicationDetails,
      valueMapper: (v) =>
          fieldOptionDisplayLabel('complicationsDuringDelivery', v),
    );
    addIfPresent(
      'numberOfLivingChildren',
      PatientDetailStrings.livingChildren,
    );
    addIfPresent('motherCare', PatientDetailStrings.postnatalCare);
    addIfPresent('newbornCare', PatientDetailStrings.newbornCare);

    // ── Snapshot-only obstetric detail (programme-scoped) ──────────────────
    // These columns are written by ANC / outcome flows, not PW registration.
    // Dumping them on every maternal sheet made PW look like it captured
    // answers the SK never saw.
    if (snap != null && prog == Programme.anc) {
      addSnapshotList(
        snap.previousPregnancyComplications,
        PatientDetailStrings.previousComplications,
      );
      final existingIllness =
          AncExistingIllness.formatExistingIllnessList(snap.existingIllness);
      if (existingIllness.isNotEmpty) {
        entries.add(
          MapEntry(PatientDetailStrings.existingIllness, existingIllness),
        );
      }
      final onTreatment =
          AncExistingIllness.formatOnTreatmentList(snap.onTreatment);
      if (onTreatment.isNotEmpty) {
        entries.add(MapEntry(PatientDetailStrings.onTreatment, onTreatment));
      }
      if (snap.ttTdCompleted?.isNotEmpty == true) {
        entries.add(MapEntry(
          PatientDetailStrings.ttTdCompleted,
          ClinicalStatusStrings.label(snap.ttTdCompleted!),
        ));
      }
      if (snap.facilityIdentifiedForDelivery?.isNotEmpty == true) {
        entries.add(MapEntry(
          PatientDetailStrings.deliveryFacility,
          DeliveryFacilityType.labelOfId(snap.facilityIdentifiedForDelivery!),
        ));
      }
      if (snap.ancWeight != null) {
        entries.add(MapEntry(
          PatientDetailStrings.lastAncWeightKg,
          '${snap.ancWeight}',
        ));
      }
      addSnapshotDate(snap.lastAncVisitDateMs, PatientDetailStrings.lastAncVisit);
    }
    if (snap != null && prog == Programme.pnc) {
      addSnapshotDate(
        snap.deliveryDateMillis,
        PatientDetailStrings.deliveryDate,
      );
    }

    // ── TB ─────────────────────────────────────────────────────────────────
    addIfPresent('has_cough', PatientDetailStrings.cough);
    addIfPresent('had_tb_before', PatientDetailStrings.coughOver2Weeks);
    addIfPresent('has_night_sweats', PatientDetailStrings.nightSweats);
    addIfPresent('has_fever', PatientDetailStrings.fever);
    addIfPresent('has_weight_loss', PatientDetailStrings.weightLoss);

    // ── IMCI / childhood ──────────────────────────────────────────────────
    addIfPresent('anyIllness', PatientDetailStrings.illnessComplication);
    addIfPresent('childIllnessType', PatientDetailStrings.complicationType);
    addIfPresent('receivedVaccine', PatientDetailStrings.vaccinesReceived);
    addIfPresent('childBreastFeeding', PatientDetailStrings.breastfeeding);
    addIfPresent('dewormingMedicine', PatientDetailStrings.deworming);
    addIfPresent('childReferral', PatientDetailStrings.referralMade);
    addIfPresent('childReferralFacilityType', PatientDetailStrings.referTo);

    // ── Eye care / cataract ───────────────────────────────────────────────
    addIfPresent('eyeTestOutcome', PatientDetailStrings.eyeTestOutcome);
    addIfPresent('eyeDisease', PatientDetailStrings.eyeDisease);
    addIfPresent('glassPower', PatientDetailStrings.glassPower);
    addIfPresent('haveTheGlassesBeenSold', PatientDetailStrings.glassesSold);
    addIfPresent('typeOfGlass', PatientDetailStrings.glassType);
    addIfPresent('typeOfFrame', PatientDetailStrings.frameType);
    addIfPresent('firstTimeUser', PatientDetailStrings.firstTimeUser);
    addIfPresent('referPlace', PatientDetailStrings.referTo);
    addIfPresent(
      'patientReferredForOperation',
      PatientDetailStrings.referredForOperation,
    );
    addIfPresent('operationName', PatientDetailStrings.operation);
    addIfPresent(
      'pseudophakiaPostCataractSurgery',
      PatientDetailStrings.postSurgeryStatus,
    );
    addIfPresent(
      'ncdServiceProvided',
      PatientDetailStrings.ncdServiceProvided,
    );

    // ── FP ─────────────────────────────────────────────────────────────────
    addIfPresent('familyPlanningMethods', PatientDetailStrings.fpMethod);
    addIfPresent(
      'desireForChildrenInFuture',
      PatientDetailStrings.desireForChildren,
    );

    // ── Referral (programmes that surface referral status in history) ─────
    if (_shouldShowReferralStatus(prog)) {
      addIfPresent('referralStatus', PatientDetailStrings.referralStatus,
          valueMapper: ClinicalStatusStrings.label);
      // Humanize referral reason codes (JSON array or comma list → readable labels)
      final reasonRaw = raw['referralReason'] ??
          raw['referredReasons'] ??
          assessment.notes;
      final reasonTokens = parseReferralReasonTokens(reasonRaw);
      if (reasonTokens.isNotEmpty) {
        final humanized = reasonTokens
            .map(_shortReasonLabel)
            .where((r) => r.isNotEmpty)
            .join(', ');
        if (humanized.isNotEmpty) {
          entries.add(MapEntry(PatientDetailStrings.referralReason, humanized));
        }
      }
    }

    // ── customStatus — only if distinct from referralStatus (avoid duplicate) ──
    final cs = raw['customStatus'];
    if (cs is List && cs.isNotEmpty) {
      // Codes like HIGH_RISK_PW / UNCONTROLLED_BP were rendered verbatim.
      final joined = ClinicalStatusStrings.labelAll(
          cs.map((e) => e.toString()));
      final rawJoined = cs.map((e) => e.toString()).join(', ');
      final refStatus = (raw['referralStatus']?.toString() ?? assessment.status ?? '').toLowerCase();
      // Compare on the raw codes, not the localized text — the dedupe must not
      // change behaviour with the language.
      if (joined.isNotEmpty && rawJoined.toLowerCase() != refStatus) {
        entries.add(MapEntry(PatientDetailStrings.status, joined));
      }
    }

    final sheetTitle = prog == Programme.pw
        ? PatientProfileStrings.pregnancyRegistrationCategory
        : ProgrammeLabels.forServiceKind(assessment.type);
    final sheetHeading = assessment.visitNumber != null
        ? '$sheetTitle — ${PatientContextStrings.visitNumberLabel(assessment.visitNumber!)}'
        : sheetTitle;

    final result = DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.92,
      minChildSize: 0.4,
      builder: (_, scrollCtrl) => Column(
        children: [
          Container(
            width: 40,
            height: 4,
            margin: const EdgeInsets.only(top: 12, bottom: 8),
            decoration: BoxDecoration(
              color: AppColors.border,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(color: typeColor, shape: BoxShape.circle),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    sheetHeading,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: typeColor,
                    ),
                  ),
                ),
                if (assessment.status != null &&
                    _shouldShowReferralStatus(prog) &&
                    _isClinicalReferralStatus(assessment.status))
                  _StatusChip(status: assessment.status!),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                dateFormat.format(assessment.date),
                style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
              ),
            ),
          ),
          const SizedBox(height: 12),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              controller: scrollCtrl,
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
              children: [
                if (entries.isEmpty)
                  Text(
                    PatientProfileStrings.noVitalsYet,
                    style: const TextStyle(
                      fontSize: 13,
                      color: AppColors.textMuted,
                      fontStyle: FontStyle.italic,
                    ),
                  )
                else
                  ...entries.map(
                    (e) => Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 140,
                            child: Text(
                              e.key,
                              style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
                            ),
                          ),
                          Expanded(
                            child: Text(
                              e.value,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (assessment.notes != null && assessment.notes!.isNotEmpty) ...[
                  const Divider(height: 24),
                  Text(
                    PatientProfileStrings.notesLabel,
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.textMid),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    () {
                      final localized = parseReferralReasonTokens(assessment.notes)
                          .map(localizeReferralReasonPhrase)
                          .where((s) => s.isNotEmpty)
                          .join(', ');
                      return localized.isNotEmpty
                          ? localized
                          : assessment.notes!;
                    }(),
                    style: const TextStyle(fontSize: 13, color: AppColors.textPrimary, height: 1.5),
                  ),
                ],
                if (prescription != null && prescription!.hasAnyDocument) ...[
                  const Divider(height: 24),
                  Text(
                    TeleconsultStrings.prescriptionTitle,
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.textMid),
                  ),
                  if (prescription!.doctorName != null && prescription!.doctorName!.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      TeleconsultStrings.doctorNameOnly(prescription!.doctorName!),
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textPrimary),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Builder(builder: (context) {
                    final local = prescription!.local;
                    final remote = prescription!.remote;
                    // Local (already-downloaded) bytes win when present -- no
                    // network call needed. Otherwise fall back to a live fetch
                    // from the durable remote link (see
                    // `_fetchAndOpenRemoteDocument`/`DocumentDownloadButton`'s
                    // same idiom in `TeleconsultCallDetailScreen`).
                    final needsRemoteClient = (local?.prescriptionBytes == null &&
                            remote?.hasPrescription == true) ||
                        (local?.invoiceBytes == null && remote?.hasInvoice == true);
                    final client = needsRemoteClient ? buildShukheeClient(context) : null;
                    return Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        if (local?.prescriptionBytes != null)
                          OutlinedButton.icon(
                            onPressed: () => _openPrescriptionDocument(
                              context,
                              title: TeleconsultStrings.viewPrescription,
                              bytes: local!.prescriptionBytes!,
                            ),
                            icon: const Icon(Icons.description_outlined, size: 16),
                            label: Text(TeleconsultStrings.viewPrescription),
                          )
                        else if (remote?.hasPrescription == true)
                          DocumentDownloadButton(
                            client: client!,
                            callLog: remote!.id,
                            docType: 'prescription',
                            title: TeleconsultStrings.viewPrescription,
                            buttonLabel: TeleconsultStrings.viewPrescription,
                            icon: Icons.description_outlined,
                          ),
                        if (local?.invoiceBytes != null)
                          OutlinedButton.icon(
                            onPressed: () => _openPrescriptionDocument(
                              context,
                              title: TeleconsultStrings.viewInvoice,
                              bytes: local!.invoiceBytes!,
                            ),
                            icon: const Icon(Icons.receipt_long_outlined, size: 16),
                            label: Text(TeleconsultStrings.viewInvoice),
                          )
                        else if (remote?.hasInvoice == true)
                          DocumentDownloadButton(
                            client: client!,
                            callLog: remote!.id,
                            docType: 'invoice',
                            title: TeleconsultStrings.viewInvoice,
                            buttonLabel: TeleconsultStrings.viewInvoice,
                            icon: Icons.receipt_long_outlined,
                          ),
                      ],
                    );
                  }),
                ],
              ],
            ),
          ),
        ],
      ),
    );
    debugPrint('⏱ [PatientContext] _TimelineEventSheet build in ${sw.elapsedMilliseconds}ms'
        ' type=${assessment.type} fields=${entries.length}');
    return result;
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Patient Profile Card — collapsible demographic card. Shows identity,
// location, contact, care-team, and household-role fields sourced from
// HouseholdMemberEntity (Android-parity: matches HouseholdMemberEntity.kt).
// ─────────────────────────────────────────────────────────────────────────────

class _PatientProfileCard extends StatefulWidget {
  const _PatientProfileCard({required this.data});
  final PatientOrMemberData data;

  @override
  State<_PatientProfileCard> createState() => _PatientProfileCardState();
}

class _PatientProfileCardState extends State<_PatientProfileCard> {
  bool _expanded = false;

  Future<void> _openContact() async {
    debugPrint('[_PatientProfileCardState] _openContact');
    if (!mounted) return;
    await showContactSheet(context, widget.data);
  }

  Future<void> _openMaps(String place) async {
    debugPrint('[_PatientProfileCardState] _openMaps place=${place}');
    final uri = Uri.parse(
        'https://www.google.com/maps/search/?api=1&query=${Uri.encodeComponent(place.trim())}');
    try {
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication) && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(PatientProfileStrings.mapsOpenFailed)),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(PatientProfileStrings.mapsOpenFailed)),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.data;
    final scheme = Theme.of(context).colorScheme;

    Widget buildRow(String label, String? value,
        {IconData? icon, VoidCallback? onTap}) {
      if (value == null || value.isEmpty) return const SizedBox.shrink();
      final row = Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 130,
              child: Row(
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 14, color: AppColors.textMuted),
                    const SizedBox(width: 4),
                  ],
                  Expanded(
                    child: Text(
                      label,
                      style: const TextStyle(fontSize: 13, color: AppColors.textMuted),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Text(
                value,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
            if (onTap != null)
              const Icon(Icons.chevron_right, size: 16, color: AppColors.textMuted),
          ],
        ),
      );
      if (onTap != null) {
        return GestureDetector(onTap: onTap, child: row);
      }
      return row;
    }

    Widget buildSection(String title, List<Widget> rows) {
      final visible = rows.whereType<Padding>().isNotEmpty ||
          rows.any((w) => w is! SizedBox);
      if (!visible) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 4),
            child: Text(
              title,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: AppColors.navy,
                letterSpacing: 0.6,
              ),
            ),
          ),
          ...rows,
        ],
      );
    }

    String? formatGps() {
      final lat = d.latitude;
      final lon = d.longitude;
      if (lat == null || lon == null) return null;
      return '${lat.toStringAsFixed(5)}, ${lon.toStringAsFixed(5)}';
    }

    String? boolLabel(bool v) => v ? PatientProfileStrings.yes : null;

    final collapsed = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (d.nationalId != null)
          buildRow(PatientProfileStrings.labelNid, d.nationalId,
              icon: Icons.badge_outlined,
              onTap: () => setState(() => _expanded = true)),
        if (d.dateOfBirth != null)
          buildRow(PatientProfileStrings.labelDob, _formatDob(d.dateOfBirth),
              icon: Icons.cake_outlined),
        if (d.phoneNumber != null)
          buildRow(PatientProfileStrings.labelPhone, d.phoneNumber,
              icon: Icons.phone_outlined,
              onTap: _openContact),
        if (d.villageName != null)
          buildRow(PatientProfileStrings.labelVillage, d.villageName,
              icon: Icons.location_on_outlined,
              onTap: () => _openMaps(d.villageName!)),
      ],
    );

    final full = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        buildSection(PatientProfileStrings.sectionIdentity, [
          buildRow(PatientProfileStrings.labelNid, d.nationalId,
              icon: Icons.badge_outlined),
          buildRow(PatientProfileStrings.labelGender, d.gender,
              icon: Icons.person_outline),
          buildRow(PatientProfileStrings.labelDob, _formatDob(d.dateOfBirth),
              icon: Icons.cake_outlined),
          buildRow(PatientProfileStrings.labelIdType, d.idType),
          buildRow(PatientProfileStrings.labelMaritalStatus, d.maritalStatus),
          buildRow(PatientProfileStrings.labelDisability, d.disability),
          buildRow(PatientProfileStrings.labelIsPregnant,
              d.isPregnant ? PatientProfileStrings.yes : null,
              icon: Icons.pregnant_woman),
        ]),
        buildSection(PatientProfileStrings.sectionLocation, [
          buildRow(PatientProfileStrings.labelVillage, d.villageName,
              icon: Icons.location_on_outlined,
              onTap: d.villageName != null ? () => _openMaps(d.villageName!) : null),
          buildRow(PatientProfileStrings.labelGps, formatGps(),
              icon: Icons.gps_fixed),
        ]),
        buildSection(PatientProfileStrings.sectionContact, [
          buildRow(PatientProfileStrings.labelPhone, d.phoneNumber,
              icon: Icons.phone_outlined,
              onTap: _openContact),
        ]),
        buildSection(PatientProfileStrings.sectionCareTeam, [
          buildRow(PatientProfileStrings.labelSk, d.shasthyaShebikaId,
              icon: Icons.health_and_safety_outlined),
          buildRow(PatientProfileStrings.labelGuardian, d.guardianId),
          buildRow(PatientProfileStrings.labelMother, d.motherReferenceId),
        ]),
        buildSection(PatientProfileStrings.sectionHousehold, [
          buildRow(PatientProfileStrings.labelIsHouseholdHead,
              boolLabel(d.isHouseholdHead),
              icon: Icons.house_outlined),
        ]),
      ],
    );

    final vitals = _parseVitals();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          decoration: BoxDecoration(
            color: AppColors.cardSurface,
            borderRadius: BorderRadius.circular(14),
            boxShadow: AppShadows.householdCard,
          ),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.person_pin_outlined, color: AppColors.navy, size: 20),
                  const SizedBox(width: 8),
                  Text(
                    PatientProfileStrings.profileTitle,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const Spacer(),
                  TextButton(
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () => setState(() => _expanded = !_expanded),
                    child: Text(
                      _expanded
                          ? PatientProfileStrings.hide
                          : PatientProfileStrings.showMore,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              _expanded ? full : collapsed,
            ],
          ),
        ),
        const SizedBox(height: 10),
        if (d.programmes.isEmpty)
          _NoServicesCard(
            patientId: d.patientId ?? '',
            patientName: d.name,
            patientAge: d.age,
            patientGender: d.gender,
            householdId: d.householdId,
            villageId: d.villageId,
            memberId: d.memberId,
            householdMemberLocalId: int.tryParse(d.localPatient?.patient.id ?? ''),
            isDeceased: d.isDeceased,
          )
        else
          Container(
            decoration: BoxDecoration(
              color: AppColors.cardSurface,
              borderRadius: BorderRadius.circular(14),
              boxShadow: AppShadows.householdCard,
            ),
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.medical_services_outlined,
                        size: 16, color: AppColors.navy),
                    const SizedBox(width: 6),
                    Text(
                      PatientProfileStrings.servicesProvidedTitle,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const Spacer(),
                    GestureDetector(
                      onTap: () {
                        context.push(
                          '/patients/${d.patientId ?? ''}/enroll',
                          extra: <String, dynamic>{
                            'patientName': d.name,
                            'patientAge': d.age,
                            'patientGender': d.gender,
                            'villageName': d.villageName,
                            'existingProgrammes': d.programmes,
                          },
                        );
                      },
                      child: Text(
                        PatientDetailStrings.editPlus,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: AppColors.navy,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: d.programmes.map((p) {
                    final label = p.wireTag.toUpperCase();
                    return Chip(
                      label: Text(
                        label,
                        style: const TextStyle(
                            fontSize: 11, fontWeight: FontWeight.w700),
                      ),
                      backgroundColor: scheme.primaryContainer,
                      labelStyle: TextStyle(color: scheme.onPrimaryContainer),
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
        // ── Scheduling / Next Due ─────────────────────────────────────────
        if (d.localPatient?.patient.nextDueAt != null ||
            d.localPatient?.patient.lastVisitAt != null) ...[
          const SizedBox(height: 10),
          _buildNextDueCard(scheme),
        ],

        // ── Last Vitals ───────────────────────────────────────────────────
        if (vitals != null) ...[
          const SizedBox(height: 10),
          _buildVitalsCard(context, scheme, vitals),
        ],
      ],
    );
  }

  // ── Next Due / Overdue ─────────────────────────────────────────────────────

  Widget _buildNextDueCard(ColorScheme scheme) {
    final lastMs = widget.data.localPatient?.patient.lastVisitAt;
    final nextMs = widget.data.localPatient?.patient.nextDueAt;
    if (lastMs == null && nextMs == null) return const SizedBox.shrink();

    final now = DateTime.now();
    final lastDate = lastMs != null ? DateTime.fromMillisecondsSinceEpoch(lastMs) : null;
    final nextDate = nextMs != null ? DateTime.fromMillisecondsSinceEpoch(nextMs) : null;

    // Compare calendar dates only — wall-clock difference truncates (e.g.
    // next due midnight tomorrow vs evening today ⇒ 0 days, not 1).
    final daysToDue =
        nextDate == null ? null : CalendarDay.daysBetween(now, nextDate);
    final isOverdue = daysToDue != null && daysToDue < 0;
    final overdueDays = (daysToDue != null && daysToDue < 0) ? -daysToDue : 0;
    final dueSoonDays = (daysToDue != null && daysToDue >= 0) ? daysToDue : null;

    Color headerColor = scheme.primary;
    if (isOverdue) headerColor = AppColors.statusCritical;
    else if (dueSoonDays != null && dueSoonDays <= 7) headerColor = AppColors.statusWarning;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.event_outlined, size: 16, color: headerColor),
                const SizedBox(width: 6),
                Text(PatientProfileStrings.schedulingSectionTitle,
                    style: Theme.of(context)
                        .textTheme
                        .titleSmall
                        ?.copyWith(fontWeight: FontWeight.w700)),
                const Spacer(),
                if (isOverdue)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: AppColors.statusCriticalSurface,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      PatientProfileStrings.overdueByDaysBadge(overdueDays),
                      style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: AppColors.statusCriticalText),
                    ),
                  )
                else if (dueSoonDays != null && dueSoonDays <= 7)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: AppColors.statusWarningSurface,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      PatientProfileStrings.dueSoonBadge(dueSoonDays),
                      style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: AppColors.statusWarningText),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            if (lastDate != null)
              _scheduleRow(
                PatientDetailStrings.lastVisit,
                AppDateFormat.dayMonthYearPaddedFmt.format(lastDate),
                scheme,
              ),
            if (nextDate != null)
              _scheduleRow(
                PatientDetailStrings.nextDue,
                AppDateFormat.dayMonthYearPaddedFmt.format(nextDate),
                scheme,
                valueColor: isOverdue ? AppColors.statusCritical : null,
              ),
          ],
        ),
      ),
    );
  }

  Widget _scheduleRow(String label, String value, ColorScheme scheme,
      {Color? valueColor}) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          SizedBox(
            width: 90,
            child: Text(label,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          ),
          Text(value,
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: valueColor ?? scheme.onSurface)),
        ],
      ),
    );
  }

  // ── Last Vitals (start of next section — visit history removed: redundant
  // with the existing "Recent visits" section lower on the screen) ───────────

  // ── Last Vitals ────────────────────────────────────────────────────────────

  _VitalsSnapshot? _parseVitals() {
    for (final a in widget.data.assessments) {
      final j = a.rawJson;
      if (j.isEmpty) continue;
      final bpLog = j['bpLog'] as Map<String, dynamic>?;
      final glucoseLog = j['glucoseLog'] as Map<String, dynamic>?;
      final phys = j['medicalHistoryPhysicalExamination'] as Map<String, dynamic>?;
      final poc = j['pointOfCareInvestigations'] as Map<String, dynamic>?;

      final bpSys = (bpLog?['avgSystolic'] as num?)?.toInt() ??
          (phys?['bloodPressureSystolic'] as num?)?.toInt();
      final bpDia = (bpLog?['avgDiastolic'] as num?)?.toInt() ??
          (phys?['bloodPressureDiastolic'] as num?)?.toInt();
      final weight = (bpLog?['weight'] as num?)?.toDouble() ??
          (phys?['weight'] as num?)?.toDouble();

      double? glucose;
      String? glucoseType;
      String? glucoseUnit;
      double? hb;

      if (glucoseLog != null) {
        glucose = (glucoseLog['glucoseValue'] as num?)?.toDouble();
        glucoseType = glucoseLog['glucoseType'] as String?;
        glucoseUnit = glucoseLog['glucoseUnit'] as String? ?? 'mmol/L';
      }
      if (poc != null) {
        // 0 means not tested: show no Hb rather than "0.0 g/dL" in red.
        hb = measuredHemoglobin(poc['hemoglobin']);
        glucose ??= (poc['bloodSugarFasting'] as num?)?.toDouble();
        if (glucose != null) {
          glucoseType ??= 'fasting';
          glucoseUnit ??= 'mg/dL';
        }
      }

      if (bpSys != null || glucose != null || weight != null || hb != null) {
        return _VitalsSnapshot(
          bpSys: bpSys, bpDia: bpDia,
          glucose: glucose, glucoseType: glucoseType, glucoseUnit: glucoseUnit,
          weight: weight, hb: hb, recordedAt: a.date,
        );
      }
    }
    return null;
  }

  Widget _buildVitalsCard(BuildContext context, ColorScheme scheme, _VitalsSnapshot v) {
    final date = AppDateFormat.dayMonthYearPaddedFmt.format(v.recordedAt);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.favorite_outline_rounded, size: 16, color: scheme.primary),
                const SizedBox(width: 6),
                Text(PatientProfileStrings.lastVitalsSectionTitle,
                    style: Theme.of(context)
                        .textTheme
                        .titleSmall
                        ?.copyWith(fontWeight: FontWeight.w700)),
                const Spacer(),
                Text(PatientProfileStrings.vitalsRecordedOn(date),
                    style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
              ],
            ),
            const SizedBox(height: 10),
            if (v.bpSys != null && v.bpDia != null)
              _vitalRow(
                PatientContextStrings.bloodPressureLabel,
                '${v.bpSys}/${v.bpDia} mmHg',
                v.bpSys! >= 140 ? AppColors.statusCritical : null,
                scheme,
              ),
            if (v.glucose != null)
              _vitalRow(
                PatientContextStrings.glucoseLabel(v.glucoseType),
                '${v.glucose!.toStringAsFixed(1)} ${v.glucoseUnit ?? ''}',
                null,
                scheme,
              ),
            if (v.weight != null)
              _vitalRow(
                PatientContextStrings.weightLabel,
                '${v.weight!.toStringAsFixed(1)} kg',
                null,
                scheme,
              ),
            if (v.hb != null)
              _vitalRow(
                PatientContextStrings.haemoglobinLabel,
                '${v.hb!.toStringAsFixed(1)} g/dL',
                v.hb! < 10 ? AppColors.statusCritical : v.hb! < 11 ? AppColors.statusWarning : null,
                scheme,
              ),
          ],
        ),
      ),
    );
  }

  Widget _vitalRow(String label, String value, Color? flagColor, ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          SizedBox(
            width: 150,
            child: Text(label,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          ),
          Text(value,
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: flagColor ?? scheme.onSurface)),
          if (flagColor != null) ...[
            const SizedBox(width: 4),
            Icon(Icons.arrow_upward_rounded, size: 13, color: flagColor),
          ],
        ],
      ),
    );
  }

  static String? _formatDob(String? dob) {
    if (dob == null || dob.isEmpty) return null;
    try {
      final d = DateTime.parse(dob);
      return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
    } catch (_) {
      return dob;
    }
  }
}

class _VitalsSnapshot {
  const _VitalsSnapshot({
    this.bpSys, this.bpDia,
    this.glucose, this.glucoseType, this.glucoseUnit,
    this.weight, this.hb,
    required this.recordedAt,
  });
  final int? bpSys;
  final int? bpDia;
  final double? glucose;
  final String? glucoseType;
  final String? glucoseUnit;
  final double? weight;
  final double? hb;
  final DateTime recordedAt;
}

// ─────────────────────────────────────────────────────────────────────────────
// HTML-composition widgets for the Patient Detail screen.
// Match `Leapfrog .html` patient summary view: purple header strip, greeting
// card with bilingual prompt, AI summary card with lavender background.
// ─────────────────────────────────────────────────────────────────────────────

class _DeceasedMemberBanner extends StatelessWidget {
  const _DeceasedMemberBanner({this.deceasedReason});

  final String? deceasedReason;

  @override
  Widget build(BuildContext context) {
    final reason = deceasedReason?.trim();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: AppColors.progressTrack,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.no_accounts_outlined,
                  size: 18, color: Colors.grey.shade700),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  MemberDeceasedStrings.deceasedBanner,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Colors.grey.shade800,
                  ),
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.grey.shade500,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  MemberDeceasedStrings.deceased,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
          if (reason != null && reason.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              '${MemberDeceasedStrings.reasonForDeath}: '
              '${DeceasedReason.formatForDisplay(reason)}',
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textMuted,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _PatientDetailHeader extends StatelessWidget {
  const _PatientDetailHeader({
    required this.data,
    required this.refreshing,
    required this.onBack,
    required this.onRefresh,
  });

  final PatientOrMemberData data;
  final bool refreshing;
  final VoidCallback onBack;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    final name = data.name ?? PatientContextStrings.fallbackTitle;

    final ageLabel = _ageLabelFromDob(data.dateOfBirth, data.age);
    final genderInitial = data.gender != null && data.gender!.isNotEmpty
        ? data.gender![0].toUpperCase()
        : null;
    final ageSuffix = ageLabel != null && genderInitial != null
        ? '$ageLabel/$genderInitial'
        : ageLabel ?? genderInitial;
    final displayName = ageSuffix != null ? '$name $ageSuffix' : name;
    final subtitle = data.householdId != null
        ? (data.householdName ??
            PatientContextStrings.householdFallback(data.householdId!))
        : null;

    final chips = <_HeaderChip>[
      if (data.nationalId != null)
        _HeaderChip(Icons.badge_outlined, data.nationalId!),
      if (data.phoneNumber != null || data.householdHeadPhone != null)
        _HeaderChip(Icons.phone_outlined, data.phoneNumber ?? data.householdHeadPhone!,
            onTap: () => showContactSheet(context, data)),
      if (data.villageName != null)
        _HeaderChip(Icons.location_on_outlined, data.villageName!,
            onTap: () => _launchMaps(context, data.villageName!)),
      if (data.isPregnant)
        _HeaderChip(Icons.pregnant_woman, PatientContextStrings.pregnantChip),
      if (data.isDeceased)
        _HeaderChip(Icons.no_accounts_outlined, MemberDeceasedStrings.deceased),
    ];

    return Container(
      color: AppColors.navy,
      padding: EdgeInsets.fromLTRB(
        8,
        MediaQuery.of(context).padding.top + 8,
        8,
        14,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              HeaderIconButton(
                icon: Icons.arrow_back,
                tooltip: PatientContextStrings.backToWorklist,
                onTap: onBack,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (subtitle != null)
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              HeaderIconButton(
                icon: Icons.cloud_download_outlined,
                tooltip: PatientContextStrings.refresh,
                onTap: onRefresh,
                child: refreshing
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : null,
              ),
            ],
          ),
          if (chips.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: chips
                    .map(
                      (c) => _buildHeaderChip(context, c),
                    )
                    .toList(),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildHeaderChip(BuildContext context, _HeaderChip c) {
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: c.onTap != null ? 0.22 : 0.15),
        borderRadius: BorderRadius.circular(12),
        border: c.onTap != null
            ? Border.all(color: Colors.white.withValues(alpha: 0.35), width: 0.8)
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(c.icon, size: 12, color: Colors.white70),
          const SizedBox(width: 4),
          Text(
            c.label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
    if (c.onTap == null) return chip;
    return GestureDetector(onTap: c.onTap, child: chip);
  }

  static Future<void> _launchMaps(BuildContext context, String place) async {
    final uri = Uri.parse(
        'https://www.google.com/maps/search/?api=1&query=${Uri.encodeComponent(place.trim())}');
    try {
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication) &&
          context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(PatientProfileStrings.mapsOpenFailed)),
        );
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(PatientProfileStrings.mapsOpenFailed)),
        );
      }
    }
  }

  /// Compact age for the header chip: `4m` under 24 months, else years.
  /// Matches household list / visit-header shorthand (not "4 months").
  static String? _ageLabelFromDob(String? dob, int? ageYears) =>
      EnrollmentAge.compactChipLabel(dob, fallbackYears: ageYears);
}

class _HeaderChip {
  const _HeaderChip(this.icon, this.label, {this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
}


/// Horizontal chip strip showing other members of the same household.
/// Hidden when the household has only the current patient.
/// Per spec Phase 5: Household clustering = info chip strip on patient
/// detail screen, not main-list reorder.
class _SameHouseholdStrip extends StatelessWidget {
  const _SameHouseholdStrip({
    required this.currentPatientId,
    required this.householdId,
  });

  final String currentPatientId;
  final String householdId;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<LeapfrogColors>()!;
    final memberDao = context.read<MemberDao>();

    return FutureBuilder<List<HouseholdMemberEntity>>(
      future: memberDao.getByHouseholdId(householdId),
      builder: (context, snap) {
        if (!snap.hasData) return const SizedBox.shrink();
        final members = snap.data!;
        // Show all household members including the current patient
        final others = members
            .where((m) => m.name != null && m.name!.isNotEmpty)
            .toList();
        if (others.isEmpty) return const SizedBox.shrink();

        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: const BoxDecoration(
            color: AppColors.cardSurface,
            border: Border(
              bottom: BorderSide(color: AppColors.border),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Make header tappable to navigate to household detail
              Semantics(
                label: PatientContextStrings.viewHouseholdDetails,
                button: true,
                child: GestureDetector(
                key: const Key('patient_household_header_tap'),
                onTap: () {
                  context.push('/patients/household/$householdId');
                },
                child: Row(
                  children: [
                    Icon(
                      Icons.home_outlined,
                      size: 14,
                      color: tokens.brandNavy,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      PatientContextStrings.sameHousehold,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: tokens.brandNavy,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.brandNavy.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '${others.length}',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: tokens.brandNavy,
                        ),
                      ),
                    ),
                    const Spacer(),
                    Icon(
                      Icons.chevron_right,
                      size: 16,
                      color: tokens.brandNavy,
                    ),
                  ],
                ),
                ),
              ),
              const SizedBox(height: 6),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: others.map((m) {
                    final name = m.name ?? PatientContextStrings.unknownMemberName;
                    final age = CalendarDay.ageFromDob(m.dob);
                    // Patient-scoped DAOs key on the national-ID-style
                    // patient_id (e.g. `0390444751459`), not the internal
                    // member.id. Push patientId when present so the
                    // detail screen + downstream repositories find rows.
                    final navId = (m.patientId != null &&
                            m.patientId!.isNotEmpty)
                        ? m.patientId!
                        : m.id;
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: _HouseholdMemberChip(
                        name: name,
                        age: age,
                        gender: m.gender,
                        isCurrent: m.id == currentPatientId ||
                            m.patientId == currentPatientId,
                        onTap: () {
                          context.push('/patients/$navId');
                        },
                      ),
                    );
                  }).toList(),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

}

/// Individual chip for a household member in the same-household strip.
class _HouseholdMemberChip extends StatelessWidget {
  const _HouseholdMemberChip({
    required this.name,
    required this.age,
    required this.onTap,
    this.gender,
    this.isCurrent = false,
  });

  final String name;
  final int? age;
  final String? gender;
  final bool isCurrent;
  final VoidCallback onTap;

  String get _label {
    final buf = StringBuffer(name);
    if (age != null) buf.write(' · ${age}y');
    if (gender != null && gender!.isNotEmpty) {
      final g = gender![0].toUpperCase();
      if (g == 'M' || g == 'F') buf.write(' · $g');
    }
    return buf.toString();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<LeapfrogColors>()!;
    final bgColor = isCurrent
        ? tokens.brandNavy.withValues(alpha: 0.18)
        : tokens.brandNavy.withValues(alpha: 0.08);
    return Semantics(
      label: PatientContextStrings.viewPatientSemantics(name, age),
      button: true,
      child: GestureDetector(
      key: const Key('patient_member_chip_tap'),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: tokens.brandNavy.withValues(alpha: isCurrent ? 0.6 : 0.3),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircleAvatar(
              radius: 10,
              backgroundColor: tokens.brandNavy.withValues(alpha: 0.15),
              child: Text(
                name.isNotEmpty ? name[0].toUpperCase() : '?',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: tokens.brandNavy,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              _label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: tokens.brandNavy,
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.chevron_right,
              size: 14,
              color: tokens.brandNavy.withValues(alpha: 0.5),
            ),
          ],
        ),
      ),
      ),
    );
  }
}

/// Banner shown when a patient has no programmes enrolled yet.
class _NoServicesCard extends StatefulWidget {
  const _NoServicesCard({
    required this.patientId,
    required this.patientName,
    this.patientAge,
    this.patientGender,
    this.householdId,
    this.villageId,
    this.memberId,
    this.householdMemberLocalId,
    this.origin,
    this.isDeceased = false,
  });

  final String patientId;
  final String? patientName;
  final int? patientAge;
  final String? patientGender;
  final String? householdId;
  final String? villageId;
  final String? memberId;
  final int? householdMemberLocalId;
  final String? origin;
  final bool isDeceased;

  @override
  State<_NoServicesCard> createState() => _NoServicesCardState();
}

class _NoServicesCardState extends State<_NoServicesCard> {
  bool _starting = false;

  Future<void> _startVisit() async {
    if (_starting || widget.isDeceased) return;
    Analytics.event(AnalyticsEvent.startVisitTapped, {
      AnalyticsParam.source: AnalyticsValue.patientProfile,
      AnalyticsParam.button: AnalyticsValue.noServicesCard,
    });
    setState(() => _starting = true);

    final controller = context.read<VisitController>();
    final result = await startOrResumeVisit(
      context,
      controller: controller,
      patientId: widget.patientId,
      programme: Programme.unknown,
      patientName: widget.patientName,
      patientAge: widget.patientAge,
      patientGender: widget.patientGender,
      householdId: widget.householdId,
    );

    if (!mounted) return;

    if (result.succeeded) {
      final encounterId = result.encounterId!;
      final originParam =
          widget.origin != null ? '?origin=${widget.origin}' : '';
      context.go(
        '/patients/visit/$encounterId/flow$originParam',
        extra: {
          'patientId': widget.patientId,
          'patientName': widget.patientName,
          'patientAge': widget.patientAge,
          'patientGender': widget.patientGender,
          'householdId': widget.householdId,
          'villageId': widget.villageId,
          'memberId': widget.memberId,
          if (widget.householdMemberLocalId != null)
            'householdMemberLocalId': widget.householdMemberLocalId,
        },
      );
    } else {
      setState(() => _starting = false);
      if (mounted && !result.messageAlreadyShown) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              controller.error ?? PatientContextStrings.startVisitFailed,
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFDF2F8),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(
                    Icons.medical_services_outlined,
                    size: 18,
                    color: Color(0xFF9D174D),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        EnrollStrings.noServicesTitle,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF111827),
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        EnrollStrings.noServicesSubtitle,
                        style: TextStyle(
                          fontSize: 12,
                          color: Color(0xFF6B7280),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed:
                    (_starting || widget.isDeceased) ? null : _startVisit,
                icon: _starting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.add, size: 18, color: Colors.white),
                label: Text(
                  widget.isDeceased
                      ? MemberDeceasedStrings.deceased
                      : _starting
                          ? PatientContextStrings.startingEllipsis
                          : EnrollStrings.addServicesCta,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFEC4899),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
