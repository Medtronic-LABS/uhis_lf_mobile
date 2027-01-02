import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../../core/api/api_client.dart';
import '../../../core/api/api_repository.dart';
import '../../../core/auth/auth_repository.dart';
import '../../../core/auth/user_hierarchy_service.dart';
import '../../../core/db/household_dao.dart';
import '../../../core/db/member_dao.dart';
import '../../../core/db/member_edit.dart';
import '../../../core/db/patient_dao.dart';
import '../../../core/db/roster_revision.dart';
import '../../../core/debug/console_log.dart';
import '../../../core/models/patient.dart';
import '../../../core/services/location_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/analytics/analytics.dart';
import '../../../core/analytics/analytics_events.dart';
import '../../../core/analytics/enrollment_analytics.dart';
import '../../../core/constants/app_strings.dart';
import '../../../core/sync/offline_push_service.dart';
import '../../../core/sync/offline_sync_service.dart';
import '../../dashboard/mission_dashboard_repository.dart';
import 'enrollment_controller.dart';
import 'enrollment_dob.dart';
import 'enrollment_entry_sheet.dart';
import 'enrollment_id_number.dart';
import 'enrollment_view_member.dart';
import 'enrollment_mobile_number.dart';
import 'enrollment_option_ids.dart';
import 'enrollment_repository.dart';
import 'household_location.dart';
import 'household_wire_builder.dart';
import 'nid_ocr_service.dart';
import 'patient_lookup_repository.dart';
import 'qr_scan_screen.dart';
import 'models/household_enrollment_models.dart';
import 'widgets/enrollment_input_field.dart';
import 'widgets/enrollment_segmented_buttons.dart';
import 'widgets/enrollment_dropdown.dart';
import 'widgets/enrollment_sticky_bar.dart';
import 'widgets/member_qr_field.dart';
import 'enrollment_form_config.dart';

/// Screen for adding a new household member.
///

/// Spice `MemberRegistration.ADD_GUARDIAN_ID` (-2).
const _addGuardianOptionId = '-2';

class _GuardianOption {
  const _GuardianOption({
    required this.id,
    required this.name,
    this.fhirId,
  });

  final String id;
  final String name;
  final String? fhirId;
}

/// Redesigned with numbered questions (Q1–Q9), sticky bottom CTA.
/// NID scan is a purple gradient CTA button; after mock scan a green
/// confirmation chip appears and name/DOB/gender fields are auto-filled.
class AddHouseholdMemberScreen extends StatefulWidget {
  const AddHouseholdMemberScreen({
    super.key,
    this.existingHouseholdId,
    this.existingHouseholdReferenceId,
    this.existingVillageId,
    this.existingVillageName,
    this.existingSubVillageId,
    this.existingSubVillageName,
    this.fromNidScan = false,
    this.scannedNidNumber,
    this.scannedName,
    this.scannedDateOfBirth,
    this.scannedGender,
    this.initialMemberNames = const [],
    this.existingHouseholdName,
    this.existingHeadName,
    this.existingHeadPhoneNumber,
    this.gaSource,
    this.editMemberId,
    this.external = false,
  });

  /// When non-null, the screen operates in standalone mode: submits the member
  /// directly to [EnrollmentRepository.submitStandaloneMember] instead of
  /// adding to the enrollment controller's pending batch.
  final String? existingHouseholdId;
  final String? existingHouseholdReferenceId;

  /// Parent village of the household — distinct from [existingSubVillageId].
  /// spice-service resolves the hierarchy from both, so they must never carry
  /// the same id.
  final String? existingVillageId;
  final String? existingVillageName;
  final String? existingSubVillageId;
  final String? existingSubVillageName;

  final bool fromNidScan;
  final String? scannedNidNumber;
  final String? scannedName;
  final String? scannedDateOfBirth;
  /// Male / Female from NID review (matches [EnrollmentStrings.gendersMember]).
  final String? scannedGender;

  /// Pre-populated member names from the caller (e.g. household detail screen).
  /// When non-empty, skips the DB query in [_loadHouseholdMembers].
  final List<String> initialMemberNames;

  /// Shown under the AppBar title — e.g. `Nasrin Begum's`.
  final String? existingHouseholdName;
  final String? existingHeadName;
  final String? existingHeadPhoneNumber;

  /// GA `source` of `member_added`: where Add member started
  /// (members_list / household_detail / select_household / add_guardian).
  final String? gaSource;

  /// Local id of a saved member to edit. The form opens filled with the
  /// member's details, gender and date of birth locked (Spice member edit),
  /// and Save updates that row instead of adding a member.
  final String? editMemberId;

  /// A new external member (LEAP-307): one with no household, as Spice's
  /// external_member_registration. The SK picks the SS and Village the
  /// household would otherwise give, and household-only questions are left
  /// out.
  final bool external;

  bool get isEdit => editMemberId != null;

  bool get isStandalone => existingHouseholdId != null || isEdit || external;

  @override
  State<AddHouseholdMemberScreen> createState() =>
      _AddHouseholdMemberScreenState();
}

/// Pushes an already-persisted member and stamps the result on its local row.
///
/// Deliberately free of any `State` / `BuildContext`: it outlives the screen,
/// which pops as soon as the local write lands. Every failure is swallowed and
/// left as a pending sync status — the member is already on disk, so a network
/// problem must never look like a failed save.
@visibleForTesting
Future<void> pushMemberInBackground({
  required EnrollmentRepository repo,
  required MemberDao memberDao,
  required String memberLocalId,
  required String householdFhirId,
  required int userId,
  required String userFhirId,
  required String organizationId,
  required String deviceId,
  required UserHierarchyService hierarchy,
  Future<void> Function()? onPushed,
}) async {
  var pushed = false;
  try {
    // Built from the saved row — same as an Offline Sync retry of it.
    final result = await repo.submitStandaloneMember(
      memberDao: memberDao,
      memberLocalId: memberLocalId,
      householdFhirId: householdFhirId,
      userId: userId,
      userFhirId: userFhirId,
      organizationId: organizationId,
      deviceId: deviceId,
      builder: HouseholdWireBuilder.fromFormConfig(
        names: VillageNames.fromHierarchy(hierarchy),
      ),
    );
    // Accepted by the server — park it so an Offline Sync started while we are
    // still polling cannot post the same member a second time.
    // resetStuckInProgress puts it back in the queue if status never lands.
    await memberDao.updateSyncStatus([memberLocalId], 'InProgress');
    // Without this the row stays unstamped forever, and the next Offline Sync
    // would post the same member again.
    await repo.pollAndApplyFhirIds(
      requestId: result.requestId,
      deviceId: deviceId,
      userId: userId,
      memberDao: memberDao,
      memberIds: [memberLocalId],
    );
    pushed = true;
    debugPrint('[AddMember] background push done localId=$memberLocalId');
  } on DioException catch (e) {
    final isNetwork = e.response == null ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.sendTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.connectionError;
    await memberDao.updateSyncStatus(
      [memberLocalId],
      isNetwork ? 'NetworkError' : 'NotSynced',
    );
    debugPrint('[AddMember] background push failed (${e.type}) — '
        'member $memberLocalId queued for retry');
  } on SocketException {
    await memberDao.updateSyncStatus([memberLocalId], 'NetworkError');
    debugPrint('[AddMember] offline — member $memberLocalId queued for retry');
  } catch (e) {
    await memberDao.updateSyncStatus([memberLocalId], 'NotSynced');
    debugPrint('[AddMember] background push error: $e');
  }
  // Spice fetches after every accepted push (GetSyncStatusWorker →
  // fetchSyncedData). The status reply carries only the member's fhirId;
  // the fetch brings the patientId the server generated, which her
  // assessments then carry.
  if (pushed && onPushed != null) {
    try {
      await onPushed();
    } catch (e) {
      debugPrint('[AddMember] fetch after push failed: $e');
    }
  }
}

class _AddHouseholdMemberScreenState extends State<AddHouseholdMemberScreen> {
  late TextEditingController _brnCtrl;
  late TextEditingController _nameCtrl;
  late TextEditingController _dobCtrl;
  late TextEditingController _ageCtrl;
  late TextEditingController _mobileCtrl;


  /// Parsed date of birth. [_dobCtrl] holds its DD-MM-YYYY rendering; the
  /// model and payload get [EnrollmentDob.wire].
  DateTime? _dob;
  String? _gender;
  String? _phoneCategory;

  /// Household head's mobile — used when phone category is
  /// "Head of Household". Loaded from the enrollment controller (new HH)
  /// or MemberDao (standalone link-member).
  String? _headMobileNumber;
  String? _maritalStatus;
  String? _disabilityStatus;
  bool _nidScanned = false;

  /// Optional QR code linked to this member (LEAP-306).
  String? _qrCode;
  String? _qrError;
  bool _qrScanning = false;
  String? _idType;
  String? _ageSummary;

  /// The saved member being edited ([AddHouseholdMemberScreen.isEdit]);
  /// null until it has loaded.
  HouseholdMemberEntity? _editing;

  /// Selected guardian member id (local PK in standalone, client UUID in batch).
  /// Spice stores Long `guardianId` — never a display name.
  String? _guardianId;

  /// Eligible guardians (age > 10) for the Spice guardian spinner.
  List<_GuardianOption> _guardianOptions = [];

  /// Age in whole years — used for validation and the `age` field sent to the
  /// server. Distinct from [_ageCtrl] which shows the most human-meaningful
  /// unit (months for babies < 1 year, days for newborns).
  int _ageInYears = 0;

  bool get _needsGuardian =>
      EnrollmentDob.needsGuardian(_dob, ageYears: _ageInYears);

  bool get _needsMaritalStatus =>
      EnrollmentDob.needsMaritalStatus(_dob, ageYears: _ageInYears);

  /// Unit label shown next to the age field after DOB auto-fill.
  /// Empty for manual entry (user implies years).
  String _ageUnit = '';

  bool _submitting = false;

  // External member location (LEAP-307), as Create Household's.
  SsWorker? _ssWorker;
  SubVillageRef? _subVillage;
  VillageRef? _union;

  /// No household: a new external member, or one being edited. Their form
  /// leaves out what only a household member has (mobile category, which
  /// offers the head's number, and Guardian, picked from the household).
  bool get _isExternal =>
      widget.external ||
      (_editing != null && isExternalMember(_editing!));

  /// Spice `disableLocationFieldsInEditMode`: an edit can't change a saved
  /// SS or Village, only fill one that is empty.
  bool get _ssLocked => _notBlank(_editing?.shasthyaShebikaId);
  bool get _villageLocked => _notBlank(_editing?.subVillageId);

