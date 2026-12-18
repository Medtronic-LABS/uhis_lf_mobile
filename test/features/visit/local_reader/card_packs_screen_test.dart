import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/features/visit/local_reader/ui/card_packs_screen.dart';

void _tests() {
  late Directory dir;
  late Uint8List anc;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('packs_screen_');
    anc = File('assets/packs/anc_v9.cardpack').readAsBytesSync();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  // The screen reads and verifies real packs (hashing a few MB), which takes real time: wait until its spinner is gone.
  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 200; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await t.pump();
      if (find.byType(CircularProgressIndicator).evaluate().isEmpty) return;
    }
    fail('the packs screen never finished loading');
  }

  Future<void> open(WidgetTester t, PickedPack? Function() pick) async {
    // the screen reads real files: its first load has to start inside runAsync or it never completes under the fake clock
    await t.runAsync(() => t.pumpWidget(MaterialApp(home: CardPacksScreen(dir: dir, pick: () async => pick()))));
    await settle(t);
  }

  Future<void> tapAdd(WidgetTester t) async {
    await t.runAsync(() => t.tap(find.byKey(const ValueKey('add-card-pack'))));
    await settle(t);
  }

  testWidgets('an empty packs folder says so', (t) async {
    await open(t, () => null);
    expect(find.text('No card pack installed. Add a .cardpack file.'), findsOneWidget);
  });

  testWidgets('adding a good pack installs it and lists it', (t) async {
    await open(t, () => (name: 'anc_v9.cardpack', bytes: anc));
    await tapAdd(t);
    expect(find.textContaining('Added '), findsOneWidget);
    expect(find.textContaining('anc · v9'), findsOneWidget);
    expect(File('${dir.path}/anc_v9.cardpack').existsSync(), isTrue);
  });

  testWidgets('a file that is not a .cardpack is refused with its name', (t) async {
    await open(t, () => (name: 'notes.txt', bytes: Uint8List.fromList([1, 2, 3])));
    await tapAdd(t);
    expect(find.text('notes.txt is not a .cardpack file'), findsOneWidget);
    expect(dir.listSync(), isEmpty);
  });

  testWidgets('adding the same pack twice is refused, not overwritten', (t) async {
    await open(t, () => (name: 'anc_v9.cardpack', bytes: anc));
    await tapAdd(t);
    await tapAdd(t);
    expect(find.textContaining('already installed'), findsOneWidget);
    expect(dir.listSync().length, 1);
  });

  testWidgets('a damaged .cardpack is refused and left out of the folder', (t) async {
    await open(t, () => (name: 'broken.cardpack', bytes: Uint8List.fromList([1, 2, 3, 4])));
    await tapAdd(t);
    expect(dir.listSync(), isEmpty);
    expect(find.byType(SnackBar), findsOneWidget);
  });

  testWidgets('tapping a pack shows its details, and deleting it removes the file', (t) async {
    await open(t, () => (name: 'anc_v9.cardpack', bytes: anc));
    await tapAdd(t);
    await t.runAsync(() => t.tap(find.byKey(const ValueKey('card-pack-anc-9'))));
    await t.pumpAndSettle();
    expect(find.text('Pack id'), findsOneWidget);
    expect(find.text('anc'), findsWidgets);
    expect(find.byKey(const ValueKey('delete-card-pack')), findsOneWidget);

    await t.ensureVisible(find.byKey(const ValueKey('delete-card-pack')));
    await t.tap(find.byKey(const ValueKey('delete-card-pack')));
    await t.pumpAndSettle();
    expect(find.text('Delete pack'), findsWidgets);
    await t.runAsync(() => t.tap(find.byKey(const ValueKey('confirm-delete-card-pack'))));
    await settle(t);
    for (var i = 0; i < 50 && dir.listSync().isNotEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await t.pump();
    }
    await settle(t);
    expect(dir.listSync(), isEmpty);
    expect(find.textContaining('Deleted '), findsOneWidget);
    expect(find.text('No card pack installed. Add a .cardpack file.'), findsOneWidget);
  });
}

void main() {
  // These tests need the bundled ANC pack, which is kept out of git (trained on real cards): put it at assets/packs/anc_v9.cardpack to run them.
  if (!File('assets/packs/anc_v9.cardpack').existsSync()) {
    test('card packs screen tests', () {}, skip: 'assets/packs/anc_v9.cardpack is not present');
    return;
  }
  _tests();
}
