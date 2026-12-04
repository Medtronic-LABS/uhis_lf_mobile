import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/features/visit/local_reader/card_pack.dart';

Map<String, dynamic> _manifest(List<(int n, int correct)> fields) => {
      'metrics': {
        'heldout': {
          'per_field': {
            for (var i = 0; i < fields.length; i++) 'f$i': {'n': fields[i].$1, 'correct': fields[i].$2},
          },
        },
      },
    };

void main() {
  group('CardPack.heldOutExactOf', () {
    test('pools every field', () {
      expect(CardPack.heldOutExactOf(_manifest([(40, 2), (52, 0), (8, 6)])), closeTo(8 / 100, 1e-9));
    });

    test('a pack with no held-out results has none', () {
      expect(CardPack.heldOutExactOf({'metrics': {'heldout': null}}), isNull);
      expect(CardPack.heldOutExactOf(const {}), isNull);
      expect(CardPack.heldOutExactOf(_manifest(const [])), isNull);
    });

    test('anc_brac v3 as measured: 2 of 416 cells is below the usable floor', () {
      final exact = CardPack.heldOutExactOf(_manifest([(40, 2), (52, 0), (52, 0), (52, 0), (52, 0), (52, 0), (52, 0), (50, 0), (4, 0), (2, 0), (4, 0), (4, 0)]))!;
      expect(exact, closeTo(2 / 416, 1e-9));
      expect(exact < CardPack.minUsableExact, isTrue);
    });

    test('anc_v9 as measured: 184 of 247 cells is usable', () {
      expect(184 / 247 >= CardPack.minUsableExact, isTrue);
    });
  });

  group('PackTooWeakException', () {
    test('carries the pack and its score for the screen to localize', () {
      final e = PackTooWeakException('anc_brac', 3, 2 / 416);
      expect(e.packName, 'anc_brac');
      expect(e.version, 3);
      expect(e.heldOut, closeTo(0.0048, 1e-4));
      expect(e, isA<PackException>());
      expect(e.message, contains('anc_brac v3'));
    });
  });

  test('PackUntrainedException is a PackException', () {
    expect(PackUntrainedException('anc_brac', 3), isA<PackException>());
  });
}
