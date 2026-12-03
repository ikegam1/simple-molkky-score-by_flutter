// 3 ミス失格のテスト。
//
// **3 ミスしたセットは 0 点。** 公式ルールで、モードによる例外はない
// (ユーザ指摘 2026-12-03)。以前は失格の印を付けるだけで、**点はそのまま
// 残っていた。**
//
// 100均は 1 セット目の点を 2 セット目に持ち越す (2 セット目の目標が
// `100 - 1 セット目`)。なので残った点がそのまま次のセットに効いてしまう
// —— これがユーザ報告の「10 点を持ち越して次のセットにいっている」。
//
// 0 にするのは**そのセットだけ**。100均の 2 セット目で失格しても、
// 1 セット目に取った点は失わない (ユーザ確認 2026-12-03)。
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_molkky_score/logic/game_logic.dart';
import 'package:simple_molkky_score/models/game_models.dart';

MolkkyMatch matchOf(List<Player> ps, {MatchType type = MatchType.raceTo}) =>
    MolkkyMatch(players: ps, limit: 99, type: type);

Player solo(String id) => Player(id: id, name: id, initialOrder: 0);

Player team(String id, List<String> names) {
  final p = Player(id: id, name: id, initialOrder: 0);
  p.members = [
    for (var i = 0; i < names.length; i++)
      TeamMember(id: '$id-m$i', name: names[i]),
  ];
  return p;
}

/// 3 回ミスさせる。
void missThreeTimes(Player p, MolkkyMatch m) {
  for (var i = 0; i < 3; i++) {
    GameLogic.processThrow(p, const <int>[], m);
  }
}

void main() {
  group('3 ミスしたセットは 0 点', () {
    test('**通常モードでも 0 になる** (例外はない)', () {
      final p = solo('p1');
      final m = matchOf([p]);
      p.currentScore = 32;
      missThreeTimes(p, m);
      expect(p.isDisqualified, isTrue);
      expect(p.currentScore, 0, reason: '失格したのに点が残っている');
    });

    test('2 ミスまでは点を持ったまま', () {
      final p = solo('p1');
      final m = matchOf([p]);
      p.currentScore = 32;
      GameLogic.processThrow(p, const <int>[], m);
      GameLogic.processThrow(p, const <int>[], m);
      expect(p.isDisqualified, isFalse);
      expect(p.currentScore, 32);
    });

    test('ミスを挟んでも、間に当てればやり直し', () {
      final p = solo('p1');
      final m = matchOf([p]);
      p.currentScore = 10;
      GameLogic.processThrow(p, const <int>[], m);
      GameLogic.processThrow(p, const <int>[], m);
      GameLogic.processThrow(p, const <int>[5], m); // 当てた
      GameLogic.processThrow(p, const <int>[], m);
      GameLogic.processThrow(p, const <int>[], m);
      expect(p.isDisqualified, isFalse);
      expect(p.currentScore, 15);
    });

    test('**チーム戦も同じ** (チーム単位で 0)', () {
      final t = team('t1', ['A', 'B', 'C']);
      final m = matchOf([t]);
      t.currentScore = 44;
      missThreeTimes(t, m);
      expect(t.isDisqualified, isTrue);
      expect(t.currentScore, 0);
    });

    test('37 点ルールでも、3 回目なら 0', () {
      final p = solo('p1');
      final m = matchOf([p]);
      p.currentScore = 42;
      for (var i = 0; i < 3; i++) {
        GameLogic.processThrow(p, const <int>[], m, hillu37: true);
      }
      expect(p.isDisqualified, isTrue);
      expect(p.currentScore, 0, reason: '25 のまま残っている');
    });

    test('**取り消せるように、投げる前の点は控えてある**', () {
      // 「決着 → 違うので戻す」で点が復元できないと、試合が壊れる。
      final p = solo('p1');
      final m = matchOf([p]);
      p.currentScore = 32;
      missThreeTimes(p, m);
      expect(p.scoreSnapshot.last, 32, reason: '投げる前の点が控えられていない');
      // 通常の undo と同じ戻し方で元に戻る。
      p.currentScore = p.scoreSnapshot.removeLast();
      p.consecutiveMisses = p.missSnapshot.removeLast();
      p.isDisqualified = p.consecutiveMisses >= m.maxMisses;
      expect(p.currentScore, 32);
      expect(p.isDisqualified, isFalse);
    });
  });

  group('100均モード', () {
    test('**1 セット目で失格したら、次のセットに持ち越さない**', () {
      // ユーザ報告 2026-12-03:「10 点を持ち越して次のセットにいっています」
      final p = solo('p1');
      final other = solo('p2');
      final m = matchOf([p, other], type: MatchType.hyakin);
      GameLogic.processThrow(p, const <int>[10], m); // 10 点
      missThreeTimes(p, m);
      m.finalizeCurrentSetIfNeeded();

      expect(p.setFinalScores.first, 0, reason: '1 セット目の点が残っている');
      // 2 セット目の目標は 100 - 1 セット目。
      expect(100 - p.setFinalScores.first, 100);
    });

    test('**2 セット目で失格しても、1 セット目の点は失わない**', () {
      // ユーザ確認 2026-12-03:「2セット目が0点になるだけです」
      final p = solo('p1');
      final m = matchOf([p], type: MatchType.hyakin);
      p.setFinalScores.add(40); // 1 セット目で 40 点
      p.currentScore = 12;
      for (var i = 0; i < 3; i++) {
        GameLogic.processHyakinSet2Throw(p, const <int>[], m, 40);
      }
      expect(p.isDisqualified, isTrue);
      expect(p.currentScore, 0, reason: '2 セット目が 0 になっていない');
      expect(p.setFinalScores.first, 40, reason: '1 セット目の点まで消えている');
    });
  });
}
