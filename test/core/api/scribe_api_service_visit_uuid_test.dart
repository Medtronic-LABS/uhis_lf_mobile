import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/api/api_client.dart';
import 'package:uhis_next/core/api/scribe_api_service.dart';

/// LEAP-155: scribe calls carry the visit's telemetry visitUuid, looked up
/// from the encounter id they already send.
void main() {
  late ApiClient api;

  setUp(() async {
    api = await ApiClient.create();
  });

  test('looks the visitUuid up from the encounter id', () {
    final service = ScribeApiService(api,
        visitUuidFor: (enc) => enc == 'enc-1' ? ' uuid-1 ' : null);
    expect(service.visitUuidOf('enc-1'), 'uuid-1');
    expect(service.visitUuidOf(' enc-1 '), 'uuid-1');
    expect(service.visitUuidOf('enc-2'), isNull);
  });

  test('no encounter id, blank result or no lookup gives none', () {
    final service = ScribeApiService(api, visitUuidFor: (_) => '  ');
    expect(service.visitUuidOf(null), isNull);
    expect(service.visitUuidOf(''), isNull);
    expect(service.visitUuidOf('enc-1'), isNull);
    expect(ScribeApiService(api).visitUuidOf('enc-1'), isNull);
  });
}