  /// A locked SS that isn't among this SK's SS workers: there are no
  /// villages to pick under it, so an empty Village can't be required.
  bool get _ssUnknown => _ssLocked && _ssWorker == null;

  // GA (LEAP-152): form open time and whether scanned details were cleared.
  final int _gaOpenedAtMs = DateTime.now().millisecondsSinceEpoch;
  bool _gaScanCleared = false;

  void _gaMemberAdded() => gaMemberAdded(
        source: widget.gaSource,
        nidScan: _nidScanned,
        scanCleared: _gaScanCleared,
        formMs: DateTime.now().millisecondsSinceEpoch - _gaOpenedAtMs,
      );

  final Map<String, GlobalKey> _fieldKeys = {};
  Map<String, String?> _fieldErrors = {};

  static const _validationOrder = [
    'ssWorker', 'subVillage',
    'name', 'idType', 'idNumber', 'phoneCategory', 'mobile', 'dob', 'gender',
    'maritalStatus', 'guardian', 'disability', 'qrCode',
  ];

  GlobalKey _key(String name) =>
      _fieldKeys.putIfAbsent(name, GlobalKey.new);

  void _clearError(String name) {
    if (_fieldErrors[name] != null) setState(() => _fieldErrors.remove(name));
  }

  void _scrollToFirstError() {
    for (final k in _validationOrder) {
      if (_fieldErrors[k] != null) {
        final ctx = _fieldKeys[k]?.currentContext;
        if (ctx != null) {
          Scrollable.ensureVisible(
            ctx,
            duration: const Duration(milliseconds: 350),
            curve: Curves.easeInOut,
            alignment: 0.15,
          );
        }
        return;
      }
    }
  }

  /// The saved member holding the same ID number, set by the duplicate
  /// check on Save; the "View member" link under the ID field opens it.
  HouseholdMemberEntity? _duplicateMember;

