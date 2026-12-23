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
    final save = block.startVote('up');
    expect((block.blocked, block.vote, block.savingVote), (false, 'up', true));

    block.endVote(save, saved: false);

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

  // A down vote still saving when the sheet submits a second one.
  for (final newerFirst in [false, true]) {
    final order = newerFirst ? 'the newer finishes first' : 'in tap order';
    for (final (older, newer) in [
      (true, true),
      (true, false),
      (false, true),
      (false, false),
    ]) {
      test('two saves, $order, older saved $older, newer saved $newer', () {
        final down = block.startVote('down');
        final up = block.startVote('up');
        final first = newerFirst ? (up, newer) : (down, older);
        final second = newerFirst ? (down, older) : (up, newer);

        block.endVote(first.$1, saved: first.$2);
        expect(block.savingVote, isTrue);
        if (!newerFirst) expect(block.vote, 'up');
        block.endVote(second.$1, saved: second.$2);

        expect(block.vote, newer ? 'up' : (older ? 'down' : null));
        expect((block.blocked, block.savingVote), (false, false));
      });
    }
  }

  test('a failed save restores the last saved vote and reasons', () {
    block.endVote(block.startVote('down', reasons: ['too_long']), saved: true);

    block.endVote(block.startVote('up'), saved: false);

    expect(block.vote, 'down');
    expect(block.reasons, ['too_long']);
    expect(block.blocked, isFalse);
  });

  test('a failed save restores a vote stored before this screen', () {
    block.restoreVote('down', reasons: ['other']);

    block.endVote(block.startVote('up'), saved: false);

    expect(block.vote, 'down');
    expect(block.reasons, ['other']);
  });

  test('reasons that failed to save are not shown as kept', () {
    final first = block.startVote('down', reasons: ['other']);
    final second = block.startVote('down');

    block
      ..endVote(first, saved: false)
      ..endVote(second, saved: true);

    expect(block.vote, 'down');
    expect(block.reasons, null);
  });
}
