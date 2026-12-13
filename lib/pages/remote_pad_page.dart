import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../logic/remote_input.dart';
import '../models/live_match.dart';
import '../services/live_match_service.dart';
import '../services/remote_input_service.dart';
import '../ui/app_colors.dart';
import '../ui/app_theme.dart';
import '../ui/app_tokens.dart';
import '../utils/remote_pad_device.dart';

/// 別のスマホ (子機) から点数を入れるページ (`/#/remote/<token>`)。
///
/// **OBS 用のライブ表示 (`/#/live/<id>`) とは別のページ。** あちらは配信に
/// 重ねるので、ボタンを出さない。
///
/// 試合の状態を持つのは親機だけ。ここは押されたボタンを親機に伝え、
/// 結果はライブ表示と同じ文書 (liveMatches) を見て出す。
class RemotePadPage extends StatefulWidget {
  const RemotePadPage({
    super.key,
    required this.token,
    this.watchToken,
    this.watchMatch,
    this.send,
    this.newId,
    this.signIn,
    this.now,
    this.version,
  });

  final String token;

  /// 画面に出す版の番号 (例 `v2.0.6`)。どの版が動いているか分かるように。
  final String? version;

  /// 以下はテストで差し替える。省略時は Firestore を使う。
  final Stream<RemoteTokenInfo?> Function(String token)? watchToken;
  final Stream<LiveMatch?> Function(String liveId)? watchMatch;
  final Future<void> Function(String token, String id, RemoteCommand cmd)? send;

  /// 入力の ID を作る (テストで差し替える)。
  final String Function(String token)? newId;

  /// 匿名ログイン (テストで差し替える)。
  final Future<void> Function()? signIn;

  /// いまの時刻 (テストで差し替える)。
  final DateTime Function()? now;

  @override
  State<RemotePadPage> createState() => _RemotePadPageState();
}

/// 送った入力の行方。
enum RemoteSendState { idle, sending, applied, notApplied }

/// 同じ番号をもう一度押すと「◯ 狙い通り」になる間 (親機と同じ 0.3 秒)。
///
/// 子機では 1 回目を**この間だけ待ってから送る。** 親機のように「送った
/// あとで印を付け直す」と、送信中は次を押せない子機では 2 回目が届かない。
const Duration kRemoteDoubleTapWindow = Duration(milliseconds: 300);

/// 押してから、親機の状態が変わるのを待つ時間。過ぎたら「入りませんでした」。
const Duration kRemoteApplyTimeout = Duration(seconds: 8);

class _RemotePadPageState extends State<RemotePadPage> {
  RemoteInputService? _remoteService;
  LiveMatchService? _liveService;

  Stream<RemoteTokenInfo?> _watchToken(String token) =>
      widget.watchToken?.call(token) ??
      (_remoteService ??= RemoteInputService()).watchToken(token);

  Stream<LiveMatch?> _watchMatch(String liveId) =>
      widget.watchMatch?.call(liveId) ??
      (_liveService ??= LiveMatchService()).watchLiveMatch(liveId);

  Future<void> _sendCommand(String token, String id, RemoteCommand cmd) =>
      widget.send?.call(token, id, cmd) ??
      (_remoteService ??= RemoteInputService()).sendCommand(token, id, cmd);

  String _newCommandId(String token) =>
      widget.newId?.call(token) ??
      (_remoteService ??= RemoteInputService()).newCommandId(token);

  StreamSubscription<RemoteTokenInfo?>? _tokenSub;
  StreamSubscription<LiveMatch?>? _liveSub;

  /// いま見ている試合。親機が次の試合に付け替えたら変わる。
  String? _liveId;

  /// いまの受け付けの回 ([RemoteTokenInfo.session])。
  String? _session;

  /// 押し始めたときの受け付けの回。送る入力に添える。
  String? _pressedSession;

  /// 画面を消させない・効果音 (ブラウザ)。
  final RemotePadDevice _device = RemotePadDevice();

  /// 送った入力の種類 (入ったときに鳴らす音)。score / miss / undo。
  String? _sentSound;

  /// 「次の試合を待っています」の期限が来たら描き直す。
  Timer? _idleTimer;

