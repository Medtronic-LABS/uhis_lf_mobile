import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/local_assessment_dao.dart';
import 'package:uhis_next/core/db/member_assessment_history_dao.dart';
import 'package:uhis_next/core/db/member_assessment_history_writer.dart';
import 'package:uhis_next/core/db/member_dao.dart';
import 'package:uhis_next/core/db/spice_dashboard_dao.dart';
import 'package:uhis_next/core/db/sync_meta_dao.dart';
import 'package:uhis_next/core/models/assessment_history_item.dart';
import 'package:uhis_next/features/dashboard/sk_dashboard_card_catalog.dart';
import 'package:uhis_next/features/dashboard/sk_dashboard_gating.dart';
import 'package:uhis_next/features/household/service_static_filter.dart';

/// LEAP-312: Communicable Diseases on the SK dashboard ("CD Services")
/// and in the Members filter, as in Spice.
void main() {
  const gating = SkDashboardGating(
    showNcd: true,
    showEyeCare: true,
    showCataract: false,
  );

  group('dashboard', () {
    test('CD Services comes after RMNCH, before NCD (Spice order)', () {
      expect(
        SkDashboardCardCatalog.programmeCategories(gating),
        [
          SkDashboardServicesCategory.rmnch,
          SkDashboardServicesCategory.cd,
          SkDashboardServicesCategory.ncd,
          SkDashboardServicesCategory.eye,
        ],
      );
      expect(
        SkDashboardCardCatalog.serviceSubTabs(gating),
        contains(SkDashboardServicesCategory.cd),
      );
    });

    test('shown even with no other clinical workflow', () {
      const none = SkDashboardGating(
        showNcd: false,
        showEyeCare: false,
        showCataract: false,
      );
      expect(
        SkDashboardCardCatalog.programmeCategories(none),
        contains(SkDashboardServicesCategory.cd),
      );
    });

    test('the All list has a CD Services section with its count', () {
      const counts = SpiceDashboardCounts(otherServicesCount: 3);
      final entries =
          SkDashboardCardCatalog.allServicesGrouped(counts, gating);
      final header = entries.indexWhere(
        (e) => e.isHeader && e.title == PerformanceStrings.dashboardSubTabCd,
      );
      expect(header, isNot(-1));
      final card = entries[header + 1];
      expect(card.isHeader, isFalse);
      expect(card.title, 'CD Services');
      expect(card.count, 3);
    });
  });

  test('Members filter offers Communicable Diseases after Eye Screening', () {
    final filters = ServiceStaticFilter.allowedForSk();
    expect(filters.last, ServiceStaticFilter.otherServices);
    expect(
      filters[filters.length - 2],
      ServiceStaticFilter.eyeScreening,
    );
    expect(ServiceStaticFilter.otherServices.label, 'Communicable Diseases');
  });

  group('count', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    late AppDatabase app;
    late MemberAssessmentHistoryWriter writer;

    setUp(() async {
      final db = await databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: AppDatabase.schemaVersion,
          onCreate: AppDatabase.createSchema,
          singleInstance: false,
        ),
      );
      app = AppDatabase.forTesting(db);
      writer = MemberAssessmentHistoryWriter(
        mah: MemberAssessmentHistoryDao(app),
        members: MemberDao(app),
        appDb: app,
        syncMeta: SyncMetaDao(app),
      );
    });

    tearDown(() => app.db.close());

    test('counts a visit saved on the phone and one from the server',
        () async {
      final local = LocalAssessmentEntity(
        id: 'la-cd',
        referenceId: 1,
        householdMemberLocalId: 7,
        memberId: 'member-fhir-1',
        assessmentType: 'OTHER_SERVICES',
        assessmentDetails: '{}',
        otherDetails: '{"encounterId":"client-cd-1"}',
        createdAt: DateTime.utc(2026, 12, 1, 9),
        syncStatus: AssessmentSyncStatus.pending,
      );
      await app.db.insert(LocalAssessmentDao.tableName, local.toDb());
      await writer.upsertFromLocal(local, projectPregnancy: false);
      await writer.upsertFromHistoryItems([
        AssessmentHistoryItem(
          householdMemberId: 'member-fhir-2',
          encounterId: 'server-cd-1',
          visitDate: DateTime.utc(2026, 12, 2, 9),
          serviceProvided: 'other_services',
        ),
      ]);

      final counts = await SpiceDashboardDao(app).loadCounts();
      expect(counts.otherServicesCount, 2);
    });
  });
}
