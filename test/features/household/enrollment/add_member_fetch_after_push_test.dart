import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/api/api_client.dart';
import 'package:uhis_next/core/auth/auth_repository.dart';
import 'package:uhis_next/core/auth/user_hierarchy_service.dart';
import 'package:uhis_next/core/db/household_dao.dart';
import 'package:uhis_next/core/db/member_dao.dart';
import 'package:uhis_next/features/household/enrollment/add_household_member_screen.dart';
import 'package:uhis_next/features/household/enrollment/enrollment_repository.dart';
import 'package:uhis_next/features/visit/forms/form_config.dart';

/// LEAP-288 — adding a member to an existing household must fetch after the
/// push the server accepts, as Spice does after every push
/// (GetSyncStatusWorker → fetchSyncedData). The status reply carries only
/// the member's fhirId; the fetch brings her server patientId.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late UserHierarchyService hierarchy;

  // The push builds its payload helper from the form's option ids.
  setUpAll(() => FormConfig.loadAndCache(rootBundle));

  setUp(() async {
    hierarchy = UserHierarchyService(await ApiClient.create(), _FakeAuth());
  });

  Future<int> push(_FakeRepo repo, {Future<void> Function()? onPushed}) async {
    var fetches = 0;
    await pushMemberInBackground(
      repo: repo,
      memberDao: _FakeMembers(),
      memberLocalId: '569',
      householdFhirId: '975896',
      userId: 402,
      userFhirId: '823054',
      organizationId: '981',
      deviceId: 'device',
      hierarchy: hierarchy,
      onPushed: onPushed ??
          () async {
            fetches++;
          },
    );
    return fetches;
  }

  test('accepted push: fetches once', () async {
    expect(await push(_FakeRepo()), 1);
  });

  test('rejected push: no fetch, member left for retry', () async {
    expect(await push(_FakeRepo(fail: true)), 0);
  });

  test('a failing fetch does not break the push', () async {
    await expectLater(
      push(_FakeRepo(), onPushed: () async => throw StateError('offline')),
      completes,
    );
  });
}

class _FakeRepo implements EnrollmentRepository {
  _FakeRepo({this.fail = false});

  final bool fail;

  @override
  Future<StandaloneMemberResult> submitStandaloneMember({
    required MemberDao memberDao,
    required String memberLocalId,
    required String householdFhirId,
    required int userId,
    required String userFhirId,
    required String organizationId,
    required String deviceId,
    Object? builder,
  }) async {
    if (fail) {
      throw DioException(
        requestOptions: RequestOptions(),
        response: Response(requestOptions: RequestOptions(), statusCode: 400),
      );
    }
    return StandaloneMemberResult(
      memberReferenceId: memberLocalId,
      requestId: 'req-1',
    );
  }

  @override
  Future<void> pollAndApplyFhirIds({
    required String requestId,
    required String deviceId,
    required int userId,
    HouseholdDao? householdDao,
    MemberDao? memberDao,
    List<String> householdIds = const [],
    List<String> memberIds = const [],
    int maxAttempts = 4,
    Duration delayBetween = Duration.zero,
  }) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeMembers implements MemberDao {
  @override
  Future<void> updateSyncStatus(List<String> ids, String status) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuth implements AuthRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
