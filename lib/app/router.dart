import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';
import 'package:go_router/go_router.dart';

import '../core/analytics/analytics_events.dart';
import '../core/analytics/analytics_route_observer.dart';
import '../core/auth/auth_state.dart';
import '../core/version/app_version_home_gate.dart';
import '../core/version/app_version_service.dart';
import 'nav_keys.dart';
import '../core/models/programme.dart';
import '../core/constants/app_strings.dart';
import '../core/theme/app_theme.dart';
import '../features/dashboard/mission_dashboard_screen.dart';
import '../features/household/household_detail_screen.dart';
import '../features/household/household_list_screen.dart';
import '../features/lock/lock_screen.dart';
import '../features/login/login_screen.dart';
import '../features/login/forgot_password_screen.dart';
import '../features/onboarding/onboarding_screen.dart';
import '../features/patient/patient_context_screen.dart';
import '../features/pin/pin_setup_screen.dart';
import '../features/pin/pin_unlock_screen.dart';
import '../features/sync/sync_progress_screen.dart';
import '../features/sync/offline_sync_screen.dart';
import '../features/counselling/counselling_screen.dart';
import '../core/config/app_config.dart';
import '../features/debug/telemetry_viewer_screen.dart';
import '../features/teleconsult/teleconsult_screen.dart';
import '../features/teleconsult/teleconsult_consent_screen.dart';
import '../features/assistant/assistant_screen.dart';
import '../features/visit/immunisation/immunisation_timeline_screen.dart';
import '../features/patient/enroll/programme_enroll_screen.dart';
import '../features/visit/visit_flow_screen.dart';
import '../core/api/api_client.dart';
import '../core/auth/auth_repository.dart';
import '../features/household/enrollment/create_household_screen.dart';
import '../features/household/enrollment/add_household_member_screen.dart';
import '../features/household/enrollment/enrollment_controller.dart';
import '../features/household/enrollment/select_household_screen.dart';
import '../features/consent/consent_screen.dart';
import '../core/db/household_dao.dart';
import '../core/db/member_dao.dart';
import '../core/db/patient_dao.dart';
import '../core/sync/offline_sync_service.dart';
import 'bottom_nav.dart';

/// Navigation keys for each tab's navigator.
final _homeNavigatorKey = GlobalKey<NavigatorState>(debugLabel: 'home');
final _patientsNavigatorKey = GlobalKey<NavigatorState>(debugLabel: 'patients');
final _mapNavigatorKey = GlobalKey<NavigatorState>(debugLabel: 'assistant');
final _galleryNavigatorKey = GlobalKey<NavigatorState>(debugLabel: 'gallery');

