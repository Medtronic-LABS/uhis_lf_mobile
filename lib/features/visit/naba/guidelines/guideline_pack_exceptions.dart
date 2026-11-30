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
