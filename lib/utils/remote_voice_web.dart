import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import 'remote_voice_api.dart';

/// web/remote_voice.js の場所 (同一オリジン)。
const String _scriptPath = 'remote_voice.js';

/// 子機の音声入力 (ブラウザ)。web/remote_voice.js を呼ぶだけ。
///
/// **[prepare] はページを開いたときに呼ぶ。** iOS は操作の中で作った
/// AudioContext しか動かないので、[start] はタップの処理から**同期的に**
/// JS を呼ぶ必要がある。スクリプトの読み込みを待っていると操作の外に出る。
class RemoteVoice implements RemoteVoiceApi {
  RemoteVoice();

  static Completer<void>? _loading;

  /// 開始・停止の通し番号。**読み込みを待つ間に止められたら始めない**
  /// (codex 指摘 2026-12-19: 読み込み中に ON → OFF とすると、読み込み後に
  /// マイクが起動していた)。
  int _startToken = 0;

  JSObject? get _api {
    final v = web.window.getProperty<JSAny?>('molkkyRemoteVoice'.toJS);
    return v != null && v.isA<JSObject>() ? v as JSObject : null;
  }

  @override
  bool get supported {
    final api = _api;
    if (api == null) return true; // まだ読み込んでいない。開始時に確かめる。
    final r = api.callMethod<JSAny?>('supported'.toJS);
    return r != null && r.isA<JSBoolean>() ? (r as JSBoolean).toDart : false;
  }

  /// スクリプトを読み込んでおく (小さい。Vosk 本体は [start] まで読まない)。

  @override
  void prepare() {
    unawaited(_ensureLoaded());
  }

  Future<void> _ensureLoaded() {
    if (_api != null) return Future<void>.value();
    final pending = _loading;
    if (pending != null) return pending.future;
    final c = Completer<void>();
    _loading = c;
    final s =
        web.HTMLScriptElement()
          ..src = _scriptPath
          ..async = true;
    s.onload =
        ((web.Event _) {
          if (!c.isCompleted) c.complete();
        }).toJS;
    s.onerror =
        ((web.Event _) {
          _loading = null;
          if (!c.isCompleted) c.completeError(StateError('load failed'));
        }).toJS;
    web.document.head?.append(s);
    return c.future;
  }

  @override
  Future<Map<String, dynamic>> start({
    required String modelUrl,
    required List<String> grammar,
  }) async {
    final token = ++_startToken;
    var api = _api;
    if (api == null) {
      // 読み込みが間に合わなかった。iOS では動かないことがあるが、
      // そのときは「タップで再開」でもう一度押してもらう。
      try {
        await _ensureLoaded();
      } catch (_) {
        return <String, dynamic>{'ok': false, 'error': 'script load failed'};
      }
      if (token != _startToken) {
        return <String, dynamic>{'ok': false, 'error': 'superseded'};
      }
      api = _api;
      if (api == null) {
        return <String, dynamic>{'ok': false, 'error': 'script missing'};
      }
    }
    final config =
        <String, Object?>{'modelUrl': modelUrl, 'grammar': grammar}.jsify();
    // **ここまで await せずに来ること** (読み込み済みなら同期で JS に入る)。
    final promise = api.callMethod<JSPromise<JSAny?>>('start'.toJS, config);
    final res = await promise.toDart;
    return _toMap(res);
  }

  @override
  void stop() {
    _startToken++;
    _api?.callMethod<JSAny?>('stop'.toJS);
  }

  @override
  Map<String, dynamic> status({int sinceSeq = 0}) {
    final api = _api;
    if (api == null) {
      return <String, dynamic>{'running': false, 'status': 'idle'};
    }
    final res = api.callMethod<JSAny?>(
      'status'.toJS,
      <String, Object?>{'sinceSeq': sinceSeq}.jsify(),
    );
    return _toMap(res);
  }

  static Map<String, dynamic> _toMap(JSAny? v) {
    final d = v?.dartify();
    if (d is Map) {
      return d.map((k, val) => MapEntry(k.toString(), _deep(val)));
    }
    return <String, dynamic>{};
  }

  static Object? _deep(Object? v) {
    if (v is Map) {
      return v.map((k, val) => MapEntry(k.toString(), _deep(val)));
    }
    if (v is List) return v.map(_deep).toList();
    return v;
  }
}
