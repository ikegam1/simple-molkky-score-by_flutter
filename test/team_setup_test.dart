// チーム戦の組み立てのテスト。
//
// **取り違えると試合が別物になる所。** 名簿 (個人) をチームに畳むところと、
// 始めてよいかの判定を固定する。
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_molkky_score/logic/team_setup.dart';
import 'package:simple_molkky_score/models/game_models.dart';

List<Player> roster(List<String> names) => [
  for (var i = 0; i < names.length; i++)
    Player(id: 'p$i', name: names[i], initialOrder: i),
];

void main() {
  group('組み立て', () {
    test('**メンバーの id は名簿のプレイヤー id をそのまま使う**', () {
      // 試合をまたいで同じ人を指せないと、個人別の成績が積めない。
      final r = roster(['A', 'B', 'C', 'D']);
      final teams = buildTeams(
        roster: r,
        teamCount: 2,
        assign: {'p0': 0, 'p1': 1, 'p2': 0, 'p3': 1},
        nameFor: (n) => 'チーム$n',
      );
      expect(teams[0].members.map((e) => e.id).toList(), ['p0', 'p2']);
      expect(teams[1].members.map((e) => e.id).toList(), ['p1', 'p3']);
    });

    test('**チーム内の並びは名簿の並び順**', () {
      final r = roster(['A', 'B', 'C']);
      final teams = buildTeams(
        roster: r,
        teamCount: 2,
        assign: {'p0': 0, 'p1': 0, 'p2': 1},
        nameFor: (n) => 'チーム$n',
      );
      expect(teams[0].membersLabel, 'A/B');
      expect(teams[0].currentThrower!.name, 'A');
    });

    test('チーム名が付く', () {
      final teams = buildTeams(
        roster: roster(['A', 'B']),
        teamCount: 2,
        assign: {'p0': 0, 'p1': 1},
        nameFor: (n) => 'チーム$n',
      );
      expect(teams.map((e) => e.name).toList(), ['チーム1', 'チーム2']);
    });

    test('割り当てが無い人は 0 番に入る', () {
      final teams = buildTeams(
        roster: roster(['A', 'B']),
        teamCount: 2,
        assign: {'p1': 1},
        nameFor: (n) => 'チーム$n',
      );
      expect(teams[0].members.single.name, 'A');
    });
  });

  group('始めてよいかの判定', () {
    test('**空のチームがあったら始めさせない**', () {
      // 空だと members.isEmpty になり、個人戦のプレイヤーと区別が付かない。
      expect(
        teamsAreValid(
          roster: roster(['A', 'B']),
          teamCount: 2,
          assign: {'p0': 0, 'p1': 0},
        ),
        isFalse,
      );
    });

    test('全チームに 1 人以上居れば通る', () {
      expect(
        teamsAreValid(
          roster: roster(['A', 'B', 'C']),
          teamCount: 2,
          assign: {'p0': 0, 'p1': 1, 'p2': 1},
        ),
        isTrue,
      );
    });

    test('1 チームでは始められない', () {
      expect(
        teamsAreValid(
          roster: roster(['A', 'B']),
          teamCount: 1,
          assign: {'p0': 0, 'p1': 0},
        ),
        isFalse,
      );
    });

    test('範囲外の割り当ては弾く', () {
      expect(
        teamsAreValid(
          roster: roster(['A', 'B']),
          teamCount: 2,
          assign: {'p0': 0, 'p1': 5},
        ),
        isFalse,
      );
    });

    test('名簿が空なら始められない', () {
      expect(
        teamsAreValid(roster: const [], teamCount: 2, assign: const {}),
        isFalse,
      );
    });
  });

  group('チーム数', () {
    test('**人数より多いチームは作れない** (空ができるため)', () {
      expect(maxTeamCount(2), 2);
      expect(maxTeamCount(3), 3);
      expect(maxTeamCount(8), 4);
    });

    test('はみ出した割り当ては振り直す', () {
      final r = roster(['A', 'B', 'C']);
      final out = normalizeAssign(
        roster: r,
        teamCount: 2,
        assign: {'p0': 0, 'p1': 1, 'p2': 7}, // 7 は範囲外
      );
      expect(out['p2'], 0, reason: '3 人目は 2 % 2 = 0');
      expect(out['p0'], 0);
      expect(out['p1'], 1);
    });

    test('既定は交互に振り分ける', () {
      final out = normalizeAssign(
        roster: roster(['A', 'B', 'C', 'D']),
        teamCount: 2,
        assign: const {},
      );
      expect([out['p0'], out['p1'], out['p2'], out['p3']], [0, 1, 0, 1]);
    });

    test('**振り直しても全チームが埋まる**', () {
      for (final n in [2, 3, 4, 5, 8]) {
        for (final tc in [2, 3, 4]) {
          if (tc > maxTeamCount(n)) continue;
          final r = roster(List.generate(n, (i) => 'P$i'));
          final a = normalizeAssign(roster: r, teamCount: tc, assign: const {});
          expect(
            teamsAreValid(roster: r, teamCount: tc, assign: a),
            isTrue,
            reason: '$n 人 / $tc チームで空ができる',
          );
        }
      }
    });
  });

  group('ルーレットの並びで作り直す', () {
    List<Player> twoTeams() => buildTeams(
      roster: roster(['A', 'B', 'C']),
      teamCount: 2,
      assign: {'p0': 0, 'p1': 0, 'p2': 1},
      nameFor: (n) => 'チーム$n',
    );

    test('**initialOrder は投げ順に振り直す**', () {
      // 同点のときの順位付けに使われる。振り直さないと、抽選で後ろに
      // なったチームが同点時に先に扱われる。
      final shuffled = twoTeams().reversed.toList();
      final out = reindexThrowOrder(shuffled);
      expect(out.map((e) => e.name), ['チーム2', 'チーム1']);
      expect(out.map((e) => e.initialOrder), [0, 1]);
    });

    test('**チームの id とメンバーは変わらない**', () {
      // id が変わると戦績の個人別が別人になる。
      final out = reindexThrowOrder(twoTeams().reversed.toList());
      expect(out[0].id, 'team-1');
      expect(out[0].members.map((e) => e.id), ['p2']);
      expect(out[1].id, 'team-0');
      expect(out[1].members.map((e) => e.id), ['p0', 'p1']);
    });

    test('**メンバーの並びは混ぜない** (ユーザ決定 2026-12-03 案A)', () {
      final out = reindexThrowOrder(twoTeams());
      expect(out[0].members.map((e) => e.name), ['A', 'B']);
    });

    test('members は別リストにコピーする (元を触らない)', () {
      final src = twoTeams();
      final out = reindexThrowOrder(src);
      out[0].members.clear();
      expect(src[0].members, isNotEmpty);
    });

    test('個人戦でも通る (メンバーは空のまま)', () {
      final out = reindexThrowOrder(roster(['A', 'B']).reversed.toList());
      expect(out.map((e) => e.name), ['B', 'A']);
      expect(out.every((e) => e.members.isEmpty), isTrue);
      expect(out.map((e) => e.initialOrder), [0, 1]);
    });
  });

  group('チーム分けをシャッフルする', () {
    test('**全員にチームが付く**', () {
      final r = roster(['A', 'B', 'C', 'D', 'E']);
      final out = shuffleTeamAssign(roster: r, teamCount: 2);
      expect(out.length, 5);
      expect(out.values.every((v) => v >= 0 && v < 2), isTrue);
    });

    test('**人数はできるだけ均す** (5 人 2 チームなら 3 / 2)', () {
      final r = roster(['A', 'B', 'C', 'D', 'E']);
      final out = shuffleTeamAssign(roster: r, teamCount: 2);
      final counts = <int, int>{};
      for (final v in out.values) {
        counts[v] = (counts[v] ?? 0) + 1;
      }
      expect(counts[0], 3);
      expect(counts[1], 2);
    });

    test('3 チームでも均す (7 人なら 3 / 2 / 2)', () {
      final out = shuffleTeamAssign(
        roster: roster(['A', 'B', 'C', 'D', 'E', 'F', 'G']),
        teamCount: 3,
      );
      final counts = <int, int>{};
      for (final v in out.values) {
        counts[v] = (counts[v] ?? 0) + 1;
      }
      expect(counts[0], 3);
      expect(counts[1], 2);
      expect(counts[2], 2);
    });

    test('**乱数を固定すれば同じ結果**', () {
      final r = roster(['A', 'B', 'C', 'D']);
      final a = shuffleTeamAssign(roster: r, teamCount: 2, random: Random(42));
      final b = shuffleTeamAssign(roster: r, teamCount: 2, random: Random(42));
      expect(a, b);
    });

    test('**空のチームを作らない** (人数がチーム数以上なら)', () {
      final out = shuffleTeamAssign(
        roster: roster(['A', 'B', 'C', 'D']),
        teamCount: 4,
      );
      expect(out.values.toSet(), <int>{0, 1, 2, 3});
    });

    test('名簿が空でも落ちない', () {
      expect(shuffleTeamAssign(roster: <Player>[], teamCount: 2), isEmpty);
    });
  });
}
