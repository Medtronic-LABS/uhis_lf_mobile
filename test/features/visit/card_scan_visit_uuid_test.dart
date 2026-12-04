import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/features/visit/anc/anc_visit_extraction_repository.dart';
import 'package:uhis_next/features/visit/immunisation/epi_date_extraction_repository.dart';
import 'package:uhis_next/features/visit/ncd/ncd_visit_extraction_repository.dart';

import '../../helpers/scripted_dio_adapter.dart';
import '../../helpers/scripted_frappe_client.dart';

/// LEAP-155: every card programme (ANC, EPI, NCD) forwards the visit's
/// telemetry visitUuid to the scan call, so all scans join to GA and
/// telemetry. A 417 keeps the response out of the way: only the request
/// matters here.
void main() {
  late Directory dir;
  late File card;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('card_scan_visit_uuid_test');
    card = File('${dir.path}/card.jpg')..writeAsBytesSync([0xFF, 0xD8, 0xFF]);
  });

  tearDown(() => dir.delete(recursive: true));

  final unreadable = [
    (RequestOptions _) async =>
        jsonResponseBody({'exc_type': 'X'}, statusCode: 417),
  ];

  Map<String, String> fieldsOf(ScriptedDioAdapter adapter) =>
      Map.fromEntries((adapter.requests.single.data as FormData).fields);

  test('ANC sends visit_uuid', () async {
    final (client, adapter) = scriptedFrappeClient(unreadable);
    await expectLater(
      AncVisitExtractionRepository(client)
          .extractAncVisit(card, 2, visitUuid: 'uuid-anc'),
      throwsA(isA<AncVisitExtractionException>()),
    );
    expect(fieldsOf(adapter)['visit_uuid'], 'uuid-anc');
    expect(fieldsOf(adapter)['programme'], 'anc');
  });

  test('EPI sends visit_uuid', () async {
    final (client, adapter) = scriptedFrappeClient(unreadable);
    await expectLater(
      EpiDateExtractionRepository(client)
          .extractEpiDates(card, visitUuid: 'uuid-epi'),
      throwsA(isA<EpiDateExtractionException>()),
    );
    expect(fieldsOf(adapter)['visit_uuid'], 'uuid-epi');
    expect(fieldsOf(adapter)['programme'], 'epi');
  });

  test('NCD sends visit_uuid', () async {
    final (client, adapter) = scriptedFrappeClient(unreadable);
    await expectLater(
      NcdVisitExtractionRepository(client)
          .extractNcdVisit(card, 1, visitUuid: 'uuid-ncd'),
      throwsA(isA<NcdVisitExtractionException>()),
    );
    expect(fieldsOf(adapter)['visit_uuid'], 'uuid-ncd');
  });

  test('no visit open: no visit_uuid field', () async {
    final (client, adapter) = scriptedFrappeClient(unreadable);
    await expectLater(
      AncVisitExtractionRepository(client).extractAncVisit(card, 2),
      throwsA(isA<AncVisitExtractionException>()),
    );
    expect(fieldsOf(adapter).containsKey('visit_uuid'), isFalse);
  });
}