GoRouter buildRouter(AuthState auth) {
  return GoRouter(
    navigatorKey: rootNavigatorKey,
    refreshListenable: auth,
    // GA screen_view per navigator (LEAP-152); each branch/shell has its own.
    observers: [AnalyticsRouteObserver()],
    initialLocation: '/',
    redirect: (context, state) {
      final loc = state.matchedLocation;
      switch (auth.status) {
        case AuthStatus.unknown:
          return loc == '/' ? null : '/';
        case AuthStatus.signedOut:
          if (!auth.splashReady && loc == '/') return null;
          if (loc == '/forgot-password') return null;
          if (auth.reentryEnabled) {
            // Cold-start or post-expiry with biometric or PIN still enrolled.
            // Bounce login attempts back through /lock unless user explicitly
            // asked for the password fallback.
            if (loc.startsWith('/login') &&
                state.uri.queryParameters['from'] == 'lock') {
              return null;
            }
            if (loc == '/lock' || loc == '/pin-unlock') return null;
            return '/lock';
          }
          if (loc.startsWith('/login')) return null;
          return '/login';
        case AuthStatus.signedIn:
          if (!auth.splashReady && loc == '/') return null;
          // Mid-session lock is overlaid by LockBarrier — no route swap, so
          // route stays where the user was. Cold-start /lock is still
          // reachable via signedOut + reentryEnabled below.
          // /pin-setup and /onboarding are signed-in destinations,
          // so they are intentionally NOT redirected away.
          if (loc.startsWith('/login') || loc == '/' || loc == '/lock') {
            // Stay on login until the optional-update dialog is dismissed —
            // GoRouter refresh fires right after sign-in and would otherwise
            // navigate away while the dialog is still open.
            if (loc.startsWith('/login') && AppVersionService.needsOptionalPrompt) {
              return null;
            }
            // First-run: redirect to onboarding if not completed yet
            if (!auth.onboardingComplete && !auth.pinEnabled) {
              return '/onboarding';
            }
            return '/home';
          }
          // Safety net: first-run guard for any in-app route (e.g. /home after sync).
          if (!auth.onboardingComplete &&
              !auth.pinEnabled &&
              loc != '/onboarding' &&
              loc != '/pin-setup' &&
              loc != '/sync') {
            return '/onboarding';
          }
          return null;
      }
    },
    routes: [
      // ─────────────────────────────────────────────────────────────────────
      // Pre-auth routes
      // ─────────────────────────────────────────────────────────────────────
      GoRoute(
        path: '/',
        builder: (_, _) => const _SplashScreen(),
      ),
      GoRoute(
        path: '/login',
        builder: (context, state) => LoginScreen(
          fromLock: state.uri.queryParameters['from'] == 'lock',
        ),
      ),
      GoRoute(
        path: '/lock',
        builder: (_, _) => const LockScreen(),
      ),
      GoRoute(
        path: '/forgot-password',
        builder: (_, _) => const ForgotPasswordScreen(),
      ),
      GoRoute(
        path: '/onboarding',
        builder: (_, _) => const OnboardingScreen(),
      ),
      GoRoute(
        path: '/sync',
        builder: (_, _) => const SyncProgressScreen(),
      ),
      GoRoute(
        path: '/offline-sync',
        builder: (_, _) => const OfflineSyncScreen(),
      ),
      GoRoute(
        path: '/pin-setup',
        builder: (_, _) => const PinSetupScreen(),
      ),
      GoRoute(
        path: '/pin-unlock',
        builder: (_, _) => const PinUnlockScreen(),
      ),

      // ─────────────────────────────────────────────────────────────────────
      // Main app with bottom navigation shell
      // ─────────────────────────────────────────────────────────────────────
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) => BottomNavShell(
          navigationShell: navigationShell,
        ),
        branches: [
          // Tab 0: Home
          StatefulShellBranch(
            navigatorKey: _homeNavigatorKey,
            observers: [AnalyticsRouteObserver()],
            routes: [
              GoRoute(
                path: '/home',
                builder: (_, _) => const AppVersionHomeGate(
                  child: DashboardScreen(),
                ),
              ),
            ],
          ),

          // Tab 1: Patients
          StatefulShellBranch(
            navigatorKey: _patientsNavigatorKey,
            // Lets HouseholdListScreen re-read the local DB when a route
            // stacked above it (household detail, the duplicate
            // `/patients/households` page pushed by the enrollment flow) is
            // popped — otherwise it keeps showing the roster it opened with.
            observers: [patientsRouteObserver, AnalyticsRouteObserver()],
            routes: [
              GoRoute(
                path: '/patients',
                builder: (_, _) => const HouseholdListScreen(),
                routes: [
                  // Kept as a working route (not deleted) so any existing
                  // deep link to /patients/households still resolves —
                  // renders the identical screen as /patients now that the
                  // members/households mode distinction has been removed.
                  GoRoute(
                    path: 'households',
                    builder: (_, _) => const HouseholdListScreen(),
                  ),
                  GoRoute(
                    path: 'household/:id',
                    builder: (_, state) {
                      final extra = state.extra;
                      if (extra is HouseholdDetailData) {
                        return HouseholdDetailScreen(household: extra);
                      }
                      // Fallback: create minimal data from route params
                      final id = state.pathParameters['id'] ?? '';
                      return HouseholdDetailScreen(
                        household: HouseholdDetailData(
                          id: id,
                          householdNo: id,
                          name: null,
                          village: null,
                          memberCount: 0,
                          members: const [],
                        ),
                      );
                    },
                  ),
                  GoRoute(
                    path: ':id',
                    builder: (_, state) {
                      // Handle different types of extra data
                      Map<String, dynamic>? memberData;
                      final extra = state.extra;
                      if (extra is Map<String, dynamic>) {
                        memberData = extra;
                      } else if (extra is Map) {
                        memberData = Map<String, dynamic>.from(extra);
                      }
                      // Read origin from query params for return navigation
                      final origin = state.uri.queryParameters['origin'];
                      // Ignore HouseholdDetailData - it's for household routes, not patient routes
                      // This can happen during tab switching in StatefulShellRoute
                      return PatientContextScreen(
                        patientId: state.pathParameters['id']!,
                        memberData: memberData,
                        origin: origin,
                      );
                    },
                  ),
                  // EPI immunisation timeline
                  GoRoute(
                    path: ':id/immunisation',
                    name: 'immunisation-timeline',
                    pageBuilder: (context, state) {
                      final extra = state.extra is Map<String, dynamic>
                          ? state.extra as Map<String, dynamic>
                          : <String, dynamic>{};
                      return MaterialPage(
                        name: AnalyticsScreen.immunisationTimeline, // GA screen_view (LEAP-152)
                        key: ValueKey(
                            'immunisation-${state.pathParameters['id']}'),
                        child: ImmunisationTimelineScreen(
                          patientId: state.pathParameters['id']!,
                          patientName: extra['patientName'] as String?,
                          dob: extra['dob'] as String?,
                          memberId: extra['memberId'] as String?,
                          householdMemberLocalId:
                              extra['householdMemberLocalId'] as int?,
                        ),
                      );
                    },
                  ),
                  // Programme enrollment — edit existing services
                  GoRoute(
                    path: ':id/enroll',
                    name: 'programme-enroll',
                    pageBuilder: (context, state) {
                      final extra = state.extra is Map<String, dynamic>
                          ? state.extra as Map<String, dynamic>
                          : <String, dynamic>{};
                      return MaterialPage(
                        name: AnalyticsScreen.programmeEnroll, // GA screen_view (LEAP-152)
                        key: ValueKey(
                            'enroll-${state.pathParameters['id']}'),
                        child: ProgrammeEnrollScreen(
                          patientId: state.pathParameters['id']!,
                          patientName:
                              extra['patientName'] as String? ?? 'Patient',
                          patientAge: extra['patientAge'] as int?,
                          patientGender: extra['patientGender'] as String?,
                          villageName: extra['villageName'] as String?,
                          existingProgrammes: (extra['existingProgrammes']
                                  as Set<Programme>?) ??
                              const {},
                        ),
                      );
                    },
                  ),
                ],
              ),
            ],
          ),

          // Tab 3: AI Assistant
          StatefulShellBranch(
            navigatorKey: _mapNavigatorKey,
            observers: [AnalyticsRouteObserver()],
            routes: [
              GoRoute(
                path: '/assistant',
                name: 'assistant',
                pageBuilder: (context, state) => const MaterialPage(
                  name: AnalyticsScreen.assistant, // GA screen_view (LEAP-152)
                  key: ValueKey('assistant-page'),
                  child: AssistantScreen(),
                ),
              ),
            ],
          ),

          // Tab 4: Form Gallery
          StatefulShellBranch(
            navigatorKey: _galleryNavigatorKey,
            observers: [AnalyticsRouteObserver()],
            routes: [
              GoRoute(
                path: '/gallery',
                name: 'gallery',
                builder: (_, _) => Scaffold(body: Center(child: Text(CommonStrings.comingSoon))),
              ),
            ],
          ),
        ],
      ),

      // ─────────────────────────────────────────────────────────────────────
      // Household enrollment flow — single shared EnrollmentController
      // with auth deps, persisted across all enrollment screens.
      // ─────────────────────────────────────────────────────────────────────
      ShellRoute(
        navigatorKey: GlobalKey<NavigatorState>(debugLabel: 'enrollment'),
        observers: [AnalyticsRouteObserver()],
        builder: (context, state, child) => ChangeNotifierProvider(
          create: (ctx) {
            final sync = ctx.read<OfflineSyncService>();
            return EnrollmentController(
              auth: ctx.read<AuthRepository>(),
              apiClient: ctx.read<ApiClient>(),
              householdDao: ctx.read<HouseholdDao>(),
              memberDao: ctx.read<MemberDao>(),
              patientDao: ctx.read<PatientDao>(),
              onPushed: () =>
                  sync.warmSync(trigger: AnalyticsValue.auto),
            );
          },
          child: child,
        ),
        routes: [
          GoRoute(
            path: '/household/enrollment/create',
            pageBuilder: (context, state) {
              final extra = state.extra as Map<String, dynamic>?;
              return MaterialPage(
                name: AnalyticsScreen.householdCreate, // GA screen_view (LEAP-152)
                key: const ValueKey('enrollment-create'),
                child: CreateHouseholdScreen(
                  gaSource: extra?['gaSource'] as String?,
                  fromNidScan: extra?['fromNidScan'] == true,
                  scannedNidNumber: extra?['nidNumber'] as String?,
                  scannedName: extra?['name'] as String?,
                  scannedDateOfBirth: extra?['dateOfBirth'] as String?,
                  scannedGender: extra?['gender'] as String?,
                ),
              );
            },
          ),
          GoRoute(
            path: '/household/enrollment/add-member',
            pageBuilder: (context, state) {
              final extra = state.extra is Map<String, dynamic>
                  ? state.extra as Map<String, dynamic>
                  : const <String, dynamic>{};
              // formInstanceId changes on "+ Add Guardian" so pushReplacement
              // recreates a blank form instead of reusing the old State.
              final instanceId =
                  extra['formInstanceId'] as String? ?? 'default';
              return MaterialPage(
                name: AnalyticsScreen.memberAdd, // GA screen_view (LEAP-152)
                key: ValueKey('enrollment-add-member-$instanceId'),
                child: AddHouseholdMemberScreen(
                  gaSource: extra['gaSource'] as String?,
                ),
              );
            },
          ),
          // Member edit: from the household menu or member details.
          GoRoute(
            path: '/household/enrollment/edit-member',
            pageBuilder: (context, state) {
              final extra = state.extra is Map<String, dynamic>
                  ? state.extra as Map<String, dynamic>
                  : const <String, dynamic>{};
              final memberId = extra['memberId'] as String? ?? '';
              final householdId = extra['householdId'] as String?;
              return MaterialPage(
                key: ValueKey('edit-member-$memberId'),
                child: AddHouseholdMemberScreen(
                  editMemberId: memberId,
                  existingHouseholdId: householdId,
                  existingHouseholdReferenceId: householdId,
                  existingHouseholdName: extra['householdName'] as String?,
                ),
              );
            },
          ),
          GoRoute(
            path: '/household/enrollment/link-member',
            pageBuilder: (context, state) {
              final extra = state.extra is Map<String, dynamic>
                  ? state.extra as Map<String, dynamic>
                  : <String, dynamic>{};
              final instanceId =
                  extra['formInstanceId'] as String? ?? 'default';
              return MaterialPage(
                name: AnalyticsScreen.memberLink, // GA screen_view (LEAP-152)
                key: ValueKey('link-member-$instanceId'),
                child: AddHouseholdMemberScreen(
                  existingHouseholdId: extra['householdId'] as String?,
                  existingHouseholdReferenceId:
                      extra['householdReferenceId'] as String? ??
                          extra['householdId'] as String?,
                  existingVillageId: extra['villageId'] as String?,
                  existingVillageName: extra['villageName'] as String?,
                  existingSubVillageId: extra['subVillageId'] as String?,
                  existingSubVillageName: extra['subVillageName'] as String?,
                  fromNidScan: extra['fromNidScan'] == true,
                  scannedNidNumber: extra['nidNumber'] as String?,
                  scannedName: extra['name'] as String?,
                  scannedDateOfBirth: extra['dateOfBirth'] as String?,
                  scannedGender: extra['gender'] as String?,
                  initialMemberNames: (extra['memberNames'] as List?)
                          ?.whereType<String>()
                          .toList() ??
                      const [],
                  existingHouseholdName: extra['householdName'] as String?,
                  existingHeadName: extra['headName'] as String?,
                  existingHeadPhoneNumber:
                      extra['headPhoneNumber'] as String?,
                  gaSource: extra['gaSource'] as String?,
                ),
              );
            },
          ),
          // External member (LEAP-307): no household; from the Members
          // tab's External member list, after the NID scanner.
          GoRoute(
            path: '/household/enrollment/add-external-member',
            pageBuilder: (context, state) {
              final extra = state.extra is Map<String, dynamic>
                  ? state.extra as Map<String, dynamic>
                  : const <String, dynamic>{};
              return MaterialPage(
                name: AnalyticsScreen.memberAdd,
                child: AddHouseholdMemberScreen(
                  external: true,
                  fromNidScan: extra['fromNidScan'] == true,
                  scannedNidNumber: extra['nidNumber'] as String?,
                  scannedName: extra['name'] as String?,
                  scannedDateOfBirth: extra['dateOfBirth'] as String?,
                  scannedGender: extra['gender'] as String?,
                  gaSource: extra['gaSource'] as String?,
                ),
              );
            },
          ),
        ],
      ),

      // Household Terms and Conditions (LEAP-302), pushed before every Add
      // Household path. Accept pops true; Back pops null (not accepted).
      GoRoute(
        path: '/household/enrollment/consent',
        name: 'enrollment-consent',
        pageBuilder: (context, state) => const MaterialPage(
          name: AnalyticsScreen.enrollmentConsent, // GA screen_view (LEAP-152)
          key: ValueKey('enrollment-consent'),
          child: ConsentScreen(),
        ),
      ),

      // Select existing household → link new member
      GoRoute(
        path: '/household/enrollment/select-household',
        pageBuilder: (context, state) {
          final extra = state.extra is Map<String, dynamic>
              ? state.extra as Map<String, dynamic>
              : <String, dynamic>{};
          return MaterialPage(
            name: AnalyticsScreen.householdSelect, // GA screen_view (LEAP-152)
            key: const ValueKey('select-household'),
            child: SelectHouseholdScreen(
              fromNidScan: extra['fromNidScan'] == true,
              scannedNidNumber: extra['nidNumber'] as String?,
              scannedName: extra['name'] as String?,
              scannedDateOfBirth: extra['dateOfBirth'] as String?,
              scannedGender: extra['gender'] as String?,
            ),
          );
        },
      ),
      // ─────────────────────────────────────────────────────────────────────
      // Standalone feature routes (full-screen, outside the shell)
      // ─────────────────────────────────────────────────────────────────────
      // Visit flow — reachable from the Home dashboard, the Assistant AI
      // sheet, and the Patients tab alike. Must live at root level (not
      // nested under the Patients branch): a nested route forces GoRouter's
      // StatefulShellRoute to switch the active branch/tab before pushing,
      // which visibly flickers the bottom nav through Home -> Patients on
      // every dashboard-initiated visit. parentNavigatorKey pins it to the
      // root navigator so it always pushes on top of whichever tab is
      // active, without touching the shell's branch index.
      GoRoute(
        path: '/patients/visit/:visitId/flow',
        name: 'visit-flow',
        parentNavigatorKey: rootNavigatorKey,
        pageBuilder: (context, state) {
          Map<String, dynamic>? extra;
          if (state.extra is Map<String, dynamic>) {
            extra = state.extra as Map<String, dynamic>;
          } else if (state.extra is Map) {
            extra = Map<String, dynamic>.from(state.extra as Map);
          }
          final origin = state.uri.queryParameters['origin'];
          return MaterialPage(
            key: ValueKey('visit-flow-${state.pathParameters['visitId']}'),
            child: VisitFlowScreen(
              visitId: state.pathParameters['visitId']!,
              patientId: extra?['patientId'] as String? ?? '',
              memberId: extra?['memberId'] as String?,
              householdId: extra?['householdId'] as String?,
              villageId: extra?['villageId'] as String?,
              householdMemberLocalId:
                  extra?['householdMemberLocalId'] as int?,
              patientAge: extra?['patientAge'] as int?,
              patientName: extra?['patientName'] as String?,
              patientGender: extra?['patientGender'] as String?,
              gestationalWeeks: extra?['gestationalWeeks'] as int?,
              isPostpartum: extra?['isPostpartum'] as bool? ?? false,
              postpartumWeeks: extra?['postpartumWeeks'] as int?,
              origin: origin,
            ),
          );
        },
      ),
      // Patient-consent gate -- pushed before /teleconsult from
      // `_TeleconsultButtonState._onTap`. Returns bool: true = consented,
      // false/null = declined.
      GoRoute(
        path: '/teleconsult/consent',
        name: 'teleconsult-consent',
        pageBuilder: (context, state) {
          final extra = state.extra is Map<String, dynamic>
              ? state.extra as Map<String, dynamic>
              : <String, dynamic>{};
          return MaterialPage(
            name: AnalyticsScreen.teleconsultConsent, // GA screen_view (LEAP-152)
            key: const ValueKey('teleconsult-consent-page'),
            child: TeleconsultConsentScreen(
              patientId: extra['patientId'] as String? ?? '',
              visitId: extra['visitId'] as String?,
              patientDob: extra['patientDob'] as String?,
              patientLabel: extra['patientLabel'] as String?,
            ),
          );
        },
      ),
      GoRoute(
        path: '/teleconsult',
        name: 'teleconsult',
        pageBuilder: (context, state) {
          final extra = state.extra is Map<String, dynamic>
              ? state.extra as Map<String, dynamic>
              : <String, dynamic>{};
          return MaterialPage(
            name: AnalyticsScreen.teleconsult, // GA screen_view (LEAP-152)
            key: const ValueKey('teleconsult-page'),
            child: TeleconsultScreen(
              patientLabel: extra['patientLabel'] as String? ?? '',
              patientId: extra['patientId'] as String? ?? '',
              visitId: extra['visitId'] as String?,
              patientPhone: extra['patientPhone'] as String?,
              reason: extra['reason'] as String?,
              patientDob: extra['patientDob'] as String?,
              patientGender: extra['patientGender'] as String?,
              visitNumber: extra['visitNumber'] as int?,
              gestationalWeeks: extra['gestationalWeeks'] as int?,
              clinicalContextSummary: extra['clinicalContextSummary'] as String?,
              whatsappMessage: extra['whatsappMessage'] as String?,
              confirmedSymptoms: (extra['confirmedSymptoms'] as Set<String>?) ?? const <String>{},
              referredReasons: (extra['referredReasons'] as List<String>?) ?? const [],
              consentVersion: extra['consentVersion'] as String?,
              consentVersionId: extra['consentVersionId'] as String?,
              consentLng: extra['consentLng'] as String?,
              itemsChecked: extra['itemsChecked'] as List<bool>?,
            ),
          );
        },
      ),
      GoRoute(
        path: '/counselling',
        name: 'counselling',
        pageBuilder: (context, state) {
          final extra = state.extra is Map<String, dynamic>
              ? state.extra as Map<String, dynamic>
              : <String, dynamic>{};
          return MaterialPage(
            name: AnalyticsScreen.counselling, // GA screen_view (LEAP-152)
            key: const ValueKey('counselling-page'),
            child: CounsellingScreen(
              patientLabel: extra['patientLabel'] as String? ?? '',
              patientId: extra['patientId'] as String? ?? '',
              whatsappMessage: extra['whatsappMessage'] as String?,
              patientPhone: extra['patientPhone'] as String?,
            ),
          );
        },
      ),
      GoRoute(
        path: '/training',
        name: 'training',
        redirect: (_, _) => '/assistant',
      ),

      // ─────────────────────────────────────────────────────────────────────
      // Dev-only routes (debug builds)
      // ─────────────────────────────────────────────────────────────────────
      if (kDebugMode)
        GoRoute(
          path: '/dev/form-gallery',
          name: 'form-gallery',
          builder: (_, _) => Scaffold(body: Center(child: Text(CommonStrings.comingSoon))),
        ),
      if (kDebugMode || AppConfig.telemetryScreenEnabled)
        GoRoute(
          path: '/dev/telemetry',
          name: 'telemetry-report',
          builder: (_, _) => const TelemetryViewerScreen(),
        ),
    ],
  );
}

