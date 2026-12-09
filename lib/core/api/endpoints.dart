/// Single home for every UHIS backend path the mobile app touches.
///
/// APPROVED API SET — only the 7 Postman-approved endpoints plus scribe and
/// logout are declared here. Any path not listed is not called by this app.
class Endpoints {
  // ── Auth ─────────────────────────────────────────────────────────────────
  static const String login = '/auth-service/session';
  static const String logout = '/auth-service/logout';

  // ── User service: password recovery ──────────────────────────────────────
  /// Request a password reset email. `{client}` is the platform identifier
  /// (e.g. `mobile`). Server sends a link to the registered email address.
  static String forgotPassword(String email) =>
      '/user-service/user/forgot-password/$email/mobile';

  // ── Spice: static data ────────────────────────────────────────────────────
  /// Returns user hierarchy: villages, subVillages, workflowIds, facilities.
  static const String staticUserData = '/spice-service/static-data/user-data';

  /// App version policy + feature controls on the Frappe `spice_next_core`
  /// app (LEAP-258), relative to [AppConfig.spiceNextCoreApiBaseUrl]. Admins
  /// set the min / latest version code and name in Spice Settings.
  static const String spiceNextCoreControls =
      '/api/method/spice_next_core.api.controls.get_controls';

  /// Patient search by identifier / free text. Used to look up an existing
  /// registration from a scanned NID before enrolling a duplicate.
  /// Postman: `patient-controller/searchPatient` → `{{spice_url}}/patient/search`.
  static const String patientSearch = '/spice-service/patient/search';

  // ── Spice: immunisation / EPI ─────────────────────────────────────────────
  /// Fetch immunisation schedule for a patient. Matches Android POST immunisation/list.
  static const String immunisationList = '/spice-service/immunisation/list';

  /// Push updated vaccine statuses for a visit encounter. Matches Android POST immunisation/create.
  static const String immunisationCreate = '/spice-service/immunisation/create';

  /// Post immunisation visit summary (vaccinated count, next visit date). Matches Android POST immunisation/summary-create.
  static const String immunisationSummaryCreate =
      '/spice-service/immunisation/summary-create';

  // ── Spice: assessments & clinical logs ───────────────────────────────────
  /// Create or update a visit assessment record.
  static const String assessmentCreate = '/spice-service/assessment/create';

  /// Create a screening record (initial NCD/ANC screening visit).
  static const String screeningCreate = '/spice-service/screening/create';

  /// Push a blood pressure log entry for a patient.
  static const String bpLogCreate = '/spice-service/bp-log/create';

  /// Push a blood glucose log entry for a patient.
  static const String glucoseLogCreate = '/spice-service/glucose-log/create';

  /// Create a CHW assessment-level BP log (multi-reading average within one visit).
  static const String assessmentBpLogCreate =
      '/spice-service/assessment/bplog-create';

  /// Create a CHW assessment-level glucose log.
  static const String assessmentGlucoseLogCreate =
      '/spice-service/assessment/glucoselog-create';

  /// Create a nurse/facility BP log (different path from CHW).
  static const String nurseBpLogCreate =
      '/spice-service/assessment/bp-log-create';

  /// Create a nurse/facility glucose log.
  static const String nurseGlucoseLogCreate =
      '/spice-service/assessment/glucose-log-create';

  // ── Spice: referrals ──────────────────────────────────────────────────────
  /// Create a referral ticket for a patient.
  static const String referralTicketCreate =
      '/spice-service/patient-transfer/create';

  /// Fetch existing referral tickets for a patient.
  static const String referralTicketFetch =
      '/spice-service/patient-transfer/list';

  // ── Spice: pregnancy details ──────────────────────────────────────────────
  /// Create ANC pregnancy episode record for a new pregnancy.
  static const String pregnancyDetailsCreate =
      '/spice-service/patient/pregnancy-details/create';

  /// Update an existing ANC pregnancy episode.
  static const String pregnancyDetailsUpdate =
      '/spice-service/patient/pregnancy-details/update';

  /// Fetch ANC pregnancy episode info for a patient.
  static const String pregnancyDetailsInfo =
      '/spice-service/patient/pregnancy-details/info';

