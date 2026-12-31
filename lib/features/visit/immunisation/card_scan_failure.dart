import 'dart:io';

import 'epi_card_scanner.dart' show EpiCardScanner;

/// Why a card scan failed — the one vocabulary shared by the transport, every
/// programme's extraction repository and the scan screens, so the UI can show
/// a specific, localized message per cause instead of one generic error.
enum CardScanFailure {
  /// Photo is out of focus (set by the on-device quality check, not the server).
  blurry,

  /// No card could be located in the frame.
  cardNotIdentified,

  /// The photo shows a different programme's card (e.g. an ANC card scanned
  /// in an NCD visit).
  wrongCard,

  /// Card was found but holds no data for the requested visit.
  visitDataMissing,

  /// Card was found but its contents could not be read.
  unreadable,

  /// The visit the scan targets could not be determined before scanning.
  visitNotResolved,

  /// No connectivity (or the request timed out) — manual entry is the fallback.
  offline,

  /// Extraction service reachable but failed or answered unexpectedly.
  serviceUnavailable,

  /// The on-device reader has no usable card pack (none installed, or its reader was never trained): manual entry is the fallback.
  readerNotReady,
}

/// Refines a read failure with a blur check on the captured photo: a blurry
/// photo is the most actionable cause (retake), so it wins over the generic
/// "unreadable" / "no data" outcomes. Connectivity and service failures are
/// never blur-related and pass through untouched.
Future<CardScanFailure> refineScanFailure(
  File image,
  CardScanFailure failure,
) async {
  const refinable = {
    CardScanFailure.unreadable,
    CardScanFailure.visitDataMissing,
    CardScanFailure.cardNotIdentified,
    CardScanFailure.wrongCard,
  };
  if (!refinable.contains(failure)) return failure;
  final quality = await EpiCardScanner.assessCaptureQuality(image);
  return quality.isBlurry ? CardScanFailure.blurry : failure;
}

/// GA `failure_reason` for a failed card scan (`card_scan_result`). Fixed
/// codes only, never the server's text or anything read off the card.
extension CardScanFailureAnalytics on CardScanFailure {
  String get analyticsValue => switch (this) {
        CardScanFailure.blurry => 'blurry',
        CardScanFailure.cardNotIdentified => 'card_not_identified',
        CardScanFailure.wrongCard => 'wrong_card',
        CardScanFailure.visitDataMissing => 'visit_data_missing',
        CardScanFailure.unreadable => 'unreadable',
        CardScanFailure.visitNotResolved => 'visit_not_resolved',
        CardScanFailure.offline => 'offline',
        CardScanFailure.serviceUnavailable => 'service_unavailable',
        CardScanFailure.readerNotReady => 'reader_not_ready',
      };
}

/// GA `failure_reason` for an EPI scan that read nothing, shared by
/// `epi_scan_attempt` and `card_scan_result` so both events use one list of
/// codes. Null for a successful read; a failed read with no recorded cause
/// counts as `unreadable`.
String? epiScanFailureReason({
  required bool success,
  CardScanFailure? failure,
}) =>
    success ? null : (failure ?? CardScanFailure.unreadable).analyticsValue;
