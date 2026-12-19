/// 子機の音声入力 (ブラウザ)。認識は web/remote_voice.js が端末の中で行う。
///
/// アプリ版では使えない (子機のページはブラウザで開くもの)。
library;

export 'remote_voice_stub.dart'
    if (dart.library.js_interop) 'remote_voice_web.dart'
    show RemoteVoice;