  DateTime _now() => widget.now?.call() ?? DateTime.now();

  bool _loading = true;
  String? _error;
  RemoteTokenInfo? _token;
  LiveMatch? _match;

  RemoteSendState _send = RemoteSendState.idle;
  String? _sentLabel;

  /// 送った入力の ID。親機の返事 (合言葉の文書の lastCommandId) と比べる。
  String? _sentId;
  Timer? _applyTimer;

  /// 1 回目を押して、2 回目 (◯ 狙い通り) を待っている番号。
  int? _tapNum;
  Timer? _tapTimer;

  /// **押し始めたときに見えていた試合の状態。** 送るときの照合はこれで
  /// 作る。待っている間 (0.3 秒・長押し中) に親機の番が進んでも、押した
  /// ときの人の投擲として送る。進んでいれば親機が「古い」として捨てる
  /// (codex 指摘 2026-12-12: 送る時点の状態で作ると次の人に入っていた)。
  LiveMatch? _pressedMatch;

  /// 長押しのピッカーを出しているキー。ほかのキーの長押しは受けない。
  int? _pickerKeyNum;

  /// 長押しのフリックで選んでいる印 (ピッカーの表示用)。
  final ValueNotifier<int> _flickAnnotation = ValueNotifier<int>(0);
  OverlayEntry? _picker;

  @override
  void initState() {
    super.initState();
    _device.start();
    unawaited(_start());
  }

