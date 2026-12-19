// 子機の音声入力 (score / easy-molkky-live 共通。**両方で同じファイル**)。
//
// 子機のページ (/#/remote/<token>) で、マイクの声から点数の読み上げを拾う。
// 認識は端末の中 (Vosk / WebAssembly) で行い、音はどこにも送らない。
//
// 親機 (live) の「声でスコア」(whip_client.js) と同じ作り:
// - マイク → AudioWorklet のタップ (ブロック先頭の時刻と最大振幅) → Vosk
// - 文法つき認識 (文法と、点数への読み替えは Dart 側の voice_score.dart)
// - 結果に「聞こえた時刻 (performance.now 基準)」と「発話中の最大音量」を付ける
//
// 違うのは、**マイクを自分で掴む**こと (親機は配信のマイクから分岐する)。
//
// ここは聞き取るところまで。採るか捨てるか、何を送るかは Dart 側
// (lib/logic/remote_voice_input.dart) が決める。
(function () {
  "use strict";

  // vosk-browser の dist (同一オリジン)。使うときに初めて読み込む (5.5MB)。
  var SCRIPT_PATH = "vosk/vosk.js";

  // 音響モデル (47MB) の置き場。IndexedDB に残るので取得はふつう初回だけ。
  var MODEL_ALLOWED_PREFIXES = [
    "https://storage.googleapis.com/easy-molkky-live-voice/",
  ];

  // メインスレッドへ渡す単位。48kHz で約 85ms。
  var TAP_BLOCK = 4096;

  // 残しておく聞き取りの件数。
  var LOG_MAX = 40;

  // 音量の履歴 (秒)。認識は遅れて確定するので、あとから引けるように持つ。
  var LEVEL_WINDOW_SEC = 60;

  // ブロックがこれだけ届かなければ、マイクが止まったとみなす (ミリ秒)。
  var STALL_MS = 3000;

  var TAP_WORKLET_SRC =
    "class MolkkyRemoteVoiceTap extends AudioWorkletProcessor {\n" +
    "  constructor() {\n" +
    "    super();\n" +
    "    this._buf = new Float32Array(" + TAP_BLOCK + ");\n" +
    "    this._n = 0;\n" +
    "    this._blockStart = 0;\n" +
    "    this._peak = 0;\n" +
    "  }\n" +
    "  process(inputs) {\n" +
    "    const input = inputs[0];\n" +
    "    if (!input || !input.length || !input[0]) return true;\n" +
    "    const ch = input.length;\n" +
    "    const frames = input[0].length;\n" +
    "    for (let i = 0; i < frames; i++) {\n" +
    "      if (this._n === 0) { this._blockStart = currentTime + i / sampleRate; this._peak = 0; }\n" +
    "      let s = 0;\n" +
    "      for (let c = 0; c < ch; c++) s += input[c][i];\n" +
    "      const v = s / ch;\n" +
    "      const a = v < 0 ? -v : v;\n" +
    "      if (a > this._peak) this._peak = a;\n" +
    "      this._buf[this._n++] = v;\n" +
    "      if (this._n === this._buf.length) {\n" +
    "        const out = this._buf.slice();\n" +
    "        const peak = this._peak;\n" +
    "        this._n = 0;\n" +
    "        this._peak = 0;\n" +
    "        this.port.postMessage({ data: out, time: this._blockStart, peak: peak }, [out.buffer]);\n" +
    "      }\n" +
    "    }\n" +
    "    return true;\n" +
    "  }\n" +
    "}\n" +
    "registerProcessor('molkky-remote-voice-tap', MolkkyRemoteVoiceTap);\n";

  var generation = 0;
  var scriptPromise = null;
  var tapModuleUrl = null;

  // 動いている認識。null なら止まっている。
  var cur = null;

  // 組み立て中のもの (開始の途中で止められたら、ここから畳む)。
  var pending = null;

  var report = {
    status: "idle", // idle | loading | downloading | starting | listening | interrupted | denied | unsupported | error
    error: null,
    seq: 0,
    records: [],
  };

  function setStatus(status, error) {
    report.status = status;
    report.error = error || null;
  }

  function supported() {
    try {
      if (typeof AudioWorkletNode === "undefined") return false;
      if (typeof Worker === "undefined") return false;
      if (typeof WebAssembly === "undefined") return false;
      if (typeof indexedDB === "undefined") return false;
      if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
        return false;
      }
      return !!(window.AudioContext || window.webkitAudioContext);
    } catch (_) {
      return false;
    }
  }

  function modelUrlAllowed(u) {
    if (typeof u !== "string" || u.length === 0) return false;
    for (var i = 0; i < MODEL_ALLOWED_PREFIXES.length; i++) {
      if (u.indexOf(MODEL_ALLOWED_PREFIXES[i]) === 0) return true;
    }
    return false;
  }

  function loadScript() {
    if (window.Vosk) return Promise.resolve(window.Vosk);
    if (scriptPromise) return scriptPromise;
    var p = new Promise(function (resolve, reject) {
      var s = document.createElement("script");
      s.src = SCRIPT_PATH;
      s.async = true;
      s.onload = function () {
        if (window.Vosk) resolve(window.Vosk);
        else reject(new Error("Vosk global not found"));
      };
      s.onerror = function () {
        reject(new Error("failed to load " + SCRIPT_PATH));
      };
      document.head.appendChild(s);
    });
    p.catch(function () {
      if (scriptPromise === p) scriptPromise = null;
    });
    scriptPromise = p;
    return p;
  }

  // **モデルの Worker を本当に止める。** vosk-browser の terminate() は
  // Worker へのメッセージなので、読み込み前だと届かず、取得と展開が
  // 続いてしまう (codex 指摘 2026-12-19)。Worker そのものも落とす。
  function killModel(model) {
    if (!model) return;
    try { model.terminate(); } catch (_) {}
    try { if (model.worker) model.worker.terminate(); } catch (_) {}
  }

  function dropParts(p) {
    if (!p) return;
    if (p.node) {
      try { p.node.port.onmessage = null; } catch (_) {}
      try { p.node.disconnect(); } catch (_) {}
    }
    if (p.source) { try { p.source.disconnect(); } catch (_) {} }
    if (p.sink) { try { p.sink.disconnect(); } catch (_) {} }
    if (p.recognizer) { try { p.recognizer.remove(); } catch (_) {} }
    killModel(p.model);
    // **マイクを離す。** 掴んだままだと iOS のオレンジの点が消えない。
    if (p.stream) {
      try {
        p.stream.getTracks().forEach(function (t) { t.stop(); });
      } catch (_) {}
    }
    if (p.ctx) { try { p.ctx.close(); } catch (_) {} }
    if (p.stallTimer) { try { clearInterval(p.stallTimer); } catch (_) {} }
  }

  // 後始末。**世代を上げてから離す。** 開始の途中で止められたとき、遅れて
  // 終わった開始処理が組み立てを続けないように。
  function teardown() {
    generation++;
    // **止めたら聞き取りも捨てる。** 残すと、マイクが止まったあと
    // (「タップで再開」の前) に古い結果から入力が送られうる
    // (codex 指摘 2026-12-19)。
    report.records = [];
    report.seq = 0;
    var c = cur;
    cur = null;
    var p = pending;
    pending = null;
    dropParts(c);
    if (p && p !== c) {
      dropParts(p);
      // モデルの読み込みを待っていたら、その待ちも解く。
      if (p.cancelLoad) { try { p.cancelLoad(); } catch (_) {} }
    }
  }

  function onResult(gen, result) {
    var c = cur;
    if (!c || c.gen !== gen) return;
    var text = result && typeof result.text === "string" ? result.text.trim() : "";
    var words = result && Array.isArray(result.result) ? result.result : [];
    if (text.length === 0) return;
    var startSec = null;
    var endSec = null;
    var conf = null;
    if (words.length > 0) {
      startSec = words[0].start;
      endSec = words[words.length - 1].end;
      var min = 1;
      for (var i = 0; i < words.length; i++) {
        var w = words[i];
        if (w && typeof w.conf === "number" && w.conf < min) min = w.conf;
      }
      conf = min;
    }
    // 聞こえた時刻 (performance.now 基準)。直近のブロックで換算する
    // (AudioContext が止まっていた時間でずれないように)。
    //
    // **ブロックの受信時刻だけに頼らない。** メインスレッドが詰まって
    // ブロックの受け取りが遅れると、その遅れのぶん過去の発話が新しく
    // 見え、状態が変わる前の発話が次の投擲に入りうる (codex 指摘
    // 2026-12-19)。AudioContext の時計と performance.now() の対応は
    // getOutputTimestamp() でも取れる (受け取りの遅れに左右されない。
    // 出力の遅延ぶんだけ新しく見える)。**2 つのうち古い方を使う**
    // (新しく見えるのが危ない側なので)。
    var atMs = null;
    if (c.feedBaseCtxTime !== null && startSec !== null) {
      var ctxAt = c.feedBaseCtxTime + startSec;
      atMs = c.anchorPerfMs + (ctxAt - c.anchorCtxTime) * 1000;
      try {
        var ts = c.ctx && c.ctx.getOutputTimestamp ? c.ctx.getOutputTimestamp() : null;
        if (ts && typeof ts.contextTime === "number" &&
            typeof ts.performanceTime === "number" && ts.performanceTime > 0) {
          var viaOutput = ts.performanceTime + (ctxAt - ts.contextTime) * 1000;
          if (viaOutput < atMs) atMs = viaOutput;
        }
      } catch (_) {}
    }
    // 発話のあいだの最大音量 (dBFS)。近くで言ったかの判断に使う。
    var db = null;
    var dbStale = false;
    if (c.feedBaseCtxTime !== null && startSec !== null && endSec !== null) {
      var from = c.feedBaseCtxTime + startSec - c.blockSec;
      var to = c.feedBaseCtxTime + endSec;
      if (c.levels.length === 0 || c.levels[0].t > from) {
        dbStale = true;
      } else {
        var peak = 0;
        for (var j = 0; j < c.levels.length; j++) {
          var e = c.levels[j];
          if (e.t >= from && e.t <= to && e.peak > peak) peak = e.peak;
        }
        if (peak > 0) db = Math.round(20 * Math.log10(peak) * 10) / 10;
      }
    }
    report.seq++;
    report.records.push({
      seq: report.seq,
      text: text,
      conf: conf,
      unk: text.indexOf("[unk]") >= 0,
      startSec: startSec,
      endSec: endSec,
      atMs: atMs,
      db: db,
      dbStale: dbStale,
    });
    while (report.records.length > LOG_MAX) report.records.shift();
  }

  // マイクが止まった (画面ロック・別アプリ・通話など)。畳んで知らせる。
  // **自動では張り直さない。** iOS では操作の外で AudioContext を
  // 動かせないので、子機の「タップで再開」を待つ。
  function interrupted(gen, why) {
    if (!cur || cur.gen !== gen) return;
    teardown();
    setStatus("interrupted", why);
  }

  // 開始。**AudioContext はここで同期的に作る** (iOS は操作の中で作った
  // ものしか動かない)。Dart のタップの処理から直接呼ぶこと。
  function start(config) {
    var modelUrl = config && config.modelUrl;
    var grammar = config && config.grammar;
    if (!supported()) {
      setStatus("unsupported", "この環境では使えません");
      return Promise.resolve({ ok: false, error: "unsupported" });
    }
    if (!modelUrlAllowed(modelUrl)) {
      setStatus("error", "modelUrl not allowed");
      return Promise.resolve({ ok: false, error: "modelUrl not allowed" });
    }
    if (!Array.isArray(grammar) || grammar.length === 0) {
      setStatus("error", "grammar required");
      return Promise.resolve({ ok: false, error: "grammar required" });
    }
    teardown();
    var gen = ++generation;
    var p = { gen: gen };
    pending = p;
    report.records = [];
    report.seq = 0;
    setStatus("loading", null);

    var Ctx = window.AudioContext || window.webkitAudioContext;
    try {
      p.ctx = new Ctx();
      if (p.ctx.state === "suspended") p.ctx.resume().catch(function () {});
    } catch (e) {
      pending = null;
      setStatus("error", String(e && e.message ? e.message : e));
      return Promise.resolve({ ok: false, error: "audio context" });
    }

    function superseded() {
      // 途中で止められた。ここで作ったものは自分で畳む。
      dropParts(p);
      if (pending === p) pending = null;
      return { ok: false, error: "superseded" };
    }

    return (async function () {
      try {
        try {
          p.stream = await navigator.mediaDevices.getUserMedia({
            audio: {
              echoCancellation: true,
              noiseSuppression: true,
              // **自動音量調整は切る。** 効いていると遠くの声が持ち上がり、
              // 音量で「近くで言ったか」を見分けられない。
              autoGainControl: false,
            },
          });
        } catch (e) {
          // **許可の返事が止めた後に来ても、マイクは離す** (superseded で畳む)。
          if (gen !== generation) return superseded();
          dropParts(p);
          pending = null;
          var name = e && e.name;
          if (name === "NotAllowedError" || name === "SecurityError") {
            setStatus("denied", "マイクが許可されていません");
          } else {
            setStatus("error", String(e && e.message ? e.message : e));
          }
          return { ok: false, error: String(name || e) };
        }
        if (gen !== generation) return superseded();

        var Vosk = await loadScript();
        if (gen !== generation) return superseded();

        if (!tapModuleUrl) {
          tapModuleUrl = URL.createObjectURL(
            new Blob([TAP_WORKLET_SRC], { type: "application/javascript" })
          );
        }
        await p.ctx.audioWorklet.addModule(tapModuleUrl);
        if (gen !== generation) return superseded();

        // 47MB の取得と展開。new してすぐ掴む (途中で止められるように)。
        setStatus("downloading", null);
        p.model = new Vosk.Model(modelUrl);
        await new Promise(function (resolve, reject) {
          p.model.on("load", function (m) {
            if (m && m.result) resolve();
            else reject(new Error("model load failed"));
          });
          p.model.on("error", function (m) {
            reject(new Error(String((m && m.error) || "model error")));
          });
          // 止められたら待ちも解く (畳んだ Worker からは返事が来ない)。
          p.cancelLoad = function () { reject(new Error("superseded")); };
        });
        if (gen !== generation) return superseded();

        setStatus("starting", null);
        var sampleRate = p.ctx.sampleRate;
        p.recognizer = new p.model.KaldiRecognizer(sampleRate, JSON.stringify(grammar));
        p.recognizer.setWords(true);
        p.recognizer.on("result", function (msg) {
          onResult(gen, msg && msg.result);
        });
        p.recognizer.on("error", function (msg) {
          if (gen !== generation) return;
          teardown();
          setStatus("error", String(msg && msg.error));
        });

        p.source = p.ctx.createMediaStreamSource(p.stream);
        p.node = new AudioWorkletNode(p.ctx, "molkky-remote-voice-tap", {
          numberOfInputs: 1,
          numberOfOutputs: 1,
          outputChannelCount: [1],
          channelCount: 1,
          channelCountMode: "explicit",
          channelInterpretation: "speakers",
        });
        p.sink = p.ctx.createMediaStreamDestination();
        p.feedBaseCtxTime = null;
        p.anchorCtxTime = 0;
        p.anchorPerfMs = 0;
        p.lastBlockPerfMs = performance.now();
        p.levels = [];
        p.blockSec = TAP_BLOCK / sampleRate;
        p.sampleRate = sampleRate;
        p.node.port.onmessage = function (ev) {
          if (gen !== generation || cur !== p) return;
          var msg = ev.data;
          if (!msg || !msg.data) return;
          if (p.feedBaseCtxTime === null) p.feedBaseCtxTime = msg.time;
          p.anchorCtxTime = msg.time;
          p.anchorPerfMs = performance.now();
          p.lastBlockPerfMs = p.anchorPerfMs;
          p.blocks = (p.blocks || 0) + 1;
          if (typeof msg.peak === "number") {
            if (msg.peak > (p.maxPeak || 0)) p.maxPeak = msg.peak;
            p.levels.push({ t: msg.time, peak: msg.peak });
            var cutoff = msg.time - LEVEL_WINDOW_SEC;
            while (p.levels.length > 0 && p.levels[0].t < cutoff) p.levels.shift();
          }
          try {
            p.recognizer.acceptWaveformFloat(msg.data, sampleRate);
          } catch (_) {}
        };
        p.source.connect(p.node);
        // スピーカーには出さない (ハウリングさせない)。
        p.node.connect(p.sink);

        // マイクが止まったのを拾う。
        p.stream.getAudioTracks().forEach(function (t) {
          t.addEventListener("ended", function () {
            interrupted(gen, "マイクが止まりました");
          });
          // **ミュートされても無音のブロックは届き続ける** (iOS で写真の
          // 選択や通話から戻ったとき)。届き具合では気付けないので、
          // ミュートも止まったとみなす (codex 指摘 2026-12-19)。
          t.addEventListener("mute", function () {
            interrupted(gen, "マイクが止まりました");
          });
        });
        p.ctx.addEventListener("statechange", function () {
          var st = p.ctx.state;
          if (st === "interrupted" || st === "closed") {
            interrupted(gen, "マイクが止まりました");
          }
        });
        // running のまま音が届かなくなることもある (iOS)。届き具合で見る。
        p.stallTimer = setInterval(function () {
          if (cur !== p) return;
          if (document.visibilityState !== "visible") return;
          if (performance.now() - p.lastBlockPerfMs > STALL_MS) {
            interrupted(gen, "マイクの音が届いていません");
          }
        }, 1000);

        if (gen !== generation) return superseded();
        pending = null;
        cur = p;
        setStatus("listening", null);
        return { ok: true, sampleRate: sampleRate };
      } catch (e) {
        if (gen !== generation) return superseded();
        dropParts(p);
        pending = null;
        setStatus("error", String(e && e.message ? e.message : e));
        return { ok: false, error: String(e && e.message ? e.message : e) };
      }
    })();
  }

  function stop() {
    teardown();
    setStatus("idle", null);
    return { ok: true };
  }

  // 裏に回ったら止める。**マイクを掴んだまま裏に回らない**
  // (iOS はどのみち止める。戻ったら子機の「タップで再開」で張り直す)。
  document.addEventListener("visibilitychange", function () {
    if (document.visibilityState !== "hidden") return;
    if (!cur && !pending) return;
    teardown();
    setStatus("interrupted", "画面を離れたので止めました");
  });

  function agc() {
    try {
      if (!cur || !cur.stream) return null;
      var t = cur.stream.getAudioTracks()[0];
      var s = t && t.getSettings ? t.getSettings() : null;
      return s && typeof s.autoGainControl === "boolean" ? s.autoGainControl : null;
    } catch (_) {
      return null;
    }
  }

  // 状態と聞き取り。[opts.sinceSeq] より新しいものだけ返す。
  function status(opts) {
    var since = opts && typeof opts.sinceSeq === "number" ? opts.sinceSeq : 0;
    return {
      supported: supported(),
      running: !!cur,
      status: report.status,
      error: report.error,
      // 何代目の認識か。張り直すと seq が 0 に戻るので、読み手はこれで気付く。
      session: cur ? cur.gen : 0,
      nowMs: performance.now(),
      agc: agc(),
      // 届いた音のブロック数と、いちばん大きかった音 (dBFS)。実機で
      // 「マイクの音が来ているか」を確かめる用。
      blocks: cur ? cur.blocks || 0 : 0,
      maxDb: cur && cur.maxPeak > 0
        ? Math.round(20 * Math.log10(cur.maxPeak) * 10) / 10
        : null,
      seq: report.seq,
      records: report.records.filter(function (r) { return r.seq > since; }),
    };
  }

  window.molkkyRemoteVoice = {
    supported: supported,
    start: start,
    stop: stop,
    status: status,
  };
})();
