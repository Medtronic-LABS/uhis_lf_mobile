import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/features/visit/rating/counselling_rating_block.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late CounsellingRatingBlock block;
  late int notified;

  setUp(() {
    notified = 0;
    block = CounsellingRatingBlock()
      ..setDue(true)
      ..setShown(true)
      ..addListener(() => notified++);
  });

  test('thumbs leaving the screen release the block', () {
    expect(block.blocked, isTrue);

    block.setShown(false);

    expect(block.blocked, isFalse);
    expect(notified, 1);
  });

  test('nothing changes or notifies after dispose', () {
    block.dispose();

    block
      ..setShown(false)
      ..markRated();

    expect(notified, 0);
  });
}
