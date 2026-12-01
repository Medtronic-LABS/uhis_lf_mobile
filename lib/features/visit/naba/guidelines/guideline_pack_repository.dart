import 'dart:convert';

import 'package:sqflite/sqflite.dart' show DatabaseException;

import '../../../../core/clinical/guidelines/guideline_engine.dart';
import '../../../../core/clinical/guidelines/guideline_models.dart';
import '../../../../core/db/guideline_pack_dao.dart';
import '../../../../core/debug/console_log.dart';
import 'guideline_pack_exceptions.dart';
import 'guideline_pack_limits.dart';

abstract interface class GuidelinePackRepository {
  /// The stored pack for [programme], or null when there is none, it cannot
  /// be read, or it was written by a newer schema. Never throws for bad data;
  /// a database failure is a [GuidelinePackStorageException].
  Future<GuidelinePack?> packFor(String programme);
}

/// A stored row as a pack, or null (logged by programme and kind only) when
/// it was written by a newer schema or cannot be parsed. Never throws.
GuidelinePack? parseStoredPack(GuidelinePackRow row) {
  if (row.schemaVersion > GuidelineEngine.supportedSchemaVersion) {
    ConsoleLog.warn(
      '[GuidelinePacks] ${GuidelinePackLimits.logName(row.programme)}: schemaTooNew',
    );
    return null;
  }
  try {
    final json = jsonDecode(row.payloadJson);
    if (json is! Map<String, dynamic>) {
      throw const FormatException('stored guideline pack is not an object');
    }
    final pack = GuidelinePack.fromJson(json).withFetchedAt(row.fetchedAt);
    if (!pack.hasContent) {
      ConsoleLog.warn(
        '[GuidelinePacks] ${GuidelinePackLimits.logName(row.programme)}: '
        'emptyStoredPack',
      );
      return null;
    }
    return pack;
  } on FormatException {
    ConsoleLog.warn(
      '[GuidelinePacks] ${GuidelinePackLimits.logName(row.programme)}: unparsableStoredPack',
    );
    return null;
  }
}

/// Reads packs from [GuidelinePackDao]. The parse is cached per programme and
/// keyed by pack hash and download time, so a sync that replaces a pack is
/// picked up on the next
/// read without any invalidation call.
class LocalGuidelinePackRepository implements GuidelinePackRepository {
  LocalGuidelinePackRepository(this._dao);

  final GuidelinePackDao _dao;
  final Map<String, ({String hash, DateTime fetchedAt, GuidelinePack pack})>
  _parsed = {};

  @override
  Future<GuidelinePack?> packFor(String programme) async {
    final GuidelinePackRow? row;
    try {
      row = await _dao.get(programme);
    } on DatabaseException {
      throw const GuidelinePackStorageException();
    }
    if (row == null) {
      _parsed.remove(programme);
      return null;
    }
    final cached = _parsed[programme];
    if (cached != null &&
        cached.hash == row.packHash &&
        cached.fetchedAt == row.fetchedAt) {
      return cached.pack;
    }
    final pack = parseStoredPack(row);
    if (pack == null) {
      _parsed.remove(programme);
      return null;
    }
    _parsed[programme] = (
      hash: row.packHash,
      fetchedAt: row.fetchedAt,
      pack: pack,
    );
    return pack;
  }
}
