import '../models/game_models.dart';

/// スコア表の「累計」列: このセットの [turn] 投目 (1 始まり) を投げた直後の
/// 点数。
///
/// **控え (投擲前の点) から引く。** 以前は投擲点を足し直していたので、
/// 37 点ルールで 25 点に戻ったことや、3 ミス失格で 0 点になったことが
/// 反映されなかった (ユーザ確認 2026-12-15)。
///
/// - 次の投擲の「投げる前の点」= この投擲の直後の点
/// - 最後の投擲なら今の点
/// - 最後にシステムが補完した 1 投があれば、その前は今の点から引く
/// - 控えが無い・合わない (古い版のデータ) ときは
///   従来どおり足し直す ([target] を超えたら [burstReset])。
///
/// 100均の 2 セット目は、呼び元で 1 セット目の点を足す。
int runningTotalAfter(
  Player p,
  int turn, {
  required int target,
  required int burstReset,
}) {
  final k = turn - 1;
  final history = p.scoreHistory;
  final snaps = p.scoreSnapshot;
  if (k < 0 || k >= history.length) return 0;
  if (snaps.length == history.length) {
    if (k + 1 < snaps.length) return snaps[k + 1];
    return p.currentScore;
  }
  // 生存者が 1 人になってシステムが残りを埋めた場合は、最後に控えの無い
  // 1 投が付く (今の点 = 目標点、その 1 投 = 目標点 - 直前の点)。
  // 補完したときは今の点がちょうど目標点。そうでなければ、控えが 1 件
  // 欠けた古いデータなので足し直す (codex 指摘 2026-12-15)。
  if (snaps.isNotEmpty &&
      snaps.length == history.length - 1 &&
      p.currentScore == target) {
    if (k + 1 < snaps.length) return snaps[k + 1];
    if (k == history.length - 1) return p.currentScore;
    return p.currentScore - history.last;
  }
  var tmp = 0;
  for (var i = 0; i <= k; i++) {
    tmp += history[i];
    if (tmp > target) tmp = burstReset;
  }
  return tmp;
}
