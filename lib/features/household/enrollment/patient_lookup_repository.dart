import 'package:dio/dio.dart';

import '../../../core/api/api_client.dart';
import '../../../core/api/api_repository.dart';
import '../../../core/api/endpoints.dart';
import '../../../core/models/patient.dart';

/// Looks up an already-registered patient on the spice-service by NID.
///
/// Best-effort enrichment layered on top of the on-device NID OCR: when the
/// device is online and a scanned NID matches an existing registration, the
/// caller can pull authoritative demographics instead of trusting OCR alone,
/// and warn the health worker before creating a duplicate. Offline or on any
/// transport error the caller degrades to OCR-only — this lookup never blocks
/// enrollment.
///
/// Wire: `POST /spice-service/patient/search` (Postman
/// `patient-controller/searchPatient`). Response mapped through the shared
/// [Patient.fromApiJson] so no bespoke DTO is introduced.
class PatientLookupRepository extends ApiRepository {
  PatientLookupRepository(super.api);

  /// Search patients whose identifier / demographics match [nid] and return the
  /// first hit, or null when nothing matches (or [nid] is blank). Throws
  /// [ApiException] on a non-2xx response and lets the underlying
  /// `DioException` propagate on a transport failure, so the caller decides how
  /// to degrade.
  Future<Patient?> lookupByNid(String nid) async {
    final trimmed = nid.trim();
    if (trimmed.isEmpty) return null;

    final body = <String, dynamic>{
      'searchText': trimmed,
      'skip': 0,
      'limit': _searchLimit,
      'count': _searchLimit,
    };

    final data = await postOk(
      Endpoints.patientSearch,
      data: body,
      action: 'Patient NID lookup',
      // Optional lookup: a 401 here (e.g. the role lacks /patient/search) must
      // not sign the user out mid-registration. It surfaces as ApiException.
      options: Options(extra: {kNoSessionExpiryKey: true}),
    );
    return firstMatch(data, nid: trimmed);
  }

  /// Pull the first mappable [Patient] out of a `/patient/search` response body
  /// (a bare list, a `{ entityList: [...] }`, or a `{ data: [...] }` envelope).
  /// Pure and side-effect-free so the parsing is unit-testable without a live
  /// HTTP client.
  ///
  /// With [nid], only a patient whose national id is exactly [nid] counts.
  /// The server's search is a *contains* match on national id and phone
  /// (`national-id-search:contains`, `phone-search:contains`), so a 10-digit
  /// NID can otherwise return someone whose 17-digit NID or phone number
  /// merely contains those digits.
  static Patient? firstMatch(dynamic body, {String? nid}) {
    for (final entry in ApiRepository.extractListStatic(body)) {
      if (entry is Map) {
        final patient = Patient.fromApiJson(entry);
        if (patient == null) continue;
        if (nid != null && patient.nationalId?.trim() != nid) continue;
        return patient;
      }
    }
    return null;
  }

  /// The server search is a *contains* match, so other patients whose NID or
  /// phone merely contains these digits come back too, and the exact match
  /// can sit past them. Fetch enough hits for [firstMatch] to find it.
  static const int _searchLimit = 50;
}