  Future<void> _start() async {
    try {
      if (widget.signIn != null) {
        await widget.signIn!();
      } else if (FirebaseAuth.instance.currentUser == null) {
        await FirebaseAuth.instance.signInAnonymously();
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '接続できませんでした。通信を確認して開き直してください';
      });
      return;
    }
    _tokenSub = _watchToken(widget.token).listen(
      (info) {
        if (!mounted) return;
        setState(() {
          _token = info;
          _checkAck();
          if (info == null) {
            _loading = false;
            _error = 'この入力用 URL は使えません (期限切れか、URL が違います)';
          }
        });
        _scheduleIdleTick(info);
        if (info == null) return;
        // 受け付けの回が変わった (付け替え・再開)。前の回の操作は捨てる。
        if (_session != null && info.session != _session) _dropPending();
        _session = info.session;
        if (info.liveId != _liveId) _followMatch(info.liveId);
      },
      onError: (_) {
        if (!mounted) return;
        setState(() {
          _loading = false;
          _error = 'この入力用 URL は使えません (期限切れか、URL が違います)';
        });
      },
    );
  }

  /// 見る試合を [liveId] にする。親機が次の試合に付け替えたときは、
  /// **前の試合の途中の操作を全部捨てる** (待っている 1 回目・長押し・
  /// 送信中の表示)。前の試合を見て押したものを新しい試合に送らない。
  void _followMatch(String liveId) {
    final switching = _liveId != null;
    _liveId = liveId;
    unawaited(_liveSub?.cancel());
    if (switching) {
      _dropPending();
      setState(() {
        _match = null;
        _loading = true;
      });
    }
    _liveSub = _watchMatch(liveId).listen((m) {
      // 付け替えの直後に、前の試合の知らせが遅れて届いても使わない。
      if (liveId != _liveId) return;
      if (m != null && m.liveId != liveId) return;
      _onMatch(m);
    }, onError: (_) {});
  }

  /// 待っている 1 回目・長押し・送信中の表示を捨てる。
  void _dropPending() {
    _tapTimer?.cancel();
    _tapNum = null;
    _pressedMatch = null;
    _pressedSession = null;
    _applyTimer?.cancel();
    _dismissPicker();
    setState(() {
      _send = RemoteSendState.idle;
      _sentId = null;
      _sentLabel = null;
      _sentSound = null;
    });
  }

  /// 待ちの期限 (3 分) が来たら表示を変える。
  void _scheduleIdleTick(RemoteTokenInfo? info) {
    _idleTimer?.cancel();
    final since = info?.idleSince;
    if (info == null || !info.idle || since == null) return;
    final left = since.add(kRemoteReuseWindow).difference(_now());
    if (left.isNegative) return;
    _idleTimer = Timer(left + const Duration(seconds: 1), () {
      if (mounted) setState(() {});
    });
  }

  void _onMatch(LiveMatch? m) {
    if (!mounted) return;
    setState(() {
      _loading = false;
      _match = m;
    });
  }

  /// 親機の返事を見る。**自分の入力の ID で判定する。** 親機の状態が
  /// 変わっただけでは、親機で手入力した分かもしれない (codex 指摘)。
  void _checkAck() {
    final t = _token;
    if (_send != RemoteSendState.sending || t == null || _sentId == null) {
      return;
    }
    if (t.lastCommandId != _sentId) return;
    _applyTimer?.cancel();
    final applied = t.lastCommandApplied ?? false;
    _send = applied ? RemoteSendState.applied : RemoteSendState.notApplied;
    // 親機に入ったときだけ鳴らす (利用者の要望 2026-12-13)。
    final sound = _sentSound;
    if (applied && sound != null) _device.play(sound);
    _sentSound = null;
  }

  @override
  void dispose() {
    _tokenSub?.cancel();
    _liveSub?.cancel();
    _applyTimer?.cancel();
    _tapTimer?.cancel();
    _idleTimer?.cancel();
    _device.dispose();
    _picker?.remove();
    _flickAnnotation.dispose();
    super.dispose();
  }

  /// いまボタンを押せるか。押せないときは理由を返す。
  String? _blockedReason() {
    final t = _token;
    final m = _match;
    if (t == null || m == null) return '試合の情報を読み込んでいます';
    if (t.isExpired) return 'この入力用 URL は期限切れです';
    if (t.idle) {
      return t.idleExpired(_now())
          ? '試合が終わりました。次の試合では親機で新しい入力用 URL を'
              '出してもらってください'
          : '親機で次の試合が始まるのを待っています (3 分以内に始まれば'
              'このまま入力できます)';
    }
    if (!t.enabled) return '親機で入力の受け付けが止められています';
    if (m.isEnded) return '試合が終わりました';
    if (m.isSetFinished) return '親機でセットの結果を確認しています';
    if (_send == RemoteSendState.sending) return null;
    return null;
  }

  /// 点数ボタンを押した。**0.3 秒待ってから送る。** その間に同じ番号を
  /// もう一度押したら「◯ 狙い通り」を付けて 1 回だけ送る (親機と同じ操作)。
  void _onKeyTap(int n) {
    _device.onUserGesture();
    if (_tapNum != null && (_tapTimer?.isActive ?? false)) {
      // 同じ番号なら ◯ 狙い通り。**違う番号は受けない** (先に押した方を
      // 待っているあいだに順番が入れ替わらないように)。
      if (_tapNum == n) {
        _tapTimer!.cancel();
        _tapNum = null;
        _press(
          RemoteCommandType.score,
          n,
          annotation: 1,
          snapshot: _pressedMatch,
        );
      }
      return;
    }
    if (_pickerKeyNum != null) return;
    _tapNum = n;
    _pressedMatch = _match;
    _pressedSession = _session;
    _tapTimer = Timer(kRemoteDoubleTapWindow, () {
      final waiting = _tapNum;
      _tapNum = null;
      if (waiting != null && mounted) {
        _press(RemoteCommandType.score, waiting, snapshot: _pressedMatch);
      }
    });
    setState(() {});
  }

  /// 1 回目の点数を待っているあいだ。ミス・取り消し・ほかの番号は受けない。
  bool get _waitingSecondTap => _tapTimer?.isActive ?? false;

  void _dismissPicker() {
    _picker?.remove();
    _picker = null;
    _pickerKeyNum = null;
    _flickAnnotation.value = 0;
  }

  /// 長押しを始めた。指の周りに印のピッカーを出す。
  void _onKeyLongPressStart(int n, Offset globalPos) {
    _device.onUserGesture();
    // 1 回目を待っている・別のキーを長押ししているときは受けない。
    if (_waitingSecondTap || _pickerKeyNum != null) return;
    _pressedMatch = _match;
    _pressedSession = _session;
    _pickerKeyNum = n;
    _flickAnnotation.value = 0;
    _picker?.remove();
    _picker = OverlayEntry(
      builder:
          (_) => _FlickPicker(center: globalPos, selected: _flickAnnotation),
    );
    Overlay.of(context).insert(_picker!);
  }

  void _onKeyLongPressMove(int n, Offset fromOrigin) {
    if (_pickerKeyNum != n) return;
    _flickAnnotation.value = annotationFromFlick(fromOrigin.dx, fromOrigin.dy);
  }

  /// 長押しが途中で切れた (指が外れた・ボタンが止まった)。何も送らない。
  void _onKeyLongPressCancel(int n) {
    if (_pickerKeyNum == n) _dismissPicker();
  }

  /// 指を離した。選んだ印を付けて送る (動かしていなければ印なし)。
  void _onKeyLongPressEnd(int n) {
    // ピッカーを出したキーだけ。2 本指で別のキーの印が付かないように。
    if (_pickerKeyNum != n) return;
    final ann = _flickAnnotation.value;
    _dismissPicker();
    _press(
      RemoteCommandType.score,
      n,
      annotation: ann,
      snapshot: _pressedMatch,
    );
  }

  Future<void> _press(
    RemoteCommandType type,
    int value, {
    int annotation = 0,
    LiveMatch? snapshot,
  }) async {
    final m = snapshot ?? _match;
    // 押し始めた後に回が変わっていたら送らない (付け替え・再開の直後)。
    final session = snapshot != null ? _pressedSession : _session;
    if (snapshot != null && session != _session) return;
    if (m == null || _blockedReason() != null) return;
    if (_send == RemoteSendState.sending) return;
    final cmd = RemoteCommand(
      type: type,
      value: value,
      expectedSet: m.currentSetIndex,
      expectedTurn: m.currentTurnInSet,
      expectedPlayerIndex: m.currentPlayerIndex,
      expectedThrowerId: m.currentThrowerId,
      expectedSeq: m.inputSeq,
      annotation: annotation,
      expectedSession: session,
    );
    setState(() {
      _send = RemoteSendState.sending;
      // **送る前に ID を決めて覚える。** 親機の返事が書き込みの完了より
      // 先に届いても取りこぼさない。
      _sentId = _newCommandId(widget.token);
      _sentSound =
          type == RemoteCommandType.undo
              ? 'undo'
              : (value == 0 ? 'miss' : 'score');
      _sentLabel =
          type == RemoteCommandType.undo
              ? '取り消し'
              : (value == 0
                  ? 'ミス'
                  : (annotation == 0
                      ? '$value点'
                      : '$value点 ${annotationLabel(annotation)}'));
    });
    _applyTimer?.cancel();
    _applyTimer = Timer(kRemoteApplyTimeout, () {
      if (!mounted || _send != RemoteSendState.sending) return;
      setState(() => _send = RemoteSendState.notApplied);
    });
    final id = _sentId!;
    try {
      await _sendCommand(widget.token, id, cmd);
    } catch (_) {
      // 付け替えなどで、もう別の入力を待っているなら触らない。
      if (!mounted || _sentId != id) return;
      _applyTimer?.cancel();
      setState(() => _send = RemoteSendState.notApplied);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      backgroundColor: c.page,
      appBar: AppBar(
        title: const Text('スコア入力'),
        centerTitle: false,
        actions: <Widget>[
          Padding(
            padding: const EdgeInsets.only(right: AppSpace.md),
            child: Center(
              child: Text(
                widget.version == null
                    ? 'Easy Molkky Score'
                    : 'Easy Molkky Score ${widget.version}',
                key: const ValueKey<String>('remote-version'),
                style: TextStyle(fontSize: 12, color: c.inkMuted),
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(child: _buildBody(context)),
    );
  }

  Widget _buildBody(BuildContext context) {
    final c = context.colors;
    if (_error != null) {
      return _Message(icon: Icons.link_off, text: _error!);
    }
    final m = _match;
    if (_loading || m == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final blocked = _blockedReason();
    final canPress = blocked == null && _send != RemoteSendState.sending;
    // ボタンが止まると長押しの終わりが届かない。ピッカーを残さない。
    if (!canPress && _picker != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _dismissPicker();
      });
    }
    final current =
        m.currentPlayerIndex >= 0 && m.currentPlayerIndex < m.players.length
            ? m.players[m.currentPlayerIndex]
            : null;
    final who = m.currentThrowerName ?? current?.name ?? '';
    return LayoutBuilder(
      builder: (context, box) {
        // 小さい画面ではボタンを低くする (8 人ぶんの点と並べても収まるよう)。
        final rows = (m.players.length + 3) ~/ 4;
        // タイルは名前・点・直近 3 投の 3 段 (約 64px)。
        final fixed = 92.0 + rows * 64.0 + 40 + AppSpace.sm * 3 + 60;
        final keyHeight = ((box.maxHeight - fixed) / 4.4).clamp(38.0, 64.0);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            // ── いまの番 ─────────────────────────────────────
            Container(
              key: const ValueKey<String>('remote-current'),
              margin: const EdgeInsets.fromLTRB(
                AppSpace.md,
                AppSpace.md,
                AppSpace.md,
                AppSpace.sm,
              ),
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpace.lg,
                vertical: AppSpace.md,
              ),
              decoration: BoxDecoration(
                color: c.turnHighlight,
                borderRadius: AppRadius.cardAll,
                border: Border.all(color: c.turnHighlightBorder, width: 1.5),
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'SET ${m.currentSetIndex} ・ ターン ${m.currentTurnInSet}',
                          style: TextStyle(fontSize: 12, color: c.inkSecondary),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '$who の番',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: AppWeight.bold,
                            color: c.ink,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (current != null)
                    Text(
                      '${current.currentScore}',
                      style: TextStyle(
                        fontSize: 36,
                        fontWeight: AppWeight.numeral,
                        color: c.accentInk,
                        fontFeatures: kTabularFigures,
                      ),
                    ),
                ],
              ),
            ),
            // ── 全員の点 (8 人まで) ─────────────────────────────
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
              child: _PlayerGrid(match: m),
            ),
            const SizedBox(height: AppSpace.sm),
            // ── 送った入力の行方 ───────────────────────────────
            _StatusBar(blocked: blocked, send: _send, label: _sentLabel),
            const Spacer(),
            // ── 点数ボタン ───────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpace.md,
                0,
                AppSpace.md,
                AppSpace.md,
              ),
              child: _Keypad(
                keyHeight: keyHeight,
                enabled: canPress,
                onKeyTap: _onKeyTap,
                onKeyLongPressStart: _onKeyLongPressStart,
                onKeyLongPressMove: _onKeyLongPressMove,
                onKeyLongPressCancel: _onKeyLongPressCancel,
                onKeyLongPressEnd: _onKeyLongPressEnd,
                onMiss: () {
                  _device.onUserGesture();
                  if (_waitingSecondTap || _pickerKeyNum != null) return;
                  _press(RemoteCommandType.score, 0);
                },
                onUndo: () {
                  _device.onUserGesture();
                  if (_waitingSecondTap || _pickerKeyNum != null) return;
                  _press(RemoteCommandType.undo, 0);
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 48, color: c.inkMuted),
            const SizedBox(height: AppSpace.md),
            Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 16, color: c.inkSecondary),
            ),
          ],
        ),
      ),
    );
  }
}