  /// "View member" under the duplicate-ID error, when the member holding the
  /// number is saved on this phone (LEAP-297). Save stays blocked.
  Widget _viewDuplicateLink() {
    final dup = _duplicateMember;
    if (dup == null || _fieldErrors['idNumber'] == null) {
      return const SizedBox.shrink();
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        key: const Key('viewDuplicateMember'),
        onPressed: () => openMemberFromEnrollment(context, dup),
        icon: const Icon(Icons.person_search_outlined, size: 16),
        label: Text(EnrollmentStrings.duplicateViewMember),
      ),
    );
  }

  /// Set when the NID matches a patient already registered on the server —
  /// surfaces a de-duplication banner. Their details are not filled into the
  /// form (LEAP-297): the SK enters this member's own details.
  Patient? _existingPatient;

  /// The NID [_existingPatient] was found for, so the banner goes away when
  /// the NID changes to one that isn't registered.
  String? _matchedNid;

  /// The member saved on this phone with the matched NID, if any: the
  /// banner's "View member" opens it. A person only on the server has no
  /// local page to open, so the banner then shows no link.
  HouseholdMemberEntity? _bannerMember;

  /// What the last NID scan filled in, so a scan of another card can clear
  /// it first: a field the new card can't read must end up empty, not keep
  /// the previous card's value.
  _MatchFields? _fromScan;

  /// The NID the last scan filled in (null when the card's NID was
  /// unreadable). Cleared on a rescan like the other scanned fields, so an
  /// unreadable NID on the new card never leaves the previous card's NID —
  /// nor lets the previous card's lookup still match it.
  String? _scannedNid;

  /// AppBar context for standalone link-member (batch flow reads controller).
  String _headerHouseholdLabel = '';
  String _headerPhoneRaw = '';

  static String _possessiveHouseholdLabel({
    String? headName,
    String? householdName,
  }) {
    const suffix = ' Household';
    final raw = (headName?.trim().isNotEmpty == true
            ? headName!.trim()
            : householdName?.trim()) ??
        '';
    if (raw.isEmpty) return '';
    if (raw.endsWith(suffix)) return raw;
    final possessive = raw.endsWith("'s") ? raw : "$raw's";
    return '$possessive$suffix';
  }

  void _seedStandaloneHeader() {
    _headerHouseholdLabel = _possessiveHouseholdLabel(
      headName: widget.existingHeadName,
      householdName: widget.existingHouseholdName,
    );
    _headerPhoneRaw = widget.existingHeadPhoneNumber?.trim() ?? '';
  }

  @override
  void initState() {
    debugPrint('[_AddHouseholdMemberScreenState] initState standalone=${widget.isStandalone}');
    super.initState();
    _brnCtrl = TextEditingController();
    _nameCtrl = TextEditingController();
    _dobCtrl = TextEditingController();
    _ageCtrl = TextEditingController();
    _mobileCtrl = TextEditingController();

    // Pre-fill from NID scan when navigated here with scan data.
    if (widget.fromNidScan) {
      if (widget.scannedNidNumber?.isNotEmpty ?? false) {
        _brnCtrl.text = widget.scannedNidNumber!;
        _idType = 'National ID';
        _nidScanned = true;
      }
      if (widget.scannedName?.isNotEmpty ?? false) {
        _nameCtrl.text = widget.scannedName!;
      }
      _applyDateOfBirth(EnrollmentDob.parse(widget.scannedDateOfBirth));
      final fromScan = _matchGender(widget.scannedGender);
      if (fromScan != null) _gender = fromScan;
      // Record the opening scan, so a rescan on this screen can clear it.
      _fromScan = _currentMatchFields();
      if (widget.scannedNidNumber?.isNotEmpty ?? false) {
        _scannedNid = widget.scannedNidNumber;
      }
    }

    // Seed guardian candidates + resolve the household head's mobile so the
    // "Head of Household" phone-category option can autofill it.
    // Spice MemberRegistrationFragment: request location when the form opens,
    // not only at save — otherwise Geolocator may never surface a dialog.
    if (!widget.isEdit) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(LocationService.ensurePermission());
      });
    }

    if (widget.isEdit) {
      _seedStandaloneHeader();
      WidgetsBinding.instance.addPostFrameCallback((_) => _initEdit());
    } else if (widget.external) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _initExternal());
    } else if (widget.isStandalone) {
      _seedStandaloneHeader();
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadHouseholdMembers());
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final ctrl = context.read<EnrollmentController>();
        final head = ctrl.householdHead;
        final mobile = head?.mobileNumber?.trim();
        setState(() {
          if (mobile != null && mobile.isNotEmpty) {
            _headMobileNumber = mobile;
          }
          _guardianOptions = _batchGuardianOptions(ctrl);
        });
      });
    }
  }

  /// Loads the SK's SS and villages, then picks the only SS and the only
  /// village when there is just one (as Create Household does).
  Future<void> _initExternal() async {
    final hierarchy = context.read<UserHierarchyService>();
    await hierarchy.loadCachedOnly();
    if (hierarchy.ssWorkers == null && hierarchy.subVillages == null) {
      await hierarchy
          .prefetch()
          .timeout(const Duration(seconds: 10), onTimeout: () {});
    }
    if (!mounted) return;
    setState(() {
      final ssWorkers = hierarchy.ssWorkers ?? const <SsWorker>[];
      final saved = _editing;
      if (saved != null) {
        _ssWorker ??= ssWorkers
            .where((s) => s.id == saved.shasthyaShebikaId)
            .firstOrNull;
        final village = (hierarchy.subVillages ?? const <SubVillageRef>[])
            .where((v) => v.id == saved.subVillageId)
            .firstOrNull;
        if (_subVillage == null && village != null) {
          _selectVillage(village, hierarchy);
        }
      }
      if (_ssWorker == null && !_ssLocked && ssWorkers.length == 1) {
        _ssWorker = ssWorkers.first;
      }
      final villages = householdVillageOptions(
        _ssWorker,
        hierarchy.subVillages ?? const [],
      );
      if (_subVillage == null && !_villageLocked && villages.length == 1) {
        _selectVillage(villages.first, hierarchy);
      }
    });
  }

  /// Sets the Village and, from its parent, the Union.
  void _selectVillage(SubVillageRef? village, UserHierarchyService hierarchy) {
    _subVillage = village;
    _union = householdUnionFor(village, hierarchy.villages ?? const []);
    if (village != null) _fieldErrors.remove('subVillage');
  }

  /// Spice `getOtherHouseholdExcludeTBPatient`: active HH members with age > 10.
  List<_GuardianOption> _batchGuardianOptions(EnrollmentController ctrl) {
    final options = <_GuardianOption>[];
    void consider(HouseholdMember? m) {
      if (m == null) return;
      final name = m.name.trim();
      final id = m.id?.trim() ?? '';
      if (name.isEmpty || id.isEmpty) return;
      final dob = EnrollmentDob.parse(m.dateOfBirth);
      if (!EnrollmentDob.isEligibleGuardian(dob, ageYears: m.age)) return;
      options.add(_GuardianOption(id: id, name: name));
    }

    consider(ctrl.householdHead);
    for (final m in ctrl.members) {
      consider(m);
    }
    return options;
  }

  Future<void> _loadHouseholdMembers() async {
    final hhId = widget.existingHouseholdId;
    if (hhId == null || !mounted) return;
    final dao = context.read<MemberDao>();
    // Try household_id first, then householdReferenceId as fallback (UUID vs FHIR ID).
    var entities = await dao.getByHouseholdId(hhId);
    if (entities.isEmpty && widget.existingHouseholdReferenceId != null &&
        widget.existingHouseholdReferenceId != hhId) {
      entities = await dao.getByHouseholdId(widget.existingHouseholdReferenceId!);
    }
    if (!mounted) return;

    final options = <_GuardianOption>[];
    String? headMobile;
    String? headName;
    for (final e in entities) {
      if (!e.isActive) continue;
      final name = e.name?.trim() ?? '';
      if (name.isEmpty) continue;
      final dob = EnrollmentDob.parse(e.dob);
      // Age unknown from DOB alone falls through as ineligible (matches SQL
      // requiring a DOB older than 10 years).
      if (!EnrollmentDob.isEligibleGuardian(dob)) continue;
      // A member is never their own guardian.
      if (e.id != widget.editMemberId) {
        options.add(_GuardianOption(
          id: e.id,
          name: name,
          fhirId: e.fhirId,
        ));
      }
      if (e.isHouseholdHead) {
        headName = name;
        final phone = e.phone?.trim();
        if (phone != null && phone.isNotEmpty) headMobile = phone;
      }
    }

    if (_headerPhoneRaw.isEmpty) {
      final hhDao = context.read<HouseholdDao>();
      final hhRef = widget.existingHouseholdReferenceId;
      final hhEntity = (hhRef != null && hhRef.isNotEmpty
              ? await hhDao.getById(hhRef)
              : null) ??
          await hhDao.getByFhirId(hhId);
      final stored = hhEntity?.headPhoneNumber?.trim();
      if (stored != null && stored.isNotEmpty) {
        headMobile ??= stored;
      }
    }

    setState(() {
      _guardianOptions = options;
      if (headMobile != null) _headMobileNumber = headMobile;
      if (_headerHouseholdLabel.isEmpty && headName != null) {
        _headerHouseholdLabel = _possessiveHouseholdLabel(headName: headName);
      }
      if (_headerPhoneRaw.isEmpty && headMobile != null) {
        _headerPhoneRaw = headMobile;
      }
    });
  }

  // "+ Add Guardian" leaves this form for a blank one, which would drop
  // an edit in progress, so it is offered only when adding.
  List<String> get _guardianDropdownIds => [
        ..._guardianOptions.map((o) => o.id),
        if (!widget.isEdit) _addGuardianOptionId,
      ];

  /// Loads the member being edited, then the household's guardians, and
  /// fills the form with what is saved. Leaves if the member is gone.
  Future<void> _initEdit() async {
    final member =
        await context.read<MemberDao>().getById(widget.editMemberId!);
    if (!mounted) return;
    if (member == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(MemberEditStrings.notFound)),
      );
      context.pop(false);
      return;
    }
    await _loadHouseholdMembers();
    if (!mounted) return;
    setState(() {
      _editing = member;
      _fillFrom(member);
    });
    if (isExternalMember(member)) await _initExternal();
  }

  /// Puts a saved member's values into the form. The row stores option ids
  /// (EnrollmentOptionIds); the form shows its own option labels.
  void _fillFrom(HouseholdMemberEntity m) {
    final ids = EnrollmentOptionIds.fromFormConfig();
    _nameCtrl.text = m.name?.trim() ?? '';
    // Save sends 'NID' for National ID, so map back the same way.
    _idType = _formOption(
      EnrollmentStrings.idTypesV2,
      m.idType,
      (o) => ids.idType(o == EnrollmentIdNumber.nationalId ? 'NID' : o),
    );
    _brnCtrl.text = m.nationalId?.trim() ?? '';
    _phoneCategory = _formOption(
      EnrollmentStrings.phoneCategoryOptions,
      m.phoneNumberCategory,
      ids.phoneNumberCategory,
    );
    _mobileCtrl.text = m.phone?.trim() ?? '';
    // Before the answers that depend on age: it clears the ones the age
    // hides, as it does when a date is picked.
    _applyDateOfBirth(EnrollmentDob.parse(m.dob));
    _gender = _formOption(
      EnrollmentStrings.gendersMember,
      m.gender,
      ids.gender,
    );
    _maritalStatus = _needsMaritalStatus
        ? _formOption(
            EnrollmentStrings.maritalStatusesV2,
            m.maritalStatus,
            ids.maritalStatus,
          )
        : null;
    _disabilityStatus = _formOption(
      EnrollmentStrings.disabilityStatusesV2,
      m.disability,
      ids.disability,
    );
    // Stored as a local id, or only the server id for a pulled member.
    _guardianId = _needsGuardian
        ? _guardianOptions
            .where((o) =>
                o.id == m.guardianId ||
                (_notBlank(o.fhirId) && o.fhirId == m.guardianFhirId))
            .firstOrNull
            ?.id
        : null;
    final qr = m.qrCode?.trim();
    _qrCode = _notBlank(qr) ? qr : null;
  }

  static bool _notBlank(String? v) => v != null && v.trim().isNotEmpty;

  /// The form option whose label or option id is [stored] (any case), or
  /// null when none is, so the SK picks one again.
  static String? _formOption(
    List<String> options,
    String? stored,
    String? Function(String?) toId,
  ) {
    final want = stored?.trim().toLowerCase();
    if (want == null || want.isEmpty) return null;
    for (final o in options) {
      if (o.toLowerCase() == want || toId(o)?.toLowerCase() == want) return o;
    }
    return null;
  }

  String _guardianOptionLabel(String id) {
    if (id == _addGuardianOptionId) return EnrollmentStrings.addGuardian;
    for (final o in _guardianOptions) {
      if (o.id == id) return o.name;
    }
    return id;
  }

  String? _guardianFhirIdFor(String? id) {
    if (id == null) return null;
    for (final o in _guardianOptions) {
      if (o.id == id) return o.fhirId;
    }
    return null;
  }

  Future<void> _onGuardianChanged(String? value) async {
    if (value == _addGuardianOptionId) {
      // Do not keep ADD_GUARDIAN_ID selected — Spice rejects id < 0 on submit.
      setState(() {
        _guardianId = null;
        _fieldErrors.remove('guardian');
      });
      // DropdownButton pops its menu route after onChanged. Showing a dialog
      // in the same frame lets that pop dismiss the dialog immediately.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_handleAddGuardian());
      });
      return;
    }
    setState(() {
      _guardianId = value;
      _fieldErrors.remove('guardian');
    });
  }

  /// Spice `handleAddGuardian`: confirm leave (unsaved data lost) → open
  /// member registration for the same household.
  Future<void> _handleAddGuardian() async {
    final proceed = await showDialog<bool>(
      context: context,
      builder: (dlgCtx) => AlertDialog(
        title: Text(EnrollmentStrings.alertTitle),
        content: Text(EnrollmentStrings.exitReason),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dlgCtx).pop(false),
            child: Text(EnrollmentStrings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dlgCtx).pop(true),
            child: Text(OfflineSyncStrings.okay),
          ),
        ],
      ),
    );
    if (proceed != true || !mounted) return;
    Analytics.event(AnalyticsEvent.addMemberTapped,
        {AnalyticsParam.source: AnalyticsValue.addGuardian});

    // Unique formInstanceId forces a fresh MaterialPage (new State) so the
    // child form is discarded and a blank Add Member opens — same household.
    final formInstanceId = DateTime.now().microsecondsSinceEpoch.toString();
    if (widget.isStandalone) {
      final extra = <String, dynamic>{
        'householdId': widget.existingHouseholdId,
        'householdReferenceId':
            widget.existingHouseholdReferenceId ?? widget.existingHouseholdId,
        'villageId': widget.existingVillageId,
        'villageName': widget.existingVillageName,
        'subVillageId': widget.existingSubVillageId,
        'subVillageName': widget.existingSubVillageName,
        'formInstanceId': formInstanceId,
        'gaSource': AnalyticsValue.addGuardian,
      };
      context.pushReplacement('/household/enrollment/link-member', extra: extra);
    } else {
      context.pushReplacement(
        '/household/enrollment/add-member',
        extra: <String, dynamic>{
          'formInstanceId': formInstanceId,
          'gaSource': AnalyticsValue.addGuardian,
        },
      );
    }
  }

  /// Spice: picking "Head of Household" copies the head's number; any other
  /// category clears the field so the SK enters a fresh number.
  void _onPhoneCategoryChanged(String? category) {
    setState(() {
      _phoneCategory = category;
      _fieldErrors.remove('phoneCategory');
      if (category == 'Head of Household') {
        _mobileCtrl.text = _headMobileNumber ?? '';
      } else {
        _mobileCtrl.clear();
      }
      _fieldErrors.remove('mobile');
    });
  }

  @override
  void dispose() {
    debugPrint('[_AddHouseholdMemberScreenState] dispose');
    _brnCtrl.dispose();
    _nameCtrl.dispose();
    _dobCtrl.dispose();
    _ageCtrl.dispose();
    _mobileCtrl.dispose();
    super.dispose();
  }

  Future<void> _selectDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _dob ?? DateTime.now(),
      firstDate: EnrollmentDob.earliestBirthDate(),
      lastDate: DateTime.now(),
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: ColorScheme.light(
              primary: AppColors.navy,
              onPrimary: Colors.white,
              surface: AppColors.cardSurface,
            ),
          ),
          child: child!,
        );
      },
    );

    if (picked != null) setState(() => _applyDateOfBirth(picked));
  }

  /// Single entry point for every source of a date of birth (picker, NID scan,
  /// server lookup) so the field, the age and the marital-status gate (age ≥ 14)
  /// can never drift apart. Call inside setState.
  void _applyDateOfBirth(DateTime? dob) {
    if (dob == null) return;
    _dob = dob;
    _dobCtrl.text = EnrollmentDob.display(dob);

    final age = EnrollmentAge.from(dob);
    _ageInYears = age.years;
    _ageCtrl.text = age.value.toString();
    _ageUnit = age.unit;
    _ageSummary = age.summary;

    // Spice handleDob: hide + reset marital status when age < 14.
    if (!EnrollmentDob.needsMaritalStatus(dob, ageYears: age.years)) {
      _maritalStatus = null;
    }
    // Spice handleDob: hide + reset guardian when age > 2.
    if (!EnrollmentDob.needsGuardian(dob, ageYears: age.years)) {
      _guardianId = null;
    }
  }

  /// Manual age entry is always whole years. Sets DOB to 01-01 of the
  /// implied birth year so the two fields stay consistent on the wire.
  void _applyAgeYears(String raw) {
    final years = int.tryParse(raw.trim());
    if (years == null) {
      _ageInYears = 0;
      _ageUnit = '';
      _ageSummary = null;
      return;
    }
    _ageInYears = years;
    _ageUnit = years == 1 ? EnrollmentStrings.ageUnitYear : EnrollmentStrings.ageUnitYears;
    _ageSummary = null;
    _dob = EnrollmentDob.fromAgeYears(years);
    _dobCtrl.text = EnrollmentDob.display(_dob!);
    if (!EnrollmentDob.needsMaritalStatus(_dob, ageYears: years)) {
      _maritalStatus = null;
    }
    if (!EnrollmentDob.needsGuardian(_dob, ageYears: years)) {
      _guardianId = null;
    }
  }

  Future<void> _scanNid() async {
    debugPrint('[_AddHouseholdMemberScreenState] _scanNid');
    final result = await showNidScannerForMember(context,
        source: AnalyticsValue.addMember);
    if (!mounted || result == null) return;

    switch (result.status) {
      case NidScanStatus.success:
        final data = result.data!;
        setState(() {
          _nidScanned = true;
          _idType = 'National ID';
          // A new card replaces any earlier match ...
          _undoMatch();
          // ... and what the previous card's scan filled in, unless the user
          // has edited it since.
          final previous = _fromScan;
          if (previous != null) {
            if (_nameCtrl.text == previous.name) _nameCtrl.clear();
            if (_dob == previous.dob) _clearDateOfBirth();
            if (_gender == previous.gender) _gender = null;
          }
          if (_scannedNid != null && _brnCtrl.text == _scannedNid) {
            _brnCtrl.clear();
          }
          if (data.nidNumber != null) _brnCtrl.text = data.nidNumber!;
          if (data.name != null) _nameCtrl.text = data.name!;
          _applyDateOfBirth(EnrollmentDob.parse(data.dateOfBirth));
          _gender = _matchGender(data.gender?.label) ?? _gender;
          _fromScan = _currentMatchFields();
          _scannedNid = data.nidNumber;
        });
        final nid = data.nidNumber;
        if (nid != null) await _lookupExisting(nid);
      case NidScanStatus.notFound:
        break;
      case NidScanStatus.error:
        break;
      case NidScanStatus.cancelled:
        break;
      case NidScanStatus.skipped:
        // SK chose manual entry — leave all fields blank for hand-fill.
        break;
    }
  }

  /// Best-effort remote lookup: if the NID is already registered, flag it
  /// with the banner. Nothing from the match is filled into the form
  /// (LEAP-297). Offline / transport failures degrade silently.
  Future<void> _lookupExisting(String nid) async {
    final repo = context.read<PatientLookupRepository>();
    try {
      final patient = await repo.lookupByNid(nid);
      if (!mounted || patient == null) return;
      // The reply can land long after the scan on a slow network. Show it
      // only if the form still holds this NID as a National ID.
      if (_idType != EnrollmentIdNumber.nationalId) return;
      if (_brnCtrl.text.trim() != nid.trim()) return;
      final saved = await context
          .read<MemberDao>()
          .findByIdNumber(nid, excludeMemberId: widget.editMemberId);
      if (!mounted) return;
      if (_idType != EnrollmentIdNumber.nationalId) return;
      if (_brnCtrl.text.trim() != nid.trim()) return;
      setState(() {
        _existingPatient = patient;
        _matchedNid = nid.trim();
        _bannerMember =
            EnrollmentIdNumber.firstTaken(_idType, saved, (m) => m.idType);
      });
    } on DioException catch (_) {
      // Offline or transport error — keep OCR values, no user-facing error.
    } on ApiException catch (e) {
      debugPrint('Add member: patient lookup failed: $e');
    }
  }

  _MatchFields _currentMatchFields() => (
        name: _nameCtrl.text,
        dob: _dob,
        gender: _gender,
        phone: _mobileCtrl.text,
        maritalStatus: _maritalStatus,
        guardianId: _guardianId,
      );

  /// Typed / edited ID number. Drops a match made for a different NID, and
  /// looks up only a complete NID (10, 13 or 17 digits) — not every keystroke
  /// from the 10th on.
  void _onIdNumberChanged(String value) {
    // The server's copy of an edited member is this member: a lookup would
    // only offer to load their own older details over the edit.
    if (widget.isEdit) return;
    final nid = value.trim();
    if (_existingPatient != null && nid != _matchedNid) _dropMatch();
    if (_idType == EnrollmentIdNumber.nationalId &&
        RegExp(r'^\d+$').hasMatch(nid) &&
        EnrollmentIdNumber.nidLengths.contains(nid.length)) {
      _lookupExisting(nid);
    }
  }

  /// Empty the date of birth and age, then apply the age rules for "no date
  /// of birth" (as [_applyDateOfBirth] does for a date), so no answer the
  /// form now hides is kept.
  void _clearDateOfBirth() {
    _dob = null;
    _dobCtrl.clear();
    _ageCtrl.clear();
    _ageInYears = 0;
    _ageUnit = '';
    _ageSummary = null;
    if (!EnrollmentDob.needsMaritalStatus(_dob, ageYears: _ageInYears)) {
      _maritalStatus = null;
    }
    if (!EnrollmentDob.needsGuardian(_dob, ageYears: _ageInYears)) {
      _guardianId = null;
    }
  }

  /// Whether the server lookup found a registered patient holding [nid]
  /// (the banner is showing), which blocks the save too (LEAP-297). Not on
  /// edit: the server's copy of an edited member may be this member.
  /// Offline, or before the lookup replies, there is no match to block on.
  bool _serverHoldsNid(String nid) =>
      !widget.isEdit &&
      _existingPatient != null &&
      _matchedNid == nid &&
      EnrollmentIdNumber.isNid(_idType);

  /// Clear the lookup match (see [_undoMatch]) and rebuild.
  void _dropMatch() => setState(_undoMatch);

  /// Forget the lookup match, which hides the banner. Call inside
  /// `setState`. Every path that changes the NID (edited, ID type switched,
  /// scan cleared, new card) uses this.
  void _undoMatch() {
    _existingPatient = null;
    _matchedNid = null;
    _bannerMember = null;
  }

  /// Map a server gender string onto one of the segmented-button options,
  /// case-insensitively. Returns null when it doesn't match so the control is
  /// left untouched rather than desynced.
  String? _matchGender(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    for (final g in EnrollmentStrings.gendersMember) {
      if (g.toLowerCase() == raw.toLowerCase()) return g;
    }
    return null;
  }


  Future<void> _handleSaveMember(EnrollmentController controller) async {
    debugPrint('[_AddHouseholdMemberScreenState] _handleSaveMember name=${_nameCtrl.text} gender=$_gender maritalStatus=$_maritalStatus');
    if (widget.isEdit && _editing == null) return;
    if (widget.isStandalone && !widget.isEdit) {
      await LocationService.ensurePermission();
      if (!mounted) return;
    }
    final maritalRequired = _needsMaritalStatus;
    // Skipped for "Not Available", digits-and-length checked for National ID.
    final idError = EnrollmentIdNumber.validate(
      _idType,
      _brnCtrl.text,
      requiredMessage: CommonStrings.required,
    );

    // Android member_registration.json: phone_number_category, phone_number,
    // and disability are all isMandatory: true — do not soft-default them.
    final errors = <String, String?>{
      if (_idType == null) 'idType': CommonStrings.required,
      'idNumber': ?idError,
      if (_nameCtrl.text.trim().isEmpty) 'name': CommonStrings.required,
      if (_dobCtrl.text.trim().isEmpty) 'dob': CommonStrings.required,
      if (_gender == null) 'gender': CommonStrings.required,
      if (maritalRequired && _maritalStatus == null) 'maritalStatus': CommonStrings.required,
      // Spice: guardian mandatory when age ≤ 2; ADD_GUARDIAN_ID is not valid.
      if (_isExternal && !_ssLocked && _ssWorker == null)
        'ssWorker': CommonStrings.required,
      if (_isExternal &&
          !_villageLocked &&
          !_ssUnknown &&
          (_subVillage == null || _union == null))
        'subVillage': CommonStrings.required,
      if (_needsGuardian &&
          !_isExternal &&
          (_guardianId == null ||
              _guardianId == _addGuardianOptionId ||
              _guardianId!.isEmpty))
        'guardian': CommonStrings.required,
      if (!_isExternal && _phoneCategory == null)
        'phoneCategory': CommonStrings.required,
      'mobile': ?EnrollmentMobileNumber.validate(
        _mobileCtrl.text,
        required: true,
        requiredMessage: CommonStrings.required,
      ),
      if (_disabilityStatus == null) 'disability': CommonStrings.required,
      if (EnrollmentFormConfig.qrCodeMandatory &&
          (_qrCode?.trim() ?? '').isEmpty)
        'qrCode': EnrollmentStrings.memberQrRequiredError,
    };
    if (errors.isNotEmpty) {
      setState(() => _fieldErrors = errors);
      _scrollToFirstError();
      return;
    }
    setState(() => _fieldErrors = {});

    // LEAP-297: an ID number another member already holds blocks the save,
    // as Spice's onFormSubmit does (no "continue anyway"). An edited member
    // keeps their own number.
    final nid = _brnCtrl.text.trim();
    _duplicateMember = null;
    if (nid.isNotEmpty && EnrollmentIdNumber.isCollected(_idType)) {
      final saved = await context
          .read<MemberDao>()
          .findByIdNumber(nid, excludeMemberId: widget.editMemberId);
      if (!mounted) return;
      final onPhone =
          EnrollmentIdNumber.firstTaken(_idType, saved, (m) => m.idType);
      final taken = onPhone != null ||
          (!widget.isStandalone && controller.idNumberInBatch(_idType, nid)) ||
          _serverHoldsNid(nid);
      if (taken) {
        ConsoleLog.warn('[Enrollment] duplicate member ID number blocked');
        setState(() {
          _duplicateMember = onPhone;
          _fieldErrors = {
            'idNumber': EnrollmentIdNumber.duplicateError(_idType),
          };
        });
        _scrollToFirstError();
        return;
      }
    }

    final mobile = _mobileCtrl.text.trim();
    final member = HouseholdMember(
      name: _nameCtrl.text,
      age: _ageInYears,
      gender: _gender!,
      dateOfBirth: _dob == null ? '' : EnrollmentDob.wire(_dob!),
      idType: _idType == EnrollmentIdNumber.nationalId
          ? 'NID'
          : (_idType ?? EnrollmentIdNumber.brn),
      idNumber: EnrollmentIdNumber.isCollected(_idType)
          ? (nid.isNotEmpty ? nid : null)
          : null,
      mobileNumber: mobile,
      phoneNumberCategory: _phoneCategory,
      mobileAvailable: true,
      maritalStatus: _maritalStatus ?? '',
      disabilityStatus: _disabilityStatus!,
      relationshipToHead: 'Other',
      villageId: controller.household?.subVillageId?.isNotEmpty == true
          ? controller.household!.subVillageId
          : controller.household?.villageId,
      nidScanned: _nidScanned,
      // Guardian is hidden for an external member: an edit keeps the
      // stored value, as null would clear it (MemberEdit.changesFrom).
      guardianId: _isExternal
          ? _editing?.guardianId
          : (_needsGuardian ? _guardianId : null),
      guardianFhirId: _isExternal
          ? _editing?.guardianFhirId
          : (_needsGuardian ? _guardianFhirIdFor(_guardianId) : null),
      qrCode: _qrCode,
    );

    if (widget.isEdit) {
      await _submitEdit(member);
    } else if (widget.external) {
      await _submitExternal(member);
    } else if (widget.isStandalone) {
      await _submitStandalone(member);
    } else {
      controller.addMember(member);
      _gaMemberAdded();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(EnrollmentStrings.memberAddedSuccess),
          duration: const Duration(seconds: 2),
        ),
      );
      context.pop();
    }
  }

  /// Opens the scanner and links the code unless another member holds it
  /// (Spice `validateQRCodeLocally`). In a new household the members added
  /// so far are not in the members table yet, so they are checked too.
  Future<void> _scanQr(EnrollmentController controller) async {
    setState(() => _qrScanning = true);
    try {
      final code = (await scanQrCode(context))?.trim();
      if (!mounted || code == null || code.isEmpty) return;
      // An edited member may rescan their own card.
      final takenOnPhone = await context
          .read<MemberDao>()
          .isQrCodeTaken(code, excludeMemberId: widget.editMemberId);
      final takenInBatch =
          !widget.isStandalone && controller.qrCodeInBatch(code);
      if (!mounted) return;
      final taken = takenOnPhone || takenInBatch;
      // Spice showErrorQRScanned drops the code (resultHashMap.remove), so a
      // rescan that hits a taken code leaves the member with none linked.
      // On edit the card can only be replaced, never removed: a taken code
      // keeps the member's current card and only shows the error.
      setState(() {
        if (!taken) {
          _qrCode = code;
        } else if (!widget.isEdit) {
          _qrCode = null;
        }
        _qrError = taken ? EnrollmentStrings.memberQrAlreadyUsed : null;
        if (!taken) _fieldErrors.remove('qrCode');
      });
    } finally {
      if (mounted) setState(() => _qrScanning = false);
    }
  }

  /// Saves the edit over the member's row and queues it for sync (Spice
  /// HouseholdMemberRepository.registerMember with an entity). Nothing
  /// changed → nothing is saved or synced. An edited household head also
  /// renames the household and passes a new phone to the members whose
  /// phone category is "Household head".
  /// Home's queue is cached in [MissionDashboardRepository] and doesn't
  /// follow [rosterRevision]: clear it so an edited name or phone shows when
  /// the SK goes back to Home. Absent in widget tests that build this screen
  /// without it.
  void _refreshHomeQueue() {
    try {
      context.read<MissionDashboardRepository>().clearCache();
    } on ProviderNotFoundException {
      // Nothing caches the queue here.
    }
  }

  Future<void> _submitEdit(HouseholdMember member) async {
    final before = _editing!;
    setState(() => _submitting = true);
    try {
      final memberDao = context.read<MemberDao>();
      final patientDao = context.read<PatientDao>();
      final hhDao = context.read<HouseholdDao>();
      final push = context.read<OfflinePushService>();
      final ids = EnrollmentOptionIds.fromFormConfig();
      final name = member.name.trim();
      final phone = member.mobileNumber?.trim();
      // An external member's empty Village, filled on this edit.
      final filled = _isExternal && !_villageLocked && _subVillage != null
          ? _externalLocation(context.read<UserHierarchyService>())
          : null;

      final saved = await memberDao.updateFromEdit(
        before.id,
        MemberEdit(
          name: name,
          phone: phone,
          phoneNumberCategory:
              ids.phoneNumberCategory(member.phoneNumberCategory),
          idType: ids.idType(member.idType),
          nationalId: member.idNumber,
          maritalStatus: ids.maritalStatus(member.maritalStatus),
          disability: ids.disability(member.disabilityStatus),
          guardianId: member.guardianId,
          guardianFhirId: member.guardianFhirId,
          qrCode: member.qrCode,
          shasthyaShebikaId:
              _isExternal && !_ssLocked ? _ssWorker?.id : null,
          villageId: filled?.villageId,
          villageName: filled?.villageName,
          subVillageId: filled?.subVillageId,
          subVillageName: filled?.subVillageName,
        ),
      );
      if (!mounted) return;
      if (!saved) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(MemberEditStrings.noChanges)),
        );
        context.pop(false);
        return;
      }

      await patientDao.updateFromMemberEdit(
        before.id,
        name: name,
        phone: phone,
        nationalId: member.idNumber,
        villageId: filled?.subVillageId ?? filled?.villageId,
        villageName: filled?.subVillageName ?? filled?.villageName,
      );
      final householdId = before.householdId;
      if (before.isHouseholdHead && _notBlank(householdId)) {
        if ((before.phone?.trim() ?? '') != (phone ?? '')) {
          await memberDao.copyHeadPhoneToMembers(
            householdId: householdId!,
            headMemberId: before.id,
            phone: phone,
          );
        }
        await hhDao.applyHeadEdit(
          householdId: householdId!,
          headName: name,
          headPhone: phone,
        );
      }
      bumpRosterRevision();
      _refreshHomeQueue();
      // Same as marking a member deceased: push now, and Offline Sync
      // retries whatever this cannot send.
      if (!OfflinePushService.isPushInFlight) {
        unawaited(push.pushAll(syncMode: 'ManualSync'));
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(MemberEditStrings.updated)),
      );
      context.pop(true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(MemberEditStrings.updateFailed(e))),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  /// Submits a member to an already-synced household (standalone mode).
  /// Mirrors [LinkMemberScreen._submit] + [LinkMemberScreen._persistLocally].
  Future<void> _submitStandalone(HouseholdMember member) async {
    setState(() => _submitting = true);
    try {
      final auth = context.read<AuthRepository>();
      final api = context.read<ApiClient>();
      final memberDao = context.read<MemberDao>();
      final patientDao = context.read<PatientDao>();
      final hhDao = context.read<HouseholdDao>();
      final hierarchy = context.read<UserHierarchyService>();
      final sync = context.read<OfflineSyncService>();

      final userId = await auth.userId() ?? 0;
      final userFhirId = await auth.userFhirId() ?? '';
      final orgId = await auth.organizationFhirId() ?? '';
      final deviceId = await auth.deviceId();

      final repo = EnrollmentRepository(api);
      final nowMs = DateTime.now().millisecondsSinceEpoch;

      // Resolve the household row this member hangs off. Callers pass either a
      // server id (household detail) or a local PK (select-household), and both
      // id spaces are plain integers — so trust the caller's explicit reference
      // id first and only then fall back to fhir_id/id lookups. Guessing wrong
      // files the member under another household, or under none, and no screen
      // can surface it again.
      final hhArg = widget.existingHouseholdId!;
      final hhRef = widget.existingHouseholdReferenceId;
      final household = (hhRef != null && hhRef.isNotEmpty
              ? await hhDao.getById(hhRef)
              : null) ??
          await hhDao.getByFhirId(hhArg) ??
          await hhDao.getById(hhArg);
      final localHhId = household?.id ?? hhRef ?? hhArg;
      final householdFhirId = household?.fhirId;
      debugPrint('[AddMember] household arg=$hhArg ref=$hhRef '
          '→ local=$localHhId fhir=$householdFhirId');

      // Village hierarchy must stay distinct (same id for village + sub-village
      // breaks fhir-mapper). SK GPS is stamped separately via [LocationService].
      var villageId = household?.villageId ?? widget.existingVillageId ?? '';
      var villageName = household?.village ?? widget.existingVillageName ?? '';
      var subVillageId =
          household?.subVillageId ?? widget.existingSubVillageId ?? '';
      var subVillageName =
          household?.subVillageName ?? widget.existingSubVillageName ?? '';

      // Village lists from memory or disk first: saving a member must not
      // wait on a request. Only when there is no copy at all and a village
      // has to be looked up, try the network briefly (offline fails fast or
      // times out) rather than saving an empty village.
      await hierarchy.loadCachedOnly();
      if ((subVillageId.isEmpty || villageId.isEmpty) &&
          hierarchy.ssWorkers == null &&
          hierarchy.subVillages == null) {
        await hierarchy
            .prefetch()
            .timeout(const Duration(seconds: 10), onTimeout: () {});
      }

      // Households enrolled before v37 have no sub-village of their own, and a
      // NID-scan entry can arrive with neither — fall back to the worker's
      // hierarchy, then derive the missing level from the one we do have.
      if (subVillageId.isEmpty || villageId.isEmpty) {
        final subs = <SubVillageRef>[
          ...(hierarchy.ssWorkers ?? []).expand((s) => s.subVillages),
          ...(hierarchy.subVillages ?? const <SubVillageRef>[]),
        ];
        SubVillageRef? match;
        if (subVillageId.isNotEmpty) {
          match = subs.where((s) => s.id == subVillageId).firstOrNull;
        }
        // A pre-v37 household stored the sub-village in `village_id`.
        match ??= villageId.isNotEmpty
            ? subs.where((s) => s.id == villageId).firstOrNull
            : null;
        match ??= subs.firstOrNull;
        if (match != null) {
          subVillageId = match.id;
          subVillageName = match.name;
          final parentId = match.villageId ?? '';
          if (parentId.isNotEmpty && parentId != subVillageId) {
            villageId = parentId;
            villageName = (hierarchy.villages ?? const <VillageRef>[])
                    .where((v) => v.id == parentId)
                    .firstOrNull
                    ?.name ??
                villageName;
          }
        }
      }
      // Names come from the worker's village list by id (what Spice joins
      // from VillageEntity / SubVillageEntity). The household row can hold no
      // names — the server never returns them — and the screen's fallback is
      // a display name, which for a household is its sub-village.
      final names = VillageNames.fromHierarchy(hierarchy);
      villageName = names.village(villageId) ?? villageName;
      subVillageName = names.subVillage(subVillageId) ?? subVillageName;
      debugPrint('[AddMember] village=$villageId/$villageName '
          'subVillage=$subVillageId/$subVillageName');

      final skLocation = await LocationService.getCurrentPosition();

      // Patients (and assessment scoping) key off the finest level available.
      final canonicalVillageId =
          subVillageId.isNotEmpty ? subVillageId : villageId;
      final canonicalVillageName =
          subVillageName.isNotEmpty ? subVillageName : villageName;

      final ids = EnrollmentOptionIds.fromFormConfig();
      final registrar = HouseholdWireBuilder.registrarFor(userId);
      final memberLocalId = await memberDao.insertLocal(
        HouseholdMemberEntity(
          id: '0',
          householdId: localHhId,
          householdFhirId: householdFhirId,
          householdReferenceId: localHhId,
          name: member.name,
          // Stored as field_library.json option ids — what every push sends.
          gender: ids.gender(member.gender),
          dob: member.dateOfBirth,
          phone: member.mobileNumber,
          phoneNumberCategory: ids.phoneNumberCategory(member.phoneNumberCategory),
          nationalId: member.idNumber,
          idType: ids.idType(member.idType),
          villageId: villageId.isEmpty ? null : villageId,
          villageName: villageName.isEmpty ? null : villageName,
          subVillageId: subVillageId.isEmpty ? null : subVillageId,
          subVillageName: subVillageName.isEmpty ? null : subVillageName,
          shasthyaShebikaId: household?.shasthyaShebikaId,
          // The registering SK, stored so later pushes keep the registrar.
          shasthyaKormiId: registrar.id,
          createdBySpiceUserId: registrar.id,
          createdByRoleName: registrar.role,
          maritalStatus: ids.maritalStatus(member.maritalStatus),
          disability: ids.disability(member.disabilityStatus),
          qrCode: member.qrCode,
          guardianId: member.guardianId,
          guardianFhirId: member.guardianFhirId,
          isHouseholdHead: false,
          isActive: true,
          isPregnant: false,
          latitude: skLocation.latitude,
          longitude: skLocation.longitude,
          createdAt: nowMs,
          updatedAt: nowMs,
          syncStatus: 'NotSynced',
        ),
      );
      await memberDao.setReferenceId(memberLocalId);

      await patientDao.upsertMany([
        Patient(
          id: memberLocalId,
          name: member.name,
          gender: member.gender,
          dob: member.dateOfBirth,
          phone: member.mobileNumber,
          nationalId: member.idNumber,
          villageId: canonicalVillageId,
          villageName: canonicalVillageName,
          householdId: localHhId,
          isActive: true,
          updatedAt: nowMs,
          rawJson: jsonEncode({
            'id': memberLocalId,
            'name': member.name,
            'gender': member.gender,
            'dateOfBirth': member.dateOfBirth,
            'phoneNumber': member.mobileNumber,
            'nationalId': member.idNumber,
            'villageId': canonicalVillageId,
            'houseHoldId': localHhId,
            'isActive': true,
          }),
        ),
      ]);
      debugPrint('[AddMember] standalone saved localId=$memberLocalId');
      // Raise the household's member / disability counts to the live roster
      // and queue the household, so the server's noOfPeople follows (Spice
      // HouseholdMemberRepository: updateHeadCountIfUnderCounted). Household
      // cards read households.member_count, so this also refreshes them.
      await hhDao.queueUndercountedHouseholds(householdId: localHhId);
      bumpRosterRevision();

      // The member is safely on disk, so the save is already done as far as the
      // health worker is concerned — push in the background rather than making
      // them wait on (or fail because of) the network. Anything left NotSynced
      // is picked up by Offline Sync and by the reconnect trigger.
      //
      // Only push at all when the household exists server-side: otherwise the
      // create would carry a local PK as `householdId` and orphan the member,
      // so we leave it for Offline Sync, which posts household and members
      // together.
      if (householdFhirId != null && householdFhirId.isNotEmpty) {
        unawaited(
          pushMemberInBackground(
            repo: repo,
            memberDao: memberDao,
            memberLocalId: memberLocalId,
            householdFhirId: householdFhirId,
            userId: userId,
            userFhirId: userFhirId,
            organizationId: orgId,
            deviceId: deviceId,
            hierarchy: hierarchy,
            onPushed: () => sync.warmSync(trigger: AnalyticsValue.auto),
          ),
        );
      } else {
        debugPrint('[AddMember] household $localHhId has no fhir_id yet — '
            'member queued for Offline Sync');
      }

      _gaMemberAdded();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(EnrollmentStrings.memberAddedSuccess)),
      );
      // Pop back to the caller (household detail / select-household) so it can
      // re-read the roster it is showing. `go` would rebuild the whole branch
      // and can leave an older, already-queried list instance on screen — the
      // new member then stays invisible until the app is restarted.
      if (context.canPop()) {
        context.pop(true);
      } else {
        context.go('/patients/households');
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(EnrollmentStrings.memberAddFailed(e)),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  /// Saves a new external member (LEAP-307): no household, its own SS and
  /// Village, the SK's GPS, as Spice's registerMember(householdId = null).
  /// Offline Sync posts it with the other standalone members.
  Future<void> _submitExternal(HouseholdMember member) async {
    setState(() => _submitting = true);
    try {
      final memberDao = context.read<MemberDao>();
      final patientDao = context.read<PatientDao>();
      final push = context.read<OfflinePushService>();
      final hierarchy = context.read<UserHierarchyService>();
      final userId = await context.read<AuthRepository>().userId() ?? 0;
      final location = _externalLocation(hierarchy);
      final villageId = location.villageId ?? '';
      final villageName = location.villageName ?? '';
      final subVillageId = location.subVillageId ?? '';
      final subVillageName = location.subVillageName ?? '';
      final skLocation = await LocationService.getCurrentPosition();
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final ids = EnrollmentOptionIds.fromFormConfig();
      final registrar = HouseholdWireBuilder.registrarFor(userId);

      final memberLocalId = await memberDao.insertLocal(
        HouseholdMemberEntity(
          id: '0',
          name: member.name,
          gender: ids.gender(member.gender),
          dob: member.dateOfBirth,
          phone: member.mobileNumber,
          nationalId: member.idNumber,
          idType: ids.idType(member.idType),
          villageId: villageId.isEmpty ? null : villageId,
          villageName: villageName.isEmpty ? null : villageName,
          subVillageId: subVillageId.isEmpty ? null : subVillageId,
          subVillageName: subVillageName.isEmpty ? null : subVillageName,
          shasthyaShebikaId: _ssWorker?.id,
          shasthyaKormiId: registrar.id,
          createdBySpiceUserId: registrar.id,
          createdByRoleName: registrar.role,
          maritalStatus: ids.maritalStatus(member.maritalStatus),
          disability: ids.disability(member.disabilityStatus),
          qrCode: member.qrCode,
          isHouseholdHead: false,
          isActive: true,
          isPregnant: false,
          latitude: skLocation.latitude,
          longitude: skLocation.longitude,
          createdAt: nowMs,
          updatedAt: nowMs,
          syncStatus: 'NotSynced',
        ),
      );
      await memberDao.setReferenceId(memberLocalId);

      // Patients key off the finest level available, as for other members.
      final patientVillageId =
          subVillageId.isNotEmpty ? subVillageId : villageId;
      final patientVillageName =
          subVillageName.isNotEmpty ? subVillageName : villageName;
      await patientDao.upsertMany([
        Patient(
          id: memberLocalId,
          name: member.name,
          gender: member.gender,
          dob: member.dateOfBirth,
          phone: member.mobileNumber,
          nationalId: member.idNumber,
          villageId: patientVillageId,
          villageName: patientVillageName,
          isActive: true,
          updatedAt: nowMs,
          rawJson: jsonEncode({
            'id': memberLocalId,
            'name': member.name,
            'gender': member.gender,
            'dateOfBirth': member.dateOfBirth,
            'phoneNumber': member.mobileNumber,
            'nationalId': member.idNumber,
            'villageId': patientVillageId,
            'isActive': true,
          }),
        ),
      ]);
      debugPrint('[AddMember] external saved localId=$memberLocalId');
      bumpRosterRevision();
      // Saved on the phone: push now in the background, and Offline Sync
      // retries whatever this cannot send.
      if (!OfflinePushService.isPushInFlight) {
        unawaited(push.pushAll(syncMode: 'ManualSync'));
      }

      _gaMemberAdded();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(EnrollmentStrings.memberAddedSuccess)),
      );
      context.pop(true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(EnrollmentStrings.memberAddFailed(e)),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  /// The picked Village and its Union, ids and names, as an external
  /// member saves them; blank values are null.
  ({
    String? villageId,
    String? villageName,
    String? subVillageId,
    String? subVillageName,
  }) _externalLocation(UserHierarchyService hierarchy) {
    final location = householdLocationFields(_subVillage, _union);
    final names = VillageNames.fromHierarchy(hierarchy);
    final villageId = location.villageId ?? '';
    final subVillageId = location.subVillageId;
    String? orNull(String? v) => (v?.trim() ?? '').isEmpty ? null : v;
    return (
      villageId: orNull(villageId),
      villageName: orNull(names.village(villageId) ?? location.villageName),
      subVillageId: orNull(subVillageId),
      subVillageName:
          orNull(names.subVillage(subVillageId) ?? location.subVillageName),
    );
  }

  /// SS and Village for an external member, as Create Household asks them.
  /// On edit a saved value is shown locked (Spice).
  List<Widget> _externalLocationFields() {
    final hierarchy = context.watch<UserHierarchyService>();
    final ssWorkers = hierarchy.ssWorkers ?? const <SsWorker>[];
    final villages = householdVillageOptions(
      _ssWorker,
      hierarchy.subVillages ?? const [],
    );
    // A saved SS that isn't in this SK's list has no name to show.
    final ssName = _ssWorker?.name ?? (_ssLocked ? '—' : null);
    final villageName = _subVillage?.name ??
        (_villageLocked ? _editing!.subVillageName : null);
    return [
      SizedBox(key: _key('ssWorker'), height: 0),
      EnrollmentDropdown(
        label: EnrollmentStrings.healthWorkerLabel,
        options: _ssLocked
            ? [?ssName]
            : ssWorkers.map((s) => s.name).toList(),
        value: ssName,
        enabled: !_ssLocked,
        onChanged: (name) {
          final ss = ssWorkers.where((s) => s.name == name).firstOrNull;
          setState(() {
            // As Create Household: a new SS clears the village, unless that
            // SS has only one.
            if (ss?.id != _ssWorker?.id && !_villageLocked) {
              final options = householdVillageOptions(
                ss,
                hierarchy.subVillages ?? const [],
              );
              _selectVillage(
                options.length == 1 ? options.first : null,
                hierarchy,
              );
            }
            _ssWorker = ss;
            _fieldErrors.remove('ssWorker');
          });
        },
        hint: EnrollmentStrings.healthWorkerHint,
        isRequired: true,
        errorText: _fieldErrors['ssWorker'],
      ),
      const SizedBox(height: 14),
      SizedBox(key: _key('subVillage'), height: 0),
      EnrollmentDropdown(
        label: EnrollmentStrings.subVillageLabel,
        options: _villageLocked
            ? [?villageName]
            : villages.map((v) => v.name).toList(),
        value: villageName,
        enabled: !_villageLocked,
        onChanged: (name) => setState(() {
          _selectVillage(
            villages.where((v) => v.name == name).firstOrNull,
            hierarchy,
          );
        }),
        hint: EnrollmentStrings.subVillageHint,
        isRequired: true,
        errorText: _fieldErrors['subVillage'],
      ),
      const SizedBox(height: 20),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<EnrollmentController>(
      builder: (context, controller, child) {
        final householdLabel = widget.isStandalone
            ? _headerHouseholdLabel
            : _possessiveHouseholdLabel(
                headName: controller.householdHead?.name,
              );
        final phoneRaw = widget.isStandalone
            ? _headerPhoneRaw
            : controller.householdHead?.mobileNumber?.trim() ?? '';

        return Scaffold(
          backgroundColor: AppColors.pageBackground,
          appBar: AppBar(
            backgroundColor: AppColors.navy,
            elevation: 0,
            leading: IconButton(
              icon: const Icon(Icons.arrow_back, color: Colors.white),
              onPressed: () => Navigator.of(context).pop(),
            ),
            title: Text(
              widget.isEdit
                  ? MemberEditStrings.title
                  : widget.external
                      ? EnrollmentStrings.addExternalMemberAppBar
                      : EnrollmentStrings.addMemberAppBar,
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
          ),
          body: SafeArea(
            child: Stack(
              children: [
                ListView(
                  // Keep every row built: a lazy ListView drops rows scrolled far
                  // away, so an error anchor near the top (e.g. the ID number) had
                  // no context and Save didn't scroll to it (LEAP-297).
                  scrollCacheExtent: const ScrollCacheExtent.pixels(20000),
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.h5xl,
                    AppSpacing.h5xl,
                    AppSpacing.h5xl,
                    AppSpacing.stickyBarClearance,
                  ),
                  children: [
                    if (householdLabel.isNotEmpty || phoneRaw.isNotEmpty)
                      _HouseholdContextBanner(
                        householdLabel: householdLabel,
                        phoneNumber: phoneRaw,
                      ),
                    if (_isExternal) ..._externalLocationFields(),
                    // ── Q1: Name — hidden when NID scanned (card has it) ──
                    if (!_nidScanned) ...[
                      SizedBox(key: _key('name'), height: 0),
                      _QuestionLabel(
                        number: 'Q1',
                        text: EnrollmentStrings.memberNameLabel,
                      ),
                      const SizedBox(height: 10),
                      EnrollmentInputField(
                        key: const ValueKey('add-member-name'),
                        label: EnrollmentStrings.memberNameLabel,
                        hint: EnrollmentStrings.memberNameHint,
                        controller: _nameCtrl,
                        isRequired: true,
                        onChanged: (_) => _clearError('name'),
                        errorText: _fieldErrors['name'],
                      ),
                      const SizedBox(height: 20),
                    ],

                    // ── Q2: ID Type ────────────────────────────────────────
                    _QuestionLabel(
                      number: 'Q2',
                      text: EnrollmentStrings.idTypeLabel,
                    ),
                    const SizedBox(height: 10),
                    SizedBox(key: _key('idType'), height: 0),
                    EnrollmentSegmentedButtons(
                      label: EnrollmentStrings.idTypeLabel,
                      options: EnrollmentStrings.idTypesV2,
                      selectedValue: _idType,
                      optionLabel: EnrollmentStrings.optionDisplay,
                      allowDeselect: false,
                      isRequired: true,
                      errorText: _fieldErrors['idType'],
                      onChanged: (v) => setState(() {
                        _idType = v;
                        _fieldErrors.remove('idType');
                        _fieldErrors.remove('idNumber');
                        if (_idType != EnrollmentIdNumber.nationalId) {
                          if (_nidScanned) _gaScanCleared = true;
                          _nidScanned = false;
                          _brnCtrl.clear();
                          _undoMatch();
                        }
                      }),
                    ),
                    const SizedBox(height: 14),

                    // NID scan purple CTA — shown only for National ID, and
                    // not on edit (a scan refills name, DOB and gender).
                    if (_idType == EnrollmentIdNumber.nationalId) ...[
                    if (!widget.isEdit)
                    Material(
                      borderRadius: BorderRadius.circular(AppRadius.patRow),
                      child: InkWell(
                        onTap: _scanNid,
                        borderRadius: BorderRadius.circular(AppRadius.patRow),
                        child: Ink(
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(
                              colors: [
                                AppColors.aiPurple,
                                AppColors.aiPurpleLight,
                              ],
                              begin: Alignment.centerLeft,
                              end: Alignment.centerRight,
                            ),
                            borderRadius: BorderRadius.circular(AppRadius.patRow),
                          ),
                          child: SizedBox(
                            height: 52,
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                ...[
                                  const Icon(
                                    Icons.qr_code_scanner,
                                    color: Colors.white,
                                    size: 20,
                                  ),
                                  const SizedBox(width: 10),
                                  Text(
                                    EnrollmentStrings.nidScanButtonLabel,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),

                    // Manual entry for SKs who cannot scan (damaged card, no
                    // camera light); the scanned card below carries the same
                    // controller once a scan succeeds.
                    if (!_nidScanned) ...[
                      const SizedBox(height: 14),
                      SizedBox(key: _key('idNumber'), height: 0),
                      EnrollmentInputField(
                        key: const ValueKey('add-member-id-manual'),
                        label: EnrollmentIdNumber.label(_idType),
                        hint: EnrollmentIdNumber.hint(_idType),
                        controller: _brnCtrl,
                        isRequired: true,
                        keyboardType: EnrollmentIdNumber.keyboard(_idType),
                        inputFormatters: EnrollmentIdNumber.formatters(_idType),
                        onChanged: (value) {
                          _clearError('idNumber');
                          _onIdNumberChanged(value);
                        },
                        errorText: _fieldErrors['idNumber'],
                      ),
                      _viewDuplicateLink(),
                    ],

                    // NID scan editable card — shown when scan succeeded so SK
                    // can correct OCR errors without rescanning.
                    if (_nidScanned) ...[
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        decoration: BoxDecoration(
                          color: AppColors.tbSurface,
                          border: Border.all(color: AppColors.statusSuccessBorder),
                          borderRadius: BorderRadius.circular(AppRadius.field),
                        ),
                        padding: const EdgeInsets.all(AppSpacing.xl),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Icon(Icons.auto_awesome, size: 14, color: AppColors.statusSuccessAction),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    EnrollmentStrings.nidScannedHint,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.statusSuccessActionDark,
                                    ),
                                  ),
                                ),
                                GestureDetector(
                                  onTap: () => setState(() {
                                    _gaScanCleared = true;
                                    _nidScanned = false;
                                    _brnCtrl.clear();
                                    _undoMatch();
                                  }),
                                  child: Text(
                                    EnrollmentStrings.clearNidScan,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.statusCritical,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            SizedBox(key: _key('idNumber'), height: 0),
                            EnrollmentInputField(
                              key: const ValueKey('add-member-id-scanned'),
                              label: EnrollmentStrings.nidNumberLabel,
                              hint: EnrollmentStrings.nidNumberHint,
                              controller: _brnCtrl,
                              keyboardType:
                                  EnrollmentIdNumber.keyboard(_idType),
                              inputFormatters:
                                  EnrollmentIdNumber.formatters(_idType),
                              onChanged: (value) {
                                _clearError('idNumber');
                                _onIdNumberChanged(value);
                              },
                              errorText: _fieldErrors['idNumber'],
                            ),
                            _viewDuplicateLink(),
                            const SizedBox(height: 10),
                            EnrollmentInputField(
                              key: const ValueKey('add-member-name-scanned'),
                              label: EnrollmentStrings.memberNameLabel,
                              hint: EnrollmentStrings.memberNameHint,
                              controller: _nameCtrl,
                              isRequired: true,
                              onChanged: (_) => _clearError('name'),
                              errorText: _fieldErrors['name'],
                            ),
                            const SizedBox(height: 10),
                            GestureDetector(
                              onTap: _selectDate,
                              child: AbsorbPointer(
                                child: EnrollmentInputField(
                                  key: const ValueKey('add-member-dob-scanned'),
                                  label: EnrollmentStrings.dateOfBirthLabel,
                                  hint: EnrollmentStrings.dateOfBirthHint,
                                  controller: _dobCtrl,
                                  readOnly: true,
                                  isRequired: true,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],

                    // Existing-registration de-duplication banner
                    if (_existingPatient != null) ...[
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.xl,
                          vertical: AppSpacing.lg,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.childSurface,
                          border: Border.all(color: AppColors.infoAccent),
                          borderRadius: BorderRadius.circular(AppRadius.field),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(
                              Icons.badge_outlined,
                              size: 16,
                              color: AppColors.infoAccentDark,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment:
                                    CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    EnrollmentStrings.existingPatientFound(
                                      _existingPatient?.name ?? '',
                                    ),
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: AppColors.infoAccentDark,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    EnrollmentStrings.existingPatientHint,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: AppColors.infoAccentDark,
                                    ),
                                  ),
                                  if (_bannerMember != null)
                                    TextButton.icon(
                                      key: const Key('bannerViewMember'),
                                      style: TextButton.styleFrom(
                                        padding: EdgeInsets.zero,
                                        visualDensity: VisualDensity.compact,
                                      ),
                                      onPressed: () => openMemberFromEnrollment(
                                        context,
                                        _bannerMember!,
                                      ),
                                      icon: const Icon(
                                        Icons.person_search_outlined,
                                        size: 16,
                                      ),
                                      label: Text(
                                        EnrollmentStrings.duplicateViewMember,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    ], // end National ID section

                    // BRN field — shown only when ID type is BRN
                    if (_idType == EnrollmentIdNumber.brn) ...[
                      SizedBox(key: _key('idNumber'), height: 0),
                      EnrollmentInputField(
                        key: const ValueKey('add-member-brn'),
                        label: EnrollmentStrings.brnFieldLabel,
                        hint: EnrollmentStrings.brnNumberHint,
                        controller: _brnCtrl,
                        isRequired: true,
                        onChanged: (_) => _clearError('idNumber'),
                        errorText: _fieldErrors['idNumber'],
                      ),
                      _viewDuplicateLink(),
                      const SizedBox(height: 8),
                    ],
                    const SizedBox(height: 20),

                    // ── Q3: Mobile number category ─────────────────────────
                    // Not for an external member: Spice's external form has
                    // none, and its "Head of household" has no head here.
                    if (!_isExternal) ...[
                      SizedBox(key: _key('phoneCategory'), height: 0),
                      _QuestionLabel(
                        number: 'Q3',
                        text: EnrollmentStrings.phoneCategoryLabel,
                      ),
                      const SizedBox(height: 10),
                      EnrollmentDropdown(
                        label: EnrollmentStrings.phoneCategoryLabel,
                        options: EnrollmentStrings.phoneCategoryOptions,
                        value: _phoneCategory,
                        optionLabel: EnrollmentStrings.optionDisplay,
                        onChanged: _onPhoneCategoryChanged,
                        hint: EnrollmentStrings.phoneCategoryHint,
                        isRequired: true,
                        errorText: _fieldErrors['phoneCategory'],
                      ),
                      const SizedBox(height: 14),
                    ],

                    SizedBox(key: _key('mobile'), height: 0),
                    _QuestionLabel(
                      number: 'Q4',
                      text: EnrollmentStrings.mobileNumberLabel,
                    ),
                    const SizedBox(height: 10),
                    EnrollmentInputField(
                      key: const ValueKey('add-member-mobile'),
                      label: EnrollmentStrings.mobileNumberLabel,
                      hint: EnrollmentStrings.mobileNumberHint,
                      controller: _mobileCtrl,
                      keyboardType: TextInputType.phone,
                      isRequired: true,
                      validator: (v) => EnrollmentMobileNumber.validate(
                        v,
                        required: true,
                        requiredMessage: CommonStrings.required,
                      ),
                      onChanged: (_) => _clearError('mobile'),
                      errorText: _fieldErrors['mobile'],
                      inputFormatters: EnrollmentMobileNumber.formatters,
                    ),
                    const SizedBox(height: 20),

                    // ── Q5: Date of Birth — hidden when NID scanned (card has it) ──
                    if (!_nidScanned) ...[
                      SizedBox(key: _key('dob'), height: 0),
                      _QuestionLabel(
                        number: 'Q5',
                        text: EnrollmentStrings.dateOfBirthLabel,
                      ),
                      const SizedBox(height: 10),
                      GestureDetector(
                        // Locked on edit, as in Spice.
                        onTap: widget.isEdit
                            ? null
                            : () {
                                _clearError('dob');
                                _selectDate();
                              },
                        child: AbsorbPointer(
                          child: EnrollmentInputField(
                            key: const ValueKey('add-member-dob'),
                            label: EnrollmentStrings.dateOfBirthLabel,
                            hint: EnrollmentStrings.dateOfBirthHint,
                            controller: _dobCtrl,
                            readOnly: true,
                            isRequired: true,
                            errorText: _fieldErrors['dob'],
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        EnrollmentStrings.dobHelperText,
                        style: const TextStyle(
                          fontSize: 10,
                          color: AppColors.textMuted,
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],

                    // Age (always years when typed manually)
                    EnrollmentInputField(
                      key: const ValueKey('add-member-age'),
                      label: EnrollmentStrings.ageLabel,
                      hint: EnrollmentStrings.ageHint,
                      controller: _ageCtrl,
                      readOnly: widget.isEdit,
                      keyboardType: TextInputType.number,
                      labelSuffix: _ageUnit.isNotEmpty
                          ? Text(
                              '($_ageUnit)',
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textMuted,
                              ),
                            )
                          : null,
                      onChanged: (v) => setState(() => _applyAgeYears(v)),
                    ),
                    if (_ageSummary != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        _ageSummary!,
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: AppColors.enrollmentSuccess,
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),

                    // ── Q6: Gender ─────────────────────────────────────────
                    SizedBox(key: _key('gender'), height: 0),
                    _QuestionLabel(
                      number: 'Q6',
                      text: EnrollmentStrings.genderLabel,
                    ),
                    const SizedBox(height: 10),
                    IgnorePointer(
                      // Locked on edit, as in Spice.
                      ignoring: widget.isEdit,
                      child: Opacity(
                        opacity: widget.isEdit ? 0.6 : 1,
                        child: EnrollmentSegmentedButtons(
                          key: const ValueKey('add-member-gender'),
                          label: EnrollmentStrings.genderLabel,
                          options: EnrollmentStrings.gendersMember,
                          selectedValue: _gender,
                          optionLabel: EnrollmentStrings.optionDisplay,
                          onChanged: (v) => setState(() {
                            _gender = v;
                            _fieldErrors.remove('gender');
                          }),
                          isRequired: true,
                          errorText: _fieldErrors['gender'],
                        ),
                      ),
                    ),
                    if (widget.isEdit) ...[
                      const SizedBox(height: 6),
                      Text(
                        MemberEditStrings.lockedHint,
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),

                    // ── Q7: Marital Status — hidden for age < 14 (Spice) ──
                    if (_needsMaritalStatus) ...[
                      SizedBox(key: _key('maritalStatus'), height: 0),
                      _QuestionLabel(
                        number: 'Q7',
                        text: EnrollmentStrings.maritalStatusLabel,
                      ),
                      const SizedBox(height: 10),
                      EnrollmentDropdown(
                        label: EnrollmentStrings.maritalStatusLabel,
                        options: EnrollmentStrings.maritalStatusesV2,
                        value: _maritalStatus,
                        optionLabel: EnrollmentStrings.optionDisplay,
                        onChanged: (v) => setState(() {
                          _maritalStatus = v;
                          _fieldErrors.remove('maritalStatus');
                        }),
                        hint: EnrollmentStrings.maritalStatusHint,
                        isRequired: true,
                        errorText: _fieldErrors['maritalStatus'],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        EnrollmentStrings.maritalStatusInfo,
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppColors.textMuted,
                        ),
                      ),
                      const SizedBox(height: 20),
                    ],

                    // ── Q8: Guardian — Spice: required when age ≤ 2 years ─────
                    // Not for an external member: no household to pick from.
                    if (_needsGuardian && !_isExternal) ...[
                      SizedBox(key: _key('guardian'), height: 0),
                      _QuestionLabel(
                        number: 'Q8',
                        text: EnrollmentStrings.guardianLabel,
                      ),
                      const SizedBox(height: 10),
                      if (widget.isStandalone)
                        EnrollmentDropdown(
                          label: EnrollmentStrings.guardianLabel,
                          options: _guardianDropdownIds,
                          value: _guardianId,
                          optionLabel: _guardianOptionLabel,
                          onChanged: _onGuardianChanged,
                          hint: EnrollmentStrings.guardianHint,
                          isRequired: true,
                          errorText: _fieldErrors['guardian'],
                        )
                      else
                        Consumer<EnrollmentController>(
                          builder: (context, ctrl, _) {
                            // Refresh candidates as pending members are added.
                            final options = _batchGuardianOptions(ctrl);
                            final ids = [
                              ...options.map((o) => o.id),
                              _addGuardianOptionId,
                            ];
                            String labelFor(String id) {
                              if (id == _addGuardianOptionId) {
                                return EnrollmentStrings.addGuardian;
                              }
                              for (final o in options) {
                                if (o.id == id) return o.name;
                              }
                              return id;
                            }

                            return EnrollmentDropdown(
                              label: EnrollmentStrings.guardianLabel,
                              options: ids,
                              value: ids.contains(_guardianId)
                                  ? _guardianId
                                  : null,
                              optionLabel: labelFor,
                              onChanged: (v) async {
                                if (v != _addGuardianOptionId) {
                                  // Keep batch option cache in sync for fhir lookup.
                                  _guardianOptions = options;
                                }
                                await _onGuardianChanged(v);
                              },
                              hint: EnrollmentStrings.guardianHint,
                              isRequired: true,
                              errorText: _fieldErrors['guardian'],
                            );
                          },
                        ),
                      const SizedBox(height: 20),
                    ],

                    // ── Q9: Disability ─────────────────────────────────────
                    SizedBox(key: _key('disability'), height: 0),
                    _QuestionLabel(
                      number: 'Q9',
                      text: EnrollmentStrings.disabilityStatusLabel,
                    ),
                    const SizedBox(height: 10),
                    EnrollmentSegmentedButtons(
                      label: EnrollmentStrings.disabilityStatusLabel,
                      options: EnrollmentStrings.disabilityStatusesV2,
                      selectedValue: _disabilityStatus,
                      optionLabel: EnrollmentStrings.disabilityStatusDisplay,
                      onChanged: (v) => setState(() {
                        _disabilityStatus = v;
                        _fieldErrors.remove('disability');
                      }),
                      isRequired: true,
                      allowDeselect: false,
                      errorText: _fieldErrors['disability'],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      EnrollmentStrings.disabilityMemberInfo,
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.textMuted,
                      ),
                    ),
                    const SizedBox(height: 20),

                    // ── Q10: QR code (EnrollmentFormConfig.qrCodeMandatory) ──
                    _QuestionLabel(
                      number: 'Q10',
                      text: EnrollmentStrings.memberQrLabel,
                    ),
                    const SizedBox(height: 10),
                    MemberQrField(
                      key: _key('qrCode'),
                      qrCode: _qrCode,
                      errorText: _qrError ?? _fieldErrors['qrCode'],
                      scanning: _qrScanning,
                      mandatory: EnrollmentFormConfig.qrCodeMandatory,
                      onScan: () => _scanQr(controller),
                      // Edit follows Spice: a linked card can be replaced
                      // by a new scan but not unlinked.
                      onRemove: widget.isEdit
                          ? null
                          : () => setState(() {
                                _qrCode = null;
                                _qrError = null;
                              }),
                    ),
                    const SizedBox(height: 20),

                    const SizedBox(height: 8),
                  ],
                ),

                // ── Sticky bottom CTA ──────────────────────────────────────
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: EnrollmentStickyBar(
                    label: widget.isEdit
                        ? MemberEditStrings.saveCta
                        : EnrollmentStrings.saveMemberCTA,
                    onPressed: () => _handleSaveMember(controller),
                    loading: _submitting,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Household name + head mobile shown at the top of the form body.
class _HouseholdContextBanner extends StatelessWidget {
  const _HouseholdContextBanner({
    required this.householdLabel,
    required this.phoneNumber,
  });

  final String householdLabel;
  final String phoneNumber;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 20),
      padding: const EdgeInsets.all(AppSpacing.xl),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(AppRadius.field),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (householdLabel.isNotEmpty)
            Text(
              householdLabel,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
          if (phoneNumber.isNotEmpty) ...[
            if (householdLabel.isNotEmpty) const SizedBox(height: 4),
            Text(
              phoneNumber,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: AppColors.textMuted,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Numbered question label prefix (e.g. "Q1 National ID").
class _QuestionLabel extends StatelessWidget {
  const _QuestionLabel({required this.number, required this.text});

  final String number;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: AppColors.navy,
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          child: Text(
            number,
            style: const TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w800,
              color: Colors.white,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          text,
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
      ],
    );
  }
}

/// Form fields a patient lookup match can fill.
typedef _MatchFields = ({
  String name,
  DateTime? dob,
  String? gender,
  String phone,
  String? maritalStatus,
  String? guardianId,
});