class _SplashScreen extends StatefulWidget {
  const _SplashScreen();

  @override
  State<_SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<_SplashScreen>
    with TickerProviderStateMixin {
  late final AnimationController _enterCtrl;
  late final AnimationController _dotsCtrl;

  // Entry animations (driven by _enterCtrl, 2500 ms total)
  late final Animation<double> _logoScale;
  late final Animation<double> _logoTy;
  late final Animation<double> _titleFade;
  late final Animation<Offset> _titleSlide;
  late final Animation<double> _bnFade;
  late final Animation<Offset> _bnSlide;
  late final Animation<double> _taglineFade;
  late final Animation<Offset> _taglineSlide;
  late final Animation<double> _badgesFade;
  late final Animation<Offset> _badgesSlide;
  late final Animation<double> _dotsFade;

  static const _slideOffset = Offset(0, 0.08);
  static const _badges = [
    'AI Triage', 'On-device CDSS', 'Teleconsult', 'Offline-first', 'WhatsApp',
  ];

  @override
  void initState() {
    super.initState();

    _enterCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2500),
    )..forward();

    _dotsCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat();

    // Logo: spring bounce, 300–920 ms
    final logoInterval = CurvedAnimation(
      parent: _enterCtrl,
      curve: const Interval(0.12, 0.37, curve: Curves.elasticOut),
    );
    _logoScale = Tween<double>(begin: 0.4, end: 1.0).animate(logoInterval);
    _logoTy    = Tween<double>(begin: 30.0, end: 0.0).animate(
      CurvedAnimation(parent: _enterCtrl, curve: const Interval(0.12, 0.37, curve: Curves.easeOut)),
    );

