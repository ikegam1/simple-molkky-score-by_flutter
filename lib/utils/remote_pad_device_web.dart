import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

/// 効果音の並び。easy-molkky-live の whip_client.js (`UI_SOUND_PATTERNS`)
/// と同じ音にする。(周波数 Hz, 鳴らし始め 秒, 長さ 秒)
const Map<String, List<(double, double, double)>> _patterns =
    <String, List<(double, double, double)>>{
      'score': <(double, double, double)>[(880, 0, 0.07), (1320, 0.08, 0.1)],
      'miss': <(double, double, double)>[(196, 0, 0.25)],
      'undo': <(double, double, double)>[(784, 0, 0.07), (523, 0.08, 0.12)],
    };

const double _gain = 0.3;

/// 止まっていた音を動かすのを待ってよい時間 (ミリ秒)。過ぎたら鳴らさない
/// (遅れて鳴ると次の入力の音と取り違える。live と同じ考え)。
const int _maxResumeDelayMs = 300;

/// 操作の中で resume を頼んでから、これだけ経っても動いていなければ
/// 「戻らない」とみなし、次の操作で作り直す。1 回のタップで
/// pointerup・touchend・click と続けて来るので、その間は待つ。
const Duration _resumeGrace = Duration(seconds: 1);

/// 操作として数えられる DOM のイベント。
///
/// **Flutter のタップを待たず、ブラウザのイベントで直接音を起こす**
/// (2026-12-13 iOS で鳴らなくなった件)。iOS Safari が「操作の中」と
/// みなすのは touchend / click などで、Flutter の処理を経由すると外れる
/// ことがある。
const List<String> _gestureEvents = <String>[
  'touchend',
  'pointerup',
  'click',
  'keydown',
];

/// 子機の入力ページで、画面を消させない・効果音を鳴らす (ブラウザ)。
///
/// **どちらも失敗しても入力は止めない。** 対応していないブラウザ・
/// 拒否されたときは黙って何もしない。
///
/// ## iOS で音が止まる件 (2026-12-13)
///
/// iOS では AudioContext が途中で `interrupted` (ほかのアプリ・画面の
/// 切り替えなど) や `suspended` に落ち、操作の外の resume では戻らない。
/// そこで:
/// - 操作のたびに、止まっていれば resume し、**interrupted・closed や、
///   前に resume を頼んでも動かなかったものは作り直す** (操作の中で
///   作ったものは動く)
/// - 操作の中で無音を 1 つ鳴らす (iOS の音の鍵を開ける昔からの手)
/// - 鳴らすときに止まっていたら resume を試し、すぐ動いたときだけ鳴らす
/// - 裏に回ったら AudioContext を閉じる (ほかのタブの音を止めない)
/// - running のまま時計が止まっていたら作り直す (WebKit #276016)
class RemotePadDevice {
  RemotePadDevice();

  web.WakeLockSentinel? _lock;
  bool _requesting = false;
  bool _disposed = false;
  JSFunction? _onVisibility;
  JSFunction? _onGesture;
  web.AudioContext? _audio;

  /// 操作の中で resume を頼んだ時刻 (まだ動いていない)。
  DateTime? _resumeAskedAt;

  /// いまの AudioContext を作った時刻。作ってすぐは作り直さない
  /// (1 回のタップで pointerup・touchend・click と続けて来る。codex 指摘)。
  DateTime? _createdAt;

  /// 前の操作のときの音の時計 (currentTime) と、そのときの時刻。
  /// **iOS では running のまま時計が止まることがある** (WebKit #276016)。
  /// 時計が進んでいなければ作り直す。
  double? _clockValue;
  DateTime? _clockAt;

  /// 鳴らすたびに 1 進める。resume を待っている間に次の音が来たら、
  /// 待っていた方は捨てる。
  int _generation = 0;

  /// 次に鳴らせる時刻 (続けて入ったときに音を重ねない)。
  double _nextFree = 0;

  /// ページを開いた。画面を消させないよう頼み、ほかのアプリから戻った
  /// とき (ブラウザは裏に回るとロックを外す) に頼み直す。
  void start() {
    _onVisibility =
        ((web.Event _) {
          if (web.document.visibilityState == 'visible') {
            _requestLock();
            _tryResume();
          } else {
            // 裏に回ったら音を手放す。**iOS では裏のタブが AudioContext を
            // 持ったままだと、表のタブの音が止まる** (2026-12-13 live の子機
            // を開いたまま score の子機を開いたら鳴らなかった)。次の操作で
            // 作り直す。
            _releaseAudio();
          }
        }).toJS;
    web.document.addEventListener('visibilitychange', _onVisibility);
    _onGesture = ((web.Event _) => onUserGesture()).toJS;
    final options = web.AddEventListenerOptions(capture: true, passive: true);
    for (final type in _gestureEvents) {
      web.window.addEventListener(type, _onGesture, options);
    }
    _requestLock();
  }