  /// Update ANC risk flags on a pregnancy episode.
  static const String pregnancyAncRiskUpdate =
      '/spice-service/patient/pregnancy-anc-risk/update';

  // ── Spice: NCD medical reviews ────────────────────────────────────────────
  /// Create an NCD medical review for a patient.
  static const String ncdMedicalReviewCreate =
      '/spice-service/medical-review/ncd/create';

  /// Fetch NCD medical review details.
  static const String ncdMedicalReviewDetails =
      '/spice-service/medical-review/ncd/details';

  /// Create an NCD medical review summary record.
  static const String ncdMedicalReviewSummaryCreate =
      '/spice-service/medical-review/ncd/summary-create';

  /// Update confirmed NCD diagnosis.
  static const String confirmDiagnosisUpdate =
      '/spice-service/medical-review/confirm-diagnosis/update';

  /// Update patient NCD treatment plan.
  static const String patientTreatmentPlanUpdate =
      '/spice-service/patient-treatment-plan/update';

  // ── Spice: NCD follow-ups ─────────────────────────────────────────────────
  /// List NCD follow-up records for a patient.
  static const String followUpNcdList = '/spice-service/follow-up/ncd/list';

  /// Update an NCD follow-up record.
  static const String followUpNcdUpdate = '/spice-service/follow-up/ncd/update';

  // ── Spice: ANC medical reviews ────────────────────────────────────────────
  /// Create an ANC pregnancy medical review.
  static const String ancMedicalReviewCreate =
      '/spice-service/medical-review/anc-pregnancy/create';

  /// Fetch ANC pregnancy medical review details.
  static const String ancMedicalReviewDetails =
      '/spice-service/medical-review/anc-pregnancy/details';

  // ── Spice: PNC medical reviews ────────────────────────────────────────────
  /// Create a PNC mother medical review.
  static const String pncMedicalReviewCreate =
      '/spice-service/medical-review/pnc-mother/create';

  /// Fetch PNC medical review details.
  static const String pncMedicalReviewDetails =
      '/spice-service/medical-review/pnc/details';

  /// Fetch PNC history for a patient.
  static const String pncHistory = '/spice-service/medical-review/pnc-history';

  // ── Spice: Labour medical reviews ─────────────────────────────────────────
  /// Create a labour/delivery record (mother + neonate).
  static const String labourMotherNeonateCreate =
      '/spice-service/medical-review/labour-mother-neonate/create';

  /// Fetch labour/delivery details.
  static const String labourMotherNeonateDetails =
      '/spice-service/medical-review/labour-mother-neonate/details';

  // ── Spice: static data for medical reviews ────────────────────────────────
  /// Fetch NCD medical review metadata (diagnoses, conditions lookup).
  static const String staticNcdMedicalReview =
      '/spice-service/static-data/ncd-medical-review';

  /// Fetch ANC mother-neonate metadata.
  static const String staticMetaMotherNeonateAnc =
      '/spice-service/static-data/meta-data/mother-neonate-anc';

  /// Fetch PNC mother metadata.
  static const String staticMetaPncMother =
      '/spice-service/static-data/meta-data/mother-neonate-pnc-mother';

  /// Fetch PNC neonate/baby metadata.
  static const String staticMetaPncBaby =
      '/spice-service/static-data/meta-data/mother-neonate-pnc-baby';

  // ── Offline-service: entity pull (Spice Android parity) ───────────────────
  static const String offlineSyncHouseholds =
      '/offline-service/offline-sync/households';
  static const String offlineSyncMembers =
      '/offline-service/offline-sync/members';
  static const String offlineSyncFollowUps =
      '/offline-service/offline-sync/follow-ups';

  /// Legacy monolithic pull — replaced by [offlineSyncHouseholds] et al.
  @Deprecated('Use offlineSyncHouseholds/Members/FollowUps')
  static const String offlineSyncFetch =
      '/offline-service/offline-sync/fetch-synced-data';

  /// Assessment timeline per village.
  static const String offlineSyncMemberAssessmentHistory =
      '/offline-service/offline-sync/member-assessment-history';

  /// Bulk push — households, householdMembers, assessments, followUps, links.
  static const String offlineSyncCreate =
      '/offline-service/offline-sync/create';

