import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_sqlcipher/sqflite.dart' as sqlcipher;
import 'package:uuid/uuid.dart';

import '../debug/console_log.dart';
import 'follow_up_dao.dart';
import 'key_store.dart';

/// Local SQLite store for the offline cache (households, members, patients)
/// plus per-entity sync bookkeeping. Schema v2 added the AI Worklist tables
/// (programmes, follow_ups, immunisations, assessments) and the risk columns
/// on `patients`. Schema v3 adds the Referral SLA tables (referrals,
/// referral_status_events, notification_log) — see
/// `leapfrog-setup/designs/referral-sla-engine.md`.
///
/// The database is encrypted at rest with SQLCipher using a per-device key
/// from Android EncryptedSharedPreferences (backed by the Android Keystore).
class AppDatabase {
  AppDatabase._(this.db);

  final Database db;

  static const int schemaVersion = 68;
  static const String _fileName = 'uhis_offline.db';

  static const String tableHouseholds = 'households';
  static const String tableMembers = 'members';
  static const String tablePatients = 'patients';
  static const String tableSyncMeta = 'sync_meta';
  static const String tablePatientProgrammes = 'patient_programmes';
  static const String tableFollowUps = 'follow_ups';
  static const String tableFollowUpCalls = 'follow_up_calls';
  static const String tableImmunisations = 'immunisations';
  static const String tableAssessments = 'assessments';
  static const String tableReferrals = 'referrals';
  static const String tableReferralStatusEvents = 'referral_status_events';
  static const String tableNotificationLog = 'notification_log';
  static const String tableEncounters = 'encounters';
  static const String tableLocalAssessments = 'local_assessments';
  static const String tablePregnancySnapshot = 'patient_pregnancy_snapshot';
  static const String tablePregnancyEpisodes = 'pregnancy_episodes';
  static const String tablePregnancyDetail = 'pregnancy_detail';
  static const String tableMemberAssessmentHistory = 'member_assessment_history';
  static const String tableSsLinkedVillages = 'shasthya_shebika_linked_villages';
  static const String tableTreatmentPresence = 'patient_treatment_presence';
  static const String tableAssessmentDraft = 'assessment_draft';
  static const String tableAiSuggestions = 'ai_suggestions';
  static const String tableEvalLog = 'eval_log';
  static const String tableAiResponseCache = 'ai_response_cache';

  /// Programme guideline packs for offline NABA: one row per programme, the
  /// pack wire JSON as served. Programme content only, no patient data; in
  /// [_allTables] so it is cleared with everything else on an SK handover.
  static const String tableGuidelinePacks = 'guideline_packs';
  static const String tableCoachingModules = 'coaching_modules';
  static const String tableCoachingProgress = 'coaching_progress';
  static const String tableChatMessages = 'chat_messages';
  static const String tableCoachingFaqs = 'coaching_faqs';
  static const String tableScreenings = 'screenings';
  static const String tableNcdMedicalReviews = 'ncd_medical_reviews';
  static const String tableDiagnoses = 'diagnoses';
  static const String tableTreatmentDetails = 'treatment_details';
  static const String tableRxBuddyCheckins = 'rx_buddy_checkins';
  static const String tableHealthFacilities = 'health_facilities';
  static const String tableAudioSamples = 'audio_samples';
  static const String tableTelemetryEvents = 'telemetry_events';

  /// Before/after values of AI-filled fields the SK edited.
  ///
  /// **PHI, unlike [tableTelemetryEvents]** — and therefore listed in
  /// [_allTables] so a different-SK login clears it. That is the opposite
  /// treatment to telemetry, deliberately: clinical values must not outlive
  /// the health worker's session on a shared device, even at the cost of
  /// losing rows that had not uploaded yet.
  static const String tableAiValueAudit = 'ai_value_audit';

  /// Transcript + Step 3 summary text for product QA. PHI — wiped on SK handover.
  static const String tableVisitContentTelemetry = 'visit_content_telemetry';
  static const String tableTeleconsultPrescriptions = 'teleconsult_prescriptions';
  static const String tableCallLogHistory = 'call_log_history';

  /// AI assistant ("Ask") question/answer text. PHI — wiped on SK handover.
  static const String tableAssistantContentTelemetry =
      'assistant_content_telemetry';

  /// Opens (creating if needed) the on-device database, encrypted with
  /// a per-device key stored in Android EncryptedSharedPreferences.
  ///
  /// If a stale plain-SQLite file is found (e.g. from a pre-encryption build),
  /// SQLCipher raises SQLITE_NOTADB (code 26). We delete the corrupt/stale file
  /// and recreate a fresh encrypted DB — data is recovered via the next sync.
  static Future<AppDatabase> open() async {
    final dir = await getDatabasesPath();
    final path = p.join(dir, _fileName);
    final key = await KeyStore.getKey();
    try {
      final db = await sqlcipher.openDatabase(
        path,
        password: key,
        version: schemaVersion,
        onCreate: createSchema,
        onUpgrade: onUpgrade,
      );
      return AppDatabase._(db);
    } on DatabaseException catch (e) {
      // SQLITE_NOTADB (26) or SQLITE_CANTOPEN (14) — stale unencrypted file
      // or corrupted DB. Wipe and recreate; data re-syncs from server.
      if (e.isOpenFailedError() ||
          e.toString().contains('not a database') ||
          e.toString().contains('open_failed')) {
        final file = File(path);
        if (await file.exists()) await file.delete();
        final db = await sqlcipher.openDatabase(
          path,
          password: key,
          version: schemaVersion,
          onCreate: createSchema,
          onUpgrade: onUpgrade,
        );
        return AppDatabase._(db);
      }
      rethrow;
    }
  }

  /// Opens an in-memory database — used for web e2e testing where the file
  /// system is unavailable. Data does not persist across page reloads.
  static Future<AppDatabase> openInMemory() async {
    final db = await openDatabase(
      inMemoryDatabasePath,
      version: schemaVersion,
      onCreate: createSchema,
    );
    return AppDatabase._(db);
  }

  /// Wraps an already-open [Database] — used by tests with an in-memory FFI db.
  AppDatabase.forTesting(this.db);