  /// ユーザが操作した (その処理の中で呼ぶ)。
  ///
  /// - 音は**操作の中で鳴らす準備をしないと鳴らない** (iOS Safari など)。
  ///   ここで AudioContext を作る・再開しておき、親機の返事が来たら鳴らす
  /// - 画面ロックも、ページを開いた時点で断られていれば頼み直す
  void onUserGesture() {
    if (_disposed) return;
    _requestLock();
    try {
      var ac = _audio;
      final state = ac?.state;
      final now = DateTime.now();
      final createdAt = _createdAt;
      final young =
          createdAt != null && now.difference(createdAt) < _resumeGrace;
      final askedAt = _resumeAskedAt;
      final clockAt = _clockAt;
      final clockValue = _clockValue;
      final clockStopped =
          ac != null &&
          state == 'running' &&
          clockAt != null &&
          clockValue != null &&
          now.difference(clockAt) > const Duration(milliseconds: 500) &&
          ac.currentTime - clockValue < 0.05;
      final stuck =
          state == 'closed' ||
          (!young &&
              (state == 'interrupted' ||
                  clockStopped ||
                  (state != 'running' &&
                      askedAt != null &&
                      now.difference(askedAt) > _resumeGrace)));
      if (ac == null || stuck) {
        // 動かないものは捨てて、操作の中で作り直す。
        if (ac != null && state != 'closed') {
          try {
            unawaited(ac.close().toDart.then((_) {}, onError: (_) {}));
          } catch (_) {}
        }
        ac = web.AudioContext();
        _audio = ac;
        _createdAt = now;
        _nextFree = 0;
        _resumeAskedAt = null;
        _clockAt = null;
        _clockValue = null;
      }
      if (ac.state == 'running') {
        _resumeAskedAt = null;
        _clockAt = now;
        _clockValue = ac.currentTime;
      } else {
        _resumeAskedAt ??= DateTime.now();
        final target = ac;
        unawaited(
          ac.resume().toDart.then((_) {
            if (identical(_audio, target) && target.state == 'running') {
              _resumeAskedAt = null;
            }
          }, onError: (_) {}),
        );
      }
      _playSilence(ac);
    } catch (_) {}
  }

  /// 無音を 1 サンプル鳴らす。iOS は操作の中で何か鳴らすと音の鍵が開く。
  void _playSilence(web.AudioContext ac) {
    try {
      final buf = ac.createBuffer(1, 1, 22050);
      final src = ac.createBufferSource();
      src.buffer = buf;
      src.connect(ac.destination);
      src.start();
    } catch (_) {}
  }

  /// 止まっていれば resume だけ試す (画面に戻ったときなど。効かなければ
  /// 次の操作で作り直す)。
  void _tryResume() {
    final ac = _audio;
    if (_disposed || ac == null) return;
    final state = ac.state;
    if (state == 'running' || state == 'closed') return;
    try {
      unawaited(ac.resume().toDart.then((_) {}, onError: (_) {}));
    } catch (_) {}
  }

  /// 入力が親機に入った。[kind] は score / miss / undo。
  void play(String kind) {
    final pattern = _patterns[kind];
    final ac = _audio;
    if (_disposed || pattern == null || ac == null) return;
    final generation = ++_generation;
    try {
      final state = ac.state;
      if (state == 'running') {
        _schedule(ac, pattern);
        return;
      }
      if (state == 'closed') return;
      // suspended / interrupted。resume して、すぐ動いたら鳴らす。
      final askedAt = DateTime.now();
      unawaited(
        ac.resume().toDart.then((_) {
          if (_disposed || !identical(_audio, ac)) return;
          if (ac.state != 'running' || generation != _generation) return;
          final waited = DateTime.now().difference(askedAt).inMilliseconds;
          if (waited > _maxResumeDelayMs) return;
          try {
            _schedule(ac, pattern);
          } catch (_) {}
        }, onError: (_) {}),
      );
    } catch (_) {}
  }

  void _schedule(web.AudioContext ac, List<(double, double, double)> pattern) {
    final now = ac.currentTime + 0.01;
    final t0 = now > _nextFree ? now : _nextFree;
    var last = t0;
    for (final (f, at, dur) in pattern) {
      final osc = ac.createOscillator();
      final g = ac.createGain();
      osc.type = 'triangle';
      osc.frequency.value = f;
      final s = t0 + at;
      final e = s + dur;
      if (e > last) last = e;
      // 立ち上がりと減衰を付ける。いきなり切るとプチッと鳴る。
      g.gain.setValueAtTime(0.0001, s);
      g.gain.exponentialRampToValueAtTime(_gain, s + 0.01);
      g.gain.exponentialRampToValueAtTime(0.0001, e);
      osc.connect(g);
      g.connect(ac.destination);
      osc.start(s);
      osc.stop(e + 0.02);
    }
    _nextFree = last + 0.05;
  }

  void _requestLock() {
    if (_disposed || _requesting) return;
    if (_lock != null && !_lock!.released) return;
    if (web.document.visibilityState != 'visible') return;
    final nav = web.window.navigator as JSObject;
    if (!nav.has('wakeLock')) return;
    _requesting = true;
    unawaited(() async {
      try {
        final lock =
            await web.window.navigator.wakeLock.request('screen').toDart;
        if (_disposed) {
          unawaited(lock.release().toDart);
          return;
        }
        _lock = lock;
      } catch (_) {
        // 拒否された (省電力モード・操作の前など)。次の操作で頼み直す。
      } finally {
        _requesting = false;
      }
    }());
  }

  /// ページを離れる。ロックと音を手放す。
  void dispose() {
    _disposed = true;
    _generation++;
    final f = _onVisibility;
    if (f != null) {
      web.document.removeEventListener('visibilitychange', f);
    }
    final g = _onGesture;
    if (g != null) {
      final options = web.EventListenerOptions(capture: true);
      for (final type in _gestureEvents) {
        web.window.removeEventListener(type, g, options);
      }
    }
    final lock = _lock;
    _lock = null;
    if (lock != null && !lock.released) {
      try {
        unawaited(lock.release().toDart);
      } catch (_) {}
    }
    _releaseAudio();
  }

  void _releaseAudio() {
    _generation++;
    _resumeAskedAt = null;
    _createdAt = null;
    _clockAt = null;
    _clockValue = null;
    final ac = _audio;
    _audio = null;
    if (ac != null && ac.state != 'closed') {
      try {
        unawaited(ac.close().toDart.then((_) {}, onError: (_) {}));
      } catch (_) {}
    }
  }
}
