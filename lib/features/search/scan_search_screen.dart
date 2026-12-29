import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:google_mlkit_barcode_scanning/google_mlkit_barcode_scanning.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import '../../core/analytics/analytics.dart';
import '../../core/analytics/analytics_events.dart';
import '../../core/constants/app_strings.dart';
import '../../core/db/household_dao.dart';
import '../../core/db/member_dao.dart';
import '../../core/device/permission_gate.dart';
import '../../core/theme/app_theme.dart';
import '../../core/time/calendar_day.dart';
import '../household/enrollment/nid_ocr_service.dart';
import '../household/enrollment/qr_scan_screen.dart';
import 'member_search_repository.dart';
import 'scan_search.dart';

/// A scan to show in the search box (LEAP-300).
class ScanSearchResult {
  const ScanSearchResult({required this.text, required this.hits});

  /// The NID or code to show in the search box.
  final String text;

  /// The members on this phone with that NID or QR card.
  final List<MemberHit> hits;
}

/// Opens the scanner, then looks up the card's members on this phone.
/// Null when the scanner is closed without reading a card.
Future<ScanSearchResult?> scanToSearch(BuildContext context) async {
  final members = context.read<MemberDao>();
  final households = context.read<HouseholdDao>();
  // The scanner covers the whole screen, bottom bar included.
  final card = await Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<ScannedCard>(
      fullscreenDialog: true,
      builder: (_) => const ScanSearchScreen(),
    ),
  );
  if (card == null) return null;
  final outcome = await searchScannedCard(members, card);
  final names = <String, String?>{};
  for (final m in outcome.members) {
    final id = m.householdId;
    if (id != null) names[id] ??= (await households.getById(id))?.name;
  }
  Analytics.event(AnalyticsEvent.scanSearch, {
    AnalyticsParam.result: outcome.members.isEmpty
        ? AnalyticsValue.none
        : outcome.match.name,
  });
  return ScanSearchResult(
    text: scanSearchText(card, outcome),
    hits: [
      for (final m in outcome.members)
        MemberHit(
          id: m.patientId ?? m.id,
          memberLocalId: m.id,
          name: m.name,
          age: CalendarDay.ageFromDob(m.dob)?.toString(),
          gender: m.gender,
          phone: m.phone,
          nid: m.nationalId,
          householdId: m.householdId,
          householdName: names[m.householdId],
          isActive: m.isActive,
          deceasedReason: m.deceasedReason,
        ),
    ],
  );
}

/// One scanner for both cards (LEAP-300). The live camera reads a QR card,
/// or the 2D barcode on the back of an NID card, by itself; Capture takes a
/// photo of an NID card and reads its number. Pops the [ScannedCard], or
/// null when closed.
class ScanSearchScreen extends StatefulWidget {
  const ScanSearchScreen({super.key, NidOcrService? ocr}) : _ocr = ocr;

  final NidOcrService? _ocr;

  @override
  State<ScanSearchScreen> createState() => _ScanSearchScreenState();
}

class _ScanSearchScreenState extends State<ScanSearchScreen> {
  final BarcodeScanner _scanner = BarcodeScanner(
    formats: [BarcodeFormat.qrCode, BarcodeFormat.pdf417],
  );
  late final NidOcrService _ocr = widget._ocr ?? NidOcrService();
  CameraController? _camera;
  int _sensorOrientation = 0;
  bool _unavailable = false;
  bool _torchOn = false;

  /// A frame is being decoded; later frames are dropped, not queued.
  bool _busy = false;

  /// A photo is being taken and read.
  bool _capturing = false;

  /// The last photo had no NID or code in it.
  bool _cantRead = false;

