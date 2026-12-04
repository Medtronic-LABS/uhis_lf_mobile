import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../features/scribe/form_field_schema_builder.dart';
import '../../features/scribe/models/ai_extracted_field.dart';
import '../config/app_config.dart';
import 'api_repository.dart';
import 'endpoints.dart';

/// Mode for AI scribe transcription.
enum ScribeMode {
  /// Traditional SOAP note extraction.
  soap,

  /// Form field extraction with schema.
  formPrefill,

  /// Triage symptom extraction.
  triage,
}

/// SOAP note produced by the scribe service.
class SoapNote {
  const SoapNote({
    this.subjective,
    this.objective,
    this.assessment,
    this.plan,
  });

  final String? subjective;
  final String? objective;
  final String? assessment;
  final String? plan;

  factory SoapNote.fromJson(Map<String, dynamic> j) => SoapNote(
        subjective: j['subjective'] as String?,
        objective: j['objective'] as String?,
        assessment: j['assessment'] as String?,
        plan: j['plan'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'subjective': ?subjective,
        'objective': ?objective,
        'assessment': ?assessment,
        'plan': ?plan,
      };

  SoapNote copyWith({
    String? subjective,
    String? objective,
    String? assessment,
    String? plan,
  }) =>
      SoapNote(
        subjective: subjective ?? this.subjective,
        objective: objective ?? this.objective,
        assessment: assessment ?? this.assessment,
        plan: plan ?? this.plan,
      );
}

/// Rationale payload attached to every scribe result.
class ScribeRationale {
  const ScribeRationale({
    required this.confidence,
    required this.humanReviewRequired,
    this.modelVersion,
    this.asrProvider,
    this.llmModel,
  });

  final double confidence;
  final bool humanReviewRequired;
  final String? modelVersion;
  final String? asrProvider;
  final String? llmModel;

  factory ScribeRationale.fromJson(Map<String, dynamic> j) => ScribeRationale(
        confidence: (j['confidence'] as num?)?.toDouble() ?? 0.0,
        humanReviewRequired: j['humanReviewRequired'] as bool? ?? true,
        modelVersion: j['modelVersion'] as String?,
        asrProvider: j['asrProvider'] as String?,
        llmModel: j['llmModel'] as String?,
      );
}

/// Status of an async transcription job.
enum ScribeJobStatus { queued, processing, completed, failed }

ScribeJobStatus _parseStatus(String? s) {
  switch (s) {
    case 'completed':
      return ScribeJobStatus.completed;
    case 'failed':
      return ScribeJobStatus.failed;
    case 'processing':
      return ScribeJobStatus.processing;
    default:
      return ScribeJobStatus.queued;
  }
}

/// Polling result from GET /scribe/results/{jobId}.
class ScribeJobResult {
  const ScribeJobResult({
    required this.jobId,
    required this.status,
    this.mode = ScribeMode.soap,
    this.soap,
    this.formPrefill,
    this.triageResult,
    this.transcriptText,
    this.transcriptTranslation,
    this.noteId,
    this.rationale,
    this.errorMessage,
  });

  final String jobId;
  final ScribeJobStatus status;
  final ScribeMode mode;
  final SoapNote? soap;
  final FormPrefillResult? formPrefill;
  final TriageExtractionResult? triageResult;
  final String? transcriptText;
  final String? transcriptTranslation;
  final String? noteId;
  final ScribeRationale? rationale;
  final String? errorMessage;

