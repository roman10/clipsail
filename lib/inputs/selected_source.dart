import '../media/media_info.dart';
import 'input_store.dart';

/// A receipt-verified private copy paired with its inspected stream metadata.
class SelectedSource {
  const SelectedSource(this.input, this.media);
  final StagedInput input;
  final MediaInfo media;
}
