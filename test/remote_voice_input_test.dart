import 'package:flutter_test/flutter_test.dart';
import 'package:simple_molkky_score/logic/remote_voice_input.dart';
import 'package:simple_molkky_score/logic/voice_score.dart';
import 'package:simple_molkky_score/models/live_match.dart';

/// 子機の音声入力の採否 (画面から切り離した部分)。
void main() {
  LiveMatch match({
    int current = 0,
    int seq = 5,
    List<List<int>> recent = const <List<int>>[<int>[], <int>[]],
    String liveId = 'L1',
  }) => LiveMatch(
    liveId: liveId,
    matchId: 'm',
    players: <LivePlayer>[
      for (var i = 0; i < recent.length; i++)
        LivePlayer(
          name: 'P$i',
          // 点は直近の投擲の合計にしておく (投擲が足されたら変わる)
          currentScore: recent[i].fold(0, (a, b) => a + b),
          setsWon: 0,
          recentThrows: recent[i],
          isDisqualified: false,
        ),
    ],
    currentPlayerIndex: current,
    currentTurnInSet: 1,
    currentSetIndex: 1,
    matchTypeIndex: 0,
    isEnded: false,
    createdAt: DateTime(2026),
    expiresAt: DateTime(2099),
    inputSeq: seq,
  );

  group('committedScoreBetween', () {
    test('1 投進んだら、前の番の人の最後の投擲を返す', () {
      final a = match(current: 0, seq: 5);
      final b = match(
        current: 1,
        seq: 6,
        recent: <List<int>>[
          <int>[7],
          <int>[],
        ],
      );
      expect(committedScoreBetween(a, b), 7);
    });

    test('直近 3 投が 1 つずれた (先頭が落ちた) ときも返す', () {
      final a = match(
        current: 0,
        seq: 5,
        recent: <List<int>>[
          <int>[1, 2, 3],
          <int>[],
        ],
      );
      final b = match(
        current: 1,
        seq: 6,
        recent: <List<int>>[
          <int>[2, 3, 9],
          <int>[],
        ],
      );
      expect(committedScoreBetween(a, b), 9);
    });

    test('取り消し・付け替え・通し番号が飛んだときは返さない', () {
      final a = match(
        current: 1,
        seq: 5,
        recent: <List<int>>[
          <int>[1, 2, 3],
          <int>[],
        ],
      );
      // 取り消し: 前の番の人 (1) の投擲は増えていない
      final undo = match(
        current: 0,
        seq: 6,
        recent: <List<int>>[
          <int>[1, 2],
          <int>[],
        ],
      );
      expect(committedScoreBetween(a, undo), isNull);
      expect(
        committedScoreBetween(a, match(liveId: 'L2', seq: 6, current: 0)),
        isNull,
      );
      expect(committedScoreBetween(a, match(seq: 8)), isNull);
      expect(committedScoreBetween(null, a), isNull);
    });
  });

  test('**同じ値が並んでいても、別の人の取り消しを投擲と取り違えない**', () {
    // 番の人 (1) の直近 3 投が [5, 5, 5]。前の人 (0) の投擲を取り消した。
    final a = match(
      current: 1,
      seq: 5,
      recent: <List<int>>[
        <int>[3],
        <int>[5, 5, 5],
      ],
    );
    final undo = match(
      current: 0,
      seq: 6,
      recent: <List<int>>[
        <int>[],
        <int>[5, 5, 5],
      ],
    );
    expect(committedScoreBetween(a, undo), isNull);
  });

  group('RemoteVoiceInput', () {
    late DateTime clock;
    late RemoteVoiceInput input;

    setUp(() {
      clock = DateTime(2026, 12, 19, 12);
      input = RemoteVoiceInput(now: () => clock);
    });

    /// [agoMs] ミリ秒前に聞こえた [text]。JS の時計は 10000 を「いま」とする。
    Map<String, dynamic> status(
      List<(int, String, int)> heard, {
      int session = 1,
    }) => <String, dynamic>{
      'status': 'listening',
      'running': true,
      'session': session,
      'nowMs': 10000,
      'records': <Map<String, dynamic>>[
        for (final (seq, text, agoMs) in heard)
          <String, dynamic>{
            'seq': seq,
            'text': text,
            'atMs': 10000 - agoMs,
            'db': -10.0,
          },
      ],
    };

    void settle() {
      input.observeState('k1');
      clock = clock.add(const Duration(seconds: 2));
      // 初回の返事で代を覚える (この返事は捨てられる)
      input.handle(status(const <(int, String, int)>[]));
    }

    test('「ポイント 五」で 5 点を採る', () {
      settle();
      final d = input.handle(status(<(int, String, int)>[(1, 'ポイント 五', 500)]));
      expect(d?.score, 5);
      expect(d?.isUndo, isFalse);
      expect(input.sinceSeq, 1);
    });

    test('**状態が変わる前に聞こえた音は捨てる**', () {
      settle();
      // 投擲が進んだ (鍵が変わった)
      input.observeState('k2');
      clock = clock.add(const Duration(seconds: 1));
      // 1.5 秒前 = 変わる前に聞こえた音
      final d = input.handle(status(<(int, String, int)>[(1, 'ポイント 五', 1500)]));
      expect(d, isNull);
    });

    test('状態が変わった直後 (余白のうち) の音も捨てる', () {
      settle();
      input.observeState('k2');
      clock = clock.add(const Duration(milliseconds: 200));
      final d = input.handle(status(<(int, String, int)>[(1, 'ポイント 五', 0)]));
      expect(d, isNull);
    });

    test('**親機で入った値は 5 秒受けない** (復唱が次の人に入らない)', () {
      settle();
      input.noteCommitted(5);
      clock = clock.add(const Duration(seconds: 1));
      expect(
        input.handle(status(<(int, String, int)>[(1, 'ポイント 五', 500)])),
        isNull,
      );
      // 違う値は通す
      expect(
        input.handle(status(<(int, String, int)>[(2, 'ポイント 八', 300)]))?.score,
        8,
      );
      // 5 秒過ぎたら同じ値も通す
      clock = clock.add(kVoiceLockout);
      expect(
        input.handle(status(<(int, String, int)>[(3, 'ポイント 五', 300)]))?.score,
        5,
      );
    });

    test('1 回の返事で採るのは 1 つだけ。残りは読み飛ばす', () {
      settle();
      final d = input.handle(
        status(<(int, String, int)>[(1, 'ポイント 五', 900), (2, 'ポイント 八', 400)]),
      );
      expect(d?.score, 5);
      expect(input.sinceSeq, 2);
      expect(input.handle(status(const <(int, String, int)>[])), isNull);
    });

    test('取り消しは 1 回送ったら、次の点が入るまで受けない', () {
      settle();
      final d = input.handle(
        status(<(int, String, int)>[(1, 'ポイント 取り消し', 500)]),
      );
      expect(d?.isUndo, isTrue);
      input.noteUndoAttempt();
      clock = clock.add(const Duration(seconds: 1));
      expect(
        input.handle(status(<(int, String, int)>[(2, 'ポイント 取り消し', 300)])),
        isNull,
      );
      // 点が入ったら解く
      input.noteCommitted(3);
      expect(
        input
            .handle(status(<(int, String, int)>[(3, 'ポイント 取り消し', 300)]))
            ?.isUndo,
        isTrue,
      );
    });

    test('**親機の取り消しのあとの復唱では、もう一投消さない**', () {
      settle();
      final a = match(
        current: 1,
        seq: 5,
        recent: <List<int>>[
          <int>[3],
          <int>[],
        ],
      );
      final undone = match(
        current: 0,
        seq: 6,
        recent: <List<int>>[<int>[], <int>[]],
      );
      input.observeMatch(a, undone);
      input.observeState('k2');
      clock = clock.add(const Duration(seconds: 1));
      expect(
        input.handle(status(<(int, String, int)>[(1, 'ポイント 取り消し', 300)])),
        isNull,
      );
    });

    test('代が変わったら、その返事は捨てて 0 から取り直す', () {
      settle();
      input.handle(status(<(int, String, int)>[(1, 'ポイント 五', 500)]));
      expect(input.sinceSeq, 1);
      final d = input.handle(
        status(<(int, String, int)>[(1, 'ポイント 八', 300)], session: 2),
      );
      expect(d, isNull);
      expect(input.sinceSeq, 0);
      expect(
        input
            .handle(
              status(<(int, String, int)>[(1, 'ポイント 八', 300)], session: 2),
            )
            ?.score,
        8,
      );
    });

    test('**止まった後に残っていた結果からは送らない**', () {
      settle();
      final st = status(<(int, String, int)>[(1, 'ポイント 五', 500)]);
      st['status'] = 'interrupted';
      st['running'] = false;
      expect(input.handle(st), isNull);
    });

    test('遠い声 (小さい音) は採らない', () {
      settle();
      final st = status(<(int, String, int)>[(1, 'ポイント 五', 500)]);
      ((st['records'] as List).first as Map)['db'] = -40.0;
      expect(input.handle(st), isNull);
    });
  });
}
