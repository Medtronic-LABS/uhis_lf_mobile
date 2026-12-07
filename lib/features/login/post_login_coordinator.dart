import '../visit/naba/guidelines/guideline_pack_sync_service.dart';

/// Where a successful online login sends the user.
enum PostLoginDestination { home, onboarding, sync }

/// The routing decision after login: [destination], and whether the wiping
/// background cold sync should be started as a head start.
class PostLoginPlan {
  const PostLoginPlan(this.destination, {this.startBackgroundColdSync = false});

  final PostLoginDestination destination;
  final bool startBackgroundColdSync;
}

/// Decides the post-login route and kicks off the once-per-login guideline
/// pack refresh, independent of the widget tree.
class PostLoginCoordinator {
  PostLoginCoordinator(this._guidelinePacks);

  final GuidelinePackSyncService _guidelinePacks;

  /// Refreshes the offline NABA guideline packs (forced, fire-and-forget; the
  /// service handles its own failures, [onRefreshError] covers anything
  /// unforeseen) and returns the route for the login state.
  PostLoginPlan begin({
    required bool skipLoginSync,
    required bool onboardingComplete,
    required bool pinEnabled,
    required bool biometricEnabled,
    required bool sameUserRelogin,
    required void Function(Object error) onRefreshError,
  }) {
    _guidelinePacks.refreshForLogin().catchError((Object e) {
      onRefreshError(e);
      return const GuidelinePackSyncResult();
    });
    if (skipLoginSync) {
      return const PostLoginPlan(PostLoginDestination.home);
    }
    if (!onboardingComplete && !pinEnabled) {
      return PostLoginPlan(
        PostLoginDestination.onboarding,
        startBackgroundColdSync: !sameUserRelogin,
      );
    }
    if (!pinEnabled && !biometricEnabled) {
      return PostLoginPlan(
        PostLoginDestination.onboarding,
        startBackgroundColdSync: !sameUserRelogin,
      );
    }
    return const PostLoginPlan(PostLoginDestination.sync);
  }
}
