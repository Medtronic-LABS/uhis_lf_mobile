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

  test('signing out during a network load: the old load is dropped and the '
      "next SK's load runs", () async {
    final auth = _FakeAuth(currentUser: 7)..saveGate.complete();
    final api = await ApiClient.create();
    final responseA = Completer<void>();
    final adapter =
        _JsonAdapter({'entity': entity('SK A VILLAGE')}, gate: responseA);
    api.dio.httpClientAdapter = adapter;
    final hierarchy = UserHierarchyService(api, auth);

    final loadA = hierarchy.prefetch(); // SK A, request still running
    await Future<void>.delayed(Duration.zero);
    hierarchy.invalidate(); // A signs out; B signs in
    auth.currentUser = 8;
    adapter
      ..body = {'entity': entity('SK B VILLAGE')}
      ..gate = null;
    // B's load must run, not be skipped as "already loading".
    await hierarchy.prefetch().timeout(const Duration(seconds: 5));
    expect(hierarchy.villages?.single.name, 'SK B VILLAGE');

    // A's response turns up late; it must not replace B's lists.
    adapter.body = {'entity': entity('SK A VILLAGE')};
    responseA.complete();
    await loadA.timeout(const Duration(seconds: 5), onTimeout: () {});
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(hierarchy.villages?.single.name, 'SK B VILLAGE');
    expect(auth.saved.map((c) => (c['villages'] as List).single['name']),
        everyElement('SK B VILLAGE'),
        reason: "A's result is never written to disk");
  });

  test('while a network load is still running, saves get the disk copy',
      () async {
    final auth = _FakeAuth()..saveGate.complete();
    final api = await ApiClient.create();
    final adapter =
        _JsonAdapter({'entity': entity('FRESH')}, gate: Completer<void>());
    api.dio.httpClientAdapter = adapter;
    final hierarchy = UserHierarchyService(api, auth);

    final fetch = hierarchy.prefetch(); // e.g. offline: waiting on timeouts
    final cached = hierarchy.loadCachedOnly();
    auth.diskRead.complete({...entity('CACHED'), '_ownerUserId': 7});
    await cached;
    expect(hierarchy.villages?.single.name, 'CACHED');

    adapter.gate!.complete();
    await fetch;
    expect(hierarchy.villages?.single.name, 'FRESH');
  });

  test("the disk copy survives sign-out but is only read for its owner",
      () async {
    final auth = _FakeAuth(currentUser: 8)..saveGate.complete();
    final hierarchy = UserHierarchyService(await ApiClient.create(), auth);
    auth.diskRead.complete({...entity('SK A VILLAGE'), '_ownerUserId': 7});

    await hierarchy.loadCachedOnly();
    expect(hierarchy.villages, isNull, reason: "SK B never sees SK A's copy");

    auth.currentUser = 7;
    await hierarchy.loadCachedOnly();
    expect(hierarchy.villages?.single.name, 'SK A VILLAGE');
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
  _FakeAuth({this.currentUser = 7});

  int? currentUser;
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
  Future<int?> userId() async => currentUser;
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
  _JsonAdapter(this.body, {this.gate});

  Object body;

  /// When set, `static-data/user-data` waits for it (cancellable).
  Completer<void>? gate;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final g = gate;
    if (g != null && options.path.contains('user-data')) {
      await Future.any([
        g.future,
        if (cancelFuture != null)
          cancelFuture.then((_) => throw DioException.requestCancelled(
                requestOptions: options,
                reason: 'cancelled',
              )),
      ]);
    }
    return _respond();
  }

  ResponseBody _respond() =>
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
