import 'dart:io';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:google_mlkit_barcode_scanning/google_mlkit_barcode_scanning.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../core/constants/app_strings.dart';
import '../../../core/device/permission_gate.dart';

/// Opens the full-screen QR scanner and returns the raw text of the first QR
/// code it reads, or null when the SK closes it.
///
/// Spice `QRScannerActivity`: QR format only, back camera, torch toggle and a
/// close button; the value is returned as read, with no format check. Whether
/// the code may be used (another member may hold it) is the caller's call.
Future<String?> scanQrCode(BuildContext context) {
  return Navigator.of(context).push<String>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => const QrScanScreen(),
    ),
  );
}

/// Live camera preview that decodes QR codes with ML Kit.
class QrScanScreen extends StatefulWidget {
  const QrScanScreen({super.key});

  @override
  State<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<QrScanScreen> {
  final BarcodeScanner _scanner =
      BarcodeScanner(formats: [BarcodeFormat.qrCode]);
  CameraController? _camera;
  bool _unavailable = false;
  bool _torchOn = false;

  /// A frame is being decoded — later frames are dropped, not queued.
  bool _busy = false;

  /// A code was read; the screen is closing.
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final status = await requestPermissionTracked(
      Permission.camera,
      source: 'member_qr_scan',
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
        // A QR code fills much of the frame; medium decodes faster than high.
        ResolutionPreset.medium,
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
      setState(() => _camera = camera);
      await camera.startImageStream(
        (image) => _onFrame(image, back.sensorOrientation),
      );
    } on CameraException catch (e) {
      debugPrint('[QrScan] camera init failed: $e');
      if (mounted) setState(() => _unavailable = true);
    }
  }

  Future<void> _onFrame(CameraImage image, int sensorOrientation) async {
    if (_busy || _done) return;
    final input = _inputImage(image, sensorOrientation);
    if (input == null) return;
    _busy = true;
    try {
      final codes = await _scanner.processImage(input);
      final value = codes
          .map((c) => c.rawValue?.trim() ?? '')
          .firstWhere((v) => v.isNotEmpty, orElse: () => '');
      if (value.isEmpty || _done || !mounted) return;
      _done = true;
      await _camera?.stopImageStream();
      if (mounted) Navigator.of(context).pop(value);
    } catch (e) {
      debugPrint('[QrScan] decode failed: $e');
    } finally {
      _busy = false;
    }
  }

  /// Camera frame → ML Kit input (Android NV21, iOS BGRA). The app is
  /// portrait-only, so the sensor orientation is the frame's rotation.
  static InputImage? _inputImage(CameraImage image, int sensorOrientation) {
    final format = InputImageFormatValue.fromRawValue(image.format.raw);
    final rotation = InputImageRotationValue.fromRawValue(sensorOrientation);
    if (format == null || rotation == null || image.planes.isEmpty) {
      return null;
    }
    final bytes = image.planes.length == 1
        ? image.planes.first.bytes
        : Uint8List.fromList([
            for (final plane in image.planes) ...plane.bytes,
          ]);
    return InputImage.fromBytes(
      bytes: bytes,
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: format,
        bytesPerRow: image.planes.first.bytesPerRow,
      ),
    );
  }

  Future<void> _toggleTorch() async {
    final camera = _camera;
    if (camera == null) return;
    final on = !_torchOn;
    try {
      await camera.setFlashMode(on ? FlashMode.torch : FlashMode.off);
      if (mounted) setState(() => _torchOn = on);
    } on CameraException catch (e) {
      debugPrint('[QrScan] torch failed: $e');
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
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (camera != null && camera.value.isInitialized)
              Center(child: CameraPreview(camera))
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
            const Center(child: _ScanFrame()),
            Positioned(
              left: 24,
              right: 24,
              bottom: 48,
              child: Text(
                EnrollmentStrings.memberQrScanHint,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 15),
              ),
            ),
            Positioned(
              top: 8,
              left: 8,
              child: IconButton(
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                icon: const Icon(Icons.close, color: Colors.white),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ),
            if (camera != null)
              Positioned(
                top: 8,
                right: 8,
                child: IconButton(
                  icon: Icon(
                    _torchOn ? Icons.flash_on : Icons.flash_off,
                    color: Colors.white,
                  ),
                  onPressed: _toggleTorch,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Square guide the SK lines the QR code up with.
class _ScanFrame extends StatelessWidget {
  const _ScanFrame();

  @override
  Widget build(BuildContext context) {
    final side = MediaQuery.sizeOf(context).shortestSide * 0.65;
    return IgnorePointer(
      child: Container(
        width: side,
        height: side,
        decoration: BoxDecoration(
          border: Border.all(color: Colors.white, width: 3),
          borderRadius: BorderRadius.circular(16),
        ),
      ),
    );
  }
}
