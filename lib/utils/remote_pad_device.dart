/// 子機の入力ページ (ブラウザ) で、端末に頼むこと。
///
/// - 画面を消させない (Screen Wake Lock)
/// - 入力が親機に入ったら効果音を鳴らす (Web Audio)
///
/// どちらもブラウザの機能なので Web だけ。アプリでは何もしない。
library;

export 'remote_pad_device_stub.dart'
    if (dart.library.js_interop) 'remote_pad_device_web.dart'
    show RemotePadDevice;
