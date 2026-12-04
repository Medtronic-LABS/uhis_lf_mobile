import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/features/visit/immunisation/card_capture_quality_gate.dart';
import 'package:uhis_next/features/visit/immunisation/epi_card_scanner.dart';

/// A sharp photo: busy mid-grey noise has strong edges and no blown-out white.
File _sharpPhoto(Directory dir) {
  final image = img.Image(width: 120, height: 90);
  var seed = 7;
  for (final p in image) {
    seed = (seed * 1103515245 + 12345) & 0x7fffffff;
    final v = 40 + (seed % 120);
    p.setRgb(v, v, v);
  }
  return File('${dir.path}/sharp.png')..writeAsBytesSync(img.encodePng(image));
}

/// A flat white photo: no edges (blurry) and every pixel blown out (glare).
File _washedOutPhoto(Directory dir) {
  final image = img.Image(width: 120, height: 90);
  img.fill(image, color: img.ColorRgb8(255, 255, 255));
  return File('${dir.path}/white.png')..writeAsBytesSync(img.encodePng(image));
}

void main() {
  late Directory dir;
  Future<CardCaptureQuality?>? result;

  setUp(() => dir = Directory.systemTemp.createTempSync('quality_gate_test'));
  tearDown(() {
    result = null;
    dir.deleteSync(recursive: true);
  });

  /// Starts the gate inside [WidgetTester.runAsync]: the photo is read and
  /// decoded with real IO, which the fake-async zone would never complete.
  Future<void> run(WidgetTester tester, File photo) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.runAsync(() async {
      result = confirmCaptureQualityOrRetake(context, photo);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
  }

  testWidgets('a sharp photo passes without a warning', (tester) async {
    await run(tester, _sharpPhoto(dir));

    expect(find.byType(AlertDialog), findsNothing);
    final quality = await tester.runAsync(() => result!);
    expect(quality, isNotNull);
    expect(quality!.hasIssue, isFalse);
  });

  testWidgets('a washed-out photo warns, and Retake returns null', (
    tester,
  ) async {
    await run(tester, _washedOutPhoto(dir));

    expect(find.text(EpiStrings.scanQualityWarningTitle), findsOneWidget);
    await tester.tap(find.text(EpiStrings.scanQualityRetake));
    await tester.pumpAndSettle();

    expect(await tester.runAsync(() => result!), isNull);
  });

  testWidgets('Use anyway returns the quality that raised the warning', (
    tester,
  ) async {
    await run(tester, _washedOutPhoto(dir));

    await tester.tap(find.text(EpiStrings.scanQualityUseAnyway));
    await tester.pumpAndSettle();

    final quality = await tester.runAsync(() => result!);
    expect(quality, isNotNull);
    expect(quality!.hasIssue, isTrue);
    expect(quality.isBlurry, isTrue);
    expect(quality.hasGlare, isTrue);
  });

  testWidgets('a failed capture shows the capture-failed message', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      ),
    );

    showCaptureFailedMessage(context);
    await tester.pump();

    expect(find.text(EpiStrings.scanCaptureFailed), findsOneWidget);
  });

  test('the capture-failed message has an English and a Bangla entry', () {
    expect(EpiStrings.scanCaptureFailed, isNotEmpty);
    final strings =
        jsonDecode(File('assets/translations/strings.json').readAsStringSync())
            as Map<String, dynamic>;
    final entry = strings['Epi.scanCaptureFailed'] as Map<String, dynamic>;
    expect(entry['en'], isNotEmpty);
    expect(entry['bn'], isNotEmpty);
  });
}
