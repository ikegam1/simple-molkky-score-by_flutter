import '../models/live_match.dart';
import 'voice_score.dart';

/// 音響モデル (vosk-model-small-ja-0.22, 約 47MB) の置き場。live の親機の
/// 「声でスコア」と同じもの。ブラウザが IndexedDB に残すので、ふつうは
/// 取得は初回だけ (オリジンごとなので score と live では別々に取る)。
const String kRemoteVoiceModelUrl =
    'https://storage.googleapis.com/easy-molkky-live-voice/'
    'vosk-model-small-ja-0.22.tar.gz';

/// 子機の音声入力で、聞き取りを採るか捨てるかを決める (画面から切り離して
/// 試せるようにここに置く)。score と easy-molkky-live で**同じファイル**。
///
/// 判断そのものは親機の「声でスコア」と同じ [voiceGateDecide] を使う。
/// 子機ならではの点:
///
/// - **送る照合 (expectedSeq など) は「採ると決めた瞬間」の試合の状態で作る。**
///   照合が守るのは添えた投擲だけなので、古い発話に新しい状態を添えると
///   親機の照合を通ってしまう (codex 指摘 2026-12-19)。そこで、
///   **状態が変わる前に聞こえた音は全部捨てる** ([observeState])。
/// - 状態には「入力できない間 (送信中・ボタンが止まっている・長押し中)」も
///   含める。その間に聞こえた音を、解除されてから採らない。
/// - **親機や別の子機で入った点数もロックする** ([observeMatch])。
///   手入力の直後に周りが復唱しても、次の人の点数として入らない。
class RemoteVoiceInput {
  RemoteVoiceInput({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  /// 何代目の認識を見ているか。張り直すと JS 側の通し番号が 0 に戻る。
  int _session = 0;

  /// どこまで処理したか (JS 側の通し番号)。
  int _lastSeq = 0;

  /// いまの状態の鍵。変わったら [_stateSince] を取り直す。
  String? _stateKey;

  /// これより前に聞こえた音は捨てる。
  DateTime _stateSince = DateTime.fromMillisecondsSinceEpoch(0);

  /// 値 → その値が最後に入った時刻。
  final Map<int, DateTime> _scoreLockouts = <int, DateTime>{};

  /// 最後に取り消しを送ろうとした時刻。
  DateTime? _undoLockoutFrom;

  /// 状態が変わってから、これだけは聞こえた音を捨てる。
  ///
  /// **聞こえた時刻は少し新しく見える。** ブロック (約 85ms) の先頭の時刻を
  /// 受け取った時点に合わせて換算するので、収集とメインスレッドの待ちの
  /// ぶん後ろにずれる (codex 指摘 2026-12-19)。境目は捨てる側に倒す。
  static const Duration stateMargin = Duration(milliseconds: 300);

  /// JS 側に次に頼む「これより新しいもの」。
  int get sinceSeq => _lastSeq;

  /// いまの状態を知らせる。鍵が変わったら、それより前の音を捨てる。
  void observeState(String key) {
    if (key == _stateKey) return;
    _stateKey = key;
    _stateSince = _now().add(stateMargin);
  }

  /// 試合の知らせを受けたら呼ぶ。投擲が 1 つ進んでいたら、その点数を
  /// ロックする (親機・別の子機で入った分も含めて)。
  void observeMatch(LiveMatch? prev, LiveMatch? next) {
    final v = committedScoreBetween(prev, next);
    if (v != null) {
      noteCommitted(v);
    } else if (_isOneStepUndo(prev, next)) {
      // **親機や別の子機の取り消しにも、取り消しのロックを掛ける。**
      // 親機で取り消したあと周りが「ポイント 取り消し」と復唱すると、
      // 子機は新しい状態を添えて送れてしまい、もう一投消える
      // (codex 指摘 2026-12-19)。
      noteUndoAttempt();
    }
  }

  /// 通し番号が 1 進んだのに投擲が足されていない = 取り消し。
  /// (親機の通し番号は投擲と取り消しのたびに増える。)
  static bool _isOneStepUndo(LiveMatch? prev, LiveMatch? next) {
    if (prev == null || next == null) return false;
    if (prev.liveId != next.liveId) return false;
    return next.inputSeq == prev.inputSeq + 1;
  }

  /// 点数が入った。**その値だけ** [kVoiceLockout] のあいだ受けない。
  /// 取り消しのロックは解く (入れ直したあとにまた取り消せるように)。
  void noteCommitted(int score) {
    _scoreLockouts[score] = _now();
    _undoLockoutFrom = null;
  }

  /// 取り消しを送ろうとした。**入ったかに関わらず** 復唱を止める。
  void noteUndoAttempt() {
    _undoLockoutFrom = _now();
  }

  /// JS の返事を読み、採るものがあれば 1 つ返す。
  ///
  /// **1 回の返事で採るのは 1 つだけ。** 採れば状態が変わるので、同じ
  /// 返事の残りは古い音になる。残りは処理済みとして読み飛ばす。
  RemoteVoiceDecision? handle(Map<String, dynamic> status) {
    // **聞き取り中の返事だけ使う。** 止まった後に残っていた結果から
    // 入力を送らない (codex 指摘 2026-12-19)。
    if (status['status'] != 'listening' || status['running'] != true) {
      return null;
    }
    final session = voiceSessionOf(status);
    if (session != null && session != _session) {
      // 代が変わった。この返事は先頭が欠けているかもしれないので捨てて、
      // 次の往復で 0 から取り直す。
      _session = session;
      _lastSeq = 0;
      return null;
    }
    final nowMs = status['nowMs'];
    if (nowMs is! num) return null;
    final pollWall = _now();
    RemoteVoiceDecision? picked;
    for (final heard in voiceHeardFrom(status)) {
      if (heard.seq <= _lastSeq) continue;
      _lastSeq = heard.seq;
      if (picked != null) continue;
      DateTime? capturedAt;
      if (heard.atMs != null) {
        final ageMs = nowMs.toDouble() - heard.atMs!;
        capturedAt = pollWall.subtract(
          Duration(microseconds: (ageMs * 1000).round()),
        );
      }
      final decision = voiceGateDecide(
        parse: parseVoiceUtterance(heard.text),
        capturedAtMs: capturedAt?.millisecondsSinceEpoch.toDouble(),
        stateSinceMs: _stateSince.millisecondsSinceEpoch.toDouble(),
        scoreLockouts: <int, double>{
          for (final e in _scoreLockouts.entries)
            e.key: e.value.millisecondsSinceEpoch.toDouble(),
        },
        undoLockoutFromMs: _undoLockoutFrom?.millisecondsSinceEpoch.toDouble(),
        db: heard.db,
        dbStale: heard.dbStale,
      );
      if (decision.isUndo) {
        picked = RemoteVoiceDecision.undo(heard.text);
      } else if (decision.isScore && decision.score != null) {
        picked = RemoteVoiceDecision.score(decision.score!, heard.text);
      }
    }
    return picked;
  }
}

/// 採った入力。
class RemoteVoiceDecision {
  const RemoteVoiceDecision.score(int this.score, this.heard) : isUndo = false;

  const RemoteVoiceDecision.undo(this.heard) : score = null, isUndo = true;

  /// 点数 (0 はミス)。取り消しなら null。
  final int? score;

  final bool isUndo;

  /// 聞き取った文字列 (確かめる用)。
  final String heard;
}

/// [prev] から [next] で投擲が 1 つ進んでいたら、その点数を返す。
///
/// 親機の通し番号 (inputSeq) が 1 増え、**前の番の人の直近の投擲が
/// 増えていた**ときだけ。取り消し (同じく通し番号が増える) や、試合の
/// 付け替えでは返さない。
///
/// **その人の点か連続ミスも変わっていること。** 直近 3 投が `[5, 5, 5]`
/// のように同じ値だと、別の人の投擲を取り消しただけでも「1 つずれた」
/// ように見える (codex 指摘 2026-12-19)。投擲が足されたなら点 (0 以外)
/// か連続ミス (0) のどちらかは必ず変わる。
int? committedScoreBetween(LiveMatch? prev, LiveMatch? next) {
  if (prev == null || next == null) return null;
  if (prev.liveId != next.liveId) return null;
  if (next.inputSeq != prev.inputSeq + 1) return null;
  final i = prev.currentPlayerIndex;
  if (i < 0 || i >= prev.players.length || i >= next.players.length) {
    return null;
  }
  final before = prev.players[i].recentThrows;
  final after = next.players[i].recentThrows;
  if (after.isEmpty) return null;
  // 直近 3 投しか持っていないので、長さが増えたか、3 投のまま 1 つ
  // ずれたか (先頭が落ちて末尾が足された) で「足された」を見分ける。
  final appended =
      after.length == before.length + 1 ||
      (after.length == before.length &&
          before.length >= 2 &&
          _listEquals(before.sublist(1), after.sublist(0, after.length - 1)));
  if (!appended) return null;
  final p0 = prev.players[i];
  final p1 = next.players[i];
  final changed =
      p0.currentScore != p1.currentScore ||
      p0.consecutiveMisses != p1.consecutiveMisses ||
      p0.isDisqualified != p1.isDisqualified;
  return changed ? after.last : null;
}

bool _listEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