    // Title: 800–1300 ms
    final titleAnim = CurvedAnimation(parent: _enterCtrl, curve: const Interval(0.32, 0.52, curve: Curves.easeOut));
    _titleFade  = Tween<double>(begin: 0.0, end: 1.0).animate(titleAnim);
    _titleSlide = Tween<Offset>(begin: _slideOffset, end: Offset.zero).animate(titleAnim);

    // Bengali: 1000–1500 ms
    final bnAnim = CurvedAnimation(parent: _enterCtrl, curve: const Interval(0.40, 0.60, curve: Curves.easeOut));
    _bnFade  = Tween<double>(begin: 0.0, end: 1.0).animate(bnAnim);
    _bnSlide = Tween<Offset>(begin: _slideOffset, end: Offset.zero).animate(bnAnim);

    // Tagline: 1200–1700 ms
    final taglineAnim = CurvedAnimation(parent: _enterCtrl, curve: const Interval(0.48, 0.68, curve: Curves.easeOut));
    _taglineFade  = Tween<double>(begin: 0.0, end: 1.0).animate(taglineAnim);
    _taglineSlide = Tween<Offset>(begin: _slideOffset, end: Offset.zero).animate(taglineAnim);

    // Badges: 1400–1900 ms
    final badgesAnim = CurvedAnimation(parent: _enterCtrl, curve: const Interval(0.56, 0.76, curve: Curves.easeOut));
    _badgesFade  = Tween<double>(begin: 0.0, end: 1.0).animate(badgesAnim);
    _badgesSlide = Tween<Offset>(begin: _slideOffset, end: Offset.zero).animate(badgesAnim);

