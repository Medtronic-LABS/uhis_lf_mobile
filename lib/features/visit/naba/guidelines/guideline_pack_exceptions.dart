import '../../../../core/clinical/guidelines/guideline_engine.dart';

/// The server's pack wire schema is newer than this build understands.
class GuidelinePackSchemaException implements Exception {
  const GuidelinePackSchemaException(this.serverVersion);

  final int serverVersion;
  int get supportedVersion => GuidelineEngine.supportedSchemaVersion;

  @override
  String toString() =>
      'GuidelinePackSchemaException(server $serverVersion, supported $supportedVersion)';
}

/// The local database could not be read for a guideline pack or its sync
/// state. Carries no database detail: callers degrade, they do not inspect.
class GuidelinePackStorageException implements Exception {
  const GuidelinePackStorageException();

  @override
  String toString() => 'GuidelinePackStorageException';
}

/// Why a whole refresh failed, for logging and the result. Never a payload.
enum GuidelinePackSyncError {
  unauthorized,
  rateLimited,
  network,
  unavailable,
  badResponse,
  schemaTooNew,
  storage,
}

/// The response envelope was malformed. Carries the server's offline switch
/// when the message still had it, so a reshaped envelope cannot hide an "off".
class GuidelinePackEnvelopeException extends FormatException {
  GuidelinePackEnvelopeException(
    super.message, {
    this.offlineEnabled,
    this.refreshAfterSeconds,
  });

  /// Null when the field was absent.
  final bool? offlineEnabled;

  /// Null when the field was absent or invalid.
  final int? refreshAfterSeconds;
}