  /// A card was read; the screen is closing.
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final status = await requestPermissionTracked(
      Permission.camera,
      source: 'search_scan',
    );
    if (!mounted) return;
    if (!status.isGranted) {
      setState(() => _unavailable = true);
      return;
    }
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        if (mounted) setState(() => _unavailable = true);
        return;
      }
      final back = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      final camera = CameraController(
        back,
        // High enough for the NID card's printed number in a photo.
        ResolutionPreset.high,
        enableAudio: false,
        imageFormatGroup: Platform.isAndroid
            ? ImageFormatGroup.nv21
            : ImageFormatGroup.bgra8888,
      );
      await camera.initialize();
      if (!mounted) {
        await camera.dispose();
        return;
      }
      _sensorOrientation = back.sensorOrientation;
      setState(() => _camera = camera);
      await _startStream();
    } on CameraException catch (e) {
      debugPrint('[ScanSearch] camera init failed: $e');
      if (mounted) setState(() => _unavailable = true);
    }
  }

  Future<void> _startStream() async {
    final camera = _camera;
    if (camera == null || camera.value.isStreamingImages) return;
    await camera.startImageStream(_onFrame);
  }

  Future<void> _stopStream() async {
    final camera = _camera;
    if (camera == null || !camera.value.isStreamingImages) return;
    await camera.stopImageStream();
  }

  Future<void> _onFrame(CameraImage image) async {
    if (_busy || _done || _capturing) return;
    final input = cameraImageToInputImage(image, _sensorOrientation);
    if (input == null) return;
    _busy = true;
    try {
      final codes = await _scanner.processImage(input);
      // Capture may have started while this frame was being decoded: the
      // photo is read instead.
      if (_capturing || _done) return;
      final read = codes
          .where((c) => (c.rawValue?.trim() ?? '').isNotEmpty)
          .firstOrNull;
      if (read == null) return;
      await _finish(ScannedCard(
        code: read.rawValue!.trim(),
        nidBarcode: read.format == BarcodeFormat.pdf417,
      ));
    } catch (e) {
      debugPrint('[ScanSearch] decode failed: $e');
    } finally {
      _busy = false;
    }
  }

  /// Capture: a photo of the card, read for an NID number first, then for
  /// any code. Nothing readable keeps the camera open with a message.
  Future<void> _capture() async {
    final camera = _camera;
    if (camera == null || _capturing || _done) return;
    setState(() {
      _capturing = true;
      _cantRead = false;
    });
    String? path;
    try {
      // Android can't take a photo while frames are streaming.
      await _stopStream();
      path = (await camera.takePicture()).path;
      final read = await _ocr.extractNidFromImage(path);
      final nid = read.status == NidScanStatus.success
          ? read.data?.nidNumber
          : null;
      final codeRead = nid == null ? await _ocr.extractCode(path) : null;
      final code = codeRead?.value?.trim();
      if (nid != null || (code != null && code.isNotEmpty)) {
        await _finish(ScannedCard(
          nid: nid,
          code: code,
          nidBarcode: codeRead?.format == BarcodeFormat.pdf417,
        ));
        return;
      }
      if (mounted) setState(() => _cantRead = true);
    } on CameraException catch (e) {
      debugPrint('[ScanSearch] capture failed: $e');
      if (mounted) setState(() => _cantRead = true);
    } finally {
      // The photo is only read here; don't leave an ID card on the phone.
      final photo = path;
      if (photo != null) {
        unawaited(File(photo).delete().then((_) {}, onError: (_) {}));
      }
      if (mounted && !_done) {
        setState(() => _capturing = false);
        await _startStream();
      }
    }
  }

  Future<void> _finish(ScannedCard card) async {
    if (_done || !mounted) return;
    _done = true;
    await _stopStream();
    if (mounted) Navigator.of(context).pop(card);
  }

  Future<void> _toggleTorch() async {
    final camera = _camera;
    if (camera == null) return;
    final on = !_torchOn;
    try {
      await camera.setFlashMode(on ? FlashMode.torch : FlashMode.off);
      if (mounted) setState(() => _torchOn = on);
    } on CameraException catch (e) {
      debugPrint('[ScanSearch] torch failed: $e');
    }
  }

  @override
  void dispose() {
    final camera = _camera;
    if (camera != null && camera.value.isStreamingImages) {
      camera.stopImageStream().catchError((_) {});
    }
    camera?.dispose();
    _scanner.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final camera = _camera;
    final width = MediaQuery.sizeOf(context).width;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(SearchStrings.scanSearchTitle),
        leading: IconButton(
          tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.of(context).pop(),
        ),
        actions: [
          if (camera != null)
            IconButton(
              tooltip: _torchOn
                  ? SearchStrings.torchOff
                  : SearchStrings.torchOn,
              icon: Icon(_torchOn ? Icons.flash_on : Icons.flash_off),
              onPressed: _toggleTorch,
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (camera != null && camera.value.isInitialized)
                    _FilledPreview(camera: camera)
                  else if (_unavailable)
                    Center(
                      child: Text(
                        EnrollmentStrings.cameraUnavailableLabel,
                        style: const TextStyle(color: Colors.white70),
                      ),
                    )
                  else
                    const Center(
                      child: CircularProgressIndicator(color: Colors.white),
                    ),
                  // Guide tall enough for a square QR card and an NID card
                  // (about 1.6:1), with the camera around it dimmed.
                  IgnorePointer(
                    child: CustomPaint(
                      painter: _GuidePainter(
                        width: width * 0.85,
                        height: width * 0.75,
                        color:
                            _cantRead ? AppColors.statusWarning : Colors.white,
                      ),
                    ),
                  ),
                  if (_capturing)
                    const Center(
                      child: CircularProgressIndicator(color: Colors.white),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 8),
              child: _cantRead
                  ? _CantReadCard(key: const Key('scanSearchCantRead'))
                  : Text(
                      SearchStrings.scanHint,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        height: 1.45,
                      ),
                    ),
            ),
            Semantics(
              button: true,
              label: SearchStrings.capture,
              child: GestureDetector(
                key: const Key('scanSearchCapture'),
                onTap: camera == null || _capturing ? null : _capture,
                child: Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: camera == null ? Colors.white24 : AppColors.pink,
                    border: Border.all(color: Colors.white, width: 4),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            ExcludeSemantics(
              child: Text(
                SearchStrings.capture,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }
}

/// The camera preview filling the area, cropped rather than letterboxed.
class _FilledPreview extends StatelessWidget {
  const _FilledPreview({required this.camera});

  final CameraController camera;

  @override
  Widget build(BuildContext context) {
    // previewSize is landscape; the app is portrait-only.
    final size = camera.value.previewSize;
    if (size == null) return CameraPreview(camera);
    return ClipRect(
      child: FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(
          width: size.height,
          height: size.width,
          child: CameraPreview(camera),
        ),
      ),
    );
  }
}

/// Dims everything but a rounded card-shaped window, and outlines it.
class _GuidePainter extends CustomPainter {
  const _GuidePainter({
    required this.width,
    required this.height,
    required this.color,
  });

  final double width;
  final double height;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final window = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: size.center(Offset.zero),
        width: width,
        height: height,
      ),
      const Radius.circular(16),
    );
    canvas.drawPath(
      Path.combine(
        PathOperation.difference,
        Path()..addRect(Offset.zero & size),
        Path()..addRRect(window),
      ),
      Paint()..color = Colors.black54,
    );
    canvas.drawRRect(
      window,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
  }

  @override
  bool shouldRepaint(_GuidePainter old) =>
      old.width != width || old.height != height || old.color != color;
}

/// "Couldn't read this card" over the camera, which stays open.
class _CantReadCard extends StatelessWidget {
  const _CantReadCard({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            SearchStrings.cantReadCard,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            SearchStrings.cantReadCardHint,
            style: const TextStyle(fontSize: 13, color: AppColors.textMuted),
          ),
        ],
      ),
    );
  }
}