class _PlayerGrid extends StatelessWidget {
  const _PlayerGrid({required this.match});
  final LiveMatch match;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final players = match.players;
    // 8 人でも 2 段に収まるよう、4 列で並べる。少ないときは人数ぶん。
    final cols = players.length <= 4 ? players.length.clamp(1, 4) : 4;
    return LayoutBuilder(
      builder: (context, box) {
        const gap = AppSpace.xs;
        final w = (box.maxWidth - gap * (cols - 1)) / cols;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: <Widget>[
            for (var i = 0; i < players.length; i++)
              SizedBox(
                width: w,
                child: _PlayerTile(
                  player: players[i],
                  isCurrent: i == match.currentPlayerIndex,
                  colors: c,
                ),
              ),
          ],
        );
      },
    );
  }
}

class _PlayerTile extends StatelessWidget {
  const _PlayerTile({
    required this.player,
    required this.isCurrent,
    required this.colors,
  });
  final LivePlayer player;
  final bool isCurrent;
  final AppColors colors;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    final muted = player.isDisqualified;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.sm,
        vertical: AppSpace.xs + 2,
      ),
      decoration: BoxDecoration(
        color: isCurrent ? c.accent : c.surface,
        borderRadius: AppRadius.keyAll,
        border: Border.all(color: isCurrent ? c.accent : c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            player.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              color:
                  isCurrent
                      ? c.onAccent
                      : (muted ? c.inkMuted : c.inkSecondary),
              decoration: muted ? TextDecoration.lineThrough : null,
            ),
          ),
          Row(
            children: <Widget>[
              Flexible(
                child: Text(
                  '${player.currentScore}',
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: AppWeight.numeral,
                    fontFeatures: kTabularFigures,
                    color:
                        isCurrent ? c.onAccent : (muted ? c.inkMuted : c.ink),
                  ),
                ),
              ),
              const SizedBox(width: 2),
              // 獲得セット数 (利用者の要望 2026-12-13)。数が分かるように ★2。
              if (player.setsWon > 0)
                Padding(
                  padding: const EdgeInsets.only(right: 2),
                  child: Text(
                    '★${player.setsWon}',
                    key: const ValueKey<String>('remote-sets-won'),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: AppWeight.bold,
                      color: isCurrent ? c.onAccent : c.accentInk,
                    ),
                  ),
                ),
              if (player.consecutiveMisses > 0)
                Text(
                  '☠' * player.consecutiveMisses.clamp(0, 3),
                  style: TextStyle(
                    fontSize: 11,
                    color: isCurrent ? c.onAccent : c.danger,
                  ),
                ),
            ],
          ),
          // 直近 3 投 (いまのセット)。古い順に左から (利用者の要望 2026-12-13)。
          Text(
            player.recentThrows.isEmpty ? '-' : player.recentThrows.join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontFeatures: kTabularFigures,
              color: isCurrent ? c.onAccent : c.inkMuted,
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({
    required this.blocked,
    required this.send,
    required this.label,
  });
  final String? blocked;
  final RemoteSendState send;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (String? text, Color? bg, Color? fg) = switch (send) {
      _ when blocked != null => (blocked, c.warningSoft, c.warningInk),
      RemoteSendState.sending => ('「$label」を送っています…', c.infoSoft, c.infoInk),
      RemoteSendState.applied => (
        '「$label」が入りました',
        c.successSoft,
        c.successInk,
      ),
      RemoteSendState.notApplied => (
        '「$label」は入りませんでした。ほかの入力が先に入ったか、親機で操作中です',
        c.dangerSoft,
        c.dangerInk,
      ),
      RemoteSendState.idle => (null, null, null),
    };
    if (text == null) return const SizedBox(height: 40);
    return Container(
      key: const ValueKey<String>('remote-status'),
      height: 40,
      margin: const EdgeInsets.symmetric(horizontal: AppSpace.md),
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
      alignment: Alignment.centerLeft,
      decoration: BoxDecoration(color: bg, borderRadius: AppRadius.keyAll),
      child: Text(
        text,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 13, color: fg, fontWeight: AppWeight.medium),
      ),
    );
  }
}

