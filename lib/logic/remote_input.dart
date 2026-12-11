/// 別のスマホ (子機) からの点数入力。
///
/// **試合の状態を持つのは親機だけ。** 子機は「このボタンが押された」と
/// 伝えるだけで、点数の計算もターンの進め方も親機が手で押したときと
/// 同じ処理で行う。
///
/// 子機は押した時点で見えていた「何セット目・何ターン目・誰の番か」を
/// 一緒に送る。親機の状態と合わなければ捨てる。これで
/// - 2 台で同時に押しても二重に入らない (先に届いた方だけ入る)
/// - 2 台で同時に「取り消し」しても 2 投ぶん消えない
/// - 親機が裏に回っていて後からまとめて届いても、古い入力は入らない
library;

import 'dart:math';

/// 入力用 URL の合言葉 (= Firestore の文書 ID) の長さ。
///
/// 見る用の liveId (8 文字) とは別に作る。**見る用の URL を知っている
/// だけでは入力できない**ようにするため。推測されないよう長めにする。
const int kRemoteTokenLength = 24;

const String _tokenChars =
    'abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';

String generateRemoteToken([Random? random]) {
  final rand = random ?? Random.secure();
  final sb = StringBuffer();
  for (var i = 0; i < kRemoteTokenLength; i++) {
    sb.write(_tokenChars[rand.nextInt(_tokenChars.length)]);
  }
  return sb.toString();
}

/// 入力用 URL。
String remoteInputUrl(String token) =>
    'https://easy-molkky-score.ikegam1.com/#/remote/$token';

/// URL の `#/remote/<token>` から合言葉を取り出す。合わなければ null。
String? parseRemoteToken(String fragment) {
  final m = RegExp(r'^/?remote/([A-Za-z0-9]{16,64})/?$').firstMatch(fragment);
  return m?.group(1);
}

enum RemoteCommandType { score, undo }

/// 子機から届いた 1 件。
class RemoteCommand {
  const RemoteCommand({
    required this.type,
    required this.value,
    required this.expectedSet,
    required this.expectedTurn,
    required this.expectedPlayerIndex,
    required this.expectedSeq,
    this.expectedThrowerId,
    this.annotation = 0,
  });

  final RemoteCommandType type;

  /// 点数 (0 = ミス)。取り消しでは 0。
  final int value;

  final int expectedSet;
  final int expectedTurn;
  final int expectedPlayerIndex;

  /// チーム戦で、次に投げるメンバーの id。個人戦では null。
  final String? expectedThrowerId;

  /// 親機の入力の通し番号 ([RemoteHostState.seq])。
  final int expectedSeq;

  /// 投擲の印 (親機の長押し+フリックと同じ)。
  /// 0=なし / 1=◯ 狙い通り / 2=□ ガシャ狙い通り / 3=寄せ / 4=飛ばし。
  /// ミス (0 点) と取り消しでは常に 0。
  final int annotation;

  Map<String, dynamic> toMap() => <String, dynamic>{
    'type': type.name,
    'value': value,
    'expectedSet': expectedSet,
    'expectedTurn': expectedTurn,
    'expectedPlayerIndex': expectedPlayerIndex,
    'expectedThrowerId': expectedThrowerId,
    'expectedSeq': expectedSeq,
    'annotation': annotation,
  };

  /// 読めないものは null (捨てる)。
  static RemoteCommand? fromMap(Map<String, dynamic> map) {
    final typeName = map['type'];
    final type =
        RemoteCommandType.values.where((t) => t.name == typeName).firstOrNull;
    final value = map['value'];
    final set = map['expectedSet'];
    final turn = map['expectedTurn'];
    final player = map['expectedPlayerIndex'];
    final thrower = map['expectedThrowerId'];
    final seq = map['expectedSeq'];
    if (seq is! int) return null;
    // 古い子機ページは送ってこないので、無ければ印なし。
    final ann = map['annotation'] ?? 0;
    if (ann is! int || ann < 0 || ann > 4) return null;
    if (type == null || value is! int || set is! int || turn is! int) {
      return null;
    }
    if (player is! int) return null;
    if (thrower != null && thrower is! String) return null;
    if (value < 0 || value > 12) return null;
    return RemoteCommand(
      type: type,
      value: value,
      expectedSet: set,
      expectedTurn: turn,
      expectedPlayerIndex: player,
      expectedThrowerId: thrower as String?,
      expectedSeq: seq,
      // ミスと取り消しに印は付かない。
      annotation: (type == RemoteCommandType.score && value > 0) ? ann : 0,
    );
  }
}