  /// Poll queue processing for a prior [offlineSyncCreate] requestId.
  /// Matches Android `POST /offline-service/offline-sync/status`
  /// (`RequestGetSyncStatus` → `SyncResponse.entityList`).
  static const String offlineSyncStatus =
      '/offline-service/offline-sync/status';

  // ── FHIR Server: observations ─────────────────────────────────────────────
  /// FHIR Observation search by encounter — returns a Bundle.
  static String fhirObservationByEncounter(String encounterId,
          {int count = 200}) =>
      '/fhir-server/fhir/Observation?encounter=Encounter/$encounterId&_count=$count';

  // ── AI Scribe: voice → SOAP note ─────────────────────────────────────────
  // nginx prefix on prod backend: /ai-scribe/ (not /ai-scribe-service/)
  static const String scribeTranscribe =
      '/ai-scribe/scribe/transcribe';
  static String scribeResult(String jobId) =>
      '/ai-scribe/scribe/results/$jobId';
  static String scribeNote(String noteId) =>
      '/ai-scribe/scribe/notes/$noteId';
  static String scribeAccept(String noteId) =>
      '/ai-scribe/scribe/notes/$noteId/accept';
  static String scribeReject(String noteId) =>
      '/ai-scribe/scribe/notes/$noteId/reject';

  /// Live streaming ASR + on-demand clinical extraction (WebSocket).
  static const String scribeRealtimeTranscribe =
      '/ai-scribe/scribe/realtime/transcribe';

  // ── AI Visit Briefing: pre-visit guidance cards ───────────────────────────
  /// Frappe `spice_next_ai` — same request/response as the legacy ai-scribe
  /// route, wrapped in `{"message": ...}`. Base URL:
  /// [AppConfig.spiceNextAiApiBaseUrl].
  static const String visitBriefingGenerate =
      '/api/method/spice_next_ai.api.briefing.generate';
  static const String visitBriefingSummary =
      '/api/method/spice_next_ai.api.briefing.summary';

  // ── AI Programme Recommendation: Step-2 programme picker ─────────────────
  static const String programmeRecommendation =
      '/ai-scribe/programme-recommendation/recommend';

  // ── AI Next Best Action: post-assessment care plan proposal ──────────────
  /// Frappe `spice_next_ai` NABA — same request/response as the legacy
  /// ai-scribe route plus `citations` and `visuals`; the body arrives wrapped
  /// in Frappe's `{"message": ...}`. Base URL: [AppConfig.spiceNextAiApiBaseUrl].
  static const String nabaGenerateFrappe =
      '/api/method/spice_next_ai.api.naba.generate';

  /// Programme guideline packs for offline NABA (GET, `knownHashes` query).
  /// Base URL: [AppConfig.spiceNextAiApiBaseUrl].
  static const String nabaGuidelinePacksFrappe =
      '/api/method/spice_next_ai.api.naba.get_guideline_packs';

  /// Prefix every guideline image path from a NABA `visuals` block must start
  /// with. The server supplies the full `imagePath`; anything else is refused
  /// so a response can never point the app's authenticated client elsewhere.
  static const String nabaVisualImagePrefix =
      '/api/method/spice_next_ai.api.naba.visual_image';

  // ── AI Assistant: conversational Q&A ────────────────────────────────────
  /// Frappe `spice_next_ai` — same request/response as the legacy ai-scribe
  /// route. Base URL: [AppConfig.spiceNextAiApiBaseUrl].
  static const String assistantAsk =
      '/api/method/spice_next_ai.api.assistant.ask';

  // ── AI Card Extraction: Gemini-vision read of scanned programme cards ────
  /// Frappe `spice_next_ai` — same multipart `card_image` upload as the
  /// legacy ai-scribe route. Base URL: [AppConfig.spiceNextAiApiBaseUrl].
  static const String cardExtractionExtract =
      '/api/method/spice_next_ai.api.card_scan.extract';

  // ── Telemetry: AI Scribe adoption / accuracy reporting ───────────────────
  /// Batch-ingest of `telemetry_events` rows queued on device. Idempotent on
  /// each event's client-generated id, so a retry after a lost response
  /// cannot double-count. Server: ai-scribe-service `app/api/telemetry.py`.
  static const String telemetryEvents = '/ai-scribe/telemetry/events';