  factory ScribeJobResult.fromJson(Map<String, dynamic> j) {
    final jobId = j['jobId'] as String? ?? '';
    final statusStr = j['status'] as String?;
    final soapJson = j['soap'] as Map<String, dynamic>?;
    final ratJson = j['rationale'] as Map<String, dynamic>?;
    final errJson = j['error'] as Map<String, dynamic>?;
    final transcriptJson = j['transcript'] as Map<String, dynamic>?;
    final formPrefillJson = j['formPrefill'] as Map<String, dynamic>?;
    final triageJson = j['triage'] as Map<String, dynamic>?;
    final detectedSymptoms = (j['detectedSymptoms'] as List?)
            ?.whereType<String>()
            .where((s) => s.isNotEmpty)
            .toList() ??
        const <String>[];

    debugPrint(
      '[AIScribe] poll parse: jobId=$jobId status=$statusStr '
      'keys=${j.keys.toList()}',
    );

    // Determine mode from response
    ScribeMode mode = ScribeMode.soap;
    if (formPrefillJson != null) {
      mode = ScribeMode.formPrefill;
    } else if (triageJson != null || detectedSymptoms.isNotEmpty) {
      mode = ScribeMode.triage;
    }

    TriageExtractionResult? triageResult;
    String triageSource = 'none';
    if (triageJson != null) {
      triageSource = 'triage.symptomCodes';
      triageResult = TriageExtractionResult.fromJson({
        ...triageJson,
        'transcriptText': transcriptJson?['text'],
        'noteId': j['noteId'],
      });
      debugPrint(
        '[AIScribe] triage payload from server object '
        '(keys=${triageJson.keys.toList()})',
      );
    } else if (detectedSymptoms.isNotEmpty) {
      triageSource = 'detectedSymptoms fallback';
      triageResult = TriageExtractionResult(
        symptomCodes: detectedSymptoms
            .map(
              (code) => AIExtractedField(
                fieldId: code,
                value: true,
                confidence: 0.8,
                source: FieldSource.aiPending,
                extractedAt: DateTime.now(),
              ),
            )
            .toList(),
        transcriptText: transcriptJson?['text'] as String?,
        noteId: j['noteId'] as String?,
      );
      debugPrint(
        '[AIScribe] triage payload from detectedSymptoms fallback '
        '(codes=$detectedSymptoms, confidence=0.8 each)',
      );
    }

    if (mode == ScribeMode.triage) {
      final floor = AppConfig.scribeSymptomConfidenceFloor;
      final count = triageResult?.symptomCodes.length ?? 0;
      debugPrint(
        '[AIScribe] triage resolved: source=$triageSource mode=$mode '
        'symptoms=$count floor=$floor',
      );
      if (triageResult != null) {
        for (final field in triageResult.symptomCodes) {
          final passes = field.confidence >= floor;
          debugPrint(
            '[AIScribe]   → ${field.fieldId}: '
            'confidence=${(field.confidence * 100).toStringAsFixed(0)}% '
            'passesFloor=$passes',
          );
        }
      } else {
        debugPrint('[AIScribe] triage mode but no triageResult built');
      }
      final transcriptLen = transcriptJson?['text']?.toString().length ?? 0;
      debugPrint('[AIScribe] transcript length=$transcriptLen chars');
    }

    if (soapJson != null) {
      final subj = soapJson['subjective']?.toString() ?? '';
      debugPrint(
        '[AIScribe] soap subjective (${subj.length} chars): '
        '${subj.substring(0, subj.length.clamp(0, 100))}',
      );
    }

    return ScribeJobResult(
      jobId: jobId,
      status: _parseStatus(statusStr),
      mode: mode,
      soap: soapJson != null ? SoapNote.fromJson(soapJson) : null,
      formPrefill: formPrefillJson != null
          ? FormPrefillResult.fromJson({
              ...formPrefillJson,
              'transcriptText': transcriptJson?['text'],
              'noteId': j['noteId'],
            })
          : null,
      triageResult: triageResult,
      transcriptText: transcriptJson?['text'] as String?,
      transcriptTranslation: transcriptJson?['translation'] as String?,
      noteId: j['noteId'] as String?,
      rationale: ratJson != null ? ScribeRationale.fromJson(ratJson) : null,
      errorMessage: errJson?['message'] as String?,
    );
  }
}

/// HTTP client for the AI Scribe service.
///
/// Uses a dedicated Dio instance — no UHIS auth interceptors or cookie jar.
/// Base URL: [AppConfig.aiServiceBaseUrl] when set (via --dart-define
/// AI_SERVICE_URL=`http://<emulator-host>:8095`), otherwise [AppConfig.scribeBaseUrl].
/// The nginx gateway adds an `/ai-scribe-service/` routing prefix; the
/// container itself does not. [_scribePath] strips that prefix so requests
/// hit the service directly.
class ScribeApiService extends ApiRepository {
  /// [visitUuidFor] maps a visit's encounter id to its telemetry
  /// `visitUuid` (LEAP-155), sent with each visit's scribe calls so the AI
  /// service can join them to GA and telemetry.
  ScribeApiService(super.api, {String? Function(String encounterId)? visitUuidFor})
      : _visitUuidFor = visitUuidFor {
    _dio = Dio(BaseOptions(
      baseUrl: _effectiveBaseUrl(),
      connectTimeout: const Duration(seconds: 60),
      sendTimeout: const Duration(minutes: 3),
      receiveTimeout: const Duration(minutes: 3),
      validateStatus: (s) => s != null && s < 500,
    ));
    // Inject Bearer token + tenantId at request time so scribe HTTP calls
    // are authenticated the same way RealtimeAsrService authenticates WS.
    _dio.interceptors.add(InterceptorsWrapper(
      onRequest: (options, handler) {
        final token = api.exportAuthToken();
        if (token != null && token.isNotEmpty) {
          options.headers['Authorization'] = token;
        }
        final tid = api.tenantId;
        if (tid != null) options.headers['tenantId'] = tid;
        handler.next(options);
      },
    ));
  }