/// 親機のいまの状態 (判定に要るものだけ)。
class RemoteHostState {
  const RemoteHostState({
    required this.setIndex,
    required this.turn,
    required this.playerIndex,
    required this.throwerId,
    required this.isSetFinished,
    required this.isEnded,
    required this.waitingSecondDigit,
    required this.seq,
    this.hostDialogOpen = false,
  });

  final int setIndex;
  final int turn;
  final int playerIndex;

  /// チーム戦で次に投げるメンバーの id。個人戦では null。
  final String? throwerId;

  /// セットの確定待ち (親機で確認ダイアログを出している)。
  final bool isSetFinished;

  final bool isEnded;

  /// 親機で「1」を押して、10/11/12 になるかを待っている間。
  final bool waitingSecondDigit;

  /// 親機の入力の通し番号。投擲を入れるたび・取り消すたびに 1 増える。
  ///
  /// **セット・ターン・番だけでは足りない。** 取り消すとそれらが元に
  /// 戻るので、取り消す前の状態を見て押された古い入力が通ってしまう
  /// (codex 指摘 2026-12-11)。通し番号は戻らない。
  final int seq;

  /// 親機で何かのダイアログ (投げ順の変更・設定など) が開いている。
  /// その間に点が入ると、ダイアログの確定で記録が食い違う。
  final bool hostDialogOpen;

  /// セット最初の投擲の前。ここで取り消すと親機は投げ順の変更を
  /// 出すので、子機からの取り消しは受けない。
  bool get isBeforeFirstThrow => turn == 1 && playerIndex == 0;
}

enum RemoteDecision {
  /// 点数として入れる。
  applyScore,

  /// 直前の投擲を取り消す。
  applyUndo,

  /// 子機が見ていた状態と違う (もう誰かが入れた・古い)。
  stale,

  /// 親機がいま受け付けられない (セットの確定待ち・2 桁目の待ち・試合終了)。
  busy,

  /// 取り消すものが無い。
  nothingToUndo,
}

RemoteDecision decideRemoteCommand(RemoteCommand cmd, RemoteHostState host) {
  if (host.isEnded || host.isSetFinished) return RemoteDecision.busy;
  if (host.hostDialogOpen) return RemoteDecision.busy;
  // **親機で打っている途中の「1」を壊さない。** ここで入れると、待っていた
  // 1 が黙って消える (親機の入力の都合を子機が上書きしてしまう)。
  if (host.waitingSecondDigit) return RemoteDecision.busy;
  if (cmd.expectedSeq != host.seq ||
      cmd.expectedSet != host.setIndex ||
      cmd.expectedTurn != host.turn ||
      cmd.expectedPlayerIndex != host.playerIndex ||
      cmd.expectedThrowerId != host.throwerId) {
    return RemoteDecision.stale;
  }
  switch (cmd.type) {
    case RemoteCommandType.score:
      return RemoteDecision.applyScore;
    case RemoteCommandType.undo:
      // 親機の「戻る」はここで投げ順の変更ダイアログを出す。子機から
      // 親機の画面にダイアログを出させない。
      if (host.isBeforeFirstThrow) return RemoteDecision.nothingToUndo;
      return RemoteDecision.applyUndo;
  }
}

/// 長押ししたあと指を動かした向きから、投擲の印を決める (親機と同じ)。
///
/// 上=□ ガシャ狙い通り (2)・下=◯ 狙い通り (1)・左=寄せ (3)・右=飛ばし (4)。
/// [kAnnotationFlickThreshold] 未満しか動かしていなければ印なし (0)。
const double kAnnotationFlickThreshold = 22;

int annotationFromFlick(double dx, double dy) {
  if (dx * dx + dy * dy <
      kAnnotationFlickThreshold * kAnnotationFlickThreshold) {
    return 0;
  }
  if (dy.abs() >= dx.abs()) return dy < 0 ? 2 : 1;
  return dx < 0 ? 3 : 4;
}

/// 印の表示名。
String annotationLabel(int annotation) => switch (annotation) {
  1 => '◯ 狙い通り',
  2 => '□ ガシャ狙い通り',
  3 => '寄せ',
  4 => '飛ばし',
  _ => '',
};