class _Keypad extends StatelessWidget {
  const _Keypad({
    required this.keyHeight,
    required this.enabled,
    required this.onKeyTap,
    required this.onKeyLongPressStart,
    required this.onKeyLongPressMove,
    required this.onKeyLongPressCancel,
    required this.onKeyLongPressEnd,
    required this.onMiss,
    required this.onUndo,
  });
  final double keyHeight;
  final bool enabled;
  final void Function(int) onKeyTap;
  final void Function(int, Offset) onKeyLongPressStart;
  final void Function(int, Offset) onKeyLongPressMove;
  final void Function(int) onKeyLongPressCancel;
  final void Function(int) onKeyLongPressEnd;
  final VoidCallback onMiss;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    Widget key(int n) => Expanded(
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.xs / 2 + 1),
        // 長押し+フリックで印を付ける (上=□・下=◯・左=寄せ・右=飛ばし)。
        child: GestureDetector(
          onLongPressStart:
              enabled ? (d) => onKeyLongPressStart(n, d.globalPosition) : null,
          onLongPressMoveUpdate:
              enabled ? (d) => onKeyLongPressMove(n, d.offsetFromOrigin) : null,
          onLongPressCancel: enabled ? () => onKeyLongPressCancel(n) : null,
          onLongPressEnd: enabled ? (_) => onKeyLongPressEnd(n) : null,
          child: SizedBox(
            height: keyHeight,
            child: FilledButton(
              key: ValueKey<String>('remote-key-$n'),
              onPressed: enabled ? () => onKeyTap(n) : null,
              style: FilledButton.styleFrom(
                backgroundColor: c.key,
                foregroundColor: c.keyInk,
                disabledBackgroundColor: c.surfaceSunken,
                disabledForegroundColor: c.inkMuted,
                side: BorderSide(color: c.keyBorder),
                padding: EdgeInsets.zero,
                shape: const RoundedRectangleBorder(
                  borderRadius: AppRadius.keyAll,
                ),
                textStyle: const TextStyle(
                  fontFamily: kAppFontFamily,
                  fontSize: 24,
                  fontWeight: AppWeight.numeral,
                  fontFeatures: kTabularFigures,
                ),
              ),
              child: Text('$n'),
            ),
          ),
        ),
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (var row = 0; row < 3; row++)
          Row(
            children: <Widget>[for (var i = 1; i <= 4; i++) key(row * 4 + i)],
          ),
        const SizedBox(height: AppSpace.xs),
        Row(
          children: <Widget>[
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(AppSpace.xs / 2 + 1),
                child: SizedBox(
                  height: keyHeight * 0.85,
                  child: OutlinedButton.icon(
                    key: const ValueKey<String>('remote-undo'),
                    onPressed: enabled ? onUndo : null,
                    icon: const Icon(Icons.undo),
                    label: const Text('取り消し'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: c.danger,
                      side: BorderSide(color: c.dangerBorder),
                      shape: const RoundedRectangleBorder(
                        borderRadius: AppRadius.keyAll,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(AppSpace.xs / 2 + 1),
                child: SizedBox(
                  height: keyHeight * 0.85,
                  child: FilledButton(
                    key: const ValueKey<String>('remote-miss'),
                    onPressed: enabled ? onMiss : null,
                    style: FilledButton.styleFrom(
                      backgroundColor: c.dangerSoft,
                      foregroundColor: c.danger,
                      side: BorderSide(color: c.dangerBorder),
                      shape: const RoundedRectangleBorder(
                        borderRadius: AppRadius.keyAll,
                      ),
                      textStyle: const TextStyle(
                        fontFamily: kAppFontFamily,
                        fontSize: 18,
                        fontWeight: AppWeight.bold,
                      ),
                    ),
                    child: const Text('ミス (0)'),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// 長押ししている指の周りに出す、印のピッカー (親機と同じ並び)。
class _FlickPicker extends StatelessWidget {
  const _FlickPicker({required this.center, required this.selected});

  final Offset center;
  final ValueNotifier<int> selected;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    Widget item(int ann, String icon, Offset at) {
      return Positioned(
        left: center.dx + at.dx - 48,
        top: center.dy + at.dy - 22,
        width: 96,
        height: 44,
        child: ValueListenableBuilder<int>(
          valueListenable: selected,
          builder: (_, sel, __) {
            final on = sel == ann;
            return DecoratedBox(
              decoration: BoxDecoration(
                color: on ? c.accent : c.surface,
                borderRadius: AppRadius.keyAll,
                border: Border.all(color: on ? c.accent : c.border),
                boxShadow: <BoxShadow>[
                  BoxShadow(color: c.shadow, blurRadius: 6),
                ],
              ),
              child: Center(
                child: Text(
                  '$icon ${annotationLabel(ann)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: AppWeight.bold,
                    color: on ? c.onAccent : c.ink,
                  ),
                ),
              ),
            );
          },
        ),
      );
    }

    return IgnorePointer(
      child: Stack(
        children: <Widget>[
          item(2, '↑', const Offset(0, -70)),
          item(1, '↓', const Offset(0, 70)),
          item(3, '←', const Offset(-100, 0)),
          item(4, '→', const Offset(100, 0)),
        ],
      ),
    );
  }
}
