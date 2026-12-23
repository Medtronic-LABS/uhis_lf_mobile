import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/features/visit/rating/counselling_rating_block.dart';

const _target = (message: 'Message', visitUuid: 'v1', patientId: 'p1');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late CounsellingRatingBlock block;
  late int notified;

  setUp(() {
    notified = 0;
    block = CounsellingRatingBlock()
      ..setDue(true)
      ..setShown(_target)
      ..addListener(() => notified++);
  });

  test('thumbs leaving the screen release the block', () {
    expect(block.blocked, isTrue);

    block.setShown(null);

    expect(block.blocked, isFalse);
    expect(notified, 1);
  });

  test('a vote releases the block and stays released when storing fails', () {
    block.startVote('up');
    expect((block.blocked, block.vote, block.savingVote), (false, 'up', true));

    block.endVote(saved: false);

    expect((block.blocked, block.vote, block.savingVote), (false, null, false));
  });

  test('a stored vote does not replace one just tapped', () {
    block
      ..startVote('up')
      ..restoreVote('down');

    expect(block.vote, 'up');
  });

  test('nothing changes or notifies after dispose', () {
    block.dispose();

    block
      ..setShown(null)
      ..startVote('up');

    expect(notified, 0);
  });
}