  late final Dio _dio;

  final String? Function(String encounterId)? _visitUuidFor;

  /// The telemetry `visitUuid` for [encounterId], or null when there is none.
  @visibleForTesting
  String? visitUuidOf(String? encounterId) => _visitUuid(encounterId);

  String? _visitUuid(String? encounterId) {
    final id = encounterId?.trim();
    if (id == null || id.isEmpty) return null;
    final uuid = _visitUuidFor?.call(id)?.trim();
    return uuid == null || uuid.isEmpty ? null : uuid;
  }

  static String _effectiveBaseUrl() {
    final ai = AppConfig.aiServiceBaseUrl;
    return ai.isNotEmpty ? ai : AppConfig.scribeBaseUrl;
  }

  static const int _chunkThresholdBytes = 1 * 1024 * 1024; // 1 MB

  static const String _nginxPrefix = '/ai-scribe';

  static String _scribePath(String path) {
    // Strip nginx prefix only when hitting the local service directly
    // (AI_SERVICE_URL set). Through nginx the full path is needed.
    if (AppConfig.aiServiceBaseUrl.isEmpty) return path;
    return path.startsWith(_nginxPrefix) ? path.substring(_nginxPrefix.length) : path;
  }

  /// Lower-cased file extension (without dot) of [path], defaulting to `wav`.
  static String _extensionOf(String path) {
    final dot = path.lastIndexOf('.');
    if (dot < 0 || dot == path.length - 1) return 'wav';
    return path.substring(dot + 1).toLowerCase();
  }

  Future<dynamic> _post(String path, {Object? data, String? action}) async {
    final resp = await _dio.post(path, data: data);
    final code = resp.statusCode ?? 0;
    if (code < 200 || code >= 300) throw ApiException(action ?? path, code);
    return resp.data;
  }

  Future<dynamic> _get(String path, {String? action}) async {
    final resp = await _dio.get(path);
    final code = resp.statusCode ?? 0;
    if (code < 200 || code >= 300) throw ApiException(action ?? path, code);
    return resp.data;
  }

  /// Submit audio for async transcription.
  ///
  /// Uses chunked upload when file ≥ 1 MB (2G-resilient path).
  /// Returns jobId on success.
  Future<String> submitAudio(
    File audioFile, {
    String? patientId,
    String? encounterId,
    String? programme,
    String language = 'bn',
  }) async {
    return submitAudioWithMode(
      audioFile,
      mode: ScribeMode.soap,
      patientId: patientId,
      encounterId: encounterId,
      programmes: programme != null ? [programme] : [],
      language: language,
    );
  }

  /// Submit audio for form field extraction (form_prefill mode).
  ///
  /// Extracts field values matching the provided [formSchema] from the
  /// consultation recording. Returns structured fields with confidence
  /// scores and source segments for audit trail.
  Future<String> submitAudioForFormPrefill(
    File audioFile, {
    required List<FormFieldSchema> formSchema,
    String? patientId,
    String? encounterId,
    List<String> programmes = const [],
    String language = 'bn',
    String? triageNotes,
  }) async {
    return submitAudioWithMode(
      audioFile,
      mode: ScribeMode.formPrefill,
      patientId: patientId,
      encounterId: encounterId,
      programmes: programmes,
      language: language,
      formSchema: formSchema,
      triageNotes: triageNotes,
    );
  }

  /// Submit audio for triage symptom extraction (triage mode).
  ///
  /// Extracts symptom codes from the consultation recording based on
  /// the provided [symptomCatalog]. Returns symptom codes with confidence.
  Future<String> submitAudioForTriage(
    File audioFile, {
    required List<String> symptomCatalog,
    String? patientId,
    String? encounterId,
    String language = 'bn',
  }) async {
    return submitAudioWithMode(
      audioFile,
      mode: ScribeMode.triage,
      patientId: patientId,
      encounterId: encounterId,
      language: language,
      symptomCatalog: symptomCatalog,
    );
  }