  /// Batch-ingest of the PHI value-audit stream — the before/after values of
  /// AI-filled fields the SK edited. A separate path from [telemetryEvents]
  /// because it is separately gated at both ends: a deployment can accept
  /// telemetry and refuse values. Server: ai-scribe-service
  /// `app/api/value_audit.py`.
  static const String telemetryValueAudit =
      '/ai-scribe/telemetry/value-audit';

  /// Batch-ingest of visit-scoped AI content (transcript + summary text).
  static const String telemetryVisitContent =
      '/ai-scribe/telemetry/visit-content';

  /// AI assistant ("Ask") question/answer PHI text, gated separately from
  /// usage telemetry. Server: ai-scribe-service `app/api/assistant_content.py`.
  static const String telemetryAssistantContent =
      '/ai-scribe/telemetry/assistant-content';

  // Chunked upload — for audio files ≥ 1 MB (rural 2G path)
  static const String scribeUploadInit = '/ai-scribe/upload/init';
  static String scribeUploadChunk(String uploadId, int chunk) =>
      '/ai-scribe/upload/$uploadId/chunk/$chunk';
  static String scribeUploadStatus(String uploadId) =>
      '/ai-scribe/upload/$uploadId/status';
  static String scribeUploadComplete(String uploadId) =>
      '/ai-scribe/upload/$uploadId/complete';

  // ── Micro-coaching (spice-coaching / medtronics-api) ─────────────────────
  // Base URL: [AppConfig.coachingServiceUrl] (defaults to `<API_BASE_URL>/micro-coaching` —
  // override with --dart-define=COACHING_SERVICE_URL=... if needed).
  /// Full module + card + quiz bundle (incremental via `?since=`).
  static const String coachingSyncModules = '/medtronics-api/sync/modules';

  /// CHW gap profile + module completions.
  static const String coachingSyncGaps = '/medtronics-api/sync/gaps';

  /// Today's ordered module suggestions (gap-priority ranked).
  static const String coachingMorningCards = '/medtronics-api/morning/cards';

  /// Ordered list of today's modules by CHW gap priority.
  static const String coachingMorning = '/medtronics-api/morning';

  /// Card-viewed / quiz-attempted telemetry events.
  static const String coachingTelemetryEvents =
      '/medtronics-api/telemetry/events';

  /// Coaching RAG: grounded Q&A from published module embeddings.
  static const String coachingRagQuery = '/medtronics-api/coaching/rag-query';

  /// Frequent chat questions mined from telemetry (suggestion chips).
  static const String coachingSyncChatFaqs = '/medtronics-api/sync/chat-faqs';

  /// Published source documents (knowledge library) linked to published modules.
  static const String coachingSyncSourceDocuments =
      '/medtronics-api/sync/source-documents/published';

  /// Presigned GET URLs for module thumbnails (batch POST, max 50 IDs).
  static const String coachingModuleThumbnails =
      '/medtronics-api/sync/modules/presigned-thumbnails';

  // ── AI training audio sample collection ───────────────────────────────────
  /// Upload raw audio for field-loss analysis training.
  static const String trainingAudioSample = '/ai-scribe/training/audio-sample';

  /// Post client-side counters + extract call log for a RealtimeASR session.
  static const String realtimeSessionSummary = '/ai-scribe/training/realtime-session';

  /// Server-side feature flags for mobile clients.
  static const String aiScribeConfig = '/ai-scribe/config';

  // ── Shukhee integration ───────────────────────────────────────────────────
  /// `shukhee_integration.api.settings.get_controls` -- server-side
  /// kill-switch for the Shukhee teleconsult feature (see
  /// `UserHierarchyService.shukheeControls`). Unlike every other path in this
  /// file, this one is relative to [AppConfig.shukheeApiBaseUrl] (the
  /// Shukhee/Frappe backend), not [AppConfig.apiBaseUrl] -- same base as
  /// `ShukheeConsentClient.consentPath`/`declinePath`.
  static const String shukheeGetControls =
      '/api/method/shukhee_integration.api.settings.get_controls';
}