  /// Creates the schema. Exposed (not private) so tests can build an in-memory
  /// database with the same DDL the app uses.
  static Future<void> createSchema(Database db, int version) async {
    // Spice-parity identity model (v36+):
    //   id            = local autoincrement PK (stable forever)
    //   fhir_id       = server id (unique), stamped by status API / pull merge
    //   reference_id  = wire correlation (usually equals local id as string)
    // Members.household_id is the local households.id FK; household_fhir_id
    // holds the server household id for API payloads.
    await db.execute('''
      CREATE TABLE $tableHouseholds (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        fhir_id TEXT,
        reference_id TEXT,
        household_no TEXT,
        name TEXT,
        village TEXT,
        village_id TEXT,
        sub_village_id TEXT,
        sub_village_name TEXT,
        member_count INTEGER,
        landmark TEXT,
        head_phone_number TEXT,
        head_phone_number_category TEXT,
        latitude REAL,
        longitude REAL,
        is_owned_an_improved_latrine INTEGER DEFAULT 0,
        is_owned_hand_washing_facility INTEGER DEFAULT 0,
        is_owned_a_treated_bed_net INTEGER DEFAULT 0,
        bed_net_count INTEGER,
        household_type TEXT,
        household_head_occupation TEXT,
        other_occupation TEXT,
        monthly_income REAL,
        monthly_income_range TEXT,
        disability_persons_count INTEGER,
        shasthya_shebika_id TEXT,
        created_by_spice_user_id TEXT,
        registered_on_device INTEGER DEFAULT 0,
        txn_id TEXT,
        version TEXT,
        last_updated TEXT,
        created_at INTEGER,
        updated_at INTEGER,
        sync_status TEXT DEFAULT 'Success',
        raw_json TEXT
      )''');
    await db.execute(
        'CREATE UNIQUE INDEX IF NOT EXISTS idx_households_fhir_id '
        'ON $tableHouseholds(fhir_id) WHERE fhir_id IS NOT NULL');
    await db.execute('''
      CREATE TABLE $tableMembers (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        fhir_id TEXT,
        household_id INTEGER,
        household_fhir_id TEXT,
        household_reference_id TEXT,
        reference_id TEXT,
        name TEXT,
        gender TEXT,
        dob TEXT,
        phone TEXT,
        phone_number_category TEXT,
        national_id TEXT,
        patient_id TEXT,
        village_id TEXT,
        village_name TEXT,
        sub_village_id TEXT,
        sub_village_name TEXT,
        shasthya_shebika_id TEXT,
        created_by_spice_user_id TEXT,
        created_by_role_name TEXT,
        shasthya_kormi_id TEXT,
        txn_id TEXT,
        is_active INTEGER,
        is_household_head INTEGER,
        is_pregnant INTEGER,
        relation TEXT,
        initial TEXT,
        signature TEXT,
        local_signature_file TEXT,
        mother_patient_id TEXT,
        mother_reference_id TEXT,
        marital_status TEXT,
        disability TEXT,
        qr_code TEXT,
        guardian_id TEXT,
        guardian_fhir_id TEXT,
        latitude REAL,
        longitude REAL,
        id_type TEXT,
        version TEXT,
        last_updated TEXT,
        created_at INTEGER,
        updated_at INTEGER,
        sync_status TEXT DEFAULT 'Success',
        deceased_reason TEXT,
        raw_json TEXT
      )''');
    await db.execute(
        'CREATE UNIQUE INDEX IF NOT EXISTS idx_members_fhir_id '
        'ON $tableMembers(fhir_id) WHERE fhir_id IS NOT NULL');
    await db.execute('''
      CREATE TABLE $tablePatients (
        id TEXT PRIMARY KEY,
        patient_id TEXT,
        name TEXT,
        gender TEXT,
        dob TEXT,
        phone TEXT,
        national_id TEXT,
        household_id TEXT,
        village_id TEXT,
        village_name TEXT,
        is_active INTEGER,
        updated_at INTEGER,
        raw_json TEXT,
        age INTEGER,
        risk_score INTEGER,
        risk_band TEXT,
        risk_modifier TEXT,
        risk_reasons TEXT,
        risk_hint_level TEXT,
        risk_hint_color TEXT,
        red_flag INTEGER,
        last_visit_at INTEGER,
        next_due_at INTEGER,
        missed_visit_count INTEGER
      )''');
    await db.execute('''
      CREATE TABLE $tableSyncMeta (
        entity TEXT PRIMARY KEY,
        last_sync_time INTEGER,
        last_full_sync_at INTEGER,
        cursor INTEGER
      )''');
    await db.execute('''
      CREATE TABLE $tablePatientProgrammes (
        patient_id TEXT NOT NULL,
        programme TEXT NOT NULL,
        PRIMARY KEY (patient_id, programme)
      )''');
    await db.execute('''
      CREATE TABLE $tableFollowUps (
        id TEXT PRIMARY KEY,
        patient_id TEXT,
        kind TEXT,
        due_at INTEGER,
        completed_at INTEGER,
        attempts INTEGER,
        unsuccessful_attempts INTEGER,
        type TEXT,
        referred_site_id TEXT,
        is_lost INTEGER,
        backend_id INTEGER,
        sync_status TEXT DEFAULT 'Success',
        updated_at INTEGER,
        raw_json TEXT
      )''');
    // Call attempts logged against a follow-up (mirrors Android FollowUpCall).
    // Pushed inline as `followUpDetails` inside each follow-up on the next
    // offline-sync/create; `is_synced` gates which rows ride the push.
    await db.execute('''
      CREATE TABLE $tableFollowUpCalls (
        id TEXT PRIMARY KEY,
        follow_up_id TEXT NOT NULL,
        call_date INTEGER,
        duration REAL,
        status TEXT,
        reason TEXT,
        other_reason TEXT,
        patient_status TEXT,
        attempts INTEGER,
        latitude TEXT,
        longitude TEXT,
        is_synced INTEGER NOT NULL DEFAULT 0,
        raw_json TEXT
      )''');
    await db.execute(
        'CREATE INDEX idx_fu_call_parent ON $tableFollowUpCalls(follow_up_id)');
    await db.execute('''
      CREATE TABLE $tableImmunisations (
        id TEXT PRIMARY KEY,
        patient_id TEXT,
        vaccine_code TEXT,
        due_at INTEGER,
        given_at INTEGER,
        status TEXT,
        missed_reason TEXT,
        referral_facility TEXT,
        raw_json TEXT
      )''');
    await db.execute('''
      CREATE TABLE $tableAssessments (
        id TEXT PRIMARY KEY,
        patient_id TEXT,
        kind TEXT,
        occurred_at INTEGER,
        raw_json TEXT
      )''');
    await db.execute('''
      CREATE TABLE $tableReferrals (
        id TEXT PRIMARY KEY,
        patient_id TEXT NOT NULL,
        household_id TEXT,
        village_id TEXT,
        sla_tier TEXT NOT NULL,
        diagnosis_code TEXT,
        diagnosis_label TEXT,
        state TEXT NOT NULL,
        priority_score INTEGER,
        priority_level TEXT,
        priority_drivers TEXT,
        rationale_json TEXT,
        due_arrival_at INTEGER,
        due_treatment_at INTEGER,
        breached_since INTEGER,
        escalation_level INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        closed_at INTEGER,
        raw_json TEXT
      )''');
    await db.execute('''
      CREATE TABLE $tableReferralStatusEvents (
        id TEXT PRIMARY KEY,
        referral_id TEXT NOT NULL,
        from_state TEXT,
        to_state TEXT NOT NULL,
        occurred_at INTEGER NOT NULL,
        actor TEXT,
        reason TEXT,
        raw_json TEXT
      )''');
    await db.execute('''
      CREATE TABLE $tableNotificationLog (
        id TEXT PRIMARY KEY,
        referral_id TEXT NOT NULL,
        channel TEXT NOT NULL,
        fired_at INTEGER NOT NULL,
        next_repeat_at INTEGER,
        payload_json TEXT
      )''');

    await db.execute(
        'CREATE INDEX idx_members_hh ON $tableMembers(household_id)');
    await db.execute('CREATE INDEX idx_members_name ON $tableMembers(name)');
    await _createPatientIdIndexes(db);
    await _createTxnIdTriggers(db);
    await db.execute('CREATE INDEX idx_patients_name ON $tablePatients(name)');
    await db.execute(
        'CREATE INDEX idx_households_name ON $tableHouseholds(name)');
    await db.execute(
        'CREATE INDEX idx_patients_risk_score ON $tablePatients(risk_score DESC)');
    await db.execute(
        'CREATE INDEX idx_patients_due ON $tablePatients(next_due_at)');
    await db.execute(
        'CREATE INDEX idx_pp_patient ON $tablePatientProgrammes(patient_id)');
    await db.execute(
        'CREATE INDEX idx_pp_programme ON $tablePatientProgrammes(programme)');
    await db.execute(
        'CREATE INDEX idx_fu_patient ON $tableFollowUps(patient_id, kind)');
    await db.execute(
        'CREATE INDEX idx_fu_due ON $tableFollowUps(due_at)');
    await db.execute(
        'CREATE INDEX idx_im_patient ON $tableImmunisations(patient_id)');
    await db.execute(
        'CREATE INDEX idx_as_patient ON $tableAssessments(patient_id, occurred_at)');
    await db.execute(
        'CREATE INDEX idx_ref_priority ON $tableReferrals(priority_score DESC)');
    await db.execute(
        'CREATE INDEX idx_ref_breached ON $tableReferrals(breached_since)');
    await db.execute(
        'CREATE INDEX idx_ref_state ON $tableReferrals(state)');
    await db.execute(
        'CREATE INDEX idx_ref_patient ON $tableReferrals(patient_id)');
    await db.execute(
        'CREATE INDEX idx_ref_due_arr ON $tableReferrals(due_arrival_at)');
    await db.execute(
        'CREATE INDEX idx_rse_ref ON $tableReferralStatusEvents(referral_id, occurred_at)');
    await db.execute(
        'CREATE INDEX idx_nl_ref ON $tableNotificationLog(referral_id)');
    await db.execute(
        'CREATE INDEX idx_nl_repeat ON $tableNotificationLog(next_repeat_at)');

    // v4 — Encounters table for offline-first visit capture
    await db.execute('''
      CREATE TABLE $tableEncounters (
        id TEXT PRIMARY KEY,
        patient_id TEXT NOT NULL,
        programme TEXT NOT NULL,
        started_at INTEGER NOT NULL,
        completed_at INTEGER,
        status TEXT NOT NULL DEFAULT 'draft',
        sync_status TEXT NOT NULL DEFAULT 'pending',
        server_visit_id TEXT,
        triage_json TEXT,
        vitals_json TEXT,
        assessment_json TEXT
      )''');
    await db.execute(
        'CREATE INDEX idx_enc_patient ON $tableEncounters(patient_id)');
    await db.execute(
        'CREATE INDEX idx_enc_status ON $tableEncounters(status)');
    await db.execute(
        'CREATE INDEX idx_enc_sync ON $tableEncounters(sync_status)');
    await db.execute(
        'CREATE INDEX idx_enc_started ON $tableEncounters(started_at DESC)');

    // v5 — Local assessments table for offline-first assessment capture
    await db.execute('''
      CREATE TABLE $tableLocalAssessments (
        id TEXT PRIMARY KEY,
        reference_id INTEGER,
        household_member_local_id INTEGER NOT NULL,
        member_id TEXT,
        household_id TEXT,
        patient_id TEXT,
        village_id TEXT,
        assessment_type TEXT NOT NULL,
        assessment_details TEXT NOT NULL,
        other_details TEXT,
        is_referred INTEGER DEFAULT 0,
        referral_status TEXT,
        referred_reasons TEXT,
        custom_status TEXT,
        follow_up_id INTEGER,
        pregnancy_episode_id TEXT,
        latitude REAL DEFAULT 0.0,
        longitude REAL DEFAULT 0.0,
        sync_status TEXT DEFAULT 'pending',
        fhir_id TEXT,
        created_at INTEGER,
        updated_at INTEGER,
        txn_id TEXT
      )''');
    await _createAssessmentTxnIdTrigger(db);
    await db.execute(
        'CREATE INDEX idx_local_assessments_patient ON $tableLocalAssessments(patient_id)');
    await db.execute(
        'CREATE INDEX idx_local_assessments_sync ON $tableLocalAssessments(sync_status)');
    await db.execute(
        'CREATE UNIQUE INDEX idx_local_assessments_reference '
        'ON $tableLocalAssessments(reference_id) WHERE reference_id IS NOT NULL');

    // v8 — Tiered Mission Dashboard side tables (spec
    // leapfrog-setup/designs/dashboard-prioritization-impl.md).
    await db.execute('''
      CREATE TABLE $tablePregnancySnapshot (
        patient_id TEXT PRIMARY KEY,
        high_risk_pregnant_woman INTEGER NOT NULL DEFAULT 0,
        has_gaps_in_anc INTEGER NOT NULL DEFAULT 0,
        is_postpartum_window INTEGER NOT NULL DEFAULT 0,
        is_near_term_anc INTEGER NOT NULL DEFAULT 0,
        had_delivery_complications INTEGER NOT NULL DEFAULT 0,
        has_pnc_illness INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER,
        edd_date INTEGER,
        lmp_date INTEGER,
        delivery_date_millis INTEGER,
        anc_visit_no INTEGER,
        pnc_visit_no INTEGER,
        gravida INTEGER,
        parity INTEGER,
        living_children INTEGER,
        age_of_last_child TEXT,
        pregnancy_test TEXT,
        previous_pregnancy_complications TEXT,
        existing_illness TEXT,
        on_treatment TEXT,
        tt_td_completed TEXT,
        facility_identified_for_delivery TEXT,
        anc_weight REAL,
        last_anc_visit_date_ms INTEGER
      )''');
    // One row per pregnancy episode (mirrors Android's PregnancyDetail — a
    // fresh row per pregnancy), unlike $tablePregnancySnapshot above which is
    // a single-row-per-patient "current state" projection derived from this
    // table. See lib/core/db/pregnancy_episode_dao.dart.
    await db.execute('''
      CREATE TABLE $tablePregnancyEpisodes (
        id TEXT PRIMARY KEY,
        patient_id TEXT NOT NULL,
        started_at INTEGER NOT NULL,
        closed_at INTEGER,
        high_risk_pregnant_woman INTEGER NOT NULL DEFAULT 0,
        has_gaps_in_anc INTEGER NOT NULL DEFAULT 0,
        is_postpartum_window INTEGER NOT NULL DEFAULT 0,
        is_near_term_anc INTEGER NOT NULL DEFAULT 0,
        had_delivery_complications INTEGER NOT NULL DEFAULT 0,
        has_pnc_illness INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER,
        edd_date INTEGER,
        lmp_date INTEGER,
        delivery_date_millis INTEGER,
        anc_visit_no INTEGER,
        pnc_visit_no INTEGER,
        gravida INTEGER,
        parity INTEGER,
        living_children INTEGER,
        age_of_last_child TEXT,
        pregnancy_test TEXT,
        previous_pregnancy_complications TEXT,
        existing_illness TEXT,
        on_treatment TEXT,
        tt_td_completed TEXT,
        facility_identified_for_delivery TEXT,
        anc_weight REAL,
        last_anc_visit_date_ms INTEGER
      )''');
    await db.execute(
      'CREATE INDEX idx_pregnancy_episodes_patient_open '
      'ON $tablePregnancyEpisodes(patient_id, closed_at)',
    );
    await db.execute(
      'CREATE INDEX idx_pregnancy_episodes_patient_started '
      'ON $tablePregnancyEpisodes(patient_id, started_at DESC)',
    );
    // v55 — member assessment history + SS-linked villages (in-app dashboard,
    // develop PR #704; renumbered from develop's own v50 — v50-54 were
    // already claimed on this branch by the time it merged develop again).
    await db.execute('''
      CREATE TABLE $tableMemberAssessmentHistory (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        member_id INTEGER,
        member_fhir_id TEXT,
        visit_date TEXT NOT NULL,
        service_provided TEXT,
        encounter_id TEXT,
        custom_status TEXT,
        latest_visit INTEGER NOT NULL DEFAULT 0,
        referral_status TEXT,
        referral_reason TEXT,
        next_follow_up_date TEXT,
        practitioner_id TEXT,
        observations_json TEXT,
        shasthya_shebika_id TEXT
      )''');
    await db.execute(
      'CREATE INDEX idx_mah_visit_date ON $tableMemberAssessmentHistory(visit_date)',
    );
    await db.execute(
      'CREATE INDEX idx_mah_member_id ON $tableMemberAssessmentHistory(member_id)',
    );
    await db.execute(
      'CREATE INDEX idx_mah_encounter ON $tableMemberAssessmentHistory(encounter_id)',
    );
    await db.execute(
      'CREATE INDEX idx_mah_member_service_visit ON $tableMemberAssessmentHistory(member_id, service_provided, visit_date)',
    );
    await db.execute('''
      CREATE TABLE $tableSsLinkedVillages (
        shasthya_shebika_id TEXT NOT NULL,
        sub_village_id TEXT NOT NULL,
        PRIMARY KEY (shasthya_shebika_id, sub_village_id)
      )''');
    // v56 — materialized Spice PregnancyDetail for UHIS dashboard SQL parity.
    await db.execute('''
      CREATE TABLE $tablePregnancyDetail (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        household_member_local_id INTEGER NOT NULL,
        household_member_fhir_id TEXT,
        pregnancy_episode_id TEXT NOT NULL UNIQUE,
        last_menstrual_period TEXT,
        estimated_delivery_date TEXT,
        date_of_delivery TEXT,
        start_at TEXT,
        end_at TEXT,
        anc_visit_no INTEGER,
        gravida INTEGER,
        parity INTEGER,
        pregnant_woman_existing_illness TEXT,
        gaps_in_anc TEXT,
        high_risk_pregnant_woman TEXT,
        type_of_abortion TEXT,
        pnc_visit_no INTEGER
      )''');
    await db.execute(
      'CREATE INDEX idx_pregnancy_detail_member '
      'ON $tablePregnancyDetail(household_member_local_id)',
    );
    await db.execute('''
      CREATE TABLE $tableTreatmentPresence (
        patient_id TEXT PRIMARY KEY,
        updated_at INTEGER
      )''');

    // v9 — Assessment draft table for offline-first sectioned assessment flow.
    // v24 added field_sources (AI-fill provenance).
    await db.execute('''
      CREATE TABLE $tableAssessmentDraft (
        encounter_id TEXT PRIMARY KEY,
        patient_id TEXT NOT NULL,
        member_id TEXT,
        activated_programmes TEXT NOT NULL,
        skipped_pathways TEXT,
        field_values TEXT NOT NULL,
        section_status TEXT NOT NULL,
        field_sources TEXT,
        created_at INTEGER,
        updated_at INTEGER
      )''');
    await db.execute(
        'CREATE INDEX idx_draft_patient ON $tableAssessmentDraft(patient_id)');
    await db.execute(
        'CREATE INDEX idx_draft_updated ON $tableAssessmentDraft(updated_at DESC)');

    // v10 — AI suggestions cache for fire-and-forget pathway suggestions.
    await db.execute('''
      CREATE TABLE $tableAiSuggestions (
        member_id TEXT PRIMARY KEY,
        suggestions_json TEXT NOT NULL,
        fetched_at INTEGER NOT NULL
      )''');

    // v11 — Phase 6 eval-dataset shadow log.
    await db.execute('''
      CREATE TABLE $tableEvalLog (
        id TEXT PRIMARY KEY,
        encounter_id TEXT NOT NULL,
        patient_id TEXT NOT NULL,
        member_id TEXT NOT NULL,
        captured_at INTEGER NOT NULL,
        activated_programmes TEXT NOT NULL,
        symptoms TEXT NOT NULL,
        field_values TEXT NOT NULL,
        cds_alerts TEXT NOT NULL,
        patient_context_json TEXT NOT NULL,
        upload_status TEXT NOT NULL DEFAULT 'pending',
        uploaded_at INTEGER,
        fhir_doc_ref_id TEXT
      )''');
    await db.execute(
        'CREATE INDEX idx_eval_log_patient ON $tableEvalLog(patient_id)');
    await db.execute(
        'CREATE INDEX idx_eval_log_upload ON $tableEvalLog(upload_status)');
    await db.execute(
        'CREATE INDEX idx_eval_log_captured ON $tableEvalLog(captured_at DESC)');

    // v15 — AI response cache. Stores the most recent payload returned by an
    // AI service (briefing, programme recommendation, etc) so re-opening a
    // visit or revisiting a step does not re-hit the API. Keyed by a
    // caller-controlled cache_key (typically `{kind}:{visitId|patientId}`)
    // plus a content_hash that the caller bumps when the input changes.
    await db.execute('''
      CREATE TABLE $tableAiResponseCache (
        cache_key TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        content_hash TEXT NOT NULL,
        payload TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        expires_at INTEGER NOT NULL
      )''');
    await db.execute(
        'CREATE INDEX idx_ai_cache_kind ON $tableAiResponseCache(kind)');
    await db.execute(
        'CREATE INDEX idx_ai_cache_expires ON $tableAiResponseCache(expires_at)');

    // v16 — Micro-coaching module cache + progress tables.
    await db.execute('''
      CREATE TABLE $tableCoachingModules (
        id TEXT PRIMARY KEY,
        domain TEXT NOT NULL,
        title_en TEXT NOT NULL,
        title_bn TEXT NOT NULL,
        estimated_minutes INTEGER NOT NULL DEFAULT 5,
        raw_json TEXT NOT NULL,
        priority_today INTEGER NOT NULL DEFAULT 0,
        synced_at INTEGER NOT NULL
      )''');
    await db.execute('''
      CREATE TABLE $tableCoachingProgress (
        module_id TEXT PRIMARY KEY,
        passed INTEGER NOT NULL DEFAULT 0,
        quiz_score REAL NOT NULL DEFAULT 0.0,
        last_card_viewed INTEGER NOT NULL DEFAULT -1,
        updated_at INTEGER NOT NULL
      )''');

    // v29 — Micro-coaching: chat history + FAQ cache.
    await db.execute('''
      CREATE TABLE $tableChatMessages (
        id TEXT PRIMARY KEY,
        role TEXT NOT NULL,
        text TEXT NOT NULL,
        timestamp_ms INTEGER NOT NULL,
        suggested_questions TEXT
      )''');
    await db.execute('''
      CREATE TABLE $tableCoachingFaqs (
        id TEXT PRIMARY KEY,
        question_en TEXT NOT NULL,
        question_bn TEXT,
        occurrence_count INTEGER NOT NULL DEFAULT 0,
        rank INTEGER NOT NULL DEFAULT 0,
        synced_at INTEGER NOT NULL
      )''');

    // v26 — Clinical record tables: screenings, NCD medical reviews,
    // diagnoses, treatment details, and Rx-Buddy check-ins. Mirrors the
    // onUpgrade v26 block below — fresh installs must get these tables
    // here too, not just devices upgrading from an older schema version.
    await db.execute('''
      CREATE TABLE $tableScreenings (
        id TEXT PRIMARY KEY,
        patient_id TEXT NOT NULL,
        programme TEXT NOT NULL,
        screening_date INTEGER NOT NULL,
        raw_json TEXT NOT NULL,
        sync_status TEXT NOT NULL DEFAULT 'pending',
        created_at INTEGER,
        updated_at INTEGER
      )''');
    await db.execute(
        'CREATE INDEX idx_screening_patient ON $tableScreenings(patient_id)');
    await db.execute(
        'CREATE INDEX idx_screening_sync ON $tableScreenings(sync_status)');

    await db.execute('''
      CREATE TABLE $tableNcdMedicalReviews (
        id TEXT PRIMARY KEY,
        patient_id TEXT NOT NULL,
        visit_date INTEGER NOT NULL,
        bp_systolic INTEGER,
        bp_diastolic INTEGER,
        glucose_value REAL,
        glucose_type TEXT,
        on_medication INTEGER DEFAULT 0,
        raw_json TEXT NOT NULL,
        sync_status TEXT NOT NULL DEFAULT 'pending',
        created_at INTEGER,
        updated_at INTEGER
      )''');
    await db.execute(
        'CREATE INDEX idx_ncd_review_patient ON $tableNcdMedicalReviews(patient_id)');
    await db.execute(
        'CREATE INDEX idx_ncd_review_sync ON $tableNcdMedicalReviews(sync_status)');

    await db.execute('''
      CREATE TABLE $tableDiagnoses (
        id TEXT PRIMARY KEY,
        patient_id TEXT NOT NULL,
        diagnosis_code TEXT NOT NULL,
        diagnosis_label TEXT,
        programme TEXT,
        confirmed_at INTEGER,
        raw_json TEXT NOT NULL,
        sync_status TEXT NOT NULL DEFAULT 'pending',
        created_at INTEGER,
        updated_at INTEGER
      )''');
    await db.execute(
        'CREATE INDEX idx_diagnosis_patient ON $tableDiagnoses(patient_id)');
    await db.execute(
        'CREATE INDEX idx_diagnosis_code ON $tableDiagnoses(diagnosis_code)');

    await db.execute('''
      CREATE TABLE $tableTreatmentDetails (
        id TEXT PRIMARY KEY,
        patient_id TEXT NOT NULL,
        programme TEXT,
        medication_name TEXT,
        dosage TEXT,
        frequency TEXT,
        start_date INTEGER,
        end_date INTEGER,
        raw_json TEXT NOT NULL,
        sync_status TEXT NOT NULL DEFAULT 'pending',
        created_at INTEGER,
        updated_at INTEGER
      )''');
    await db.execute(
        'CREATE INDEX idx_treatment_patient ON $tableTreatmentDetails(patient_id)');

    await db.execute('''
      CREATE TABLE $tableRxBuddyCheckins (
        id TEXT PRIMARY KEY,
        patient_id TEXT NOT NULL,
        check_date INTEGER NOT NULL,
        medications_taken INTEGER NOT NULL DEFAULT 0,
        notes TEXT,
        raw_json TEXT,
        sync_status TEXT NOT NULL DEFAULT 'pending',
        created_at INTEGER,
        updated_at INTEGER
      )''');
    await db.execute(
        'CREATE INDEX idx_rx_buddy_patient ON $tableRxBuddyCheckins(patient_id)');
    await db.execute(
        'CREATE INDEX idx_rx_buddy_date ON $tableRxBuddyCheckins(check_date DESC)');
    await db.execute(
        'CREATE INDEX idx_rx_buddy_sync ON $tableRxBuddyCheckins(sync_status)');

    // v40 — Android HealthFacilityEntity parity for NCD / PHU site spinner.
    await db.execute('''
      CREATE TABLE $tableHealthFacilities (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        fhir_id TEXT,
        phone_number TEXT,
        is_default INTEGER NOT NULL DEFAULT 0,
        is_user_site INTEGER NOT NULL DEFAULT 0,
        tenant_id TEXT,
        district_id TEXT,
        chiefdom_id TEXT
      )''');
    await db.execute(
        'CREATE INDEX idx_health_facilities_default '
        'ON $tableHealthFacilities(is_default DESC)');

    // v42 — training audio sample queue for voice sample collection.
    await db.execute('''
      CREATE TABLE $tableAudioSamples (
        id TEXT PRIMARY KEY,
        encounter_id TEXT NOT NULL,
        fhir_encounter_id TEXT,
        local_file_path TEXT NOT NULL,
        scribe_mode TEXT NOT NULL DEFAULT 'formPrefill',
        language TEXT NOT NULL DEFAULT 'bn',
        upload_status TEXT NOT NULL DEFAULT 'pending',
        retry_count INTEGER NOT NULL DEFAULT 0,
        next_retry_at INTEGER,
        created_at INTEGER NOT NULL
      )''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_audio_samples_status '
      'ON $tableAudioSamples(upload_status)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_audio_samples_encounter '
      'ON $tableAudioSamples(encounter_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_audio_samples_retry '
      'ON $tableAudioSamples(next_retry_at)',
    );

    // v47 — AI Scribe / counselling telemetry. Deliberately absent from
    // [_allTables]: see the comment on that list, and the "why this data is
    // not patient-linked" doc on lib/core/telemetry/telemetry_event.dart.
    await db.execute('''
      CREATE TABLE $tableTelemetryEvents (
        id TEXT PRIMARY KEY,
        event_type TEXT NOT NULL,
        occurred_at INTEGER NOT NULL,
        visit_uuid TEXT,
        sk_user_id TEXT,
        captured_tenant_id INTEGER,
        app_version TEXT NOT NULL DEFAULT '',
        app_build INTEGER NOT NULL DEFAULT 0,
        payload_version INTEGER NOT NULL DEFAULT 1,
        payload TEXT NOT NULL,
        upload_status TEXT NOT NULL DEFAULT 'pending',
        uploaded_at INTEGER
      )''');
    await db.execute(
        'CREATE INDEX idx_telemetry_occurred '
        'ON $tableTelemetryEvents(occurred_at DESC)');
    await db.execute(
        'CREATE INDEX idx_telemetry_upload '
        'ON $tableTelemetryEvents(upload_status)');
    await db.execute(
        'CREATE INDEX idx_telemetry_type '
        'ON $tableTelemetryEvents(event_type)');

    await db.execute('''
      CREATE TABLE $tableAiValueAudit (
        id TEXT PRIMARY KEY,
        visit_uuid TEXT NOT NULL,
        ai_feature TEXT NOT NULL DEFAULT 'scribe',
        field_id TEXT NOT NULL,
        ai_value TEXT,
        final_value TEXT,
        occurred_at INTEGER NOT NULL,
        upload_status TEXT NOT NULL DEFAULT 'pending',
        uploaded_at INTEGER
      )''');
    await db.execute(
        'CREATE INDEX idx_value_audit_upload '
        'ON $tableAiValueAudit(upload_status)');
    await db.execute(
        'CREATE INDEX idx_value_audit_visit '
        'ON $tableAiValueAudit(visit_uuid)');

    await db.execute('''
      CREATE TABLE $tableVisitContentTelemetry (
        id TEXT PRIMARY KEY,
        visit_uuid TEXT NOT NULL UNIQUE,
        patient_id TEXT NOT NULL,
        transcript TEXT,
        transcript_captured_at INTEGER,
        whatsapp_summary TEXT,
        referral_recommendation TEXT,
        summary_started_at INTEGER,
        summary_end_at INTEGER,
        helpfulness_vote TEXT,
        helpfulness_reasons TEXT,
        sk_user_id TEXT,
        captured_tenant_id INTEGER,
        occurred_at INTEGER NOT NULL,
        upload_status TEXT NOT NULL DEFAULT 'pending',
        uploaded_at INTEGER
      )''');
    await db.execute(
        'CREATE INDEX idx_visit_content_upload '
        'ON $tableVisitContentTelemetry(upload_status)');
    await db.execute(
        'CREATE INDEX idx_visit_content_visit '
        'ON $tableVisitContentTelemetry(visit_uuid)');

    // v50 — teleconsult_prescriptions: persists a completed teleconsult's
    // prescription/invoice bytes against the visit that requested the call
    // (encounters.id), so the patient timeline can show a "view prescription"
    // icon on that visit's entry without a network re-fetch. See
    // lib/core/db/teleconsult_prescription_dao.dart. (Renumbered from v42,
    // then v49 — develop independently claimed v42-49 for the tables above.)
    await db.execute('''
      CREATE TABLE $tableTeleconsultPrescriptions (
        visit_id TEXT PRIMARY KEY,
        call_log TEXT NOT NULL,
        doctor_name TEXT,
        prescription_bytes BLOB,
        invoice_bytes BLOB,
        created_at INTEGER NOT NULL
      )''');

    // v51 — call_log_history: a patient's full Shukhee call/prescription/
    // clinicalData history, synced in from Frappe's Call Logs doctype via
    // spice_next_core.api.sync.pull (see lib/core/sync/call_log_sync_service.dart)
    // -- distinct from tableTeleconsultPrescriptions above, which is
    // single-row-per-visit and only ever populated by THIS device's own live
    // call. `id` is the backend's stable Call Logs docname, not a visit id --
    // a patient can have many historical calls, including ones made from a
    // different device. prescription_link/invoice_link are presence flags
    // only (never bytes) -- documents are always fetched live, on demand,
    // when the user taps to view them (see TeleconsultCallDetailScreen).
    // (Renumbered from v43, then v50 for the same reason as v50 above.)
    await db.execute('''
      CREATE TABLE $tableCallLogHistory (
        id TEXT PRIMARY KEY,
        sync_seq INTEGER NOT NULL,
        patient_id TEXT,
        encounter_id TEXT,
        status TEXT,
        appointment_status TEXT,
        doctor_name TEXT,
        doctor_speciality TEXT,
        doctor_facility TEXT,
        reason TEXT,
        clinical_data TEXT,
        prescription_link TEXT,
        invoice_link TEXT,
        call_date INTEGER,
        updated_at INTEGER NOT NULL,
        raw_json TEXT NOT NULL,
        fhir_encounter_id TEXT
      )''');
    await db.execute(
        'CREATE INDEX idx_call_log_history_patient ON $tableCallLogHistory(patient_id, call_date DESC)');

    await db.execute('''
      CREATE TABLE $tableAssistantContentTelemetry (
        id TEXT PRIMARY KEY,
        correlator TEXT NOT NULL UNIQUE,
          patient_id TEXT,
        question TEXT,
        answer TEXT,
        app_language TEXT,
        sk_user_id TEXT,
        captured_tenant_id INTEGER,
        occurred_at INTEGER NOT NULL,
        upload_status TEXT NOT NULL DEFAULT 'pending',
        uploaded_at INTEGER
      )''');
    await db.execute(
        'CREATE INDEX idx_assistant_content_upload '
        'ON $tableAssistantContentTelemetry(upload_status)');

    await _createGuidelinePacks(db);
  }

  /// v60 — offline guideline packs. Shared by [createSchema] and the
  /// `from < 60` upgrade step; `IF NOT EXISTS` keeps a re-run harmless.
  /// Indexes on the national patient id. Opening a patient from the Members
  /// list resolves that id against both tables several times per open; without
  /// these each lookup scanned the whole table.
  static Future<void> _createPatientIdIndexes(Database db) async {
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_members_patient_id ON $tableMembers(patient_id)');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_patients_patient_id ON $tablePatients(patient_id)');
  }

  static Future<void> _createGuidelinePacks(Database db) => db.execute('''
    CREATE TABLE IF NOT EXISTS $tableGuidelinePacks (
      programme TEXT PRIMARY KEY,
      pack_version TEXT NOT NULL,
      pack_hash TEXT NOT NULL,
      schema_version INTEGER NOT NULL,
      pointer_count INTEGER NOT NULL,
      payload_json TEXT NOT NULL,
      fetched_at INTEGER NOT NULL
    )''');

  /// Runs the incremental migration chain. Exposed (not private) so tests
  /// can drive it directly against an in-memory FFI database, the same
  /// reason [createSchema] is public — [AppDatabase.open]'s real SQLCipher
  /// path isn't usable from a plain `flutter test` environment.
  static Future<void> onUpgrade(Database db, int from, int to) async {
    if (from < 49) {
      // v49 — which patient the assistant question was about. Devices that
      // reached v48 created the table without it, so ADD it here; fresh
      // installs (and upgrades from <48) get it in the CREATE above.
      try {
        await db.execute(
            'ALTER TABLE $tableAssistantContentTelemetry ADD COLUMN patient_id TEXT');
      } catch (_) {/* column already present — no-op */}
    }
    if (from < 48) {
      // v48 — the AI assistant ("Ask") PHI content stream: question + answer
      // text, keyed by the per-ask correlator. Its own table (not on
      // telemetry_events, which forbids free text), and IN [_allTables] so a
      // different-SK login wipes it.
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $tableAssistantContentTelemetry (
          id TEXT PRIMARY KEY,
          correlator TEXT NOT NULL UNIQUE,
          patient_id TEXT,
          question TEXT,
          answer TEXT,
          app_language TEXT,
          sk_user_id TEXT,
          captured_tenant_id INTEGER,
          occurred_at INTEGER NOT NULL,
          upload_status TEXT NOT NULL DEFAULT 'pending',
          uploaded_at INTEGER
        )''');
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_assistant_content_upload '
          'ON $tableAssistantContentTelemetry(upload_status)');
    }
    if (from < 2) {
      // Add risk + programme columns to the existing patients row.
      // SQLite has no IF NOT EXISTS for ADD COLUMN, so each ALTER is wrapped
      // in a tolerant try/catch — re-running the migration on a partially
      // upgraded db is a no-op.
      Future<void> addCol(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* column already present */}
      }
      await addCol('ALTER TABLE $tablePatients ADD COLUMN age INTEGER');
      await addCol('ALTER TABLE $tablePatients ADD COLUMN risk_score INTEGER');
      await addCol('ALTER TABLE $tablePatients ADD COLUMN risk_band TEXT');
      await addCol('ALTER TABLE $tablePatients ADD COLUMN risk_reasons TEXT');
      await addCol(
          'ALTER TABLE $tablePatients ADD COLUMN risk_hint_level TEXT');
      await addCol(
          'ALTER TABLE $tablePatients ADD COLUMN risk_hint_color TEXT');
      await addCol('ALTER TABLE $tablePatients ADD COLUMN red_flag INTEGER');
      await addCol(
          'ALTER TABLE $tablePatients ADD COLUMN last_visit_at INTEGER');
      await addCol(
          'ALTER TABLE $tablePatients ADD COLUMN next_due_at INTEGER');
      await addCol(
          'ALTER TABLE $tablePatients ADD COLUMN missed_visit_count INTEGER');

      await db.execute('''
        CREATE TABLE IF NOT EXISTS $tablePatientProgrammes (
          patient_id TEXT NOT NULL,
          programme TEXT NOT NULL,
          PRIMARY KEY (patient_id, programme)
        )''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $tableFollowUps (
          id TEXT PRIMARY KEY,
          patient_id TEXT,
          kind TEXT,
          due_at INTEGER,
          completed_at INTEGER,
          attempts INTEGER,
          is_lost INTEGER,
          raw_json TEXT
        )''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $tableImmunisations (
          id TEXT PRIMARY KEY,
          patient_id TEXT,
          vaccine_code TEXT,
          due_at INTEGER,
          given_at INTEGER,
          raw_json TEXT
        )''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $tableAssessments (
          id TEXT PRIMARY KEY,
          patient_id TEXT,
          kind TEXT,
          occurred_at INTEGER,
          raw_json TEXT
        )''');

      Future<void> addIdx(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* index already present */}
      }
      await addIdx(
          'CREATE INDEX IF NOT EXISTS idx_patients_risk_score ON $tablePatients(risk_score DESC)');
      await addIdx(
          'CREATE INDEX IF NOT EXISTS idx_patients_due ON $tablePatients(next_due_at)');
      await addIdx(
          'CREATE INDEX IF NOT EXISTS idx_pp_patient ON $tablePatientProgrammes(patient_id)');
      await addIdx(
          'CREATE INDEX IF NOT EXISTS idx_pp_programme ON $tablePatientProgrammes(programme)');
      await addIdx(
          'CREATE INDEX IF NOT EXISTS idx_fu_patient ON $tableFollowUps(patient_id, kind)');
      await addIdx(
          'CREATE INDEX IF NOT EXISTS idx_fu_due ON $tableFollowUps(due_at)');
      await addIdx(
          'CREATE INDEX IF NOT EXISTS idx_im_patient ON $tableImmunisations(patient_id)');
      await addIdx(
          'CREATE INDEX IF NOT EXISTS idx_as_patient ON $tableAssessments(patient_id, occurred_at)');
    }
    if (from < 3) {
      // v3 — Referral SLA tables. Additive only, no drops. Tolerant to
      // partial-upgrade re-runs (mirrors the v2 pattern above).
      Future<void> addTbl(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* table already present */}
      }
      Future<void> addIdx3(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* index already present */}
      }
      await addTbl('''
        CREATE TABLE IF NOT EXISTS $tableReferrals (
          id TEXT PRIMARY KEY,
          patient_id TEXT NOT NULL,
          household_id TEXT,
          village_id TEXT,
          sla_tier TEXT NOT NULL,
          diagnosis_code TEXT,
          diagnosis_label TEXT,
          state TEXT NOT NULL,
          priority_score INTEGER,
          priority_level TEXT,
          priority_drivers TEXT,
          rationale_json TEXT,
          due_arrival_at INTEGER,
          due_treatment_at INTEGER,
          breached_since INTEGER,
          escalation_level INTEGER NOT NULL DEFAULT 0,
          created_at INTEGER NOT NULL,
          updated_at INTEGER NOT NULL,
          closed_at INTEGER,
          raw_json TEXT
        )''');
      await addTbl('''
        CREATE TABLE IF NOT EXISTS $tableReferralStatusEvents (
          id TEXT PRIMARY KEY,
          referral_id TEXT NOT NULL,
          from_state TEXT,
          to_state TEXT NOT NULL,
          occurred_at INTEGER NOT NULL,
          actor TEXT,
          reason TEXT,
          raw_json TEXT
        )''');
      await addTbl('''
        CREATE TABLE IF NOT EXISTS $tableNotificationLog (
          id TEXT PRIMARY KEY,
          referral_id TEXT NOT NULL,
          channel TEXT NOT NULL,
          fired_at INTEGER NOT NULL,
          next_repeat_at INTEGER,
          payload_json TEXT
        )''');
      await addIdx3(
          'CREATE INDEX IF NOT EXISTS idx_ref_priority ON $tableReferrals(priority_score DESC)');
      await addIdx3(
          'CREATE INDEX IF NOT EXISTS idx_ref_breached ON $tableReferrals(breached_since)');
      await addIdx3(
          'CREATE INDEX IF NOT EXISTS idx_ref_state ON $tableReferrals(state)');
      await addIdx3(
          'CREATE INDEX IF NOT EXISTS idx_ref_patient ON $tableReferrals(patient_id)');
      await addIdx3(
          'CREATE INDEX IF NOT EXISTS idx_ref_due_arr ON $tableReferrals(due_arrival_at)');
      await addIdx3(
          'CREATE INDEX IF NOT EXISTS idx_rse_ref ON $tableReferralStatusEvents(referral_id, occurred_at)');
      await addIdx3(
          'CREATE INDEX IF NOT EXISTS idx_nl_ref ON $tableNotificationLog(referral_id)');
      await addIdx3(
          'CREATE INDEX IF NOT EXISTS idx_nl_repeat ON $tableNotificationLog(next_repeat_at)');
    }
    if (from < 4) {
      // v4 — Encounters table for offline-first visit capture.
      Future<void> addTbl4(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* table already present */}
      }
      Future<void> addIdx4(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* index already present */}
      }
      await addTbl4('''
        CREATE TABLE IF NOT EXISTS $tableEncounters (
          id TEXT PRIMARY KEY,
          patient_id TEXT NOT NULL,
          programme TEXT NOT NULL,
          started_at INTEGER NOT NULL,
          completed_at INTEGER,
          status TEXT NOT NULL DEFAULT 'draft',
          sync_status TEXT NOT NULL DEFAULT 'pending',
          server_visit_id TEXT,
          triage_json TEXT,
          vitals_json TEXT,
          assessment_json TEXT
        )''');
      await addIdx4(
          'CREATE INDEX IF NOT EXISTS idx_enc_patient ON $tableEncounters(patient_id)');
      await addIdx4(
          'CREATE INDEX IF NOT EXISTS idx_enc_status ON $tableEncounters(status)');
      await addIdx4(
          'CREATE INDEX IF NOT EXISTS idx_enc_sync ON $tableEncounters(sync_status)');
      await addIdx4(
          'CREATE INDEX IF NOT EXISTS idx_enc_started ON $tableEncounters(started_at DESC)');
    }
    if (from < 5) {
      // v5 — Local assessments table for offline-first assessment capture.
      Future<void> addTbl5(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* table already present */}
      }
      Future<void> addIdx5(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* index already present */}
      }
      await addTbl5('''
        CREATE TABLE IF NOT EXISTS $tableLocalAssessments (
          id TEXT PRIMARY KEY,
          household_member_local_id INTEGER NOT NULL,
          member_id TEXT,
          household_id TEXT,
          patient_id TEXT,
          village_id TEXT,
          assessment_type TEXT NOT NULL,
          assessment_details TEXT NOT NULL,
          other_details TEXT,
          is_referred INTEGER DEFAULT 0,
          referral_status TEXT,
          referred_reasons TEXT,
          follow_up_id INTEGER,
          latitude REAL DEFAULT 0.0,
          longitude REAL DEFAULT 0.0,
          sync_status TEXT DEFAULT 'pending',
          fhir_id TEXT,
          created_at INTEGER,
          updated_at INTEGER
        )''');
      await addIdx5(
          'CREATE INDEX IF NOT EXISTS idx_local_assessments_patient ON $tableLocalAssessments(patient_id)');
      await addIdx5(
          'CREATE INDEX IF NOT EXISTS idx_local_assessments_sync ON $tableLocalAssessments(sync_status)');
    }
    if (from < 6) {
      // v6 — Add household head, pregnant, relation columns to members table.
      Future<void> addCol6(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* column already present */}
      }
      await addCol6('ALTER TABLE $tableMembers ADD COLUMN is_household_head INTEGER');
      await addCol6('ALTER TABLE $tableMembers ADD COLUMN is_pregnant INTEGER');
      await addCol6('ALTER TABLE $tableMembers ADD COLUMN relation TEXT');
    }
    if (from < 7) {
      // v7 — Add extended fields to households and members tables to match
      // Android uhis-dev HouseholdEntity and HouseholdMemberEntity.
      Future<void> addCol7(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* column already present */}
      }
      // Households extended fields
      await addCol7('ALTER TABLE $tableHouseholds ADD COLUMN fhir_id TEXT');
      await addCol7('ALTER TABLE $tableHouseholds ADD COLUMN landmark TEXT');
      await addCol7('ALTER TABLE $tableHouseholds ADD COLUMN head_phone_number TEXT');
      await addCol7('ALTER TABLE $tableHouseholds ADD COLUMN head_phone_number_category TEXT');
      await addCol7('ALTER TABLE $tableHouseholds ADD COLUMN latitude REAL');
      await addCol7('ALTER TABLE $tableHouseholds ADD COLUMN longitude REAL');
      await addCol7('ALTER TABLE $tableHouseholds ADD COLUMN is_owned_an_improved_latrine INTEGER DEFAULT 0');
      await addCol7('ALTER TABLE $tableHouseholds ADD COLUMN is_owned_hand_washing_facility INTEGER DEFAULT 0');
      await addCol7('ALTER TABLE $tableHouseholds ADD COLUMN is_owned_a_treated_bed_net INTEGER DEFAULT 0');
      await addCol7('ALTER TABLE $tableHouseholds ADD COLUMN bed_net_count INTEGER');
      await addCol7('ALTER TABLE $tableHouseholds ADD COLUMN version TEXT');
      await addCol7('ALTER TABLE $tableHouseholds ADD COLUMN last_updated TEXT');
      await addCol7('ALTER TABLE $tableHouseholds ADD COLUMN created_at INTEGER');
      await addCol7('ALTER TABLE $tableHouseholds ADD COLUMN sync_status TEXT DEFAULT "Success"');
      // Members extended fields
      await addCol7('ALTER TABLE $tableMembers ADD COLUMN fhir_id TEXT');
      await addCol7('ALTER TABLE $tableMembers ADD COLUMN household_reference_id TEXT');
      await addCol7('ALTER TABLE $tableMembers ADD COLUMN phone_number_category TEXT');
      await addCol7('ALTER TABLE $tableMembers ADD COLUMN initial TEXT');
      await addCol7('ALTER TABLE $tableMembers ADD COLUMN signature TEXT');
      await addCol7('ALTER TABLE $tableMembers ADD COLUMN local_signature_file TEXT');
      await addCol7('ALTER TABLE $tableMembers ADD COLUMN mother_patient_id TEXT');
      await addCol7('ALTER TABLE $tableMembers ADD COLUMN mother_reference_id TEXT');
      await addCol7('ALTER TABLE $tableMembers ADD COLUMN version TEXT');
      await addCol7('ALTER TABLE $tableMembers ADD COLUMN last_updated TEXT');
      await addCol7('ALTER TABLE $tableMembers ADD COLUMN created_at INTEGER');
      await addCol7('ALTER TABLE $tableMembers ADD COLUMN sync_status TEXT DEFAULT "Success"');
    }
    if (from < 8) {
      // v8 — Tiered Mission Dashboard side tables. Additive only.
      Future<void> addCol8(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* column already present */}
      }
      Future<void> addTbl8(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* table already present */}
      }
      await addCol8(
          'ALTER TABLE $tableFollowUps ADD COLUMN unsuccessful_attempts INTEGER');
      await addCol8(
          'ALTER TABLE $tableFollowUps ADD COLUMN type TEXT');
      await addCol8(
          'ALTER TABLE $tableFollowUps ADD COLUMN referred_site_id TEXT');
      await addTbl8('''
        CREATE TABLE IF NOT EXISTS $tablePregnancySnapshot (
          patient_id TEXT PRIMARY KEY,
          high_risk_pregnant_woman INTEGER NOT NULL DEFAULT 0,
          has_gaps_in_anc INTEGER NOT NULL DEFAULT 0,
          is_postpartum_window INTEGER NOT NULL DEFAULT 0,
          is_near_term_anc INTEGER NOT NULL DEFAULT 0,
          had_delivery_complications INTEGER NOT NULL DEFAULT 0,
          has_pnc_illness INTEGER NOT NULL DEFAULT 0,
          updated_at INTEGER,
          edd_date INTEGER,
          lmp_date INTEGER
        )''');
      await addTbl8('''
        CREATE TABLE IF NOT EXISTS $tableTreatmentPresence (
          patient_id TEXT PRIMARY KEY,
          updated_at INTEGER
        )''');
    }
    if (from < 9) {
      // v9 — Assessment draft table for the Phase 2 sectioned assessment flow.
      Future<void> addTbl9(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* table already present */}
      }
      Future<void> addIdx9(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* index already present */}
      }
      await addTbl9('''
        CREATE TABLE IF NOT EXISTS $tableAssessmentDraft (
          encounter_id TEXT PRIMARY KEY,
          patient_id TEXT NOT NULL,
          member_id TEXT,
          activated_programmes TEXT NOT NULL,
          skipped_pathways TEXT,
          field_values TEXT NOT NULL,
          section_status TEXT NOT NULL,
          created_at INTEGER,
          updated_at INTEGER
        )''');
      await addIdx9(
          'CREATE INDEX IF NOT EXISTS idx_draft_patient ON $tableAssessmentDraft(patient_id)');
      await addIdx9(
          'CREATE INDEX IF NOT EXISTS idx_draft_updated ON $tableAssessmentDraft(updated_at DESC)');
    }
    if (from < 10) {
      // v10 — AI suggestions cache table. Additive only.
      Future<void> addTbl10(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* table already present */}
      }
      await addTbl10('''
        CREATE TABLE IF NOT EXISTS $tableAiSuggestions (
          member_id TEXT PRIMARY KEY,
          suggestions_json TEXT NOT NULL,
          fetched_at INTEGER NOT NULL
        )''');
    }
    if (from < 11) {
      // v11 — Phase 6 eval-dataset shadow log. Additive only.
      Future<void> addTbl11(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* table already present */}
      }
      Future<void> addIdx11(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* index already present */}
      }
      await addTbl11('''
        CREATE TABLE IF NOT EXISTS $tableEvalLog (
          id TEXT PRIMARY KEY,
          encounter_id TEXT NOT NULL,
          patient_id TEXT NOT NULL,
          member_id TEXT NOT NULL,
          captured_at INTEGER NOT NULL,
          activated_programmes TEXT NOT NULL,
          symptoms TEXT NOT NULL,
          field_values TEXT NOT NULL,
          cds_alerts TEXT NOT NULL,
          patient_context_json TEXT NOT NULL,
          upload_status TEXT NOT NULL DEFAULT 'pending',
          uploaded_at INTEGER,
          fhir_doc_ref_id TEXT
        )''');
      await addIdx11(
          'CREATE INDEX IF NOT EXISTS idx_eval_log_patient ON $tableEvalLog(patient_id)');
      await addIdx11(
          'CREATE INDEX IF NOT EXISTS idx_eval_log_upload ON $tableEvalLog(upload_status)');
      await addIdx11(
          'CREATE INDEX IF NOT EXISTS idx_eval_log_captured ON $tableEvalLog(captured_at DESC)');
    }
    if (from < 12) {
      // v12 — Add village name, sub-village, and Shasthya Shebika columns to
      // members table to enable SS / village / sub-village filter UI.
      Future<void> addCol12(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* column already present */}
      }
      await addCol12('ALTER TABLE $tableMembers ADD COLUMN village_name TEXT');
      await addCol12('ALTER TABLE $tableMembers ADD COLUMN sub_village_id TEXT');
      await addCol12('ALTER TABLE $tableMembers ADD COLUMN sub_village_name TEXT');
      await addCol12(
          'ALTER TABLE $tableMembers ADD COLUMN shasthya_shebika_id TEXT');
    }
    if (from < 13) {
      // v13 — Add village_name to patients table so the sub-village text
      // name (e.g. "NAMATARI-00") stored during member sync is available
      // for display without a cross-namespace ID lookup via UserHierarchyService.
      Future<void> addCol13(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* column already present */}
      }
      await addCol13(
          'ALTER TABLE $tablePatients ADD COLUMN village_name TEXT');
    }
    if (from < 14) {
      // v14 — Spec §2.8 band+modifier risk model. risk_band column repurposed
      // to carry `band1`/`band2`/`band3`/`band4`; risk_modifier added for the
      // `a`/`b`/`none` letter modifier. risk_score column retained as the
      // numeric sort rank (sortRankFor(band, modifier)) — DESC ORDER BY still
      // yields the spec sort sequence 1a → 1b → 1 → 2a → 2b → 2 → 3a → 3b → 3 → 4.
      Future<void> addCol14(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* column already present */}
      }
      await addCol14(
          'ALTER TABLE $tablePatients ADD COLUMN risk_modifier TEXT');
      // Stale rows: clear the legacy 0–100 score + old wire tags so the
      // first post-upgrade recompute pass fills them with the new shape.
      await db.execute(
          'UPDATE $tablePatients SET risk_score = NULL, risk_band = NULL, risk_modifier = NULL');
    }
    if (from < 15) {
      // v15 — AI response cache for briefing + programme-recommendation
      // (and future AI surfaces). Keyed by `{kind}:{scopeId}` with a content
      // hash so cache invalidates when the input changes (e.g. SK edits the
      // symptom set before re-entering Step 2).
      Future<void> addTbl15(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* table already present */}
      }
      Future<void> addIdx15(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* index already present */}
      }
      await addTbl15('''
        CREATE TABLE IF NOT EXISTS $tableAiResponseCache (
          cache_key TEXT PRIMARY KEY,
          kind TEXT NOT NULL,
          content_hash TEXT NOT NULL,
          payload TEXT NOT NULL,
          created_at INTEGER NOT NULL,
          expires_at INTEGER NOT NULL
        )''');
      await addIdx15(
          'CREATE INDEX IF NOT EXISTS idx_ai_cache_kind ON $tableAiResponseCache(kind)');
      await addIdx15(
          'CREATE INDEX IF NOT EXISTS idx_ai_cache_expires ON $tableAiResponseCache(expires_at)');
    }
    if (from < 16) {
      // v16 — Micro-coaching module cache + progress tables.
      Future<void> addTbl16(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* table already present */}
      }
      await addTbl16('''
        CREATE TABLE IF NOT EXISTS $tableCoachingModules (
          id TEXT PRIMARY KEY,
          domain TEXT NOT NULL,
          title_en TEXT NOT NULL,
          title_bn TEXT NOT NULL,
          estimated_minutes INTEGER NOT NULL DEFAULT 5,
          raw_json TEXT NOT NULL,
          priority_today INTEGER NOT NULL DEFAULT 0,
          synced_at INTEGER NOT NULL
        )''');
      await addTbl16('''
        CREATE TABLE IF NOT EXISTS $tableCoachingProgress (
          module_id TEXT PRIMARY KEY,
          passed INTEGER NOT NULL DEFAULT 0,
          quiz_score REAL NOT NULL DEFAULT 0.0,
          last_card_viewed INTEGER NOT NULL DEFAULT -1,
          updated_at INTEGER NOT NULL
        )''');
    }
    if (from < 17) {
      Future<void> addCol17(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* column already present */}
      }
      await addCol17('ALTER TABLE $tableMembers ADD COLUMN reference_id TEXT');
    }
    if (from < 18) {
      // v18 — Extended member demographic fields matching Android
      // HouseholdMemberEntity: maritalStatus, disability, guardianId,
      // guardianFhirId, latitude, longitude, idType.
      Future<void> addCol18(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* column already present */}
      }
      await addCol18('ALTER TABLE $tableMembers ADD COLUMN marital_status TEXT');
      await addCol18('ALTER TABLE $tableMembers ADD COLUMN disability TEXT');
      await addCol18('ALTER TABLE $tableMembers ADD COLUMN guardian_id TEXT');
      await addCol18('ALTER TABLE $tableMembers ADD COLUMN guardian_fhir_id TEXT');
      await addCol18('ALTER TABLE $tableMembers ADD COLUMN latitude REAL');
      await addCol18('ALTER TABLE $tableMembers ADD COLUMN longitude REAL');
      await addCol18('ALTER TABLE $tableMembers ADD COLUMN id_type TEXT');
    }
    if (from < 19) {
      // v19 — pregnancyEpisodeId on local_assessments, matching Android's
      // PregnancyDetails.pregnancyEpisodeId sent in offline-sync/create for
      // ANC/PNC encounters so the server can link sequential visits.
      try {
        await db.execute(
            'ALTER TABLE $tableLocalAssessments ADD COLUMN pregnancy_episode_id TEXT');
      } catch (_) {/* column already present */}
    }
    if (from < 20) {
      // v20 — Backfill patients.village_id with the sub-village ID from the
      // members table for any record that still holds the parent village ID.
      // Android scopes member-assessment-history pulls to sub-village IDs
      // (e.g. [203, 204, 206]) — assessments tagged with the parent village (34)
      // are invisible to Android. The offline_sync_service now writes
      // sub_village_id → patients.village_id for new syncs; this migration
      // repairs existing rows from before that fix.
      try {
        await db.execute('''
          UPDATE $tablePatients
          SET village_id = (
            SELECT sub_village_id FROM $tableMembers
            WHERE ($tableMembers.patient_id = $tablePatients.id
                   OR $tableMembers.id = $tablePatients.id)
              AND $tableMembers.sub_village_id IS NOT NULL
            LIMIT 1
          )
          WHERE EXISTS (
            SELECT 1 FROM $tableMembers
            WHERE ($tableMembers.patient_id = $tablePatients.id
                   OR $tableMembers.id = $tablePatients.id)
              AND $tableMembers.sub_village_id IS NOT NULL
          )
        ''');
      } catch (e) {
        // Non-fatal: existing records fall back to current villageId;
        // the next full sync will refresh them correctly.
        // ignore: avoid_print
        print('[DB v20] villageId backfill failed (non-fatal): $e');
      }
    }
    if (from < 21) {
      // v21 — Store EDD (epoch ms) on the pregnancy snapshot so Form 2 can
      // derive gestational age without requiring the server to include LMP in
      // individual assessment history rows.
      try {
        await db.execute(
          'ALTER TABLE $tablePregnancySnapshot ADD COLUMN edd_date INTEGER',
        );
      } catch (_) {/* column already present — safe to ignore */}
    }
    if (from < 22) {
      // v22 — Store LMP (epoch ms) directly from pregnancyInfos[].lmpDate.
      // Preferred over deriving from EDD; avoids rounding errors and handles
      // cases where server omits EDD but includes LMP.
      try {
        await db.execute(
          'ALTER TABLE $tablePregnancySnapshot ADD COLUMN lmp_date INTEGER',
        );
      } catch (_) {/* column already present — safe to ignore */}
    }
    if (from < 23) {
      // v23 — Remediation: devices that reached schemaVersion=22 before the
      // v21/v22 ALTER TABLE migrations were included in the build still lack
      // edd_date and/or lmp_date. Re-apply both; the try/catch makes this
      // idempotent if they already exist.
      try {
        await db.execute(
          'ALTER TABLE $tablePregnancySnapshot ADD COLUMN edd_date INTEGER',
        );
      } catch (_) {/* already present */}
      try {
        await db.execute(
          'ALTER TABLE $tablePregnancySnapshot ADD COLUMN lmp_date INTEGER',
        );
      } catch (_) {/* already present */}
    }

    if (from < 24) {
      // v24 — AI provenance on visit drafts: which draft values were filled
      // by the realtime ASR scribe (sources + verbatim transcript segments),
      // so restored drafts keep the "AI-filled — verify" marking.
      try {
        await db.execute(
          'ALTER TABLE $tableAssessmentDraft ADD COLUMN field_sources TEXT',
        );
      } catch (_) {/* already present */}
    }
    if (from < 25) {
      // v25 — Follow-up call/close lifecycle. The device logs call attempts
      // against server-minted follow-ups; those rows flip to NotSynced and
      // ride the next offline-sync/create push with their calls inline
      // (mirrors Android FollowUp + FollowUpCall).
      Future<void> addCol25(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* column already present */}
      }
      await addCol25(
          'ALTER TABLE $tableFollowUps ADD COLUMN backend_id INTEGER');
      await addCol25(
          "ALTER TABLE $tableFollowUps ADD COLUMN sync_status TEXT DEFAULT 'Success'");
      await addCol25(
          'ALTER TABLE $tableFollowUps ADD COLUMN updated_at INTEGER');
      try {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS $tableFollowUpCalls (
            id TEXT PRIMARY KEY,
            follow_up_id TEXT NOT NULL,
            call_date INTEGER,
            duration REAL,
            status TEXT,
            reason TEXT,
            other_reason TEXT,
            patient_status TEXT,
            attempts INTEGER,
            latitude TEXT,
            longitude TEXT,
            is_synced INTEGER NOT NULL DEFAULT 0,
            raw_json TEXT
          )''');
      } catch (_) {/* table already present */}
      try {
        await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_fu_call_parent ON $tableFollowUpCalls(follow_up_id)');
      } catch (_) {/* index already present */}
    }
    if (from < 26) {
      // v26 — Clinical record tables: screenings, NCD medical reviews,
      // diagnoses, treatment details, and Rx-Buddy check-ins. All additive.
      Future<void> addTbl26(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* table already present */}
      }
      Future<void> addIdx26(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* index already present */}
      }
      await addTbl26('''
        CREATE TABLE IF NOT EXISTS $tableScreenings (
          id TEXT PRIMARY KEY,
          patient_id TEXT NOT NULL,
          programme TEXT NOT NULL,
          screening_date INTEGER NOT NULL,
          raw_json TEXT NOT NULL,
          sync_status TEXT NOT NULL DEFAULT 'pending',
          created_at INTEGER,
          updated_at INTEGER
        )''');
      await addIdx26(
          'CREATE INDEX IF NOT EXISTS idx_screening_patient ON $tableScreenings(patient_id)');
      await addIdx26(
          'CREATE INDEX IF NOT EXISTS idx_screening_sync ON $tableScreenings(sync_status)');

      await addTbl26('''
        CREATE TABLE IF NOT EXISTS $tableNcdMedicalReviews (
          id TEXT PRIMARY KEY,
          patient_id TEXT NOT NULL,
          visit_date INTEGER NOT NULL,
          bp_systolic INTEGER,
          bp_diastolic INTEGER,
          glucose_value REAL,
          glucose_type TEXT,
          on_medication INTEGER DEFAULT 0,
          raw_json TEXT NOT NULL,
          sync_status TEXT NOT NULL DEFAULT 'pending',
          created_at INTEGER,
          updated_at INTEGER
        )''');
      await addIdx26(
          'CREATE INDEX IF NOT EXISTS idx_ncd_review_patient ON $tableNcdMedicalReviews(patient_id)');
      await addIdx26(
          'CREATE INDEX IF NOT EXISTS idx_ncd_review_sync ON $tableNcdMedicalReviews(sync_status)');

      await addTbl26('''
        CREATE TABLE IF NOT EXISTS $tableDiagnoses (
          id TEXT PRIMARY KEY,
          patient_id TEXT NOT NULL,
          diagnosis_code TEXT NOT NULL,
          diagnosis_label TEXT,
          programme TEXT,
          confirmed_at INTEGER,
          raw_json TEXT NOT NULL,
          sync_status TEXT NOT NULL DEFAULT 'pending',
          created_at INTEGER,
          updated_at INTEGER
        )''');
      await addIdx26(
          'CREATE INDEX IF NOT EXISTS idx_diagnosis_patient ON $tableDiagnoses(patient_id)');
      await addIdx26(
          'CREATE INDEX IF NOT EXISTS idx_diagnosis_code ON $tableDiagnoses(diagnosis_code)');

      await addTbl26('''
        CREATE TABLE IF NOT EXISTS $tableTreatmentDetails (
          id TEXT PRIMARY KEY,
          patient_id TEXT NOT NULL,
          programme TEXT,
          medication_name TEXT,
          dosage TEXT,
          frequency TEXT,
          start_date INTEGER,
          end_date INTEGER,
          raw_json TEXT NOT NULL,
          sync_status TEXT NOT NULL DEFAULT 'pending',
          created_at INTEGER,
          updated_at INTEGER
        )''');
      await addIdx26(
          'CREATE INDEX IF NOT EXISTS idx_treatment_patient ON $tableTreatmentDetails(patient_id)');

      await addTbl26('''
        CREATE TABLE IF NOT EXISTS $tableRxBuddyCheckins (
          id TEXT PRIMARY KEY,
          patient_id TEXT NOT NULL,
          check_date INTEGER NOT NULL,
          medications_taken INTEGER NOT NULL DEFAULT 0,
          notes TEXT,
          raw_json TEXT,
          sync_status TEXT NOT NULL DEFAULT 'pending',
          created_at INTEGER,
          updated_at INTEGER
        )''');
      await addIdx26(
          'CREATE INDEX IF NOT EXISTS idx_rx_buddy_patient ON $tableRxBuddyCheckins(patient_id)');
      await addIdx26(
          'CREATE INDEX IF NOT EXISTS idx_rx_buddy_date ON $tableRxBuddyCheckins(check_date DESC)');
      await addIdx26(
          'CREATE INDEX IF NOT EXISTS idx_rx_buddy_sync ON $tableRxBuddyCheckins(sync_status)');
    }
    if (from < 27) {
      // v27 — delivery_date_millis on pregnancy snapshot so postpartum state
      // survives across visits without waiting for a server re-sync.
      Future<void> addCol27(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* column already present */}
      }
      await addCol27(
          'ALTER TABLE $tablePregnancySnapshot ADD COLUMN delivery_date_millis INTEGER');
    }
    if (from < 28) {
      // v28 — Remediation: devices that were upgraded to v27 by a commit where
      // the v27 migration was misplaced inside the v26 block never got the
      // ALTER TABLE and are stuck at schemaVersion=27 with the column absent.
      // Safe to re-run — catch swallows "duplicate column" if already present.
      try {
        await db.execute(
            'ALTER TABLE $tablePregnancySnapshot ADD COLUMN delivery_date_millis INTEGER');
      } catch (_) {/* column already present — no-op */}
    }
    if (from < 29) {
      // v29 — Chat history and coaching FAQ cache tables.
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $tableChatMessages (
          id TEXT PRIMARY KEY,
          role TEXT NOT NULL,
          text TEXT NOT NULL,
          timestamp_ms INTEGER NOT NULL,
          suggested_questions TEXT
        )''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $tableCoachingFaqs (
          id TEXT PRIMARY KEY,
          question_en TEXT NOT NULL,
          question_bn TEXT,
          occurrence_count INTEGER NOT NULL DEFAULT 0,
          rank INTEGER NOT NULL DEFAULT 0,
          synced_at INTEGER NOT NULL
        )''');
    }
    if (from < 30) {
      // v30 — Add reference_id to households for local-placeholder deduplication.
      try {
        await db.execute(
            'ALTER TABLE $tableHouseholds ADD COLUMN reference_id TEXT');
      } catch (_) {/* column already present — no-op */}
    }
    if (from < 31) {
      // v31 — Programme-computed encounter.customStatus (e.g. HIGH_RISK_PW),
      // evaluated at submit time where the member's DOB is available. This
      // is also, independently, the fix for LocalAssessmentDao.insert()
      // always including a custom_status value (LocalAssessmentEntity
      // .toDb()) that was never actually added to this table's schema here
      // — every insert() silently threw "no column named custom_status" on
      // any device whose DB predates this fix.
      try {
        await db.execute(
            'ALTER TABLE $tableLocalAssessments ADD COLUMN custom_status TEXT');
      } catch (_) {/* column already present — no-op */}
    }
    if (from < 32) {
      // v32 — pnc_visit_no on pregnancy snapshot (Spice PregnancyDetail.pncVisitNo).
      // Incremented on each PNC_MOTHER save; seeded from pregnancyInfos[] sync.
      try {
        await db.execute(
            'ALTER TABLE $tablePregnancySnapshot ADD COLUMN pnc_visit_no INTEGER');
      } catch (_) {/* column already present — no-op */}
    }
    if (from < 33) {
      // v33 — anc_visit_no on pregnancy snapshot (Spice PregnancyDetail.ancVisitNo).
      try {
        await db.execute(
            'ALTER TABLE $tablePregnancySnapshot ADD COLUMN anc_visit_no INTEGER');
      } catch (_) {/* column already present — no-op */}
    }
    if (from < 34) {
      // v34 — status/missed_reason on immunisations: the EPI "Update Status"
      // sheet now supports recording a milestone as explicitly Missed (with
      // a reason), not just Vaccinated. Nullable/additive — existing rows
      // are unaffected (both default to NULL, read as "no explicit outcome
      // recorded yet", identical to pre-migration behaviour). Renumbered
      // from an original v31/v32 pair to slot in after the v31-33 chain
      // above, which landed on main independently and claimed the same
      // version numbers for unrelated migrations (one of which — v31's
      // local_assessments.custom_status — turned out to already be this
      // migration's other half, so that part is not duplicated here).
      Future<void> addCol34(String ddl) async {
        try {
          await db.execute(ddl);
        } catch (_) {/* column already present — no-op */}
      }
      await addCol34('ALTER TABLE $tableImmunisations ADD COLUMN status TEXT');
      await addCol34(
          'ALTER TABLE $tableImmunisations ADD COLUMN missed_reason TEXT');
    }
    if (from < 35) {
      // v35 — referral_facility on immunisations: the Refer flow already
      // captures a facility alongside the missed reason, but nothing
      // persisted it locally, so the timeline couldn't show "Facility: X"
      // inline on a referred milestone. Nullable/additive. Renumbered from
      // v33 for the same reason as v34 above.
      try {
        await db.execute(
            'ALTER TABLE $tableImmunisations ADD COLUMN referral_facility TEXT');
      } catch (_) {/* column already present — no-op */}
    }
    if (from < 36) {
      // v36 — Spice-parity local identity: INTEGER autoincrement PKs for
      // households/members, unique fhir_id, household_fhir_id on members.
      // Greenfield / pre-install only — drop+recreate (no device fleet).
      await db.execute('DROP TABLE IF EXISTS $tableMembers');
      await db.execute('DROP TABLE IF EXISTS $tableHouseholds');
      await db.execute('''
        CREATE TABLE $tableHouseholds (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          fhir_id TEXT,
          reference_id TEXT,
          household_no TEXT,
          name TEXT,
          village TEXT,
          village_id TEXT,
          member_count INTEGER,
          landmark TEXT,
          head_phone_number TEXT,
          head_phone_number_category TEXT,
          latitude REAL,
          longitude REAL,
          is_owned_an_improved_latrine INTEGER DEFAULT 0,
          is_owned_hand_washing_facility INTEGER DEFAULT 0,
          is_owned_a_treated_bed_net INTEGER DEFAULT 0,
          bed_net_count INTEGER,
          version TEXT,
          last_updated TEXT,
          created_at INTEGER,
          updated_at INTEGER,
          sync_status TEXT DEFAULT 'Success',
          raw_json TEXT
        )''');
      await db.execute(
          'CREATE UNIQUE INDEX IF NOT EXISTS idx_households_fhir_id '
          'ON $tableHouseholds(fhir_id) WHERE fhir_id IS NOT NULL');
      await db.execute('''
        CREATE TABLE $tableMembers (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          fhir_id TEXT,
          household_id INTEGER,
          household_fhir_id TEXT,
          household_reference_id TEXT,
          reference_id TEXT,
          name TEXT,
          gender TEXT,
          dob TEXT,
          phone TEXT,
          phone_number_category TEXT,
          national_id TEXT,
          patient_id TEXT,
          village_id TEXT,
          village_name TEXT,
          sub_village_id TEXT,
          sub_village_name TEXT,
          shasthya_shebika_id TEXT,
          is_active INTEGER,
          is_household_head INTEGER,
          is_pregnant INTEGER,
          relation TEXT,
          initial TEXT,
          signature TEXT,
          local_signature_file TEXT,
          mother_patient_id TEXT,
          mother_reference_id TEXT,
          marital_status TEXT,
          disability TEXT,
          guardian_id TEXT,
          guardian_fhir_id TEXT,
          latitude REAL,
          longitude REAL,
          id_type TEXT,
          version TEXT,
          last_updated TEXT,
          created_at INTEGER,
          updated_at INTEGER,
          sync_status TEXT DEFAULT 'Success',
          deceased_reason TEXT,
          raw_json TEXT
        )''');
      await db.execute(
          'CREATE UNIQUE INDEX IF NOT EXISTS idx_members_fhir_id '
          'ON $tableMembers(fhir_id) WHERE fhir_id IS NOT NULL');
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_members_hh ON $tableMembers(household_id)');
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_members_name ON $tableMembers(name)');
    }
    if (from < 37) {
      // v37 — households keep the sub-village alongside the parent village.
      // Storing one collapsed id made every add-member write the same value
      // into both member columns, which the FHIR mapper rejects.
      for (final sql in [
        'ALTER TABLE $tableHouseholds ADD COLUMN sub_village_id TEXT',
        'ALTER TABLE $tableHouseholds ADD COLUMN sub_village_name TEXT',
      ]) {
        try {
          await db.execute(sql);
        } on DatabaseException catch (e) {
          if (!e.toString().contains('duplicate column')) rethrow;
        }
      }
    }
    if (from < 38) {
      // v38 — assessments get their own numeric reference_id. offline-sync
      // correlates every entity by a Long referenceId (Android sends the
      // Assessment row PK); our PK is a UUID, so we were sending the member's
      // local id instead. That collided across assessments for the same member
      // and made a Failed entity impossible to attribute back to one row.
      try {
        await db.execute(
            'ALTER TABLE $tableLocalAssessments ADD COLUMN reference_id INTEGER');
      } on DatabaseException catch (e) {
        if (!e.toString().contains('duplicate column')) rethrow;
      }
      await db.execute(
          'UPDATE $tableLocalAssessments SET reference_id = rowid '
          'WHERE reference_id IS NULL');
      await db.execute(
          'CREATE UNIQUE INDEX IF NOT EXISTS idx_local_assessments_reference '
          'ON $tableLocalAssessments(reference_id) WHERE reference_id IS NOT NULL');
    }
    if (from < 39) {
      // v39 — Spice PregnancyDetail obstetric / ANC continuity fields on the
      // local pregnancy snapshot (gravida, illness, TT, facility, weight…).
      for (final sql in [
        'ALTER TABLE $tablePregnancySnapshot ADD COLUMN gravida INTEGER',
        'ALTER TABLE $tablePregnancySnapshot ADD COLUMN parity INTEGER',
        'ALTER TABLE $tablePregnancySnapshot ADD COLUMN living_children INTEGER',
        'ALTER TABLE $tablePregnancySnapshot ADD COLUMN age_of_last_child TEXT',
        'ALTER TABLE $tablePregnancySnapshot ADD COLUMN pregnancy_test TEXT',
        'ALTER TABLE $tablePregnancySnapshot ADD COLUMN previous_pregnancy_complications TEXT',
        'ALTER TABLE $tablePregnancySnapshot ADD COLUMN existing_illness TEXT',
        'ALTER TABLE $tablePregnancySnapshot ADD COLUMN on_treatment TEXT',
        'ALTER TABLE $tablePregnancySnapshot ADD COLUMN tt_td_completed TEXT',
        'ALTER TABLE $tablePregnancySnapshot ADD COLUMN facility_identified_for_delivery TEXT',
        'ALTER TABLE $tablePregnancySnapshot ADD COLUMN anc_weight REAL',
        'ALTER TABLE $tablePregnancySnapshot ADD COLUMN last_anc_visit_date_ms INTEGER',
      ]) {
        try {
          await db.execute(sql);
        } on DatabaseException catch (e) {
          if (!e.toString().contains('duplicate column')) rethrow;
        }
      }
    }
    if (from < 40) {
      // v40 — nearest / user health facilities for NCD referral site spinner
      // (Android HealthFacilityEntity from static-data user-data).
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $tableHealthFacilities (
          id TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          fhir_id TEXT,
          phone_number TEXT,
          is_default INTEGER NOT NULL DEFAULT 0,
          is_user_site INTEGER NOT NULL DEFAULT 0,
          tenant_id TEXT,
          district_id TEXT,
          chiefdom_id TEXT
        )''');
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_health_facilities_default '
          'ON $tableHealthFacilities(is_default DESC)');
    }
    if (from < 41) {
      // v41 — pregnancy_episodes: a real per-pregnancy entity (one row per
      // pregnancy, UUID id = pregnancyEpisodeId) replacing the ambiguity of
      // $tablePregnancySnapshot's single-row-per-patient model. See
      // lib/core/db/pregnancy_episode_dao.dart.
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $tablePregnancyEpisodes (
          id TEXT PRIMARY KEY,
          patient_id TEXT NOT NULL,
          started_at INTEGER NOT NULL,
          closed_at INTEGER,
          high_risk_pregnant_woman INTEGER NOT NULL DEFAULT 0,
          has_gaps_in_anc INTEGER NOT NULL DEFAULT 0,
          is_postpartum_window INTEGER NOT NULL DEFAULT 0,
          is_near_term_anc INTEGER NOT NULL DEFAULT 0,
          had_delivery_complications INTEGER NOT NULL DEFAULT 0,
          has_pnc_illness INTEGER NOT NULL DEFAULT 0,
          updated_at INTEGER,
          edd_date INTEGER,
          lmp_date INTEGER,
          delivery_date_millis INTEGER,
          anc_visit_no INTEGER,
          pnc_visit_no INTEGER,
          gravida INTEGER,
          parity INTEGER,
          living_children INTEGER,
          age_of_last_child TEXT,
          pregnancy_test TEXT,
          previous_pregnancy_complications TEXT,
          existing_illness TEXT,
          on_treatment TEXT,
          tt_td_completed TEXT,
          facility_identified_for_delivery TEXT,
          anc_weight REAL,
          last_anc_visit_date_ms INTEGER
        )''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_pregnancy_episodes_patient_open '
        'ON $tablePregnancyEpisodes(patient_id, closed_at)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_pregnancy_episodes_patient_started '
        'ON $tablePregnancyEpisodes(patient_id, started_at DESC)',
      );

      // One-time backfill: one episode row per existing snapshot row. This
      // can only recover the single most-recent pregnancy per patient — the
      // snapshot table already collapsed any earlier episode's data before
      // this migration ever ran, so there is nothing earlier to recover.
      // Open/closed is inferred from delivery_date_millis.
      final snapshotRows = await db.query(tablePregnancySnapshot);
      const uuid = Uuid();
      for (final row in snapshotRows) {
        final deliveryMs = row['delivery_date_millis'] as int?;
        final lmpMs = row['lmp_date'] as int?;
        final updatedAt = row['updated_at'] as int?;
        final startedAt = lmpMs ?? updatedAt ?? DateTime.now().millisecondsSinceEpoch;
        await db.insert(tablePregnancyEpisodes, {
          'id': uuid.v4(),
          'patient_id': row['patient_id'],
          'started_at': startedAt,
          'closed_at': deliveryMs,
          'high_risk_pregnant_woman': row['high_risk_pregnant_woman'],
          'has_gaps_in_anc': row['has_gaps_in_anc'],
          'is_postpartum_window': row['is_postpartum_window'],
          'is_near_term_anc': row['is_near_term_anc'],
          'had_delivery_complications': row['had_delivery_complications'],
          'has_pnc_illness': row['has_pnc_illness'],
          'updated_at': row['updated_at'],
          'edd_date': row['edd_date'],
          'lmp_date': row['lmp_date'],
          'delivery_date_millis': row['delivery_date_millis'],
          'anc_visit_no': row['anc_visit_no'],
          'pnc_visit_no': row['pnc_visit_no'],
          'gravida': row['gravida'],
          'parity': row['parity'],
          'living_children': row['living_children'],
          'age_of_last_child': row['age_of_last_child'],
          'pregnancy_test': row['pregnancy_test'],
          'previous_pregnancy_complications': row['previous_pregnancy_complications'],
          'existing_illness': row['existing_illness'],
          'on_treatment': row['on_treatment'],
          'tt_td_completed': row['tt_td_completed'],
          'facility_identified_for_delivery': row['facility_identified_for_delivery'],
          'anc_weight': row['anc_weight'],
          'last_anc_visit_date_ms': row['last_anc_visit_date_ms'],
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      ConsoleLog.step(
        '  → v41 backfilled ${snapshotRows.length} pregnancy_episodes row(s) '
        'from $tablePregnancySnapshot',
      );
    }
    if (from < 42) {
      // v42 — AI Scribe / counselling telemetry. Additive and non-PHI; see
      // lib/core/telemetry/telemetry_event.dart for why these rows carry no
      // patient/member/encounter id and are excluded from [_allTables].
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $tableTelemetryEvents (
          id TEXT PRIMARY KEY,
          event_type TEXT NOT NULL,
          occurred_at INTEGER NOT NULL,
          visit_uuid TEXT,
          sk_user_id TEXT,
          captured_tenant_id INTEGER,
          app_version TEXT NOT NULL DEFAULT '',
          app_build INTEGER NOT NULL DEFAULT 0,
          payload_version INTEGER NOT NULL DEFAULT 1,
          payload TEXT NOT NULL,
          upload_status TEXT NOT NULL DEFAULT 'pending',
          uploaded_at INTEGER
        )''');
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_telemetry_occurred '
          'ON $tableTelemetryEvents(occurred_at DESC)');
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_telemetry_upload '
          'ON $tableTelemetryEvents(upload_status)');
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_telemetry_type '
          'ON $tableTelemetryEvents(event_type)');
    }
    if (from < 47) {
      // v47 — drop transcript_source, recommendation_source, referral_recommended
      // from visit_content_telemetry (devices that reached v46 with them).
      final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
        [tableVisitContentTelemetry],
      );
      if (tables.isNotEmpty) {
        final cols = await db.rawQuery(
          'PRAGMA table_info($tableVisitContentTelemetry)',
        );
        if (cols.any((c) => c['name'] == 'transcript_source')) {
          const tmp = 'visit_content_telemetry_v47';
          await db.execute('''
            CREATE TABLE $tmp (
              id TEXT PRIMARY KEY,
              visit_uuid TEXT NOT NULL UNIQUE,
              patient_id TEXT NOT NULL,
              transcript TEXT,
              transcript_captured_at INTEGER,
              whatsapp_summary TEXT,
              referral_recommendation TEXT,
              summary_started_at INTEGER,
              summary_end_at INTEGER,
              sk_user_id TEXT,
              captured_tenant_id INTEGER,
              occurred_at INTEGER NOT NULL,
              upload_status TEXT NOT NULL DEFAULT 'pending',
              uploaded_at INTEGER
            )''');
          await db.execute('''
            INSERT INTO $tmp (
              id, visit_uuid, patient_id, transcript, transcript_captured_at,
              whatsapp_summary, referral_recommendation, summary_started_at,
              summary_end_at, sk_user_id, captured_tenant_id, occurred_at,
              upload_status, uploaded_at
            )
            SELECT
              id, visit_uuid, patient_id, transcript, transcript_captured_at,
              whatsapp_summary, referral_recommendation, summary_started_at,
              summary_end_at, sk_user_id, captured_tenant_id, occurred_at,
              upload_status, uploaded_at
            FROM $tableVisitContentTelemetry''');
          await db.execute('DROP TABLE $tableVisitContentTelemetry');
          await db.execute(
              'ALTER TABLE $tmp RENAME TO $tableVisitContentTelemetry');
          await db.execute(
              'CREATE INDEX IF NOT EXISTS idx_visit_content_upload '
              'ON $tableVisitContentTelemetry(upload_status)');
          await db.execute(
              'CREATE INDEX IF NOT EXISTS idx_visit_content_visit '
              'ON $tableVisitContentTelemetry(visit_uuid)');
        }
      }
    }
    if (from < 46) {
      // v46 — visit-scoped AI content for product QA (transcript + summary).
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $tableVisitContentTelemetry (
          id TEXT PRIMARY KEY,
          visit_uuid TEXT NOT NULL UNIQUE,
          patient_id TEXT NOT NULL,
          transcript TEXT,
          transcript_captured_at INTEGER,
          whatsapp_summary TEXT,
          referral_recommendation TEXT,
          summary_started_at INTEGER,
          summary_end_at INTEGER,
          sk_user_id TEXT,
          captured_tenant_id INTEGER,
          occurred_at INTEGER NOT NULL,
          upload_status TEXT NOT NULL DEFAULT 'pending',
          uploaded_at INTEGER
        )''');
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_visit_content_upload '
          'ON $tableVisitContentTelemetry(upload_status)');
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_visit_content_visit '
          'ON $tableVisitContentTelemetry(visit_uuid)');
    }
    if (from < 45) {
      // v45 — member deceased reason (Spice HouseholdMember.deceasedReason).
      try {
        await db.execute(
            'ALTER TABLE $tableMembers ADD COLUMN deceased_reason TEXT');
      } catch (_) {/* column already present — no-op */}
    }
    if (from < 44) {
      // v44 — the PHI value-audit stream. Separate table from telemetry
      // because it is the only part that holds clinical values, and it IS in
      // [_allTables] so a different-SK login wipes it.
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $tableAiValueAudit (
          id TEXT PRIMARY KEY,
          visit_uuid TEXT NOT NULL,
          ai_feature TEXT NOT NULL DEFAULT 'scribe',
          field_id TEXT NOT NULL,
          ai_value TEXT,
          final_value TEXT,
          occurred_at INTEGER NOT NULL,
          upload_status TEXT NOT NULL DEFAULT 'pending',
          uploaded_at INTEGER
        )''');
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_value_audit_upload '
          'ON $tableAiValueAudit(upload_status)');
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_value_audit_visit '
          'ON $tableAiValueAudit(visit_uuid)');
    }
    if (from < 43) {
      // v43 — captured_tenant_id. A device that reached v42 may already hold
      // a queue; those rows keep a NULL here and the server falls back to the
      // uploading session's tenant for them, which is the pre-v43 behaviour.
      // Guarded because the v42 block above now creates the column outright,
      // so a device arriving at 43 in one step already has it.
      final cols = await db.rawQuery(
        'PRAGMA table_info($tableTelemetryEvents)',
      );
      final hasColumn =
          cols.any((c) => c['name'] == 'captured_tenant_id');
      if (!hasColumn) {
        await db.execute(
          'ALTER TABLE $tableTelemetryEvents ADD COLUMN captured_tenant_id INTEGER',
        );
      }
    }
    if (from < 49) {
      // v49 — Step 3 counselling helpfulness vote (LEAP-68).
      try {
        await db.execute(
          'ALTER TABLE $tableVisitContentTelemetry '
          'ADD COLUMN helpfulness_vote TEXT',
        );
      } catch (_) {
        /* column already present */
      }
    }
    if (from < 56) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $tablePregnancyDetail (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          household_member_local_id INTEGER NOT NULL,
          household_member_fhir_id TEXT,
          pregnancy_episode_id TEXT NOT NULL UNIQUE,
          last_menstrual_period TEXT,
          estimated_delivery_date TEXT,
          date_of_delivery TEXT,
          start_at TEXT,
          end_at TEXT,
          anc_visit_no INTEGER,
          gravida INTEGER,
          parity INTEGER,
          pregnant_woman_existing_illness TEXT,
          gaps_in_anc TEXT
        )''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_pregnancy_detail_member '
        'ON $tablePregnancyDetail(household_member_local_id)',
      );
    }
    if (from < 55) {
      // v55 — see createSchema's identical block for why this table exists
      // (renumbered from develop's own v50 — v50-54 already claimed above).
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $tableMemberAssessmentHistory (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          member_id INTEGER,
          member_fhir_id TEXT,
          visit_date TEXT NOT NULL,
          service_provided TEXT,
          encounter_id TEXT,
          custom_status TEXT,
          latest_visit INTEGER NOT NULL DEFAULT 0,
          referral_status TEXT,
          referral_reason TEXT,
          next_follow_up_date TEXT,
          practitioner_id TEXT,
          observations_json TEXT,
          shasthya_shebika_id TEXT
        )''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_mah_visit_date ON $tableMemberAssessmentHistory(visit_date)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_mah_member_id ON $tableMemberAssessmentHistory(member_id)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_mah_encounter ON $tableMemberAssessmentHistory(encounter_id)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_mah_member_service_visit '
        'ON $tableMemberAssessmentHistory(member_id, service_provided, visit_date)',
      );
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $tableSsLinkedVillages (
          shasthya_shebika_id TEXT NOT NULL,
          sub_village_id TEXT NOT NULL,
          PRIMARY KEY (shasthya_shebika_id, sub_village_id)
        )''');
    }
    if (from < 48) {
      // v48 — training audio sample queue for voice sample collection.
      // Additive; safe on devices arriving from any prior version.
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $tableAudioSamples (
          id TEXT PRIMARY KEY,
          encounter_id TEXT NOT NULL,
          fhir_encounter_id TEXT,
          local_file_path TEXT NOT NULL,
          scribe_mode TEXT NOT NULL DEFAULT 'formPrefill',
          language TEXT NOT NULL DEFAULT 'bn',
          upload_status TEXT NOT NULL DEFAULT 'pending',
          retry_count INTEGER NOT NULL DEFAULT 0,
          next_retry_at INTEGER,
          created_at INTEGER NOT NULL
        )''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_audio_samples_status '
        'ON $tableAudioSamples(upload_status)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_audio_samples_encounter '
        'ON $tableAudioSamples(encounter_id)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_audio_samples_retry '
        'ON $tableAudioSamples(next_retry_at)',
      );
    }
    if (from < 50) {
      // v50 — see createSchema's identical block for why this table exists.
      // (Renumbered from v42, then v49 — develop independently claimed
      // v42-49 above, including its own v48/v49 for assistant_content_telemetry.)
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $tableTeleconsultPrescriptions (
          visit_id TEXT PRIMARY KEY,
          call_log TEXT NOT NULL,
          doctor_name TEXT,
          prescription_bytes BLOB,
          invoice_bytes BLOB,
          created_at INTEGER NOT NULL
        )''');
    }
    if (from < 51) {
      // v51 — see createSchema's identical block for why this table/column
      // exist. (Renumbered from v43, then v50 for the same reason as v50
      // above.)
      try {
        await db.execute('ALTER TABLE $tableSyncMeta ADD COLUMN cursor INTEGER');
      } catch (_) {/* column already present — no-op */}
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $tableCallLogHistory (
          id TEXT PRIMARY KEY,
          sync_seq INTEGER NOT NULL,
          patient_id TEXT,
          encounter_id TEXT,
          status TEXT,
          appointment_status TEXT,
          doctor_name TEXT,
          doctor_speciality TEXT,
          doctor_facility TEXT,
          reason TEXT,
          clinical_data TEXT,
          prescription_link TEXT,
          invoice_link TEXT,
          call_date INTEGER,
          updated_at INTEGER NOT NULL,
          raw_json TEXT NOT NULL,
          fhir_encounter_id TEXT
        )''');
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_call_log_history_patient ON $tableCallLogHistory(patient_id, call_date DESC)');
    }
    if (from < 52) {
      // v52 — fhir_encounter_id: the visit's server-assigned FHIR Encounter
      // id, attached after the fact once OfflineSyncService's own
      // assessment-history sync learns it (see
      // shukhee_integration.api.consultation.attach_fhir_encounter_id on the
      // backend). Unlike encounter_id (the app's own client-minted visit id,
      // sent at booking time), this survives a full local data wipe or a
      // new device -- CallLogHistoryDao.getForEncounters matches on either.
      try {
        await db.execute(
            'ALTER TABLE $tableCallLogHistory ADD COLUMN fhir_encounter_id TEXT');
      } catch (_) {/* column already present — no-op */}
    }
    if (from < 53) {
      // v53 — teleconsult patient-consent decision audit queue (table name
      // kept as a literal: v57, below, drops it again, and nothing else in
      // this app still needs a constant for it).
      await db.execute('''
        CREATE TABLE IF NOT EXISTS teleconsult_consent_log (
          id TEXT PRIMARY KEY,
          patient_id TEXT NOT NULL,
          visit_id TEXT,
          decision TEXT NOT NULL,
          lng TEXT NOT NULL,
          consent_version TEXT,
          patient_dob TEXT,
          sk_user_id TEXT,
          captured_tenant_id INTEGER,
          occurred_at INTEGER NOT NULL,
          upload_status TEXT NOT NULL DEFAULT 'pending',
          uploaded_at INTEGER
        )''');
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_teleconsult_consent_log_upload '
          'ON teleconsult_consent_log(upload_status)');
    }
    if (from < 54) {
      // v54 — version_id: the exact Shukhee Consent Version snapshot the
      // patient saw, alongside consent_version's human-readable label.
      try {
        await db.execute(
            'ALTER TABLE teleconsult_consent_log ADD COLUMN version_id TEXT');
      } catch (_) {/* column already present — no-op */}
    }
    if (from < 56) {
      // v56 — items_checked: which structured consent checkboxes were
      // ticked, positional to get_consent's own `items` order.
      try {
        await db.execute(
            'ALTER TABLE teleconsult_consent_log ADD COLUMN items_checked TEXT');
      } catch (_) {/* column already present — no-op */}
    }
    if (from < 58) {
      // v58 — Spice PregnancyDetail fields used by service-recipient SQL.
      Future<void> addPdCol(String sql) async {
        try {
          await db.execute(sql);
        } catch (_) {/* already present */}
      }

      await addPdCol(
        'ALTER TABLE $tablePregnancyDetail ADD COLUMN high_risk_pregnant_woman TEXT',
      );
      await addPdCol(
        'ALTER TABLE $tablePregnancyDetail ADD COLUMN type_of_abortion TEXT',
      );
    }
    if (from < 59) {
      // v59 — CCE ordering: backfill follow_ups.updated_at from bundle JSON.
      await FollowUpDao.backfillUpdatedAtFromRawJson(db);
    }
    if (from < 57) {
      // v57 — teleconsult_consent_log retired: an Agreed consent decision is
      // now embedded directly onto its Call Logs row by the backend's own
      // start_consultation (sent in the same booking request -- booking
      // already requires live connectivity, so no local queue is needed), and
      // a Declined one is sent immediately, fire-and-forget, via
      // ShukheeConsentClient.recordDecline. No successor table -- nothing
      // left to carry forward from whatever this device had queued.
      await db.execute('DROP TABLE IF EXISTS teleconsult_consent_log');
    }
    if (from < 60) {
      // v60 — offline guideline packs.
      await _createGuidelinePacks(db);
    }
    if (from < 61) {
      // v61 — indexes on members/patients.patient_id (Members list opens).
      await _createPatientIdIndexes(db);
    }
    if (from < 62) {
      // v62 — household registration fields on the row, so Offline Sync
      // retries send the same household the first push did (single source of
      // truth for HouseholdWireBuilder). Member rows from before v62 may
      // still hold English labels ("Male", "yes"); they need no rewrite —
      // HouseholdWireBuilder maps labels to option ids at push time
      // (EnrollmentOptionIds → FieldOption.matchId).
      await _addHouseholdRegistrationColumns(db);
      await _addTxnIds(db);
    }
    if (from < 63) {
      // v63 — mark households registered on this phone from now on. Every
      // existing row stays 0: pulled rows and rows from older builds lack
      // fields the server holds, and the server's household update blanks
      // any field it is not sent, so they are never re-sent as updates.
      try {
        await db.execute('ALTER TABLE $tableHouseholds '
            'ADD COLUMN registered_on_device INTEGER DEFAULT 0');
      } catch (_) {
        /* column already present — no-op */
      }
    }
    if (from < 64) {
      // v64 — assessment txnId (Spice Assessment.txnId), so the server can
      // skip an assessment it already ingested when a lost reply makes us
      // resend it. Rows still waiting to sync get theirs now.
      final table = await db.rawQuery(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
        [tableLocalAssessments],
      );
      if (table.isNotEmpty) await _addAssessmentTxnIds(db);
    }
    if (from < 65) {
      // v65 — Spice PregnancyDetail.pncVisitNo. The next pregnancy-detail
      // rebuild fills it from the episode's PNC visits.
      try {
        await db.execute(
          'ALTER TABLE $tablePregnancyDetail ADD COLUMN pnc_visit_no INTEGER',
        );
      } catch (_) {
        /* column already present */
      }
    }
    if (from < 66) {
      // v66 — member QR code (Spice HouseholdMemberEntity.qr_code), assigned
      // optionally when the SK adds a member. Pulled rows fill it on the next
      // member sync; nothing to backfill.
      try {
        await db.execute(
          'ALTER TABLE $tableMembers ADD COLUMN qr_code TEXT',
        );
      } catch (_) {
        /* column already present */
      }
    }
    if (from < 67) {
      // v67 — a member edit can change only the QR code, so qr_code joins
      // the columns that give a member a new txnId (else the server drops
      // the edit as already seen). The edit trigger is rebuilt with it.
      await db.execute('DROP TRIGGER IF EXISTS trg_${tableMembers}_txn_edit');
      await _createTxnIdTriggers(db);
    }
    if (from < 68) {
      // v68 — why the SK gave a thumbs-down on the counselling message, as a
      // JSON array of codes.
      final cols = await db.rawQuery(
        'PRAGMA table_info($tableVisitContentTelemetry)',
      );
      // No columns means no table here: nothing to alter.
      if (cols.isNotEmpty &&
          !cols.any((c) => c['name'] == 'helpfulness_reasons')) {
        await db.execute(
          'ALTER TABLE $tableVisitContentTelemetry '
          'ADD COLUMN helpfulness_reasons TEXT',
        );
      }
    }
  }

  static Future<void> _addAssessmentTxnIds(Database db) async {
    try {
      await db.execute(
        'ALTER TABLE $tableLocalAssessments ADD COLUMN txn_id TEXT',
      );
    } catch (_) {
      /* column already present — no-op */
    }
    await _createAssessmentTxnIdTrigger(db);
    await db.execute(
      'UPDATE $tableLocalAssessments SET txn_id = ($_uuidV4Sql) '
      "WHERE txn_id IS NULL AND COALESCE(sync_status, '') <> 'success'",
    );
  }

  /// Gives every new assessment its txnId (Spice `ensureAssessmentTxnIdValue`:
  /// one id per assessment, kept for every retry). Unlike households and
  /// members there is no edit trigger: Spice never re-keys an assessment.
  static Future<void> _createAssessmentTxnIdTrigger(Database db) async {
    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS trg_${tableLocalAssessments}_txn_insert
      AFTER INSERT ON $tableLocalAssessments WHEN NEW.txn_id IS NULL
      BEGIN
        UPDATE $tableLocalAssessments SET txn_id = ($_uuidV4Sql)
        WHERE id = NEW.id;
      END''');
  }

  static Future<void> _addHouseholdRegistrationColumns(Database db) async {
    const columns = {
      'household_type': 'TEXT',
      'household_head_occupation': 'TEXT',
      'other_occupation': 'TEXT',
      'monthly_income': 'REAL',
      'monthly_income_range': 'TEXT',
      'disability_persons_count': 'INTEGER',
      'shasthya_shebika_id': 'TEXT',
      'created_by_spice_user_id': 'TEXT',
    };
    for (final entry in columns.entries) {
      try {
        await db.execute(
          'ALTER TABLE $tableHouseholds ADD COLUMN ${entry.key} ${entry.value}',
        );
      } catch (_) {
        /* column already present — no-op */
      }
    }
    // Spice keeps the original registrar on the row (BaseEntity.created_by,
    // HouseHoldMember.createdByRoleName / shasthyaKormiId) and re-sends it,
    // so an edit by another SK never reassigns ownership on the server.
    const memberColumns = [
      'created_by_spice_user_id',
      'created_by_role_name',
      'shasthya_kormi_id',
    ];
    for (final col in memberColumns) {
      try {
        await db.execute('ALTER TABLE $tableMembers ADD COLUMN $col TEXT');
      } catch (_) {
        /* column already present — no-op */
      }
    }
  }

  /// SQLite expression for a random RFC-4122 v4 UUID — the same shape as
  /// Spice's `TxnIds.new()` (`UUID.randomUUID()`).
  static const _uuidV4Sql =
      "lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' || "
      "substr(lower(hex(randomblob(2))), 2) || '-' || "
      "substr('89ab', 1 + (abs(random()) % 4), 1) || "
      "substr(lower(hex(randomblob(2))), 2) || '-' || lower(hex(randomblob(6)))";

  /// Columns whose change is a real household edit the server must apply.
  /// Sync bookkeeping (sync_status, fhir_id, reference_id, updated_at,
  /// version, last_updated, raw_json, created_by_*) is deliberately absent:
  /// a status flip or a server-id stamp is a retry, not a new edit.
  static const _householdTxnColumns = [
    'household_no',
    'name',
    'village',
    'village_id',
    'sub_village_id',
    'sub_village_name',
    'member_count',
    'landmark',
    'head_phone_number',
    'head_phone_number_category',
    'latitude',
    'longitude',
    'is_owned_an_improved_latrine',
    'is_owned_hand_washing_facility',
    'is_owned_a_treated_bed_net',
    'bed_net_count',
    'household_type',
    'household_head_occupation',
    'other_occupation',
    'monthly_income',
    'monthly_income_range',
    'disability_persons_count',
    'shasthya_shebika_id',
  ];

  /// Member fields the app sends and the user can change. Excludes sync
  /// bookkeeping plus local-only fields that are not on the wire
  /// (is_pregnant, signature, local_signature_file, mother_patient_id) and
  /// server-derived links (household_fhir_id, guardian_fhir_id, patient_id).
  static const _memberTxnColumns = [
    'household_id',
    'name',
    'gender',
    'dob',
    'phone',
    'phone_number_category',
    'national_id',
    'village_id',
    'village_name',
    'sub_village_id',
    'sub_village_name',
    'shasthya_shebika_id',
    'is_active',
    'is_household_head',
    'relation',
    'initial',
    'mother_reference_id',
    'marital_status',
    'disability',
    'guardian_id',
    'latitude',
    'longitude',
    'id_type',
    'deceased_reason',
    'qr_code',
  ];

  /// Offline-sync idempotency key (Spice UHIS-2034 `txnId`). The backend
  /// skips any item whose txnId it has already ingested, so:
  ///  * a retry must carry the SAME id (lost-reply resend → no duplicate);
  ///  * every real edit must carry a NEW id (else the edit is dropped).
  /// Triggers own the column so no write path — present or future — can
  /// forget to rotate it, and the id is on disk before any HTTP call. Dart
  /// never writes txn_id (see HouseholdEntity/HouseholdMemberEntity.toDb), so
  /// a copied entity cannot reuse another row's id.
  static Future<void> _createTxnIdTriggers(Database db) async {
    for (final (table, wanted) in [
      (tableHouseholds, _householdTxnColumns),
      (tableMembers, _memberTxnColumns),
    ]) {
      // Only columns the table already has: a trigger naming a missing
      // column fails every later UPDATE of the table. An upgrade from before
      // v66 builds this before qr_code exists; v67 rebuilds it afterwards.
      final present = {
        for (final c in await db.rawQuery('PRAGMA table_info($table)'))
          c['name'] as String,
      };
      final columns = wanted.where(present.contains).toList();
      // No table yet, or none of its columns: nothing to watch.
      if (columns.isEmpty) continue;
      final changed = columns.map((c) => 'OLD.$c IS NOT NEW.$c').join(' OR ');
      await db.execute('''
        CREATE TRIGGER IF NOT EXISTS trg_${table}_txn_insert
        AFTER INSERT ON $table WHEN NEW.txn_id IS NULL
        BEGIN
          UPDATE $table SET txn_id = ($_uuidV4Sql) WHERE id = NEW.id;
        END''');
      await db.execute('''
        CREATE TRIGGER IF NOT EXISTS trg_${table}_txn_edit
        AFTER UPDATE OF ${columns.join(', ')} ON $table
        WHEN $changed
        BEGIN
          UPDATE $table SET txn_id = ($_uuidV4Sql) WHERE id = NEW.id;
        END''');
    }
  }

  /// v62 upgrade: add txn_id, install the triggers, and give every row that
  /// is still waiting to sync its key. Synced rows get one on their next edit.
  static Future<void> _addTxnIds(Database db) async {
    for (final table in [tableHouseholds, tableMembers]) {
      try {
        await db.execute('ALTER TABLE $table ADD COLUMN txn_id TEXT');
      } catch (_) {
        /* column already present — no-op */
      }
    }
    await _createTxnIdTriggers(db);
    for (final table in [tableHouseholds, tableMembers]) {
      await db.execute(
        'UPDATE $table SET txn_id = ($_uuidV4Sql) '
        "WHERE txn_id IS NULL AND COALESCE(sync_status, '') <> 'Success'",
      );
    }
  }

  // Single source of truth for "every table" — used by wipeAllData() so a
  // future new table can't be silently missed from a logout/login wipe.
  //
  // ONE DELIBERATE OMISSION: $tableTelemetryEvents. wipeAllData() fires when a
  // different SK signs into a shared device (see the doc on that method), and
  // a telemetry row kept here would be destroyed with the outgoing SK's
  // data — including events queued but not yet uploaded, which is exactly the
  // backlog the flush exists to drain. It would also make a report for any
  // past date range impossible. Those rows are non-PHI by construction
  // (no patient/member/encounter id, counts and form field ids only — see
  // lib/core/telemetry/telemetry_event.dart), which is what makes surviving
  // the wipe defensible. Asserted by telemetry_wipe_exclusion_test.dart.
  // Any OTHER new table belongs in this list.
  static const List<String> _allTables = [
    tableHouseholds, tableMembers, tablePatients, tableSyncMeta,
    tablePatientProgrammes, tableFollowUps, tableFollowUpCalls,
    tableImmunisations, tableAssessments,
    tableReferrals, tableReferralStatusEvents, tableNotificationLog,
    tableEncounters, tableLocalAssessments, tablePregnancySnapshot,
    tablePregnancyEpisodes,
    tablePregnancyDetail,
    tableMemberAssessmentHistory,
    tableSsLinkedVillages,
    tableTreatmentPresence, tableAssessmentDraft, tableAiSuggestions,
    tableEvalLog, tableAiResponseCache, tableCoachingModules, tableCoachingProgress,
    tableChatMessages, tableCoachingFaqs,
    tableScreenings, tableNcdMedicalReviews, tableDiagnoses,
    tableTreatmentDetails, tableRxBuddyCheckins,
    tableHealthFacilities, tableAudioSamples,
    // PHI, so it is wiped — the opposite of $tableTelemetryEvents above.
    // See the doc on that constant for why the two differ.
    tableAiValueAudit,
    tableVisitContentTelemetry,
    tableTeleconsultPrescriptions, tableCallLogHistory,
    tableAssistantContentTelemetry,
    tableGuidelinePacks,
  ];

  /// Test-only view of [_allTables] so wipe tests can assert against the
  /// real list instead of duplicating it.
  static const List<String> allTablesForTesting = _allTables;

  /// Truncates every table, keeping the schema and the existing connection
  /// intact (no file delete/reopen — that would orphan every DAO's shared
  /// [Database] handle). Used when a different SK signs into a shared device
  /// (login sync) — not on logout (UHIS parity keeps local data).
  Future<void> wipeAllData() async {
    var totalRows = 0;
    await db.transaction((tx) async {
      for (final table in _allTables) {
        final before = Sqflite.firstIntValue(
                await tx.rawQuery('SELECT COUNT(*) FROM $table')) ??
            0;
        await tx.delete(table);
        totalRows += before;
      }
    });
    debugPrint(
      '[AppDatabase] wipeAllData complete — ${_allTables.length} tables, '
      '$totalRows rows removed',
    );
  }

  Future<void> close() => db.close();
}
