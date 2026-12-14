import '../models/game_models.dart';
import 'game_logic.dart';

/// スコア表の過去の 1 投を訂正する (ユーザ要望 2026-12-15)。
///
/// Undo は直前の投擲しか直せない。ここでは**そのプレイヤーのセット内の
/// 投擲を先頭から投げ直して**、訂正後の得点・ミス数・控え (Undo 用) を
/// 作り直す。得点の計算はプレイヤーごとに独立しているので、他の人は
/// 触らない。
///
/// **試合の流れが変わる訂正は受け付けない。** 目標点に届く (セットが
/// 終わる)、失格の有無やタイミングが変わる、のどちらかになると、他の
/// プレイヤーの投げる順番やセットの結果まで変わってしまう。その場合は
/// Undo で戻して入れ直してもらう。
enum ThrowEditRejection {
  /// 訂正するとどこかで目標点ちょうどに届き、セットが終わってしまう。
  setWouldEnd,

  /// 訂正すると失格の有無・タイミングが変わる。
  disqualificationChanges,

  /// 37 点ルールは 37 点以上のときしか使えない (100均の 2 セット目は不可)。
  hillu37NotAllowed,

  /// 控えが足りない・合わない (古い版で始めた試合、システムが埋めた点)。
  noRecord,
}

/// 訂正後のプレイヤーの状態。
class ThrowEditResult {
  const ThrowEditResult({
    required this.scoreHistory,
    required this.scoreSnapshot,
    required this.missSnapshot,
    required this.currentScore,
    required this.consecutiveMisses,
    required this.isDisqualified,
    required this.bursted,
  });

  final List<int> scoreHistory;
  final List<int> scoreSnapshot;
  final List<int> missSnapshot;
  final int currentScore;
  final int consecutiveMisses;
  final bool isDisqualified;

  /// このセットで一度でもバーストしたか (勝ち方の文言に使う)。
  final bool bursted;
}

class ThrowEditOutcome {
  const ThrowEditOutcome._(this.result, this.rejection);

  final ThrowEditResult? result;
  final ThrowEditRejection? rejection;

  bool get ok => result != null;
}

/// 37 点ルールの 1 投だったか (控えから見分ける)。
///
/// 37 点以上から「0 点で 25 点に戻った」投擲。失格した投擲は直後が 0 点に
/// なるので見分けられないが、その場合はミスと扱っても結果は同じ (0 点で
/// 失格)。
bool _wasHillu37({
  required int points,
  required int pre,
  required int post,
  required int burstReset,
}) => points == 0 && pre >= 37 && post == burstReset;

