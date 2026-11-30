/// Offline guideline selection, mirroring the server's `guideline_pack.py`
/// (`resolve`, `trimester_checklist`, `pack_summary`) and `service.py`
/// (`_checklist_line`). Pure Dart: no Flutter, no I/O.
library;

import 'guideline_models.dart';

export 'guideline_models.dart' show trimesterOf;

abstract final class GuidelineEngine {
  /// Wire schema version this engine understands.
  static const supportedSchemaVersion = 1;

  /// Leads each checklist line (server `_CHECKLIST_EMOJI`).
  static const checklistEmoji = '🤰';

  /// Normalised wire tag -> programme. DUPLICATES the server's `_ALIASES`;
  /// the wire carries scopes but not aliases, so a server change needs a
  /// matching edit here (the golden file's resolve cases guard it).
  static const _aliases = <String, String>{
    'anc': 'ANC',
    'pwprofile': 'ANC',
    'ncd': 'NCD',
    'pnc': 'PNC',
    'pncmother': 'PNC',
    'pncchild': 'PNC',
    'pncneonatal': 'PNC',
    'pregnancyoutcome': 'PREGNANCY_OUTCOME',
    'pregnancyoutcomes': 'PREGNANCY_OUTCOME',
    'immunization': 'IMMUNIZATION',
    'immunisation': 'IMMUNIZATION',
    'epi': 'IMMUNIZATION',
    'childimmunization': 'IMMUNIZATION',
    'childimmunisation': 'IMMUNIZATION',
  };

  /// Normalised tags whose pack entry narrows the pack (a `scopes` key).
  /// DUPLICATES the server's `_SCOPES` keys: a tag in this set must never be
  /// read as "the whole pack" just because the pack's scope data is absent.
  static const _scopedKeys = {'pwprofile'};

  static final _nonAlphanumeric = RegExp('[^a-z0-9]');

  static String _normalise(String tag) =>
      tag.toLowerCase().replaceAll(_nonAlphanumeric, '');

  /// The programme a wire [tag] belongs to, or null when it is unknown.
  static String? programmeOf(String tag) => _aliases[_normalise(tag)];

  /// True when [tag] only ever loads part of its programme's pack.
  static bool isScopedTag(String tag) => _scopedKeys.contains(_normalise(tag));

  /// The pack a visit is grounded in: narrowed to [scope] (null = whole pack),
  /// then to the stage at [weeks]. The server injects exactly this pack.
  static GuidelinePack forVisit(
    GuidelinePack pack,
    Set<String>? scope,
    int? weeks,
  ) =>
      (scope == null ? pack : pack.scopedTo(scope)).forGestation(weeks);

  /// The approved Bangla of [pointer] when [bangla] is asked for and it has
  /// one, otherwise its English text (never an unreviewed translation).
  static String pointerText(GuidelinePointer pointer, bool bangla) {
    final bn = pointer.bn;
    return bangla && bn != null && bn.isNotEmpty ? bn : pointer.text;
  }

  /// Wire tags -> `{programme: allowed pointer ids, or null for the whole
  /// pack}`, in first-seen order. Scopes come from the wire `scopes` of
  /// [packs], keyed by programme.
  ///
  /// An unscoped tag wins outright; two scoped tags union. Unrecognised tags
  /// are dropped.
  static Map<String, Set<String>?> resolve(
    Iterable<String> tags,
    Map<String, GuidelinePack> packs,
  ) {
    final out = <String, Set<String>?>{};
    for (final tag in tags) {
      final key = _normalise(tag);
      final programme = _aliases[key];
      if (programme == null) continue;
      final ids = packs[programme]?.scopes[key.toUpperCase()];
      final scope = ids == null ? null : Set<String>.of(ids);
      if (!out.containsKey(programme)) {
        out[programme] = scope;
      } else if (scope == null || out[programme] == null) {
        out[programme] = null;
      } else {
        out[programme] = {...out[programme]!, ...scope};
      }
    }
    return out;
  }

  /// Stage-tagged pointers that apply at [weeks], in document order. Empty
  /// when the stage is unknown.
  static List<GuidelinePointer> trimesterChecklist(
    Iterable<GuidelinePack> packs,
    int? weeks,
  ) {
    if (trimesterOf(weeks) == null) return const [];
    return [
      for (final pack in packs)
        for (final p in pack.pointers)
          if (p.isStaged && p.appliesAt(weeks)) p,
    ];
  }

  /// Programme, version and counts per pack, stamped on the response.
  static List<Map<String, Object>> packSummary(Iterable<GuidelinePack> packs) =>
      [
        for (final p in packs)
          {
            'programme': p.programme,
            'packVersion': p.packVersion,
            'pointerCount': p.pointers.length,
            'fullPointerCount': p.fullPointerCount,
            'packHash': p.packHash,
          },
      ];

  /// A checklist pointer as one line, in approved Bangla when asked and
  /// available, else the English text.
  static String checklistLine(GuidelinePointer pointer, bool bangla) {
    return '$checklistEmoji ${pointerText(pointer, bangla)}';
  }
}