  /// Submit audio with explicit mode selection.
  Future<String> submitAudioWithMode(
    File audioFile, {
    required ScribeMode mode,
    String? patientId,
    String? encounterId,
    List<String> programmes = const [],
    String language = 'bn',
    List<FormFieldSchema>? formSchema,
    List<String>? symptomCatalog,
    String? triageNotes,
  }) async {
    final size = await audioFile.length();
    if (size >= _chunkThresholdBytes) {
      return _chunkedUploadWithMode(
        audioFile,
        mode: mode,
        patientId: patientId,
        encounterId: encounterId,
        programmes: programmes,
        language: language,
        formSchema: formSchema,
        symptomCatalog: symptomCatalog,
        triageNotes: triageNotes,
      );
    }
    return _simpleUploadWithMode(
      audioFile,
      mode: mode,
      patientId: patientId,
      encounterId: encounterId,
      programmes: programmes,
      language: language,
      formSchema: formSchema,
      symptomCatalog: symptomCatalog,
      triageNotes: triageNotes,
    );
  }

  Map<String, dynamic> _buildMetadata({
    required ScribeMode mode,
    String? patientId,
    String? encounterId,
    List<String> programmes = const [],
    String language = 'bn',
    List<FormFieldSchema>? formSchema,
    List<String>? symptomCatalog,
    String? triageNotes,
  }) {
    return {
      'mode': mode.name == 'formPrefill' ? 'form_prefill' : mode.name,
      'language': language,
      'transcriptionModel': AppConfig.scribeTranscriptionModel,
      'patientId': ?patientId,
      'encounterId': ?encounterId,
      'visitUuid': ?_visitUuid(encounterId),
      if (programmes.isNotEmpty) 'programmes': programmes,
      'removeNoise': true,
      'removeSilence': true,
      if (formSchema != null)
        'formSchema': formSchema.map((f) => f.toJson()).toList(),
      'symptomCatalog': ?symptomCatalog,
      if (triageNotes != null && triageNotes.isNotEmpty)
        'triageNotes': triageNotes,
    };
  }

  Future<String> _simpleUploadWithMode(
    File audioFile, {
    required ScribeMode mode,
    String? patientId,
    String? encounterId,
    List<String> programmes = const [],
    String language = 'bn',
    List<FormFieldSchema>? formSchema,
    List<String>? symptomCatalog,
    String? triageNotes,
  }) async {
    final metadata = _buildMetadata(
      mode: mode,
      patientId: patientId,
      encounterId: encounterId,
      programmes: programmes,
      language: language,
      formSchema: formSchema,
      symptomCatalog: symptomCatalog,
      triageNotes: triageNotes,
    );
    debugPrint(
      '[AIScribe] submit: mode=${metadata['mode']} '
      'baseUrl=${_effectiveBaseUrl()} '
      'catalogSize=${symptomCatalog?.length ?? 0} '
      'language=$language',
    );

    final ext = _extensionOf(audioFile.path);
    final mimeType = ext == 'wav' ? 'audio/wav'
        : ext == 'mp4' || ext == 'm4a' ? 'audio/mp4'
        : ext == 'mp3' ? 'audio/mpeg'
        : 'audio/octet-stream';
    final fileSize = await audioFile.length();
    debugPrint('[AIScribe] audio file: ext=$ext size=${fileSize}B mime=$mimeType');
    final form = FormData.fromMap({
      'audio_file': await MultipartFile.fromFile(
        audioFile.path,
        filename: 'consultation.$ext',
        contentType: DioMediaType.parse(mimeType),
      ),
      'metadata': _jsonEncode(metadata),
    });

    final resp = await _dio.post(_scribePath(Endpoints.scribeTranscribe), data: form);
    if ((resp.statusCode ?? 0) != 202) {
      throw ApiException('scribe submit', resp.statusCode ?? 0);
    }
    final jobId = (resp.data as Map<String, dynamic>)['jobId'] as String;
    debugPrint('[AIScribe] submit accepted jobId=$jobId');
    return jobId;
  }

  /// JSON encode helper that handles nested structures.
  String _jsonEncode(Map<String, dynamic> data) {
    String encodeValue(dynamic val) {
      if (val == null) return 'null';
      if (val is String) return '"$val"';
      if (val is bool || val is num) return '$val';
      if (val is List) {
        return '[${val.map(encodeValue).join(',')}]';
      }
      if (val is Map<String, dynamic>) {
        return '{${val.entries.map((e) => '"${e.key}":${encodeValue(e.value)}').join(',')}}';
      }
      return '"$val"';
    }
    return encodeValue(data);
  }

