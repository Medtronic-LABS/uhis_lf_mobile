import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../core/analytics/visit_analytics.dart';
import '../../../core/constants/app_strings.dart';
import '../immunisation/card_capture_quality_gate.dart';
import '../immunisation/card_extraction_transport.dart' show CardBoundingBox;
import '../immunisation/card_highlight_overlay.dart';
import '../immunisation/card_scan_failure.dart';
import '../local_reader/card_scan_resolution.dart';
import 'anc_visit_extraction_models.dart';
import 'anc_visit_extraction_repository.dart';
import '../../../core/device/permission_gate.dart';
import 'debug_cells_sheet.dart';

/// Full-screen "scan" surface for the ANC "মা ও নবজাতক স্বাস্থ্য তথ্যকার্ড"
/// card — a live rear-camera viewfinder with a capture button and an
/// in-frame "upload from gallery" affordance, targeted at one specific
/// visit column ([visitNumber]) since that's the one the SK is currently
/// recording.
///
/// After capture, shows the photo with a sweeping scan-line and reveals each
/// found field one by one (mirrors [EpiCardScanScreen]'s reveal chrome, but
/// visit-targeted field/value pairs instead of a per-vaccine checklist) —
/// then pops the already-complete [AncVisitExtractionResult].
class AncCardScanScreen extends StatefulWidget {
  const AncCardScanScreen({
    super.key,
    required this.visitNumber,
    required this.repository,
    this.onFailure,
    this.onResult,
  });

  /// Which visit column to target (1-indexed, left-to-right on the card).
  final int visitNumber;

  final AncVisitExtractionRepository repository;

  /// Called with the cause each time a scan fails and the error is shown.
  /// The screen then closes with null, same as a cancel, so the caller
  /// needs this to tell a failed scan from a cancelled one in analytics.
  final ValueChanged<CardScanFailure>? onFailure;

  /// Called once with a read that found values, as soon as the read returns
  /// and before the reveal animation. A screen closed during the animation
  /// pops null like a cancel; the caller keeps the finished read from here
  /// (LEAP-334).
  final ValueChanged<AncVisitExtractionResult>? onResult;

  @override
  State<AncCardScanScreen> createState() => _AncCardScanScreenState();
}