/// [player] のこのセットの [index] 番目 (0 始まり) の投擲を [newPoints] に
/// 直したらどうなるか。[newHillu37] なら 37 点ルールの投擲にする。
///
/// [hyakinSet1Score] を渡すと 100均の 2 セット目として計算する
/// (目標 `100 - 1セット目`、戻り `75 - 1セット目`、37 点ルールなし)。
ThrowEditOutcome editThrow({
  required Player player,
  required int index,
  required int newPoints,
  bool newHillu37 = false,
  required MolkkyMatch match,
  int? hyakinSet1Score,
}) {
  final history = player.scoreHistory;
  final snaps = player.scoreSnapshot;
  final n = history.length;
  // システムが埋めた点 (生存者 1 人の補完) は控えを積まないので、控えの
  // 数が合わない。そういう記録は推測で触らない。
  if (index < 0 || index >= n || snaps.length != n) {
    return const ThrowEditOutcome._(null, ThrowEditRejection.noRecord);
  }
  if (newPoints < 0 || newPoints > 12) {
    return const ThrowEditOutcome._(null, ThrowEditRejection.noRecord);
  }

  final isHyakin2 = hyakinSet1Score != null;
  final target = isHyakin2 ? 100 - hyakinSet1Score : match.targetScore;
  final burstReset = isHyakin2 ? 75 - hyakinSet1Score : match.burstResetScore;
  if (newHillu37 && isHyakin2) {
    return const ThrowEditOutcome._(null, ThrowEditRejection.hillu37NotAllowed);
  }

  // 元の投擲が 37 点ルールだったかを、書き換える前に見分けておく。
  final hillu = List<bool>.generate(n, (i) {
    if (isHyakin2) return false;
    final post = i + 1 < n ? snaps[i + 1] : player.currentScore;
    return _wasHillu37(
      points: history[i],
      pre: snaps[i],
      post: post,
      burstReset: burstReset,
    );
  });

  // **控えが本当にこの投擲の記録か確かめる。** 元の投擲をそのまま再生して、
  // 控えと今の状態に一致しなければ触らない (古い版のデータ・想定外の経路)。
  if (player.missSnapshot.length != n) {
    return const ThrowEditOutcome._(null, ThrowEditRejection.noRecord);
  }
  final original = _replay(
    player: player,
    history: history,
    hillu: hillu,
    match: match,
    hyakinSet1Score: hyakinSet1Score,
    target: target,
  );
  final orig = original.player;
  if (original.rejection != null ||
      !_sameList(orig.scoreSnapshot, snaps) ||
      !_sameList(orig.missSnapshot, player.missSnapshot) ||
      orig.currentScore != player.currentScore ||
      orig.consecutiveMisses != player.consecutiveMisses ||
      orig.isDisqualified != player.isDisqualified) {
    return const ThrowEditOutcome._(null, ThrowEditRejection.noRecord);
  }

  // 最後の 1 投で失格していて、その直前が 37 点以上だった場合は、
  // ミスか 37 点ルールか控えから見分けられない (どちらも 0 点で失格)。
  // 訂正でその直前が 37 点未満になるなら、37 点ルールだった可能性が
  // あるので触らない。
  final lastAmbiguous =
      !isHyakin2 &&
      player.isDisqualified &&
      history.last == 0 &&
      snaps.last >= 37 &&
      index != n - 1;

  final newHistory = List<int>.from(history)..[index] = newPoints;
  final newHillu = List<bool>.from(hillu)..[index] = newHillu37;
  final edited = _replay(
    player: player,
    history: newHistory,
    hillu: newHillu,
    match: match,
    hyakinSet1Score: hyakinSet1Score,
    target: target,
  );
  if (edited.rejection != null) {
    return ThrowEditOutcome._(null, edited.rejection);
  }
  final temp = edited.player;
  if (lastAmbiguous && temp.scoreSnapshot.last < 37) {
    return const ThrowEditOutcome._(null, ThrowEditRejection.noRecord);
  }
  if (temp.isDisqualified != player.isDisqualified) {
    return const ThrowEditOutcome._(
      null,
      ThrowEditRejection.disqualificationChanges,
    );
  }
  final bursted = edited.bursted;

  return ThrowEditOutcome._(
    ThrowEditResult(
      scoreHistory: temp.scoreHistory,
      scoreSnapshot: temp.scoreSnapshot,
      missSnapshot: temp.missSnapshot,
      currentScore: temp.currentScore,
      consecutiveMisses: temp.consecutiveMisses,
      isDisqualified: temp.isDisqualified,
      bursted: bursted,
    ),
    null,
  );
}

/// 拒否の理由を画面に出す文に直す。
String throwEditRejectionMessage(ThrowEditRejection r) {
  switch (r) {
    case ThrowEditRejection.setWouldEnd:
      return 'この訂正だとセットが終わってしまいます。Undo で戻して入れ直してください';
    case ThrowEditRejection.disqualificationChanges:
      return 'この訂正だと失格が変わります。Undo で戻して入れ直してください';
    case ThrowEditRejection.hillu37NotAllowed:
      return '37 点ルールは 37 点以上のときだけ使えます';
    case ThrowEditRejection.noRecord:
      return 'この投擲は訂正できません。Undo で戻して入れ直してください';
  }
}

class _Replay {
  _Replay(this.player, this.rejection, this.bursted);

  final Player player;
  final ThrowEditRejection? rejection;
  final bool bursted;
}

bool _sameList(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// セットの頭から投げ直す。
_Replay _replay({
  required Player player,
  required List<int> history,
  required List<bool> hillu,
  required MolkkyMatch match,
  required int? hyakinSet1Score,
  required int target,
}) {
  final temp = Player(
    id: player.id,
    name: player.name,
    initialOrder: player.initialOrder,
  );
  temp.currentScore = player.scoreSnapshot.first;
  temp.consecutiveMisses = player.missSnapshot.first;
  var bursted = false;
  for (var i = 0; i < history.length; i++) {
    // 最後の 1 投より前に失格する = 失格のタイミングが変わる。
    if (temp.isDisqualified) {
      return _Replay(temp, ThrowEditRejection.disqualificationChanges, bursted);
    }
    final points = history[i];
    final isHillu = hillu[i];
    final pre = temp.currentScore;
    if (isHillu && pre < 37) {
      return _Replay(temp, ThrowEditRejection.hillu37NotAllowed, bursted);
    }
    final skittles = points == 0 ? <int>[] : <int>[points];
    if (hyakinSet1Score != null) {
      GameLogic.processHyakinSet2Throw(temp, skittles, match, hyakinSet1Score);
    } else {
      GameLogic.processThrow(temp, skittles, match, hillu37: isHillu);
    }
    if (!isHillu && points > 0 && pre + points > target) bursted = true;
    if (temp.currentScore == target) {
      return _Replay(temp, ThrowEditRejection.setWouldEnd, bursted);
    }
  }
  return _Replay(temp, null, bursted);
}
