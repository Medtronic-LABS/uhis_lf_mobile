import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/member_dao.dart';

/// LEAP-288 — a pull must not drop the server's `patientId` for a member
/// whose local row the merge keeps (unsent edits, or not yet stamped with
/// its server id). Assessments read `encounter.patientId` from that row.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Database raw;
  late MemberDao members;

  setUp(() async {
    raw = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: AppDatabase.schemaVersion,
        onCreate: AppDatabase.createSchema,
        singleInstance: false,
      ),
    );
    members = MemberDao(AppDatabase.forTesting(raw));
  });

  tearDown(() => raw.close());

  /// A member registered on this phone, with its reference id set.
  Future<String> localMember({
    String name = 'Rina',
    String? fhirId,
    String? patientId,
  }) async {
    final id = await members.insertLocal(
      const HouseholdMemberEntity(
        id: '0',
        name: 'Rina',
        gender: 'female',
        villageId: '5',
        isActive: true,
        syncStatus: 'NotSynced',
      ),
    );
    await members.setReferenceId(id);
    await raw.update(
      AppDatabase.tableMembers,
      {'name': name, 'fhir_id': fhirId, 'patient_id': patientId},
      where: 'id = ?',
      whereArgs: [int.parse(id)],
    );
    return id;
  }

  HouseholdMemberEntity server(String localId, {String? patientId}) =>
      HouseholdMemberEntity(
        id: '0',
        fhirId: 'M-1',
        referenceId: localId,
        name: 'Server name',
        villageId: '5',
        isActive: true,
        patientId: patientId,
        syncStatus: 'Success',
      );

  Future<HouseholdMemberEntity> row(String id) async =>
      (await members.getById(id))!;

  test('a member with unsent edits gets the patientId, edits kept', () async {
    final id = await localMember(name: 'Edited', fhirId: 'M-1');
    final txnBefore = (await row(id)).txnId;

    await members.upsertManyFromBE([server(id, patientId: 'P-9')]);

    final after = await row(id);
    expect(after.patientId, 'P-9');
    expect(after.name, 'Edited');
    expect(after.txnId, txnBefore);
  });

  test('a member not yet stamped with its server id gets it too', () async {
    final id = await localMember();

    await members.insertOrUpdateFromBE(server(id, patientId: 'P-9'));

    final after = await row(id);
    expect(after.fhirId, 'M-1');
    expect(after.patientId, 'P-9');
  });

  test('a kept row never has its stored patientId replaced or cleared',
      () async {
    final id = await localMember(fhirId: 'M-1', patientId: 'P-1');
    // Each pull below meets the member with edits still unsent.
    Future<void> unsent() => raw.update(
          AppDatabase.tableMembers,
          {'sync_status': 'NotSynced'},
          where: 'id = ?',
          whereArgs: [int.parse(id)],
        );

    await members.upsertManyFromBE([server(id, patientId: 'P-9')]);
    expect((await row(id)).patientId, 'P-1');

    await unsent();
    await members.upsertManyFromBE([server(id)]);
    expect((await row(id)).patientId, 'P-1');
  });

  test('no server patientId leaves the member without one', () async {
    final id = await localMember(fhirId: 'M-1');

    await members.upsertManyFromBE([server(id)]);

    expect((await row(id)).patientId, isNull);
  });
}