class _AncCardScanScreenState extends State<AncCardScanScreen>
    with SingleTickerProviderStateMixin {
  CameraController? _controller;
  bool _cameraReady = false;
  bool _cameraUnavailable = false;
  bool _busy = false;
  File? _preview;
  late final AnimationController _sweepCtrl;

  /// Field/value lines revealed one-by-one as the scan "finds" them.
  final List<_FoundEntry> _found = [];
  String? _error;
  CardBoundingBox? _columnBox;

  @override
  void initState() {
    super.initState();
    _sweepCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat(reverse: true);
    _initCamera();
  }

  Future<void> _initCamera() async {
    final status = await requestPermissionTracked(Permission.camera, source: 'card_scan');
    if (!mounted) return;
    if (!status.isGranted) {
      setState(() => _cameraUnavailable = true);
      return;
    }
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        if (mounted) setState(() => _cameraUnavailable = true);
        return;
      }
      final back = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      final controller =
          CameraController(back, cardScanResolution(), enableAudio: false);
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() {
        _controller = controller;
        _cameraReady = true;
      });
    } on CameraException catch (e) {
      debugPrint('AncCardScanScreen: camera init failed: $e');
      if (mounted) setState(() => _cameraUnavailable = true);
    }
  }

  @override
  void dispose() {
    _sweepCtrl.dispose();
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _capture() async {
    final controller = _controller;
    if (_busy || controller == null || !_cameraReady) return;
    setState(() => _busy = true);
    try {
      final frame = await controller.takePicture();
      if (!mounted) return;
      await _checkAndExtract(File(frame.path));
    } on CameraException catch (e) {
      debugPrint('AncCardScanScreen: takePicture failed: $e');
      _showCaptureFailed();
    }
  }

  /// The camera could not take the photo: say so and give the controls back
  /// so the SK can retry or upload an image instead.
  void _showCaptureFailed() {
    if (!mounted) return;
    setState(() => _busy = false);
    showCaptureFailedMessage(context);
  }

  /// Warns about a blurry or glary photo before an extraction call is spent on
  /// it. "Retake photo" gives the controls back; "Use anyway" reads it.
  Future<void> _checkAndExtract(File image) async {
    final quality = await confirmCaptureQualityOrRetake(context, image);
    if (!mounted) return;
    if (quality == null) {
      setState(() => _busy = false);
      return;
    }
    await _runExtraction(image);
  }

  Future<void> _pickFromGallery() async {
    if (_busy) return;
    setState(() => _busy = true);
    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      imageQuality: 85,
    );
    if (!mounted) return;
    if (picked == null) {
      setState(() => _busy = false);
      return;
    }
    await _checkAndExtract(File(picked.path));
  }

  /// Builds the ordered (label, formatted value) list for every field the
  /// scan looked for — present entries render a green check, missing ones
  /// an amber "not found" line. `visitDate`/`fetalHeartSoundPresent` are
  /// omitted (no mobile form field to confirm them against yet — see
  /// `UnifiedFormNotifier._ancScanFieldMap`'s doc comment).
  List<_FoundEntry> _entriesFor(AncVisitExtraction visit) {
    String bp() => '${visit.bpSystolic}/${visit.bpDiastolic}';
    return [
      _FoundEntry(
        AncScanStrings.weightLabel,
        visit.weightKg != null ? '${visit.weightKg} kg' : null,
      ),
      _FoundEntry(
        AncScanStrings.bpLabel,
        visit.bpSystolic != null && visit.bpDiastolic != null ? bp() : null,
      ),
      _FoundEntry(
        AncScanStrings.fundalHeightLabel,
        visit.fundalHeightCm != null ? '${visit.fundalHeightCm} cm' : null,
      ),
      _FoundEntry(
        AncScanStrings.hemoglobinLabel,
        visit.hemoglobinGmDl != null ? '${visit.hemoglobinGmDl} g/dL' : null,
      ),
      _FoundEntry(
        AncScanStrings.glucoseLabel,
        visit.glucoseMmolL != null ? '${visit.glucoseMmolL} mmol/L' : null,
      ),
      _FoundEntry(
        AncScanStrings.pulseLabel,
        visit.pulseBpm != null ? '${visit.pulseBpm} bpm' : null,
      ),
      _FoundEntry(
        AncScanStrings.temperatureLabel,
        visit.temperatureF != null ? '${visit.temperatureF} °F' : null,
      ),
      _FoundEntry(
        AncScanStrings.urinaryAlbuminLabel,
        visit.urinaryAlbuminPresent != null
            ? (visit.urinaryAlbuminPresent! ? '+' : '-')
            : null,
      ),
      _FoundEntry(
        AncScanStrings.urinaryBilirubinLabel,
        visit.urinaryBilirubinPresent != null
            ? (visit.urinaryBilirubinPresent! ? '+' : '-')
            : null,
      ),
      _FoundEntry(
        AncScanStrings.edemaLabel,
        visit.edemaPresent != null ? (visit.edemaPresent! ? '+' : '-') : null,
      ),
      _FoundEntry(
        AncScanStrings.ttTdLabel,
        visit.ttTdCompleted != null ? (visit.ttTdCompleted! ? '✓' : '✗') : null,
      ),
      _FoundEntry(
        AncScanStrings.usgLabel,
        visit.usgDone != null ? (visit.usgDone! ? '✓' : '✗') : null,
      ),
      // Card-header LMP: shown so the SK sees the date that will be applied
      // to the PW Profile before confirming the scan.
      if (visit.lmpDate != null)
        _FoundEntry(
          AncScanStrings.lmpLabel,
          visit.lmpDate!.toIso8601String().substring(0, 10),
        ),
    ];
  }

  Future<void> _showFailure(File image, CardScanFailure failure) async {
    // Report now so the scan still counts as failed if the SK backs out
    // during the blur check below; the refined cause replaces it after.
    widget.onFailure?.call(failure);
    final cause = await refineScanFailure(image, failure);
    if (!mounted) return;
    widget.onFailure?.call(cause);
    setState(() {
      _error = CardScanFailureStrings.forFailure(
        cause,
        visitNumber: widget.visitNumber,
      );
    });
  }

  Future<void> _runExtraction(File image) async {
    // Take the camera off the tree before disposing it. Disposing first let
    // a rebuild in between build a CameraPreview on a disposed controller
    // (LEAP-334).
    final controller = _controller;
    _controller = null;
    if (mounted) {
      setState(() {
        _preview = image;
        _cameraReady = false;
      });
    }
    await controller?.dispose();
    if (!mounted) return;

    AncVisitExtractionResult result;
    try {
      result = await widget.repository.extractAncVisit(
        image,
        widget.visitNumber,
        // LEAP-155: the open visit's telemetry visitUuid (GA's visit_id is
        // the same value). The scan screen carries no encounter id.
        visitUuid: GaVisit.currentId,
      );
    } on AncVisitExtractionException catch (e) {
      debugPrint('AncCardScanScreen: extraction failed: $e');
      await _showFailure(image, e.failure);
      return;
    }

    final visit = result.visit;
    if (visit == null || !visit.anyFieldFound) {
      await _showFailure(image, CardScanFailure.visitDataMissing);
      return;
    }

    // The read is complete: hand it over now. Everything below is the reveal
    // animation, and a screen closed during it must not lose the read.
    widget.onResult?.call(result);

    if (mounted) {
      setState(() {
        _columnBox = visit.columnBoundingBox;
        _found.add(
            _FoundEntry(AncScanStrings.visitColumnFound(widget.visitNumber), ''));
      });
    }
    await Future<void>.delayed(const Duration(milliseconds: 260));

    for (final entry in _entriesFor(visit)) {
      if (!mounted) return;
      await Future<void>.delayed(const Duration(milliseconds: 220));
      setState(() => _found.add(entry));
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
    if (!mounted) return;
    if (kDebugMode && result.debugCells.isNotEmpty) {
      LastScanDebug.last.value = LastScanDebug(widget.visitNumber, result.debugCells);
      await showDebugCellsSheet(context, widget.visitNumber, result.debugCells);
    }
    if (!mounted) return;
    Navigator.of(context).pop(result);
  }

  @override
  Widget build(BuildContext context) {
    if (_preview != null) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: _error != null
              ? _ErrorOverlay(
                  image: _preview!,
                  message: _error!,
                  onDismiss: () => Navigator.of(context).pop(null),
                )
              : _ScanningPreview(
                  image: _preview!,
                  sweep: _sweepCtrl,
                  found: _found,
                  visitNumber: widget.visitNumber,
                  columnBox: _columnBox,
                ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          children: [
            if (_cameraReady && _controller != null)
              Positioned.fill(child: CameraPreview(_controller!))
            else if (_cameraUnavailable)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Text(
                    EpiStrings.scanCameraUnavailable,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontSize: 14),
                  ),
                ),
              )
            else
              const Center(
                  child: CircularProgressIndicator(color: Colors.white)),

            // Card-shaped alignment guide + hint (only over a live preview).
            if (_cameraReady)
              CardAlignmentGuide(hint: EpiStrings.scanFrameHint),

            Positioned(
              top: 8,
              left: 8,
              child: IconButton(
                icon: const Icon(Icons.close_rounded, color: Colors.white),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 24,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  IconButton(
                    icon: const Icon(Icons.photo_library_outlined,
                        color: Colors.white, size: 32),
                    onPressed: _busy ? null : _pickFromGallery,
                  ),
                  if (_cameraReady)
                    GestureDetector(
                      onTap: _busy ? null : _capture,
                      child: Container(
                        width: 72,
                        height: 72,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Colors.white.withValues(alpha: 0.2),
                          border: Border.all(color: Colors.white, width: 4),
                        ),
                        child: _busy
                            ? const Padding(
                                padding: EdgeInsets.all(20),
                                child: CircularProgressIndicator(
                                    color: Colors.white, strokeWidth: 3),
                              )
                            : const Icon(Icons.circle,
                                color: Colors.white, size: 52),
                      ),
                    )
                  else
                    const SizedBox(width: 72),
                  const SizedBox(width: 48),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Captured image under a sweeping scan line while extraction runs —
/// mirrors `EpiCardScanScreen`'s `_ScanningPreview`. When [columnBox] is
/// non-null (the backend's 3 reads reached consensus on where the targeted
/// visit column is), draws a translucent highlight over it once the image's
/// natural size is known — advisory only, see [CardBoundingBox]'s doc
/// comment.
class _ScanningPreview extends StatelessWidget {
  const _ScanningPreview({
    required this.image,
    required this.sweep,
    required this.found,
    required this.visitNumber,
    this.columnBox,
  });

  final File image;
  final Animation<double> sweep;
  final List<_FoundEntry> found;
  final int visitNumber;
  final CardBoundingBox? columnBox;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(child: Image.file(image, fit: BoxFit.contain)),
        Positioned.fill(
          child: Container(color: Colors.black.withValues(alpha: 0.25)),
        ),
        if (columnBox != null)
          Positioned.fill(
            child: CardHighlightOverlay(image: image, box: columnBox!),
          ),
        Positioned.fill(
          child: AnimatedBuilder(
            animation: sweep,
            builder: (context, _) {
              return Align(
                alignment: Alignment(0, sweep.value * 2 - 1),
                child: Container(
                  height: 3,
                  margin: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF34D399),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFF34D399).withValues(alpha: 0.6),
                        blurRadius: 12,
                        spreadRadius: 2,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        Positioned(
          top: 24,
          left: 16,
          right: 16,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                '📷 ${AncScanStrings.scanningVisit(visitNumber)}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
        if (found.isNotEmpty)
          Positioned(
            top: 60,
            left: 16,
            right: 16,
            child: _RevealTable(entries: found),
          ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 32,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                    color: Colors.white, strokeWidth: 2.5),
              ),
              const SizedBox(height: 12),
              Text(
                EpiStrings.scanReadingCard,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Wraps the revealed entries into one bordered "box table": a
/// column-located caption line, then a box containing the raw-text row
/// (full width, when present) and a Field/Value table for every scanned
/// field — rows stagger in as the scan "finds" them, same timing as before,
/// just laid out as table rows instead of floating pills.
class _RevealTable extends StatelessWidget {
  const _RevealTable({required this.entries});

  final List<_FoundEntry> entries;

  @override
  Widget build(BuildContext context) {
    final markers = entries.where((e) => e.value == '');
    final fieldEntries = entries.where((e) => e.value != '');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final m in markers)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: _animatedRow(
              m.label,
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.check_circle_rounded,
                      color: Color(0xFF34D399), size: 16),
                  const SizedBox(width: 6),
                  Text(m.label,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          ),
        if (fieldEntries.isNotEmpty)
          Container(
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.white24, width: 1),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const _TableHeaderRow(),
                for (final (i, f) in fieldEntries.indexed)
                  _TableFieldRow(
                    f,
                    showDivider: i < fieldEntries.length - 1,
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _animatedRow(String key, Widget child) => TweenAnimationBuilder<double>(
        key: ValueKey(key),
        tween: Tween(begin: 0, end: 1),
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOut,
        builder: (context, t, c) => Opacity(
          opacity: t,
          child: Transform.translate(offset: Offset(0, (1 - t) * 8), child: c),
        ),
        child: child,
      );
}

class _TableHeaderRow extends StatelessWidget {
  const _TableHeaderRow();

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(
        color: Colors.white54, fontSize: 10, fontWeight: FontWeight.w700);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Colors.white24, width: 1)),
      ),
      child: const Row(
        children: [
          Expanded(flex: 3, child: Text('FIELD', style: style)),
          Expanded(flex: 2, child: Text('VALUE', style: style)),
        ],
      ),
    );
  }
}

class _TableFieldRow extends StatelessWidget {
  const _TableFieldRow(this.entry, {required this.showDivider});

  final _FoundEntry entry;
  final bool showDivider;

  @override
  Widget build(BuildContext context) {
    final found = entry.value != null;
    final color = found ? Colors.white : const Color(0xFFFBBF24);
    return TweenAnimationBuilder<double>(
      key: ValueKey(entry.label),
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOut,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(offset: Offset(0, (1 - t) * 6), child: child),
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          border: showDivider
              ? const Border(
                  bottom: BorderSide(color: Colors.white12, width: 1))
              : null,
        ),
        child: Row(
          children: [
            Expanded(
              flex: 3,
              child: Text(entry.label,
                  style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 12,
                      fontWeight: FontWeight.w600)),
            ),
            Expanded(
              flex: 2,
              child: Text(
                found ? entry.value! : AncScanStrings.notFoundValue,
                style: TextStyle(
                    color: color, fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A revealed field's label + formatted value (null = not found on the
/// card; `''` is reserved for the column-located marker, not a real field).
class _FoundEntry {
  const _FoundEntry(this.label, this.value);

  final String label;
  final String? value;
}

class _ErrorOverlay extends StatelessWidget {
  const _ErrorOverlay({
    required this.image,
    required this.message,
    required this.onDismiss,
  });

  final File image;
  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(child: Image.file(image, fit: BoxFit.contain)),
        Positioned.fill(
          child: Container(color: Colors.black.withValues(alpha: 0.6)),
        ),
        Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, color: Colors.white, size: 40),
                const SizedBox(height: 12),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                ),
                const SizedBox(height: 16),
                TextButton(
                  onPressed: onDismiss,
                  child: Text(EpiStrings.cancel,
                      style: const TextStyle(color: Colors.white)),
                ),
              ],
            ),
          ),
        ),
        Positioned(
          top: 8,
          left: 8,
          child: IconButton(
            icon: const Icon(Icons.close_rounded, color: Colors.white),
            onPressed: onDismiss,
          ),
        ),
      ],
    );
  }
}
