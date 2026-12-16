import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/api/api_client.dart';
import 'package:uhis_next/core/auth/auth_repository.dart';
import 'package:uhis_next/core/auth/user_hierarchy_service.dart';

/// PR #806 review: `loadCachedOnly()` must never apply the (older) disk copy
/// over a network load, nor one user's copy after a sign-out.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> entity(String villageName) => {
        'villages': [
          {'id': 5, 'name': villageName},
        ],
      };

  test('a disk read that lands while the network load is saving is dropped',
      () async {
    final auth = _FakeAuth();
    final api = await ApiClient.create();
    api.dio.httpClientAdapter = _JsonAdapter({'entity': entity('FRESH')});
    final hierarchy = UserHierarchyService(api, auth);

    // Hold the network load inside its disk write: fresh data is in memory
    // but the load has not finished.
    final fetch = hierarchy.prefetch();
    await auth.saveStarted.future;
    expect(hierarchy.villages?.single.name, 'FRESH');

    final cached = hierarchy.loadCachedOnly();
    auth.diskRead.complete(entity('STALE'));
    await cached;
    expect(hierarchy.villages?.single.name, 'FRESH');

    auth.saveGate.complete();
    await fetch;
    expect(hierarchy.villages?.single.name, 'FRESH');
    // What was written back to disk is the fresh copy, not the stale one.
    expect((auth.saved.last['villages'] as List).single['name'], 'FRESH');
  });

  test('a disk read started before a sign-out is not applied', () async {
    final auth = _FakeAuth()..saveGate.complete();
    final hierarchy = UserHierarchyService(await ApiClient.create(), auth);

    final cached = hierarchy.loadCachedOnly();
    hierarchy.invalidate();
    auth.diskRead.complete(entity('PREVIOUS USER'));
    await cached;
    expect(hierarchy.villages, isNull);
  });

  test('with nothing else running, the disk copy is applied once', () async {
    final auth = _FakeAuth()..saveGate.complete();
    final hierarchy = UserHierarchyService(await ApiClient.create(), auth);

    final cached = hierarchy.loadCachedOnly();
    auth.diskRead.complete(entity('CACHED'));
    await cached;
    expect(hierarchy.villages?.single.name, 'CACHED');

    await hierarchy.loadCachedOnly();
    expect(auth.diskReads, 1);
  });
}

class _FakeAuth implements AuthRepository {
  final diskRead = Completer<Map<String, dynamic>?>();
  final saveStarted = Completer<void>();
  final saveGate = Completer<void>();
  final saved = <Map<String, dynamic>>[];
  int diskReads = 0;

  @override
  Future<Map<String, dynamic>?> loadUserHierarchyCache() {
    diskReads++;
    return diskRead.future;
  }

  @override
  Future<void> saveUserHierarchyCache(Map<String, dynamic> cache) async {
    saved.add(cache);
    if (!saveStarted.isCompleted) saveStarted.complete();
    await saveGate.future;
  }

  @override
  Future<void> clearUserHierarchyCache() async {}
  @override
  Future<void> saveArea(String? label) async {}
  @override
  Future<void> saveUpazila(String? name) async {}
  @override
  Future<void> saveUserFhirId(String? fhirId) async {}
  @override
  Future<void> saveOrganizationFhirId(String? fhirId) async {}
  @override
  Future<void> saveLinkedVillageIds(List<int> ids) async {}
  @override
  Future<void> saveSsWorkerIds(List<int> ids) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

class _JsonAdapter implements HttpClientAdapter {
  _JsonAdapter(this.body);

  final Object body;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async =>
      ResponseBody.fromString(
        jsonEncode(body),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );

  @override
  void close({bool force = false}) {}
}
