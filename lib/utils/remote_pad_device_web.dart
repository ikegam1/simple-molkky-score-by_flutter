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

/// 子機の入力ページで、画面を消させない・効果音を鳴らす (ブラウザ)。
///
/// **どちらも失敗しても入力は止めない。** 対応していないブラウザ・
/// 拒否されたときは黙って何もしない。
class RemotePadDevice {
  RemotePadDevice();

  web.WakeLockSentinel? _lock;
  bool _requesting = false;
  bool _disposed = false;
  JSFunction? _onVisibility;
  web.AudioContext? _audio;

  /// ページを開いた。画面を消させないよう頼み、ほかのアプリから戻った
  /// とき (ブラウザは裏に回るとロックを外す) に頼み直す。
  void start() {
    _onVisibility =
        ((web.Event _) {
          if (web.document.visibilityState == 'visible') _requestLock();
        }).toJS;
    web.document.addEventListener('visibilitychange', _onVisibility);
    _requestLock();
  }

  /// ボタンが押された (ユーザ操作の中)。
  ///
  /// - 音は**操作の中で鳴らす準備をしないと鳴らない** (iOS Safari など)。
  ///   ここで AudioContext を作る・再開しておき、親機の返事が来たら鳴らす
  /// - 画面ロックも、ページを開いた時点で断られていれば頼み直す
  void onUserGesture() {
    if (_disposed) return;
    _requestLock();
    try {
      final ac = _audio ??= web.AudioContext();
      if (ac.state != 'running') unawaited(ac.resume().toDart);
    } catch (_) {}
  }

  /// 入力が親機に入った。[kind] は score / miss / undo。
  void play(String kind) {
    final pattern = _patterns[kind];
    final ac = _audio;
    if (_disposed || pattern == null || ac == null) return;
    try {
      if (ac.state != 'running') return;
      final t0 = ac.currentTime + 0.01;
      for (final (f, at, dur) in pattern) {
        final osc = ac.createOscillator();
        final g = ac.createGain();
        osc.type = 'triangle';
        osc.frequency.value = f;
        final s = t0 + at;
        final e = s + dur;
        // 立ち上がりと減衰を付ける。いきなり切るとプチッと鳴る。
        g.gain.setValueAtTime(0.0001, s);
        g.gain.exponentialRampToValueAtTime(_gain, s + 0.01);
        g.gain.exponentialRampToValueAtTime(0.0001, e);
        osc.connect(g);
        g.connect(ac.destination);
        osc.start(s);
        osc.stop(e + 0.02);
      }
    } catch (_) {}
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
    final f = _onVisibility;
    if (f != null) {
      web.document.removeEventListener('visibilitychange', f);
    }
    final lock = _lock;
    _lock = null;
    if (lock != null && !lock.released) {
      try {
        unawaited(lock.release().toDart);
      } catch (_) {}
    }
    final ac = _audio;
    _audio = null;
    if (ac != null) {
      try {
        unawaited(ac.close().toDart);
      } catch (_) {}
    }
  }
}
