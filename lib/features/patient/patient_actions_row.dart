import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/clinical/service_eligibility.dart';
import '../../core/analytics/analytics.dart';
import '../../core/analytics/analytics_events.dart';
import '../../core/constants/app_strings.dart';
import '../../core/models/programme.dart';
import '../visit/assessment_repository.dart';
import '../visit/visit_controller.dart';
import '../visit/visit_start_helper.dart';

/// Row of action buttons for patient context screen.
class PatientActionsRow extends StatefulWidget {
  const PatientActionsRow({
    super.key,
    required this.patientId,
    this.patientName,
    this.patientAge,
    this.patientGender,
    this.householdId,
    this.villageId,
    this.memberId,
    this.householdMemberLocalId,
    this.programmes = const {},
    this.origin,
    this.isDeceased = false,
  });

  final String patientId;
  final String? patientName;
  final int? patientAge;
  final String? patientGender;
  final String? householdId;
  final String? villageId;
  /// Server-assigned household member ID (id column in members table).
  /// Populates encounter.memberId in the offline-sync payload so the
  /// FHIR mapper can link the assessment to the correct RelatedPerson.
  final String? memberId;
  final int? householdMemberLocalId;
  final Set<Programme> programmes;

  /// Origin screen for return navigation ('dashboard' or 'tasks').
  final String? origin;

  /// When true, new visits are blocked and the start button stays disabled.
  final bool isDeceased;

  @override
  State<PatientActionsRow> createState() => _PatientActionsRowState();
}

class _PatientActionsRowState extends State<PatientActionsRow> {
  bool _starting = false;

  /// A Communicable Diseases visit today hides that card in Step 1 (Spice
  /// once per day). Open on a failed lookup: Step 1 checks again.
  bool _otherServicesDoneToday = false;

  @override
  void initState() {
    super.initState();
    _loadOtherServicesDoneToday();
  }

  Future<void> _loadOtherServicesDoneToday() async {
    try {
      final done = await context
          .read<AssessmentRepository>()
          .otherServicesVisitedToday(
            widget.patientId,
            alsoId: widget.memberId,
          );
      if (mounted && done) setState(() => _otherServicesDoneToday = true);
    } catch (e) {
      debugPrint('[PatientActionsRow] Communicable Diseases lookup: $e');
    }
  }

  bool get _canStart => canStartVisit(
        ageYears: widget.patientAge,
        communicableDiseasesDoneToday: _otherServicesDoneToday,
      );

  void _showNotEligibleToast() {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(EnrollStrings.noProgrammes),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ));
  }

  Future<void> _startVisit() async {
    if (_starting || widget.isDeceased) return;
    Analytics.event(AnalyticsEvent.startVisitTapped, {
      AnalyticsParam.source: AnalyticsValue.patientProfile,
      AnalyticsParam.button: AnalyticsValue.actionsRow,
      AnalyticsParam.programme: widget.programmes.isNotEmpty
          ? widget.programmes.first.name
          : null,
    });
    if (!_canStart) {
      _showNotEligibleToast();
      return;
    }

    setState(() => _starting = true);

    final controller = context.read<VisitController>();
    final programme = widget.programmes.isNotEmpty
        ? widget.programmes.first
        : Programme.unknown;
    final result = await startOrResumeVisit(
      context,
      controller: controller,
      patientId: widget.patientId,
      programme: programme,
      patientName: widget.patientName,
      patientAge: widget.patientAge,
      patientGender: widget.patientGender,
      householdId: widget.householdId,
    );

    if (!mounted) return;

    if (result.succeeded) {
      final encounterId = result.encounterId!;
      final originParam = widget.origin != null ? '?origin=${widget.origin}' : '';
      context.go(
        '/patients/visit/$encounterId/flow$originParam',
        extra: {
          'patientId': widget.patientId,
          'patientName': widget.patientName,
          'patientAge': widget.patientAge,
          'patientGender': widget.patientGender,
          'householdId': widget.householdId,
          'villageId': widget.villageId,
          'memberId': widget.memberId,
          if (widget.householdMemberLocalId != null)
            'householdMemberLocalId': widget.householdMemberLocalId,
        },
      );
    } else {
      setState(() => _starting = false);
      if (mounted && !result.messageAlreadyShown) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(controller.error ?? PatientContextStrings.startVisitFailed)),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final eligible = !widget.isDeceased && _canStart;
    final visitDisabled = widget.isDeceased || _starting;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: visitDisabled ? null : _startVisit,
                icon: _starting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.play_arrow),
                label: Text(
                  widget.isDeceased
                      ? MemberDeceasedStrings.deceased
                      : _starting
                          ? PatientContextStrings.startingEllipsis
                          : PatientContextStrings.startVisit,
                ),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                  backgroundColor: eligible
                      ? null
                      : theme.colorScheme.primary.withValues(alpha: 0.4),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

