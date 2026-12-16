import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:uhis_next/core/api/api_client.dart';
import 'package:uhis_next/core/api/api_repository.dart';
import 'package:uhis_next/core/api/endpoints.dart';
import 'package:uhis_next/features/household/enrollment/patient_lookup_repository.dart';

/// Answers every request with a fixed status — no sockets.
class _StatusAdapter implements HttpClientAdapter {
  _StatusAdapter(this.status);

  final int status;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    '{"message":"Unauthorized"}',
    status,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );

  @override
  void close({bool force = false}) {}
}

Future<(ApiClient, List<int>)> _client401() async {
  final api = await ApiClient.create();
  api.dio.httpClientAdapter = _StatusAdapter(401);
  final fired = <int>[];
  api.onUnauthorized = () => fired.add(1);
  return (api, fired);
}

void main() {
  // Issue from the LEAP-280 PR: scanning an NID logged the SK out. The gateway
  // answers 401 for a role without /patient/search (UHIS-3592 removed SK), and
  // every 401 used to mean "session expired".
  test('NID lookup 401 throws ApiException but keeps the session', () async {
    final (api, fired) = await _client401();
    final repo = PatientLookupRepository(api);

    await expectLater(
      repo.lookupByNid('1234567890'),
      throwsA(isA<ApiException>()),
    );
    expect(fired, isEmpty, reason: 'optional lookup must not sign out');
  });

  test('a 401 on an ordinary request still signals session expiry', () async {
    final (api, fired) = await _client401();

    await api.dio.post(Endpoints.patientSearch, data: const {});
    expect(fired, hasLength(1));
  });
}
