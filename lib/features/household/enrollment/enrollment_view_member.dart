import 'package:flutter/material.dart';

import '../../../core/db/member_dao.dart';
import '../../patient/patient_context_screen.dart';

/// Opens [member]'s page on top of an enrollment form ("View member" on a
/// duplicate ID, LEAP-297). A plain page, not `context.push('/patients/…')`:
/// that route lives in the tab shell, and pushing it from the enrollment
/// shell crashes go_router (`!keyReservation.contains(key)`). Back returns
/// to the form with its entries kept.
Future<void> openMemberFromEnrollment(
  BuildContext context,
  HouseholdMemberEntity member,
) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PatientContextScreen(
          patientId: member.id,
          memberData: {'id': member.id, 'patientId': member.patientId},
        ),
      ),
    );
