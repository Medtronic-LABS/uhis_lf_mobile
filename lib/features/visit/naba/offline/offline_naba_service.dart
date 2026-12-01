import '../../../../core/clinical/guidelines/guideline_engine.dart';
import '../../../../core/clinical/guidelines/guideline_models.dart';
import '../../../../core/debug/console_log.dart';
import '../guidelines/guideline_pack_repository.dart';
import '../naba_models.dart';
import 'anc_offline_naba_composer.dart';
import 'anc_offline_section.dart';
import 'programme_pointer_selector.dart';

/// An offline plan: the finished ANC [response] and the [ancSection] it was
/// built from, which the mixed-plan merger reuses.
class OfflineNabaResult {
  const OfflineNabaResult(this.response, this.ancSection);

  final NabaResponse response;
  final AncOfflineSection ancSection;
}

/// Composes a NABA care plan on the device from the stored guideline packs.
///
/// Returns null when there is no usable pack or no supported programme, so
/// the caller falls back to the rule-based plan. Phase 1 supports ANC only.
class OfflineNabaService {
  OfflineNabaService(
    this._packs,
    this._selectors,
    this._composer, {
    void Function(String message)? log,
  }) : _log = log ?? ConsoleLog.warn;

  final GuidelinePackRepository _packs;
  final List<ProgrammePointerSelector> _selectors;
  final AncOfflineNabaComposer _composer;
  final void Function(String) _log;

  static const _anc = 'ANC';

  Future<OfflineNabaResult?> generate(NabaRequest req) async {
    final packs = <String, GuidelinePack>{};
    for (final selector in _selectors) {
      final pack = await _packs.packFor(selector.programme);
      if (pack != null) packs[selector.programme] = pack;
    }
    if (packs.isEmpty) return null;

    final tags = [
      ...req.activeProgrammes,
      for (final a in req.assessments) a.assessmentType,
    ];
    final resolved = GuidelineEngine.resolve(tags, packs);
    final weeks = req.gestationalWeeks;

    for (final selector in _selectors) {
      final programme = selector.programme;
      final pack = packs[programme];
      if (pack == null || !resolved.containsKey(programme)) continue;
      final scope = resolved[programme];
      if (scope == null && _onlyScopedTags(tags, programme)) {
        // Every tag for this programme narrows the pack, but the pack carries
        // no scope for it: never read that as "the whole pack".
        _log('[OfflineNaba] $programme: scope data missing, skipped');
        continue;
      }
      if (scope != null) {
        _logMissing(programme, pack.missingIds(scope));
      }
      final selection = selector.select(req, pack);
      _logMissing(programme, selection.missingIds);
      if (programme != _anc) continue;
      final section = _composer.buildSection(
        req,
        pack: pack,
        selection: selection,
      );
      return OfflineNabaResult(
        _composer.compose(
          req,
          pack: pack,
          visitPack: GuidelineEngine.forVisit(pack, scope, weeks),
          selection: selection,
          section: section,
        ),
        section,
      );
    }
    return null;
  }

  static bool _onlyScopedTags(List<String> tags, String programme) {
    final own = tags.where((t) => GuidelineEngine.programmeOf(t) == programme);
    return own.isNotEmpty && own.every(GuidelineEngine.isScopedTag);
  }

  void _logMissing(String programme, Set<String> ids) {
    if (ids.isEmpty) return;
    final sorted = ids.toList()..sort();
    _log(
      '[OfflineNaba] $programme: ids missing from the pack: ${sorted.join(', ')}',
    );
  }
}
