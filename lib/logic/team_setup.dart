// チーム戦の組み立て。
//
// **画面から切り出してあるのは、ここを取り違えると試合が別物になるから。**
// 名簿 (個人) をチームに畳む所と、始められるかの判定だけを純粋な関数にして
// test から呼ぶ。
library;

import 'dart:math';

import '../models/game_models.dart';

/// チームが成立しているか。
///
/// **空のチームで始めさせない。** メンバーが居ないチームは
/// `members.isEmpty` になり、個人戦の Player と見分けが付かなくなる
/// (codex 指摘 2026-12-03)。
bool teamsAreValid({
  required List<Player> roster,
  required int teamCount,
  required Map<String, int> assign,
}) {
  if (teamCount < 2) return false;
  final counts = List<int>.filled(teamCount, 0);
  for (final p in roster) {
    final ti = assign[p.id] ?? 0;
    if (ti < 0 || ti >= teamCount) return false;
    counts[ti]++;
  }
  return counts.every((c) => c > 0);
}

/// 名簿からチームを組み立てる。
///
/// **メンバーの id には名簿のプレイヤー id をそのまま使う。**
/// 試合をまたいで同じ人を指せるので、個人別の成績を積める
/// (codex 指摘 2026-12-03: 並び順で覚えると並べ替えで別人になる)。
///
/// チーム内の並びは**名簿の並び順**。投げ順ルーレットはチームの並びだけを
/// 混ぜる (ユーザ決定 2026-12-03)。
List<Player> buildTeams({
  required List<Player> roster,
  required int teamCount,
  required Map<String, int> assign,
  required String Function(int teamNumber) nameFor,
}) {
  return <Player>[
    for (int ti = 0; ti < teamCount; ti++)
      Player(id: 'team-$ti', name: nameFor(ti + 1), initialOrder: ti)
        ..members = [
          for (final p in roster)
            if ((assign[p.id] ?? 0) == ti) TeamMember(id: p.id, name: p.name),
        ],
  ];
}

/// 投げ順ルーレットで決まった並びで、**新しい試合用に**作り直す。
///
/// `initialOrder` は同点のときの順位付けに使われる (`game_models.dart`)
/// ので、**投げ順と一致させる**。ここを振り直さないと、抽選で後ろに
/// なったチームが同点時に先に扱われる。
///
/// チームはメンバーを引き継ぐ (別リストにコピーする)。
///
/// **進行中の Player には使えない。** 得点も履歴も引き継がないので、
/// 試合が始まる前にだけ呼ぶこと。
List<Player> reindexThrowOrder(List<Player> order) => <Player>[
  for (int i = 0; i < order.length; i++)
    Player(id: order[i].id, name: order[i].name, initialOrder: i)
      ..members = List<TeamMember>.from(order[i].members),
];

/// チームの割り当てをランダムに振り直す (ユーザ要望 2026-12-07)。
///
/// **人数はできるだけ均す。** 5 人 2 チームなら 3 / 2 になる
/// (余りは若い番号のチームに付く)。
///
/// [random] はテストから固定するためのもの。省略すると毎回変わる。
Map<String, int> shuffleTeamAssign({
  required List<Player> roster,
  required int teamCount,
  Random? random,
}) {
  if (teamCount < 1) return <String, int>{};
  final shuffled = List<Player>.from(roster)..shuffle(random);
  return <String, int>{
    for (int i = 0; i < shuffled.length; i++) shuffled[i].id: i % teamCount,
  };
}

/// チーム数の上限。**人数より多いチームは作れない** (空ができるため)。
int maxTeamCount(int rosterSize) {
  if (rosterSize < 2) return 2;
  return rosterSize < 4 ? rosterSize : 4;
}

/// チーム数が変わったときに、はみ出した割り当てを振り直す。
///
/// 既定は上から順 (2 チームなら交互)。
Map<String, int> normalizeAssign({
  required List<Player> roster,
  required int teamCount,
  required Map<String, int> assign,
}) {
  final out = Map<String, int>.from(assign);
  for (int i = 0; i < roster.length; i++) {
    final id = roster[i].id;
    final cur = out[id];
    if (cur == null || cur < 0 || cur >= teamCount) {
      out[id] = i % teamCount;
    }
  }
  return out;
}
