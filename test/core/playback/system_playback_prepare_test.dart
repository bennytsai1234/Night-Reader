import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/playback/system_playback.dart';

/// 記下被暫停幾次的一方。
class _Owner extends Fake implements PlaybackOwner {
  int pauses = 0;

  @override
  void onPause() => pauses++;
}

void main() {
  late SystemPlayback playback;
  late _Owner loading;
  late _Owner other;

  setUp(() {
    playback = SystemPlayback();
    loading = _Owner();
    other = _Owner();
  });

  void show(
    PlaybackOwner owner, {
    bool playing = true,
    bool buffering = false,
    String id = '1',
  }) => playback.show(
    owner,
    item: NowPlaying(id: id, title: '第 $id 章', bookName: '長夜', author: ''),
    playing: playing,
    controls: const {},
    buffering: buffering,
  );

  test('一方還在載入時另一方開始播：載入中的收到暫停', () {
    playback.prepare(loading);
    // 開音訊時還沒播，仍算在載入。
    show(loading, playing: false, buffering: true);
    show(other);
    expect(loading.pauses, 1);
    expect(other.pauses, 0);
  });

  test('原本就在播的一方換章：不擋載入中的那一方，載好後接手', () {
    show(other);
    playback.prepare(loading);
    show(other, id: '2');
    expect(loading.pauses, 0);
    show(loading);
    expect(other.pauses, 1);
    expect(loading.pauses, 0);
  });

  test('原本暫停的一方在別人載入時按繼續：載入中的收到暫停', () {
    show(other);
    show(other, playing: false);
    playback.prepare(loading);
    show(other);
    expect(loading.pauses, 1);
  });

  test('載好停著、或收掉之後，另一方開始播不再通知它', () {
    playback.prepare(loading);
    show(loading, playing: false);
    show(other);
    expect(loading.pauses, 0);
    playback
      ..release(other)
      ..prepare(loading)
      ..release(loading);
    show(other);
    expect(loading.pauses, 0);
  });

  test('正在播的一方換集載入時另一方開始播：只收到一次暫停', () {
    show(loading);
    playback.prepare(loading);
    show(other);
    expect(loading.pauses, 1);
  });
}
