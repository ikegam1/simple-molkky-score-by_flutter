// チーム戦の土台のテスト。
//
// **一番守りたいのは「誰が投げたか」がずれないこと。**
// セット間でチーム内の投げ順を変えられる仕様 (ユーザ要望 2026-12-03) なので、
// 投擲者を添字で覚えると過去の成績が別人のものになる。記録は id で持つ。
//
// 得点・バースト・3 連続ミス失格・セット勝利は**すべてチーム単位** (公式
// ルール)。つまり個人戦と同じロジックがそのまま効くことも、ここで固定する。
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_molkky_score/logic/game_logic.dart';
import 'package:simple_molkky_score/models/game_models.dart';

Player team(String id, List<String> names, {int order = 0}) {
  final p = Player(id: id, name: id, initialOrder: order);
  p.members = [
    for (var i = 0; i < names.length; i++)
      TeamMember(id: '$id-m$i', name: names[i]),
  ];
  return p;
}

Player solo(String name) => Player(id: name, name: name, initialOrder: 0);

MolkkyMatch matchOf(List<Player> ps) =>
    MolkkyMatch(players: ps, limit: 1, type: MatchType.fixedSets);

void main() {
  group('チームの見え方', () {
    test('**メンバーの名前は / でつないで出せる**', () {
      // 投げる人を示すところと、得点の短縮表示で使う。
      expect(team('t1', ['たけうち', 'たけし', 'マスラオ']).membersLabel, 'たけうち/たけし/マスラオ');
    });

    test('**表示名は付けたチーム名**', () {
      // 開始前のダイアログで変えられる (ユーザ要望 2026-12-03)。
      // 既定は「チーム1」。
      final t = team('t1', ['たけうち', 'たけし']);
      expect(t.displayName, 't1');
    });

    test('個人戦はこれまでどおり名前がそのまま出る', () {
      final p = solo('マスラオ');
      expect(p.isTeam, isFalse);
      expect(p.displayName, 'マスラオ');
      expect(p.currentThrower, isNull);
    });

    test('最初に投げるのは先頭のメンバー', () {
      expect(team('t1', ['A', 'B']).currentThrower!.name, 'A');
    });
  });

  group('投げる人が回る', () {
    test('**1 投ごとに次の人へ回る**', () {
      final t = team('t1', ['A', 'B', 'C']);
      final m = matchOf([t]);
      final got = <String>[];
      for (var i = 0; i < 5; i++) {
        got.add(t.currentThrower!.name);
        GameLogic.processThrow(t, [1], m);
      }
      expect(got, ['A', 'B', 'C', 'A', 'B']);
    });

    test('**ミスでも回る**', () {
      final t = team('t1', ['A', 'B']);
      final m = matchOf([t]);
      GameLogic.processThrow(t, [], m);
      expect(t.currentThrower!.name, 'B');
    });

    test('**バーストしても回る**', () {
      final t = team('t1', ['A', 'B']);
      final m = matchOf([t]);
      t.currentScore = 49;
      GameLogic.processThrow(t, [12], m);
      expect(t.currentScore, 25, reason: 'バーストの挙動は個人戦と同じ');
      expect(t.currentThrower!.name, 'B');
    });

    test('**37 点ルール (途中で return する経路) でも回る**', () {
      // ここは processThrow の途中で return するので、末尾に足すだけだと漏れる。
      final t = team('t1', ['A', 'B']);
      final m = matchOf([t]);
      t.currentScore = 40;
      GameLogic.processThrow(t, [], m, hillu37: true);
      expect(t.currentScore, 25);
      expect(t.currentThrower!.name, 'B', reason: '37 点ルールで投擲者が止まっている');
    });

    test('**100 均の第 2 セット (別の関数) でも回る**', () {
      final t = team('t1', ['A', 'B']);
      final m = matchOf([t]);
      GameLogic.processHyakinSet2Throw(t, [5], m, 30);
      expect(t.currentThrower!.name, 'B');
    });

    test('**失格したチームは記録も交代もしない**', () {
      final t = team('t1', ['A', 'B']);
      final m = matchOf([t]);
      t.isDisqualified = true;
      GameLogic.processThrow(t, [5], m);
      expect(t.scoreHistory, isEmpty);
      expect(t.currentThrower!.name, 'A');
    });

    test('個人戦では交代の処理が動かない', () {
      final p = solo('X');
      final m = matchOf([p]);
      GameLogic.processThrow(p, [5], m);
      expect(p.throwerIndex, 0);
    });
  });

  group('3 連続ミスの失格は**チーム単位**', () {
    test('別の人が投げてもミスは積み上がる', () {
      // 公式ルール。誰が投げたかに関係なくチームのミスが 3 回続いたら失格。
      final t = team('t1', ['A', 'B', 'C']);
      final m = matchOf([t]);
      for (var i = 0; i < 3; i++) {
        GameLogic.processThrow(t, [], m);
      }
      expect(t.consecutiveMisses, 3);
      expect(t.isDisqualified, isTrue);
    });

    test('誰かが決めればミスは 0 に戻る', () {
      final t = team('t1', ['A', 'B', 'C']);
      final m = matchOf([t]);
      GameLogic.processThrow(t, [], m);
      GameLogic.processThrow(t, [], m);
      GameLogic.processThrow(t, [7], m);
      expect(t.consecutiveMisses, 0);
      expect(t.isDisqualified, isFalse);
    });
  });

  group('取り消し', () {
    test('**投げる人の位置が戻る**', () {
      final t = team('t1', ['A', 'B', 'C']);
      final m = matchOf([t]);
      GameLogic.processThrow(t, [1], m);
      GameLogic.processThrow(t, [1], m);
      expect(t.currentThrower!.name, 'C');
      t.undoThrowerStep();
      expect(t.currentThrower!.name, 'B');
      t.undoThrowerStep();
      expect(t.currentThrower!.name, 'A');
    });

    test('**控えは投擲と 1:1 で積まれる**', () {
      final t = team('t1', ['A', 'B']);
      final m = matchOf([t]);
      for (var i = 0; i < 3; i++) {
        GameLogic.processThrow(t, [2], m);
      }
      expect(t.throwerSnapshot.length, t.scoreSnapshot.length);
      expect(t.throwerSnapshot.length, t.missSnapshot.length);
      expect(t.throwerSnapshot, [0, 1, 0]);
    });

    test('控えが無いときに推測で動かさない', () {
      final t = team('t1', ['A', 'B']);
      t.throwerIndex = 1;
      t.undoThrowerStep();
      expect(t.throwerIndex, 0);
    });
  });

  group('セットが変わったら', () {
    test('**投げ順は先頭に戻る**', () {
      final t = team('t1', ['A', 'B', 'C']);
      final m = matchOf([t]);
      GameLogic.processThrow(t, [1], m);
      GameLogic.processThrow(t, [1], m);
      t.resetForNewSet();
      expect(t.currentThrower!.name, 'A');
      expect(t.throwerSnapshot, isEmpty);
    });

    test('メンバーは消えない', () {
      final t = team('t1', ['A', 'B']);
      t.resetForNewSet();
      expect(t.isTeam, isTrue);
      expect(t.members.length, 2);
    });
  });

  group('保存と読み込み', () {
    test('**メンバーが往復する**', () {
      final t = team('t1', ['たけし', 'マスラオ']);
      final m = matchOf([t]);
      GameLogic.processThrow(t, [3], m);
      final back = Player.fromJson(t.toJson());
      expect(back.membersLabel, 'たけし/マスラオ');
      expect(
        back.members.map((e) => e.id).toList(),
        t.members.map((e) => e.id).toList(),
      );
      expect(back.throwerIndex, t.throwerIndex);
      expect(back.throwerSnapshot, t.throwerSnapshot);
    });

    test('**古いデータ (members 無し) は個人戦として読める**', () {
      final old = {
        'id': 'p1',
        'name': 'マスラオ',
        'initialOrder': 0,
        'currentScore': 12,
        'scoreHistory': [12],
      };
      final p = Player.fromJson(old);
      expect(p.isTeam, isFalse);
      expect(p.displayName, 'マスラオ');
      expect(p.throwerIndex, 0);
    });
  });

  group('ターンの記録に投擲者を残す', () {
    test('**id で持つ** (並べ替えても別人にならない)', () {
      final t = team('t1', ['A', 'B']);
      final rec = TurnRecord(1, {'t1': 7}, throwerIds: {'t1': t.members[1].id});
      // メンバーを並べ替えても、記録が指す先は変わらない。
      t.members = [t.members[1], t.members[0]];
      final who = t.members.firstWhere((e) => e.id == rec.throwerIds['t1']);
      expect(who.name, 'B');
    });

    test('往復しても消えない', () {
      final rec = TurnRecord(1, {'t1': 7}, throwerIds: {'t1': 't1-m1'});
      expect(TurnRecord.fromJson(rec.toJson()).throwerIds, {'t1': 't1-m1'});
    });

    test('**古い記録には投擲者が無い。推測で埋めない**', () {
      final old = {
        'turnNumber': 1,
        'scores': {'p1': 5},
      };
      expect(TurnRecord.fromJson(old).throwerIds, isEmpty);
    });
  });

  group('チーム内の投げ順を変える (セット間)', () {
    test('**並べ替えたら先頭から投げ直す**', () {
      final t = team('t1', ['A', 'B', 'C']);
      final m = matchOf([t]);
      GameLogic.processThrow(t, [1], m); // A が投げた → 次は B
      expect(t.currentThrower!.name, 'B');

      // 並べ替え (画面側がやることと同じ)
      t.members = [t.members[2], t.members[0], t.members[1]];
      t.throwerIndex = 0;

      expect(t.membersLabel, 'C/A/B');
      expect(t.currentThrower!.name, 'C');
    });

    test('**並べ替えても過去の投擲は別人にならない**', () {
      // 記録は id なので、順番が変わっても指す先は変わらない。
      final t = team('t1', ['A', 'B', 'C']);
      final before = t.members[1].id; // B
      t.members = [t.members[2], t.members[1], t.members[0]];
      expect(t.members.firstWhere((e) => e.id == before).name, 'B');
    });
  });
}
