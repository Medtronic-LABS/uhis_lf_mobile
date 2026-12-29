/// One row of visit-scoped AI content for product QA — transcript, WhatsApp
/// summary, and referral recommendation text.
///
/// **PHI, like [ValueAuditEntry].** Holds free text the SK saw or the scribe
/// heard, so the table is in [AppDatabase._allTables] and is wiped when a
/// different SK signs into a shared device. Capture and upload are gated by
/// [AppConfig.visitContentTelemetryEnabled].
library;

import 'dart:convert';

/// Upload lifecycle — same vocabulary as the telemetry and value-audit queues.
abstract final class VisitContentUploadStatus {
  VisitContentUploadStatus._();

  static const String pending = 'pending';
  static const String uploaded = 'uploaded';
}

/// Step 3 counselling guide thumbs feedback (LEAP-68) — wire + DB values.
abstract final class VisitContentHelpfulnessVote {
  VisitContentHelpfulnessVote._();

  static const String up = 'up';
  static const String down = 'down';
}

/// Why the SK gave a thumbs-down — wire + DB values. A fixed list: free text
/// could carry patient data.
abstract final class VisitContentHelpfulnessReason {
  VisitContentHelpfulnessReason._();

  static const String tooLong = 'too_long';
  static const String languageIssue = 'language_issue';
  static const String hardToUnderstand = 'hard_to_understand';
  static const String notRelevant = 'not_relevant';
  static const String moreDetailsNeeded = 'more_details_needed';
  static const String incorrect = 'incorrect';
  static const String other = 'other';

  /// In the order the SK sees them, and the order they are stored and sent.
  static const List<String> all = [
    tooLong,
    languageIssue,
    hardToUnderstand,
    notRelevant,
    moreDetailsNeeded,
    incorrect,
    other,
  ];

  /// The known codes of [reasons], each once and in [all] order; null when none.
  static List<String>? canonical(Iterable<Object?>? reasons) {
    if (reasons == null) return null;
    final known = [
      for (final code in all)
        if (reasons.contains(code)) code,
    ];
    return known.isEmpty ? null : known;
  }

  /// The DB value of [reasons]: a JSON array, or null when there are none.
  static String? encode(List<String>? reasons) {
    final known = canonical(reasons);
    return known == null ? null : jsonEncode(known);
  }

  /// Reads an [encode]d value; anything unreadable is no reasons.
  static List<String>? decode(Object? stored) {
    if (stored is! String) return null;
    try {
      final decoded = jsonDecode(stored);
      return decoded is List ? canonical(decoded) : null;
    } on FormatException {
      return null;
    }
  }
}

class VisitContentEntry {
  const VisitContentEntry({
    required this.id,
    required this.visitUuid,
    required this.patientId,
    required this.occurredAt,
    this.transcript,
    this.transcriptCapturedAt,
    this.whatsappSummary,
    this.referralRecommendation,
    this.summaryStartedAt,
    this.summaryEndAt,
    this.helpfulnessVote,
    this.helpfulnessReasons,
    this.skUserId,
    this.capturedTenantId,
    this.uploadStatus = VisitContentUploadStatus.pending,
    this.uploadedAt,
  });

  /// Client-generated UUID — server dedup key on retry.
  final String id;

  /// Telemetry correlator — same [visitUuid] as the visit's telemetry event
  /// and value-audit rows, not the encounter id.
  final String visitUuid;

  final String patientId;

  final String? transcript;
  final int? transcriptCapturedAt;

  final String? whatsappSummary;
  final String? referralRecommendation;
  final int? summaryStartedAt;
  final int? summaryEndAt;

  /// ``up`` or ``down`` after the SK rates the AI counselling message.
  final String? helpfulnessVote;

  /// [VisitContentHelpfulnessReason] codes, only with a ``down`` vote.
  final List<String>? helpfulnessReasons;

  final String? skUserId;
  final int? capturedTenantId;

  /// Latest capture instant on the row, epoch ms UTC.
  final int occurredAt;

  final String uploadStatus;
  final int? uploadedAt;

  Map<String, Object?> toDb() => {
        'id': id,
        'visit_uuid': visitUuid,
        'patient_id': patientId,
        'transcript': transcript,
        'transcript_captured_at': transcriptCapturedAt,
        'whatsapp_summary': whatsappSummary,
        'referral_recommendation': referralRecommendation,
        'summary_started_at': summaryStartedAt,
        'summary_end_at': summaryEndAt,
        'helpfulness_vote': helpfulnessVote,
        'helpfulness_reasons': VisitContentHelpfulnessReason.encode(
          helpfulnessReasons,
        ),
        'sk_user_id': skUserId,
        'captured_tenant_id': capturedTenantId,
        'occurred_at': occurredAt,
        'upload_status': uploadStatus,
        'uploaded_at': uploadedAt,
      };

  static VisitContentEntry fromDb(Map<String, Object?> row) =>
      VisitContentEntry(
        id: row['id'] as String,
        visitUuid: row['visit_uuid'] as String,
        patientId: row['patient_id'] as String,
        transcript: row['transcript'] as String?,
        transcriptCapturedAt: row['transcript_captured_at'] as int?,
        whatsappSummary: row['whatsapp_summary'] as String?,
        referralRecommendation: row['referral_recommendation'] as String?,
        summaryStartedAt: row['summary_started_at'] as int?,
        summaryEndAt: row['summary_end_at'] as int?,
        helpfulnessVote: row['helpfulness_vote'] as String?,
        helpfulnessReasons: VisitContentHelpfulnessReason.decode(
          row['helpfulness_reasons'],
        ),
        skUserId: row['sk_user_id'] as String?,
        capturedTenantId: row['captured_tenant_id'] as int?,
        occurredAt: row['occurred_at'] as int,
        uploadStatus: row['upload_status'] as String? ??
            VisitContentUploadStatus.pending,
        uploadedAt: row['uploaded_at'] as int?,
      );

  Map<String, dynamic> toApiJson() {
    // An empty list tells the server to clear reasons it holds.
    final reasons = helpfulnessVote == VisitContentHelpfulnessVote.down
        ? VisitContentHelpfulnessReason.canonical(helpfulnessReasons) ??
              const <String>[]
        : null;
    return {
        'id': id,
        'visitUuid': visitUuid,
        'patientId': patientId,
        'transcript': transcript,
        'transcriptCapturedAt': _isoOrNull(transcriptCapturedAt),
        'whatsappSummary': whatsappSummary,
        'referralRecommendation': referralRecommendation,
        'summaryStartedAt': _isoOrNull(summaryStartedAt),
        'summaryEndAt': _isoOrNull(summaryEndAt),
        if (helpfulnessVote != null) 'helpfulnessVote': helpfulnessVote,
        'helpfulnessReasons': ?reasons,
        'skUserId': skUserId,
        'capturedTenantId': capturedTenantId,
        'occurredAt': DateTime.fromMillisecondsSinceEpoch(occurredAt, isUtc: true)
            .toIso8601String(),
    };
  }

  static String? _isoOrNull(int? epochMs) {
    if (epochMs == null) return null;
    return DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true)
        .toIso8601String();
  }
}
