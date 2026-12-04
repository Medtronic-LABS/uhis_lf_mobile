import '../naba_models.dart';
import 'anc_offline_section.dart';

/// An offline plan: the finished ANC [response] and the [ancSection] it was
/// built from, which the mixed-plan merger reuses.
class OfflineNabaResult {
  const OfflineNabaResult(this.response, this.ancSection);

  final NabaResponse response;
  final AncOfflineSection ancSection;
}
