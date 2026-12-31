import 'package:camera/camera.dart';

import '../../../core/config/app_config.dart';

/// Camera preset for the ANC and NCD card scan screens.
///
/// The on-device reader straightens the photo onto the pack's card template,
/// which is about 2000 px wide. A [ResolutionPreset.high] photo is 1280 x 720
/// and has to be enlarged to fit: thin pen strokes turn grey, the ink check
/// then treats the cell as empty, and what is read is blurred. Four test
/// cards shrunk to 1280 px read 71% of their cells as they do at full size;
/// at 1920 px, 90%. [ResolutionPreset.ultraHigh] (up to 3840 x 2160) gives the
/// photo more pixels than the template. A camera that cannot do it uses the
/// closest size below. Finding the card still runs on a reduced copy
/// (`match.detect_long_side` in the pack), so it is not slower.
///
/// The online reader uploads the photo, so it keeps [ResolutionPreset.high]:
/// a larger photo would only make that upload slower.
ResolutionPreset cardScanResolution({bool? onDevice}) =>
    (onDevice ?? AppConfig.localCardReader)
        ? ResolutionPreset.ultraHigh
        : ResolutionPreset.high;
