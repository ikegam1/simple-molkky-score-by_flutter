/// 手番の進め方・戻し方。**失格した人を飛ばすときの境目**だけを切り出してある。
///
/// ## なぜ要るのか (codex 指摘 2026-12-11)
///
/// 以前は「投げ順の最後の席の人が投げたらターン終わり」「先頭の席まで戻ったら
/// ターンの境目」と**席の番号で**判定していた。失格した人がいると、
/// どちらもずれる。
///
/// - **最後の席の人が失格していると、ターンの記録が保存されない。**
///   その前の人が投げた時点で次のターンに進むのに、「最後の席」に
///   誰も座らないので記録する条件を一度も満たさない
/// - **先頭の席の人が失格していると、取り消しが別の人の投擲を消す。**
///   次のターンの 2 番目の人から 1 つ戻すと先頭の席に着き、そこで止まって
///   **失格した人の昔の投擲**を消していた。本当は前のターンの最後の人
///
/// 失格した人がいなければ、どちらも以前と全く同じ答えになる。
library;

/// [current] の人が投げ終えたら、**そのターンが終わるか。**
///
/// 後ろの席に失格していない人が 1 人もいなければ終わり。次の手番は
/// 先頭に戻る (`_nextPlayer` と同じ判定)。
///
/// [disqualified] は**この投擲を反映した後の**失格状態。投げた本人が
/// いま失格になっても、後ろの人の状態だけを見るので答えは変わらない。
bool endsTurn(List<bool> disqualified, int current) {
  for (var i = current + 1; i < disqualified.length; i++) {
    if (!disqualified[i]) return false;
  }
  return true;
}

/// [findUndoTarget] の答え。
class UndoTarget {
  const UndoTarget(this.index, {required this.crossesTurn});

  /// 取り消す投擲を投げた人の席。
  final int index;

  /// 前のターンへ戻るか。戻るなら、保存してあるターンの記録を
  /// 1 つ取り出して、そのターンの途中に戻す必要がある。
  final bool crossesTurn;
}

/// 取り消すべき投擲を**投げた人**を探す。
///
/// [current] は次に投げる人の席。そこから 1 席ずつ戻り、
///
/// - 失格していない人 → その人が直前に投げている
/// - 失格している人でも、**そのターンに投げている** (投げて失格になった) → その人
/// - 失格していて、そのターンに投げていない → 飛ばす
///
/// 先頭の席より前に戻ったら前のターンへ。そこからは前のターンに
/// 投げた人 ([previousTurnThrowers]) で判断する。
///
/// [currentTurnThrowers] はいまのターンに投げた人の席。
/// 見つからなければ null (取り消すものが無い)。
UndoTarget? findUndoTarget({
  required List<bool> disqualified,
  required int current,
  required Set<int> currentTurnThrowers,
  required Set<int>? previousTurnThrowers,
}) {
  final n = disqualified.length;
  if (n == 0) return null;
  var crossed = false;
  var threw = currentTurnThrowers;
  var i = current - 1;
  // 1 周 + 1 席ぶんで必ず終わる (前のターンに戻れるのは 1 回だけ)。
  for (var guard = 0; guard <= n * 2; guard++) {
    if (i < 0) {
      if (crossed) return null;
      crossed = true;
      // 前のターンの記録が無い (以前の版で保存されなかった等) ときは、
      // 誰が投げたか分からない。失格していない人だけを候補にする。
      threw = previousTurnThrowers ?? const <int>{};
      i = n - 1;
      continue;
    }
    if (disqualified[i] && !threw.contains(i)) {
      i--;
      continue;
    }
    return UndoTarget(i, crossesTurn: crossed);
  }
  return null;
}

/// ターンの最初に投げる人の席。**先頭から見て最初の、失格していない人。**
///
/// 全員失格していれば 0 (以前と同じ)。
int firstActiveSeat(List<bool> disqualified) {
  for (var i = 0; i < disqualified.length; i++) {
    if (!disqualified[i]) return i;
  }
  return 0;
}
