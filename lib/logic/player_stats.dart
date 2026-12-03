// チーム戦の「個人別の成績」。
//
// **チームの得点を個人に割り振ることはできない。** モルックはバーストで
// 25 点に戻るので、チームの持ち点は投擲の足し算になっていない。
// なので個人の「合計点」は**その人が倒したピンの素点の合計**にする
// (ユーザ決定 2026-12-03)。
//
//   例: たけしが 12 → 8 → 0 と投げたら
//       合計 20 点 / 3 投 / 平均 6.7 点 / ミス率 33%
//
// チームがバーストしていても、個人の記録はそのまま積み上がる。
library;

import '../models/game_models.dart';

/// 個人 1 人ぶんの成績。
class PlayerStats {
  /// 名簿のプレイヤー id (= TeamMember.id)。
  final String memberId;
  final String name;

  /// 所属チームの表示名。
  final String teamName;

  /// 実際に投げた回数。**システムが埋めた得点は入らない。**
  final int throws;

  /// 倒したピンの素点の合計。
  final int totalPoints;

  /// ミス (0 点) の回数。
  final int misses;

  const PlayerStats({
    required this.memberId,
    required this.name,
    required this.teamName,
    required this.throws,
    required this.totalPoints,
    required this.misses,
  });

  /// 1 投あたりの平均点。**投げていなければ null** (「—」と出す)。
  ///
  /// 0 投を「平均 0 点」と出すと、**本当に 0 点だった人と区別が付かない**
  /// (ユーザ決定 2026-12-03: 行は出すが値は「—」)。
  double? get average => throws == 0 ? null : totalPoints / throws;

  /// ミス率 (0.0〜1.0)。投げていなければ null。
  double? get missRate => throws == 0 ? null : misses / throws;
}

/// 試合の記録から、個人別の成績を作る。
///
/// [players] はチーム (または個人)。[sets] は全セットの記録。
///
/// **投擲者は id で突き合わせる。** セット間でチーム内の順番を変えられる
/// ので、並び順で辿ると別人の成績になる。
///
/// **投擲者が記録されていないターンは数えない。** チーム戦より前の戦績や、
/// システムが自動で埋めた得点が該当する。推測で埋めると平均が狂う。
///
/// 出る順番は「チームの並び → チーム内の並び」。**1 投もしていない人も
/// 行は出す** (居たことが分かるように)。
List<PlayerStats> buildPlayerStats({
  required List<Player> players,
  required List<SetRecord> sets,
}) {
  final out = <PlayerStats>[];
  for (final team in players) {
    if (!team.isTeam) continue;
    for (final m in team.members) {
      var throws = 0;
      var total = 0;
      var misses = 0;
      for (final set in sets) {
        for (final turn in set.turns) {
          if (turn.throwerIds[team.id] != m.id) continue;
          final pts = turn.scores[team.id];
          if (pts == null) continue;
          throws++;
          total += pts;
          if (pts == 0) misses++;
        }
      }
      out.add(
        PlayerStats(
          memberId: m.id,
          name: m.name,
          teamName: team.displayName,
          throws: throws,
          totalPoints: total,
          misses: misses,
        ),
      );
    }
  }
  return out;
}

/// 平均点の表示。投げていなければ「—」。
String formatPlayerAverage(PlayerStats s) =>
    s.average == null ? '—' : s.average!.toStringAsFixed(1);

/// ミス率の表示。投げていなければ「—」。
String formatPlayerMissRate(PlayerStats s) =>
    s.missRate == null ? '—' : '${(s.missRate! * 100).round()}%';