  Future<String> _chunkedUploadWithMode(
    File audioFile, {
    required ScribeMode mode,
    String? patientId,
    String? encounterId,
    List<String> programmes = const [],
    String language = 'bn',
    List<FormFieldSchema>? formSchema,
    List<String>? symptomCatalog,
    String? triageNotes,
  }) async {
    final size = await audioFile.length();
    const chunkSize = 256 * 1024; // 256 KB

    // 1. Init
    final initResp = await _post(
      _scribePath(Endpoints.scribeUploadInit),
      data: {
        'filename': 'consultation.${_extensionOf(audioFile.path)}',
        'size': size,
      },
      action: 'scribe upload init',
    ) as Map<String, dynamic>;
    final uploadId = initResp['uploadId'] as String;

    // 2. Check existing chunks (resume support)
    final statusResp = await _get(
      _scribePath(Endpoints.scribeUploadStatus(uploadId)),
      action: 'scribe upload status',
    ) as Map<String, dynamic>;
    final received = ((statusResp['receivedChunks'] as List?)
            ?.map((e) => e as int)
            .toSet()) ??
        <int>{};

    // 3. Upload missing chunks
    final bytes = await audioFile.readAsBytes();
    var chunkNum = 0;
    for (var offset = 0; offset < bytes.length; offset += chunkSize) {
      if (!received.contains(chunkNum)) {
        final end = (offset + chunkSize).clamp(0, bytes.length);
        final chunk = bytes.sublist(offset, end);
        final resp = await _dio.put(
          _scribePath(Endpoints.scribeUploadChunk(uploadId, chunkNum)),
          data: chunk,
          options: Options(contentType: 'application/octet-stream'),
        );
        if ((resp.statusCode ?? 0) >= 300) {
          throw ApiException('scribe upload chunk $chunkNum', resp.statusCode ?? 0);
        }
      }
      chunkNum++;
    }

    // 4. Complete
    final metadata = _buildMetadata(
      mode: mode,
      patientId: patientId,
      encounterId: encounterId,
      programmes: programmes,
      language: language,
      formSchema: formSchema,
      symptomCatalog: symptomCatalog,
      triageNotes: triageNotes,
    );
    final completeResp = await _post(
      _scribePath(Endpoints.scribeUploadComplete(uploadId)),
      data: {'metadata': metadata},
      action: 'scribe upload complete',
    ) as Map<String, dynamic>;
    return completeResp['jobId'] as String;
  }

  /// Poll job status. Returns null if network fails (caller retries).
  Future<ScribeJobResult?> pollResult(String jobId) async {
    try {
      final body = await _get(
        _scribePath(Endpoints.scribeResult(jobId)),
        action: 'scribe poll',
      );
      final result = ScribeJobResult.fromJson(body as Map<String, dynamic>);
      if (result.status != ScribeJobStatus.processing &&
          result.status != ScribeJobStatus.queued) {
        debugPrint(
          '[AIScribe] poll terminal: jobId=$jobId '
          'status=${result.status.name} mode=${result.mode.name} '
          'triageSymptoms=${result.triageResult?.symptomCodes.length ?? 0}',
        );
      }
      return result;
    } on ApiException {
      rethrow;
    } catch (e) {
      debugPrint('[AIScribe] pollResult failed, caller will retry: $e');
      return null;
    }
  }

  /// Fetch full note (includes rationale).
  Future<ScribeJobResult?> getNote(String noteId) async {
    try {
      final body = await _get(
        _scribePath(Endpoints.scribeNote(noteId)),
        action: 'scribe get note',
      );
      debugPrint('[ScribeAPI] getNote response keys: ${body.keys.toList()}');
      // /notes/{id} returns the same shape as the sync endpoint; map it.
      final rendered = body['rendered'] as Map<String, dynamic>?;
      debugPrint('[ScribeAPI] rendered keys: ${rendered?.keys.toList()}');
      final subjText = rendered?['subjective']?.toString() ?? '';
      debugPrint('[ScribeAPI] rendered subjective (${subjText.length} chars): ${subjText.substring(0, subjText.length.clamp(0, 100))}');
      final ratJson = body['rationale'] as Map<String, dynamic>?;
      return ScribeJobResult(
        jobId: '',
        status: ScribeJobStatus.completed,
        noteId: body['noteId'] as String?,
        soap: rendered != null ? SoapNote.fromJson(rendered) : null,
        rationale: ratJson != null ? ScribeRationale.fromJson(ratJson) : null,
      );
    } catch (e) {
      debugPrint('[ScribeAPI] getNote error: $e');
      return null;
    }
  }

