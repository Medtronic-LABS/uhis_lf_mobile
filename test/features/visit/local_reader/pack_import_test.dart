import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/features/visit/local_reader/card_pack.dart';
import 'package:uhis_next/features/visit/local_reader/pack_store.dart';

void _tests() {
  late Directory dir;
  late Uint8List anc;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('packs_test_');
    anc = File('assets/packs/anc_v9.cardpack').readAsBytesSync();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('a verified pack is installed under its id and version', () async {
    final r = await PackStore.importBytes(anc, into: dir);
    expect(r.file, 'anc_v9.cardpack');
    expect(r.pack.id, 'anc');
    expect(File('${dir.path}/anc_v9.cardpack').readAsBytesSync(), anc);
    final scan = await scanPackDir(dir);
    expect(scan.packs.keys, ['anc']);
    expect(scan.rejected, isEmpty);
  });

  test('an id and version that is already installed is refused and never overwritten', () async {
    await PackStore.importBytes(anc, into: dir);
    final before = File('${dir.path}/anc_v9.cardpack').lastModifiedSync();
    await expectLater(PackStore.importBytes(anc, into: dir), throwsA(isA<PackException>().having((e) => e.message, 'message', contains('already installed'))));
    expect(dir.listSync().length, 1);
    expect(File('${dir.path}/anc_v9.cardpack').lastModifiedSync(), before);
  });

  test('a file that is not a valid pack is never installed', () async {
    await expectLater(PackStore.importBytes(Uint8List.fromList([1, 2, 3, 4]), into: dir), throwsA(isA<PackException>()));
    expect(dir.listSync(), isEmpty);
  });

  test('a tampered pack fails verification and is not installed', () async {
    final bad = Uint8List.fromList(anc);
    bad[bad.length ~/ 2] ^= 0xFF; // flip a byte in the middle of the archive
    await expectLater(PackStore.importBytes(bad, into: dir), throwsA(isA<Object>()));
    expect(dir.listSync(), isEmpty);
  });

  test('a damaged file already in the folder does not block importing a good pack', () async {
    File('${dir.path}/junk.cardpack').writeAsBytesSync([9, 9, 9]);
    final r = await PackStore.importBytes(anc, into: dir);
    expect(r.pack.id, 'anc');
    final scan = await scanPackDir(dir);
    expect(scan.rejected.keys, ['junk.cardpack']);
  });

  test('a successful import bumps the revision, a refused one does not', () async {
    final r0 = PackStore.revision;
    await PackStore.importBytes(anc, into: dir);
    expect(PackStore.revision, r0 + 1);
    await expectLater(PackStore.importBytes(anc, into: dir), throwsA(isA<PackException>()));
    expect(PackStore.revision, r0 + 1);
  });
}

void main() {
  // These tests need the bundled ANC pack, which is kept out of git (trained on real cards): put it at assets/packs/anc_v9.cardpack to run them.
  if (!File('assets/packs/anc_v9.cardpack').existsSync()) {
    test('pack import tests', () {}, skip: 'assets/packs/anc_v9.cardpack is not present');
    return;
  }
  _tests();
}
