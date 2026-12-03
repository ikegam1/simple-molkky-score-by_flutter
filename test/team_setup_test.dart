// チーム戦の組み立てのテスト。
//
// **取り違えると試合が別物になる所。** 名簿 (個人) をチームに畳むところと、
// 始めてよいかの判定を固定する。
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
      expect(teams[0].displayName, 'A/B');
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
}