    // Dots container: 1500–1900 ms
    _dotsFade = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _enterCtrl, curve: const Interval(0.60, 0.76, curve: Curves.easeOut)),
    );

    // Trigger router transition after 2.5 s
    Future.delayed(const Duration(milliseconds: 2500), () {
      if (mounted) context.read<AuthState>().setSplashReady();
    });
  }

  @override
  void dispose() {
    _enterCtrl.dispose();
    _dotsCtrl.dispose();
    super.dispose();
  }

  Widget _buildLogoBox() {
    return AnimatedBuilder(
      animation: _enterCtrl,
      builder: (_, child) => Transform.translate(
        offset: Offset(0, _logoTy.value),
        child: Transform.scale(
          scale: _logoScale.value,
          child: Container(
            width: 80,
            height: 80,
            decoration: BoxDecoration(
              color: AppColors.cardSurface,
              borderRadius: BorderRadius.circular(22),
              boxShadow: [
                BoxShadow(
                  color: AppColors.pink.withValues(alpha: 0.45),
                  blurRadius: 40,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(22),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: SvgPicture.asset(
                  // Foreground-only layer — the box above already paints an
                  // opaque background, so the plain leapwell-icon.svg (which
                  // bakes in its own near-white fill) would be a redundant
                  // second background layer.
                  'assets/images/leapwell-icon-foreground.svg',
                  fit: BoxFit.contain,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _fade({required Animation<double> fade, required Animation<Offset> slide, required Widget child}) {
    return FadeTransition(
      opacity: fade,
      child: SlideTransition(position: slide, child: child),
    );
  }

  Widget _buildBadges() {
    return FadeTransition(
      opacity: _badgesFade,
      child: SlideTransition(
        position: _badgesSlide,
        child: SizedBox(
          width: 280,
          child: Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: _badges.map((label) => Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white.withValues(alpha: 0.20)),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  color: Colors.white.withValues(alpha: 0.80),
                ),
              ),
            )).toList(),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.navy,
      body: SafeArea(
        child: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _buildLogoBox(),
              const SizedBox(height: 20),
              _fade(
                fade: _titleFade, slide: _titleSlide,
                child: Text(
                  LockStrings.leapwell,
                  style: AppTextStyles.brandWordmark.copyWith(
                    fontSize: 26,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              _fade(
                fade: _bnFade, slide: _bnSlide,
                child: Text(
                  LockStrings.aponSushashthya,
                  style: TextStyle(
                    fontFamily: AppFonts.body,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Colors.white.withValues(alpha: 0.85),
                  ),
                ),
              ),
              const SizedBox(height: 2),
              _fade(
                fade: _bnFade, slide: _bnSlide,
                child: Text(
                  LockStrings.aponSushashthyaBn,
                  style: TextStyle(
                    fontFamily: AppFonts.body,
                    fontFamilyFallback: const ['NotoSansBengali'],
                    fontSize: 15,
                    // .60 not .50 — .50 measured ~4.52:1 against navy, only
                    // barely clearing WCAG AA (4.5:1) for normal text.
                    color: Colors.white.withValues(alpha: 0.60),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              _fade(
                fade: _taglineFade, slide: _taglineSlide,
                child: SizedBox(
                  width: 240,
                  child: Text(
                    LockStrings.splashTagline,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: AppFonts.body,
                      fontFamilyFallback: const ['NotoSansBengali'],
                      fontSize: 13,
                      color: Colors.white.withValues(alpha: 0.65),
                      height: 1.6,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 24),
              _buildBadges(),
              const SizedBox(height: 40),
              FadeTransition(
                opacity: _dotsFade,
                child: _AnimatedDots(controller: _dotsCtrl),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AnimatedDots extends StatelessWidget {
  const _AnimatedDots({required this.controller});
  final AnimationController controller;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(3, (n) {
        return Padding(
          padding: EdgeInsets.only(left: n == 0 ? 0 : 8),
          child: AnimatedBuilder(
            animation: controller,
            builder: (context, _) {
              final phase = (controller.value + n * 0.333) % 1.0;
              final t = sin(phase * pi).clamp(0.0, 1.0);
              final color = Color.lerp(
                Colors.white.withValues(alpha: 0.25),
                AppColors.pink,
                t,
              )!;
              return Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              );
            },
          ),
        );
      }),
    );
  }
}
