// 個人別成績のテスト。
//
// **チームの得点を個人に割り振ることはできない** (バーストで 25 に戻るため)。
// 個人の合計は「その人が倒したピンの素点の合計」。ここを固定する。
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_molkky_score/logic/player_stats.dart';
import 'package:simple_molkky_score/models/game_models.dart';

Player team(String id, List<String> names) {
  final p = Player(id: id, name: id, initialOrder: 0);
  p.members = [
    for (var i = 0; i < names.length; i++)
      TeamMember(id: '$id-m$i', name: names[i]),
  ];
  return p;
}

SetRecord setWith(int n, List<TurnRecord> turns) {
  final s = SetRecord(n, 't1', const ['t1']);
  s.turns.addAll(turns);
  return s;
}

void main() {
  group('集計', () {
    test('**投げた本人の素点だけを足す**', () {
      final t = team('t1', ['A', 'B']);
      final sets = [
        setWith(1, [
          TurnRecord(1, {'t1': 12}, throwerIds: {'t1': 't1-m0'}),
          TurnRecord(2, {'t1': 8}, throwerIds: {'t1': 't1-m1'}),
          TurnRecord(3, {'t1': 0}, throwerIds: {'t1': 't1-m0'}),
        ]),
      ];
      final stats = buildPlayerStats(players: [t], sets: sets);
      final a = stats.firstWhere((e) => e.name == 'A');
      final b = stats.firstWhere((e) => e.name == 'B');
      expect(a.throws, 2);
      expect(a.totalPoints, 12);
      expect(a.misses, 1);
      expect(b.throws, 1);
      expect(b.totalPoints, 8);
    });

    test('**チームがバーストしても個人の記録は積み上がる**', () {
      // チームの持ち点は 25 に戻るが、投げた素点はそのまま。
      final t = team('t1', ['A']);
      final sets = [
        setWith(1, [
          for (var i = 0; i < 5; i++)
            TurnRecord(i + 1, {'t1': 12}, throwerIds: {'t1': 't1-m0'}),
        ]),
      ];
      final a = buildPlayerStats(players: [t], sets: sets).single;
      expect(a.totalPoints, 60);
      expect(a.average, 12.0);
    });

    test('セットをまたいで足す', () {
      final t = team('t1', ['A']);
      final sets = [
        setWith(1, [
          TurnRecord(1, {'t1': 5}, throwerIds: {'t1': 't1-m0'}),
        ]),
        setWith(2, [
          TurnRecord(1, {'t1': 7}, throwerIds: {'t1': 't1-m0'}),
        ]),
      ];
      final a = buildPlayerStats(players: [t], sets: sets).single;
      expect(a.throws, 2);
      expect(a.totalPoints, 12);
    });

    test('**投擲者が記録されていないターンは数えない**', () {
      // チーム戦より前の戦績や、システムが埋めた得点。
      final t = team('t1', ['A']);
      final sets = [
        setWith(1, [
          TurnRecord(1, {'t1': 10}), // 投擲者なし
          TurnRecord(2, {'t1': 4}, throwerIds: {'t1': 't1-m0'}),
        ]),
      ];
      final a = buildPlayerStats(players: [t], sets: sets).single;
      expect(a.throws, 1, reason: '推測で埋めてはいけない');
      expect(a.totalPoints, 4);
    });

    test('**他チームの得点を混ぜない**', () {
      final t1 = team('t1', ['A']);
      final t2 = team('t2', ['B']);
      final sets = [
        setWith(1, [
          TurnRecord(
            1,
            {'t1': 10, 't2': 3},
            throwerIds: {'t1': 't1-m0', 't2': 't2-m0'},
          ),
        ]),
      ];
      final stats = buildPlayerStats(players: [t1, t2], sets: sets);
      expect(stats.firstWhere((e) => e.name == 'A').totalPoints, 10);
      expect(stats.firstWhere((e) => e.name == 'B').totalPoints, 3);
    });

    test('個人戦は対象にしない', () {
      final solo = Player(id: 'p1', name: 'X', initialOrder: 0);
      expect(buildPlayerStats(players: [solo], sets: const []), isEmpty);
    });
  });

  group('投げていない人', () {
    test('**行は出すが、平均とミス率は「—」**', () {
      // 0 投を「平均 0 点」と出すと、本当に 0 点だった人と区別が付かない。
      final t = team('t1', ['A', 'B']);
      final sets = [
        setWith(1, [
          TurnRecord(1, {'t1': 6}, throwerIds: {'t1': 't1-m0'}),
        ]),
      ];
      final stats = buildPlayerStats(players: [t], sets: sets);
      expect(stats.length, 2, reason: '出番が無くても行は出す');
      final b = stats.firstWhere((e) => e.name == 'B');
      expect(b.throws, 0);
      expect(b.average, isNull);
      expect(b.missRate, isNull);
      expect(formatPlayerAverage(b), '—');
      expect(formatPlayerMissRate(b), '—');
    });

    test('**本当に 0 点だった人とは区別が付く**', () {
      final t = team('t1', ['A']);
      final sets = [
        setWith(1, [
          TurnRecord(1, {'t1': 0}, throwerIds: {'t1': 't1-m0'}),
        ]),
      ];
      final a = buildPlayerStats(players: [t], sets: sets).single;
      expect(a.throws, 1);
      expect(formatPlayerAverage(a), '0.0', reason: '「—」ではない');
      expect(formatPlayerMissRate(a), '100%');
    });
  });

  group('出し方', () {
    test('平均は小数 1 桁', () {
      final t = team('t1', ['A']);
      final sets = [
        setWith(1, [
          TurnRecord(1, {'t1': 12}, throwerIds: {'t1': 't1-m0'}),
          TurnRecord(2, {'t1': 8}, throwerIds: {'t1': 't1-m0'}),
          TurnRecord(3, {'t1': 0}, throwerIds: {'t1': 't1-m0'}),
        ]),
      ];
      final a = buildPlayerStats(players: [t], sets: sets).single;
      expect(formatPlayerAverage(a), '6.7');
      expect(formatPlayerMissRate(a), '33%');
    });

    test('順番はチームの並び → チーム内の並び', () {
      final t1 = team('t1', ['A', 'B']);
      final t2 = team('t2', ['C']);
      final stats = buildPlayerStats(players: [t1, t2], sets: const []);
      expect(stats.map((e) => e.name).toList(), ['A', 'B', 'C']);
    });

    test('所属チームの名前が付く', () {
      // **チーム名が入る** (メンバーを / でつないだものではない)。
      // 開始前のダイアログで付けた名前がここに出る
      // (ユーザ要望 2026-12-03)。
      final t = team('t1', ['A', 'B']);
      final stats = buildPlayerStats(players: [t], sets: const []);
      expect(stats.first.teamName, 't1');
    });
  });
}
