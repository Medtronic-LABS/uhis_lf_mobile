import 'package:camera/camera.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/config/app_config.dart';
import 'package:uhis_next/features/visit/local_reader/card_scan_resolution.dart';

void main() {
  test('the on-device reader captures above the template size', () {
    // high is 1280 x 720: smaller than the card template the photo is
    // straightened onto, which loses about 3 cells in 10.
    expect(cardScanResolution(onDevice: true), ResolutionPreset.ultraHigh);
  });

  test('the online reader keeps the smaller photo it uploads', () {
    expect(cardScanResolution(onDevice: false), ResolutionPreset.high);
  });

  test('without the build flag the app is on the online reader', () {
    expect(AppConfig.localCardReader, isFalse);
    expect(cardScanResolution(), ResolutionPreset.high);
  });
}
