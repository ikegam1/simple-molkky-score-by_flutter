import 'package:simple_molkky_score/logic/turn_order.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('endsTurn', () {
    test('失格者がいなければ、最後の席でだけ終わる (以前と同じ)', () {
      final d = <bool>[false, false, false];
      expect(endsTurn(d, 0), isFalse);
      expect(endsTurn(d, 1), isFalse);
      expect(endsTurn(d, 2), isTrue);
    });

    test('**最後の席の人が失格していたら、その前の人で終わる**', () {
      // 以前はここでターンの記録が保存されなかった。
      final d = <bool>[false, false, true];
      expect(endsTurn(d, 1), isTrue);
      expect(endsTurn(d, 0), isFalse);
    });

    test('後ろが全員失格なら終わる', () {
      expect(endsTurn(<bool>[false, true, true], 0), isTrue);
    });

    test('投げた本人がいま失格になっても、後ろの人で決まる', () {
      expect(endsTurn(<bool>[false, true, false], 1), isFalse);
      expect(endsTurn(<bool>[false, false, true], 2), isTrue);
    });
  });

  group('firstActiveSeat', () {
    test('失格者がいなければ先頭 (以前と同じ)', () {
      expect(firstActiveSeat(<bool>[false, false]), 0);
    });

    test('**先頭が失格していたら、次の失格していない人** (codex 指摘 2026-12-11)', () {
      expect(firstActiveSeat(<bool>[true, false, false]), 1);
      expect(firstActiveSeat(<bool>[true, true, false]), 2);
    });

    test('全員失格なら 0', () {
      expect(firstActiveSeat(<bool>[true, true]), 0);
      expect(firstActiveSeat(<bool>[]), 0);
    });
  });

  group('findUndoTarget', () {
    UndoTarget? find(
      List<bool> d,
      int current, {
      Set<int> now = const <int>{},
      Set<int>? prev,
    }) => findUndoTarget(
      disqualified: d,
      current: current,
      currentTurnThrowers: now,
      previousTurnThrowers: prev,
    );

    test('失格者がいなければ 1 つ前の席 (以前と同じ)', () {
      final t = find(<bool>[false, false, false], 2, now: {0, 1})!;
      expect(t.index, 1);
      expect(t.crossesTurn, isFalse);
    });

    test('失格者がいなければ、先頭からは前のターンの最後の席 (以前と同じ)', () {
      final t = find(<bool>[false, false, false], 0, prev: {0, 1, 2})!;
      expect(t.index, 2);
      expect(t.crossesTurn, isTrue);
    });

    test('**先頭が失格していたら、前のターンの最後の人まで戻る** (codex 指摘 2026-12-11)', () {
      // A (失格) / B / C。前のターンで B, C が投げ、いまは次のターンの B の番。
      // 以前は A で止まり、A の昔の投擲を消していた。
      final t = find(<bool>[true, false, false], 1, prev: {1, 2})!;
      expect(t.index, 2);
      expect(t.crossesTurn, isTrue);
    });

    test('**このターンに投げて失格になった人は飛ばさない**', () {
      // A が 3 回目のミスで失格になった直後に取り消す。
      final t = find(<bool>[true, false, false], 1, now: {0})!;
      expect(t.index, 0);
      expect(t.crossesTurn, isFalse);
    });

    test('前のターンで投げて失格になった人には戻る', () {
      // C が前のターンの最後に投げて失格になった。
      final t = find(<bool>[false, false, true], 0, prev: {0, 1, 2})!;
      expect(t.index, 2);
      expect(t.crossesTurn, isTrue);
    });

    test('前のターンにも投げていない失格者は飛ばす', () {
      final t = find(<bool>[false, false, true], 0, prev: {0, 1})!;
      expect(t.index, 1);
      expect(t.crossesTurn, isTrue);
    });

    test('途中の失格者を飛ばす', () {
      final t = find(<bool>[false, true, false], 2, now: {0})!;
      expect(t.index, 0);
      expect(t.crossesTurn, isFalse);
    });

    test('前のターンの記録が無ければ、失格していない人に戻る', () {
      final t = find(<bool>[false, false, true], 0)!;
      expect(t.index, 1);
      expect(t.crossesTurn, isTrue);
    });

    test('1 人 (セルフ N ターン) でも以前と同じ', () {
      final t = find(<bool>[false], 0, prev: {0})!;
      expect(t.index, 0);
      expect(t.crossesTurn, isTrue);
    });

    test('誰も見つからなければ null', () {
      expect(find(<bool>[true, true], 0, prev: <int>{}), isNull);
      expect(find(<bool>[], 0), isNull);
    });
  });

  // ─── 組み立てて確かめる ───────────────────────────────
  //
  // main.dart の GameScreen は配信のタイマーを持つのでテストで動かせない。
  // そこで「投げる → ターンの記録 → 次の人」と「取り消す」を
  // main.dart と同じ順で組んで、ターンをまたいだときに記録が合うかを見る。
  group('ターンをまたぐ (main.dart と同じ組み立て)', () {
    late List<bool> disq;
    late List<List<int>> history;
    late int current;
    late int turn;
    late Map<int, int> inProgress;
    late List<Map<int, int>> turns;
    late List<int> turnNumbers;

    void setUp3() {
      disq = <bool>[false, false, false];
      history = <List<int>>[<int>[], <int>[], <int>[]];
      current = 0;
      turn = 1;
      inProgress = <int, int>{};
      turns = <Map<int, int>>[];
      turnNumbers = <int>[];
    }

    void nextPlayer() {
      final start = current;
      do {
        current = (current + 1) % disq.length;
      } while (disq[current] && current != start);
      if (current <= start) turn++;
    }

    void throwScore(int points, {bool disqualifies = false}) {
      history[current].add(points);
      inProgress[current] = points;
      if (disqualifies) disq[current] = true;
      if (endsTurn(disq, current)) {
        turns.add(Map<int, int>.from(inProgress));
        turnNumbers.add(turn);
        inProgress.clear();
      }
      nextPlayer();
    }

    /// 取り消せたら true。main.dart の _undo と同じ順。
    bool undo() {
      final hasPrev = turns.isNotEmpty && turnNumbers.last == turn - 1;
      final t = findUndoTarget(
        disqualified: disq,
        current: current,
        currentTurnThrowers: inProgress.keys.toSet(),
        previousTurnThrowers: hasPrev ? turns.last.keys.toSet() : null,
      );
      if (t == null || (t.crossesTurn && !hasPrev)) return false;
      if (t.crossesTurn) {
        turn--;
        turnNumbers.removeLast();
        inProgress = Map<int, int>.from(turns.removeLast());
      }
      current = t.index;
      history[current].removeLast();
      inProgress.remove(current);
      disq[current] = false;
      return true;
    }

    test('**先頭が失格したあと、ターンをまたいで取り消すと直前の人の投擲が消える**', () {
      setUp3();
      // A が失格するまで進める (A は 3 回目のミスで失格)。
      throwScore(0); // A
      throwScore(5); // B
      throwScore(6); // C  → ターン 2
      throwScore(0); // A
      throwScore(5); // B
      throwScore(6); // C  → ターン 3
      throwScore(0, disqualifies: true); // A 失格
      throwScore(5); // B
      throwScore(6); // C  → ターン 4。A を飛ばして B の番
      expect(current, 1);
      expect(turn, 4);

      undo();
      expect(current, 2, reason: 'C の投擲を取り消すはず');
      expect(turn, 3);
      expect(history[2], <int>[6, 6], reason: 'C の最後の 6 点が消える');
      expect(history[0], <int>[0, 0, 0], reason: 'A の投擲は残る');
    });

    test('**最後の席が失格していても、ターンの記録が保存される**', () {
      setUp3();
      throwScore(1); // A
      throwScore(2); // B
      throwScore(0, disqualifies: true); // C 失格 → ターン 2
      throwScore(3); // A
      throwScore(4); // B → ターン 3 (C は飛ばす)
      expect(turns.length, 2, reason: 'ターン 2 の記録が保存されていない');
      expect(turns.last, <int, int>{0: 3, 1: 4});
      expect(current, 0);
      expect(turn, 3);

      undo();
      expect(current, 1, reason: 'B の投擲を取り消すはず');
      expect(turn, 2);
      expect(history[1], <int>[2]);
    });

    test('**合わないターンの記録 (以前の版で途中まで進めた試合) では何も消さない**', () {
      setUp3();
      throwScore(1); // A
      throwScore(2); // B
      throwScore(3); // C → ターン 2
      throwScore(4); // A
      throwScore(5); // B
      throwScore(6); // C → ターン 3
      // 以前の版で、ターン 2 の記録が保存されないまま進んだことにする。
      turns.removeLast();
      turnNumbers.removeLast();
      expect(turn, 3);
      expect(turnNumbers.last, 1);

      expect(undo(), isFalse);
      expect(history, <List<int>>[
        <int>[1, 4],
        <int>[2, 5],
        <int>[3, 6],
      ]);
      expect(turns.length, 1);
    });
  });

  // セルフ N ターンは 1 人で、毎投ターンの記録を足してターンを進める。
  test('**セルフ N ターン: 1 回の取り消しで消えるターンの記録は 1 つだけ** (codex 指摘 2026-12-11)', () {
    final turns = <Map<int, int>>[
      <int, int>{0: 5},
      <int, int>{0: 7},
    ];
    final turnNumbers = <int>[1, 2];
    const turn = 3;
    final hasPrev = turnNumbers.last == turn - 1;
    final t =
        findUndoTarget(
          disqualified: <bool>[false],
          current: 0,
          currentTurnThrowers: <int>{},
          previousTurnThrowers: hasPrev ? turns.last.keys.toSet() : null,
        )!;
    expect(t.index, 0);
    expect(t.crossesTurn, isTrue);
    // main.dart はここで記録を 1 つだけ取り出す。以前はさらに 1 つ消していた。
    turns.removeLast();
    expect(turns, <Map<int, int>>[
      <int, int>{0: 5},
    ]);
  });
}