  /// Accept a draft note. [edits] overrides specific SOAP fields.
  Future<void> acceptNote(String noteId, {SoapNote? edits}) async {
    await _post(
      _scribePath(Endpoints.scribeAccept(noteId)),
      data: {'edits': edits?.toJson() ?? {}},
      action: 'scribe accept',
    );
  }

  /// Reject a draft note.
  Future<void> rejectNote(String noteId, {String? reason}) async {
    await _post(
      _scribePath(Endpoints.scribeReject(noteId)),
      data: {'reason': reason ?? ''},
      action: 'scribe reject',
    );
  }

  /// Post client-side counters + extract call list for a RealtimeASR session.
  ///
  /// Non-fatal — any network error is logged and swallowed; the CHW never sees
  /// a failure from this. Called after [RealtimeAsrController.stop()] completes.
  Future<void> postRealtimeSessionSummary({
    required String sessionId,
    String? encounterId,
    String language = 'bn-IN',
    String? assessmentType,
    required int clientChunksRaw,
    required int clientChunksVadGated,
    required int clientChunksSent,
    List<Map<String, dynamic>> extractCalls = const [],
  }) async {
    try {
      await _dio.post(
        _scribePath(Endpoints.realtimeSessionSummary),
        data: {
          'session_id': sessionId,
          if (encounterId != null) 'encounter_id': encounterId,
          'visit_uuid': ?_visitUuid(encounterId),
          'language': language,
          if (assessmentType != null) 'assessment_type': assessmentType,
          'client_chunks_raw': clientChunksRaw,
          'client_chunks_vad_gated': clientChunksVadGated,
          'client_chunks_sent': clientChunksSent,
          'extract_calls': extractCalls,
        },
      );
      debugPrint('[RealtimeTrace] session summary posted session_id=$sessionId extracts=${extractCalls.length}');
    } catch (e) {
      debugPrint('[RealtimeTrace] session summary POST failed (non-fatal): $e');
    }
  }

  /// Upload a raw training audio sample for field-loss analysis.
  ///
  /// Sends `Idempotency-Key: [localSampleId]` so a retry after crash
  /// between 201 and markUploaded doesn't create a duplicate server record.
  /// Returns the server sampleId on 201 or 409 (already uploaded).
  /// Throws [ApiException] on other errors — caller applies exponential backoff.
  Future<String> uploadAudioSample(
    File audioFile, {
    required String localSampleId,
    required String encounterId,
    String? fhirEncounterId,
    String scribeMode = 'formPrefill',
    String language = 'bn',
    String? coverageJson,
  }) async {
    final ext = _extensionOf(audioFile.path);
    final mimeType = ext == 'wav'
        ? 'audio/wav'
        : ext == 'm4a' || ext == 'mp4'
            ? 'audio/mp4'
            : ext == 'webm'
                ? 'audio/webm'
                : 'audio/octet-stream';
    final form = FormData.fromMap({
      'audio_file': await MultipartFile.fromFile(
        audioFile.path,
        filename: 'training.$ext',
        contentType: DioMediaType.parse(mimeType),
      ),
      'encounter_id': encounterId,
      if (fhirEncounterId != null) 'fhir_encounter_id': fhirEncounterId,
      'scribe_mode': scribeMode,
      'language': language,
      'app_version': '2.1.0',
      if (coverageJson != null) 'coverage_json': coverageJson,
    });
    final resp = await _dio.post(
      _scribePath(Endpoints.trainingAudioSample),
      data: form,
      options: Options(
        headers: {'Idempotency-Key': localSampleId},
        validateStatus: (s) => s != null && s < 500,
      ),
    );
    final code = resp.statusCode ?? 0;
    if (code == 201 || code == 409) {
      final body = resp.data as Map<String, dynamic>;
      final storageKey = body['storageKey'] as String? ?? '';
      debugPrint('[AudioSample] remote S3 key: $storageKey (status=$code sampleId=${body['sampleId']})');
      return body['sampleId'] as String;
    }
    throw ApiException('training audio upload', code);
  }
}
