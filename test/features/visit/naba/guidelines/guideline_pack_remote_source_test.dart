import 'package:flutter_test/flutter_test.dart';

import 'package:uhis_next/core/api/endpoints.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_exceptions.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_remote_source.dart';

import '../../../../helpers/scripted_dio_adapter.dart';
import '../../../../helpers/scripted_frappe_client.dart';
import 'guideline_pack_fixtures.dart';

void main() {
  test('GETs the endpoint with knownHashes and parses the envelope', () async {
    final (client, adapter) = scriptedFrappeClient([
      (_) async => jsonResponseBody({
        'message': {
          'schemaVersion': 1,
          'packs': [ancWireEntry()],
          'unavailable': ['NCD'],
        },
      }),
    ]);

    final result = await FrappeGuidelinePackRemoteSource(
      client,
    ).fetch(knownHashes: ['h1', 'h2']);

    final request = adapter.requests.single;
    expect(request.method, 'GET');
    expect(request.path, Endpoints.nabaGuidelinePacksFrappe);
    expect(request.uri.queryParameters, {'knownHashes': 'h1,h2'});
    expect(result.schemaVersion, 1);
    expect(result.packs.single['programme'], 'ANC');
    expect(result.unavailable, ['NCD']);
  });

  test('omits knownHashes when there are none', () async {
    final (client, adapter) = scriptedFrappeClient([
      (_) async => jsonResponseBody({
        'message': {'schemaVersion': 1, 'packs': [], 'unavailable': []},
      }),
    ]);

    await FrappeGuidelinePackRemoteSource(client).fetch(knownHashes: const []);

    expect(adapter.requests.single.uri.queryParameters, isEmpty);
  });

  for (final message in <Map<String, Object?>>[
    {'packs': [], 'unavailable': []},
    {'schemaVersion': 1, 'packs': 'x', 'unavailable': []},
    {
      'schemaVersion': 1,
      'packs': ['x'],
      'unavailable': [],
    },
    {'schemaVersion': 1, 'packs': [], 'unavailable': 'x'},
  ]) {
    test('malformed envelope $message -> FormatException', () async {
      final (client, _) = scriptedFrappeClient([
        (_) async => jsonResponseBody({'message': message}),
      ]);
      await expectLater(
        FrappeGuidelinePackRemoteSource(client).fetch(knownHashes: const []),
        throwsFormatException,
      );
    });
  }

  group('offlineEnabled', () {
    Future<bool?> parse(Object? value, {bool present = true}) async {
      final (client, _) = scriptedFrappeClient([
        (_) async => jsonResponseBody({
          'message': {
            'schemaVersion': 1,
            'packs': [],
            'unavailable': [],
            if (present) 'offlineEnabled': value,
          },
        }),
      ]);
      final r = await FrappeGuidelinePackRemoteSource(
        client,
      ).fetch(knownHashes: const []);
      return r.offlineEnabled;
    }

    test('true and false are read as sent', () async {
      expect(await parse(true), isTrue);
      expect(await parse(false), isFalse);
    });

    test('absent means "no change" (null), not on', () async {
      expect(await parse(null, present: false), isNull);
    });

    test('present but not a bool means off', () async {
      expect(await parse(0), isFalse);
      expect(await parse('0'), isFalse);
      expect(await parse('false'), isFalse);
      expect(await parse('true'), isFalse);
      expect(await parse(null), isFalse);
    });
  });

  group('a malformed envelope still carries the switch', () {
    Future<GuidelinePackEnvelopeException> failWith(
      Map<String, Object?> message,
    ) async {
      final (client, _) = scriptedFrappeClient([
        (_) async => jsonResponseBody({'message': message}),
      ]);
      try {
        await FrappeGuidelinePackRemoteSource(
          client,
        ).fetch(knownHashes: const []);
      } on GuidelinePackEnvelopeException catch (e) {
        return e;
      }
      throw StateError('expected an envelope exception');
    }

    test('false survives a reshaped envelope', () async {
      final e = await failWith({'packs': 'x', 'offlineEnabled': false});
      expect(e.offlineEnabled, isFalse);
      expect(e, isA<FormatException>());
    });

    test('true survives; a non-bool means off; absent means none', () async {
      expect(
        (await failWith({'packs': 'x', 'offlineEnabled': true})).offlineEnabled,
        isTrue,
      );
      expect(
        (await failWith({'packs': 'x', 'offlineEnabled': 'no'})).offlineEnabled,
        isFalse,
      );
      expect((await failWith({'packs': 'x'})).offlineEnabled, isNull);
    });
  });
}
