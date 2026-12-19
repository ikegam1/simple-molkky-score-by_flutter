# vosk-browser (vendoring)

`vosk.js` は [vosk-browser](https://github.com/ccoreilly/vosk-browser) v0.0.8 の
dist をそのまま置いたもの (npm `vosk-browser@0.0.8` の `dist/vosk.js`)。
Apache-2.0。

## なぜリポジトリに入れているか

**コードなので、差し替えで壊れると配信が止まる。** 音響モデル (47MB) は
データなので GCS に置いて差し替えられるようにしてあるが、こちらは
アプリのコードと一緒にバージョンが固定されている方が安全。

5.5MB あるが、`web/` に置いてあるだけでは誰も取らない。「声でスコア」を
オンにしたときに `whip_client.js` が `<script>` を挿して初めて読み込む
(`VOICE_SCRIPT_PATH`)。

## 中身

wasm も Web Worker も base64 で 1 ファイルに埋め込まれている (`.wasm` の
別ファイルは無い)。Worker は blob から作られるので、別オリジンに置いても
動くが、上記の理由で同一オリジンに置いている。

## 更新する場合

```
npm pack vosk-browser@<version>
tar xzf vosk-browser-<version>.tgz
cp package/dist/vosk.js web/vosk/vosk.js
```

API の形 (`Vosk.createModel` / `model.KaldiRecognizer` /
`recognizer.acceptWaveformFloat`) が変わっていないか `whip_client.js` の
`startVoiceScore` と突き合わせること。
