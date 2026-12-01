import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/features/login/post_login_coordinator.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_sync_service.dart';

class _FakePackSync implements GuidelinePackSyncService {
  int refreshCalls = 0;
  Object? failWith;

  @override
  Future<GuidelinePackSyncResult> refreshForLogin() async {
    refreshCalls++;
    if (failWith != null) throw failWith!;
    return const GuidelinePackSyncResult();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _FakePackSync packs;
  late PostLoginCoordinator coordinator;

  setUp(() {
    packs = _FakePackSync();
    coordinator = PostLoginCoordinator(packs);
  });

  PostLoginPlan begin({
    bool skipLoginSync = false,
    bool onboardingComplete = true,
    bool pinEnabled = true,
    bool biometricEnabled = false,
    bool sameUserRelogin = false,
    void Function(Object)? onRefreshError,
  }) => coordinator.begin(
    skipLoginSync: skipLoginSync,
    onboardingComplete: onboardingComplete,
    pinEnabled: pinEnabled,
    biometricEnabled: biometricEnabled,
    sameUserRelogin: sameUserRelogin,
    onRefreshError: onRefreshError ?? (_) {},
  );

  test('new user: onboarding with background cold sync, refresh once', () {
    final plan = begin(onboardingComplete: false, pinEnabled: false);
    expect(plan.destination, PostLoginDestination.onboarding);
    expect(plan.startBackgroundColdSync, isTrue);
    expect(packs.refreshCalls, 1);
  });

  test('returning user without security: onboarding, refresh once', () {
    final plan = begin(pinEnabled: false, biometricEnabled: false);
    expect(plan.destination, PostLoginDestination.onboarding);
    expect(plan.startBackgroundColdSync, isTrue);
    expect(packs.refreshCalls, 1);
  });

  test('same-user relogin skips the wiping background sync', () {
    final plan = begin(
      onboardingComplete: false,
      pinEnabled: false,
      sameUserRelogin: true,
    );
    expect(plan.destination, PostLoginDestination.onboarding);
    expect(plan.startBackgroundColdSync, isFalse);
  });

  test('skipLoginSync: home, refresh once', () {
    final plan = begin(skipLoginSync: true, sameUserRelogin: true);
    expect(plan.destination, PostLoginDestination.home);
    expect(packs.refreshCalls, 1);
  });

  test('returning user with PIN or biometric: sync, refresh once', () {
    expect(begin().destination, PostLoginDestination.sync);
    expect(packs.refreshCalls, 1);
    expect(
      begin(pinEnabled: false, biometricEnabled: true).destination,
      PostLoginDestination.sync,
    );
    expect(packs.refreshCalls, 2);
  });

  test('a failing refresh is reported, never thrown', () async {
    packs.failWith = StateError('boom');
    final errors = <Object>[];
    final plan = begin(onRefreshError: errors.add);
    await Future<void>.delayed(Duration.zero);
    expect(plan.destination, PostLoginDestination.sync);
    expect(errors, hasLength(1));
  });
}
