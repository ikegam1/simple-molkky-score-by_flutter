/// 声でスコア (試験運用中) — 聞き取った語を点数に直し、採るか捨てるかを決める。
///
/// 判定だけ切り出してある。画面の状態に埋めると試せない。
///
/// 全体の設計は `docs/voice-score-plan.md`。
///
/// ## なぜ「合計点から有り得ない点数を捨てる」ではないのか
///
/// 50 を超えてもバーストで 25 に戻るだけなので、**どの合計点からでも 0〜12 の
/// すべてが合法**になる (`game_logic.dart`)。つまり「ルール上あり得る次の点数」
/// は常に `{0..12}` で、そこから捨てられるものは 1 つも無い
/// (codex 指摘 2026-11-15)。守り方は逆で、**点数の発話でないものを捨てる**。
///
/// ## 採否のルール
///
/// ### 1. 合図「点数」が要る (ユーザ決定 2026-11-25)
///
/// > 意図せず入力される誤入力が多いですね。方針変えるしかなさそうです。
/// > ウェイクワードのように数字の前に何か言うのを必須にします。
/// > 「点数12」や「点数ミス」、「点数フォルト」のように入力するスコアの前に
/// > 点数と付けるのを必須にしてください。これまでのように「〇点」の点は
/// > いらないです
///
/// **`点数` の直後にあるものだけを読む。** それ以外は何も見ない。
///
/// - 「点数12」「点数ミス」「点数フォルト」→ **採用**
/// - 「12点」「8」「ミスです」→ **捨てる** (合図が無い)
///
/// 単位 (`点` / `ポイント`) は付けても良いが要らない。
///
/// ### 2. 1 種類だけなら採る (ユーザ決定 2026-11-15)
///
/// > 数として読めたものが **1 種類だけ**なら採る。0 個でも 2 種類以上でも捨てる。
///
/// - 「点数12です」→ 12 の 1 種類 → **採用**
/// - 「点数8、いや点数6」→ 8 と 6 の 2 種類 → **捨てる**
///
/// 同じ値の繰り返し (復唱) は 1 種類なので採る。確認のために言い直して
/// いるのであって、迷っているのではない。
///
/// ## 時刻は「聞こえた時刻」で見る
///
/// 認識は発話から遅れて確定する。受け取った時刻で判断すると、
/// **確定前に手で入力して投擲者が進んだ場合に、遅れて届いた結果が次の人の
/// 点数として入る。** ロックアウト中に拾われた復唱が、解除後に確定して
/// 2 回目として通ってしまうのも同じ原因 (codex 指摘 2026-11-15)。
/// そのため `capturedAtMs` (Vosk が返す発話の開始時刻) で判断する。
library;

/// ミスを表す点数。
const int kVoiceMiss = 0;

/// 1 投で入り得る最大点 (スキットル 12 本)。
const int kVoiceMaxScore = 12;

/// この音量より小さい発話は採らない (dBFS)。
///
/// **距離の代わり。** 距離は測れないが、音は距離の 2 乗で弱まるので音量が
/// 代わりになる (ユーザ要望 2026-11-25:「基本 30cm くらいまでしか遠く
/// ならない。1m より離れたら拾わない方が良い。拾わない場合は手で入力すれば
/// 良く、音量の問題は厳し目でもいい」)。
///
/// 0 が振り切れで、小さい (負に大きい) ほど遠い。30cm と 1m では理屈の上で
/// 約 10dB 違う。
///
/// **この値は実機で合わせる前提。** マイクの感度も AGC の効き方も端末ごとに
/// 違うので、机上では決められない。画面に測った dB を出してあるので、
/// 「この言い方は拾ってほしい / 拾ってほしくない」の実例から詰める。
///
/// 厳し目に倒してある。拾わなければ手で入れられるが、**間違って入ると
/// 試合の記録が壊れる。**
const double kVoiceMinLevelDb = -26.0;

/// 点が入ってから次を受け付けないまでの時間。
///
/// 複数人が同じ点数を口にするので、1 回の投擲で何度も入らないようにする。
///
/// 当初は 10 秒 (ユーザ決定 2026-11-15)。誤入力が減ったので 5 秒に縮めた
/// (ユーザ決定 2026-12-11)。
const Duration kVoiceLockout = Duration(seconds: 5);

/// 音響モデルが持つ「点数以外の何か」のトークン。
///
/// **文法には入れない** (実測で決定 2026-11-25)。
///
/// 当初は「語彙を点数だけに絞ると雑談も必ずどれかの数字に化ける」と考えて
/// 入れていた。**考え自体は正しいが、実際には逆効果だった。**
///
/// 実機の音声をこの端末で認識させて測った結果:
///
/// | 文法 | 点数読み上げ (拾えた数) | 雑談での誤入力 |
/// | --- | --- | --- |
/// | `[unk]` あり | 14 (4・6・11・12 が落ちる) | 0 |
/// | `[unk]` なし | **13〜16** | **0** |
///
/// `[unk]` は何でも吸い込む性質が強く、**本物の数字まで吸い込んでいた。**
/// 外しても雑談の誤入力は増えない — 数字自体は出るが、**後ろに単位が
/// 付かないので [kVoiceUnitWords] の判定で全部弾かれる。**
///
/// つまり `[unk]` に期待していた役目は、**単位を必須にしたことで既に
/// 果たされていた。** 残しておく意味は無く、数字を食う害だけがあった。
///
/// 定数は残してある。外したことが意図的だと分かるようにするためと、
/// 戻すときに辞書の表記を調べ直さずに済むため。
const String kVoiceUnknownToken = '[unk]';

/// 単独で点数として読む語。
///
/// **音響モデルの語彙に在る形だけを使う。** words.txt の見出しはひらがなでは
/// なく**漢字・カタカナ**だった。辞書に無い語を文法に書いても拾えない。
///
/// ## 同音異義語の扱いが score 側と逆になる
///
/// score 側の旧実装 (speech_to_text, commit eb3bb06 で削除) には
/// 「獣医 → じゅういち」「球/究/級/給 → きゅう」のような**同音異義語を
/// 数に寄せる表**が並んでいた。自由文の認識器は任意の漢字を返すので、
/// それを後から数に直す必要があったため。
///
/// Vosk の文法つき認識では**この表が要らない**。decoder は文法に在る語しか
/// 出せないので、「獣医」のような語はそもそも返ってこない。
///
/// 代わりに**逆向きの危険**がある。文法に入れた語の同音異義語は、
/// その語へ**寄せられてしまう**。だから
///
/// - **1 モーラの語は入れない** (`シ` `ク` `ニ` `ゴ`)。短いほど他の音と
///   区別が付かない。`四` `九` `二` `五` の漢字見出しが読みを持っているので、
///   足しても読みは増えず、誤りだけが増える。
/// - `零` と `レイ` は入れない。「礼」「例」「令」が全部ミスになる。
/// - `空` `ソラ` `スカ` も入れない。普段の会話に出る語。
/// - **英語読みは入れる** (`エイト` `シックス` など)。ユーザ報告 2026-11-16:
///   「エイト」「シックス」に反応しなかった。**文法に無い語はどう発音しても
///   出てこない**ので、発音の問題ではなく入れ忘れだった。score の旧実装にも
///   英語読みが入っていた。どれも 2 モーラ以上で日常会話に出にくい外来語なので
///   誤りは増えにくい。`テン` も入れている (`点` と読みが同じだが、
///   **数の後ろに来たら単位として読む**。[kVoiceUnitWords] 参照)。
/// 数の読み。**どれも単独では点数にならない** ([kVoiceUnitWords] が要る)。
///
/// ## 促音の形 (`イッ` `ハッ` `ジュッ`) は入れない
///
/// 「いってん」「はってん」「じゅってん」を拾うために一度入れたが、
/// **実機の音声で測ったら入れない方が良かった** (2026-11-25)。
/// `イッ` が `一 点` の邪魔をして、1 点が拾えなくなっていた。
///
/// これらが必要に見えたのは `[unk]` が数字を食っていたせいで、
/// `[unk]` を外したら素直に `一 点` `十 点` と出るようになった。
///
/// ## `ジュウ` は辞書に無い
///
/// 10 の読みは `十` (漢字見出し) だけで、`ジュウ` という見出しは無い。
/// 一時は `ジュッ` で補っていたが、`[unk]` を外したら「じゅうにてん」が
/// `十二 点` と 1 語で出るようになったので要らなくなった。
///
/// [_composeNumberRun] は `十` + `二` のように割れて返る場合のために
/// 残してある。
const Map<int, List<String>> kVoiceNumberWords = <int, List<String>>{
  // 「れいてん」「ぜろてん」でミスにする (ユーザ決定 2026-11-25)。
  // **単位が要るので `零` 単独は通らない。** 「礼」「例」「令」が
  // ミスになる心配は無くなった。
  0: <String>['零', 'レイ', 'ゼロ'],
  1: <String>['一', 'イチ', 'ワン'],
  2: <String>['二', 'ツー'],
  3: <String>['三', 'サン', 'スリー'],
  4: <String>['四', 'ヨン', 'フォー'],
  5: <String>['五', 'ファイブ', 'ファイヴ'],
  6: <String>['六', 'ロク', 'シックス'],
  7: <String>['七', 'ナナ', 'シチ', 'セブン', 'セヴン'],
  8: <String>['八', 'ハチ', 'エイト'],
  9: <String>['九', 'キュウ', 'キュー', 'ナイン'],
  // `テン` も入れる (ユーザ決定 2026-12-10:「ポイント テン」は 10 点で
  // 問題ない)。**`点` と読みが同じ**だが、[_readScoreAfterWake] が
  // **数の後ろに来た `テン` を単位として読む**ので「八 テン」は 8 点のまま。
  10: <String>['十', 'テン'],
  11: <String>['十一', 'イレブン'],
  12: <String>['十二', 'トゥウェルブ'],
};

/// ミスの言い方。**合図の直後に来たらミスになる。**
///
/// 「点数ミス」「点数フォルト」(ユーザ決定 2026-11-25)。
///
/// 以前は「です」まで言わないと採らない形にしていた。会話の中の「ミス」を
/// 拾ってしまうためだったが、**合図が前に付くようになったので不要。**
/// `点数` の直後以外では何も起きない。
const List<String> kVoiceMissWords = <String>['ミス', 'フォルト', 'フォールト'];

/// ミスの語の後ろに付いても良い語。**もう必須ではない。**
///
/// 「点数ミス」で入るが、「点数ミスです」と言っても同じに読めるように
/// しておく。
const List<String> kVoiceMissConfirmWords = <String>['です', 'ですね'];

/// 「取り消し」の言い方。**合図 ([kVoiceWakeWords]) の直後でだけ効く。**
///
/// 「ポイント 取り消し」で取り消す。「取り消し」だけでは何もしない
/// (ユーザ決定 2026-12-11。単独では効きすぎて、意図しない取り消しが
/// 起きていた)。
///
/// **間違って入った直後こそロックアウト中**なので、声でも取り消せないと
/// 直せない (ユーザ要望 2026-11-16)。
///
/// **狭く取る。** 誤って拾うと**投擲が消える**ので、点数より慎重に選ぶ。
/// 「やり直し」「違う」「間違い」「戻して」は入れない。普段の会話に出るので、
/// その同音異義語まで取り消しへ寄せられる。
const List<String> kVoiceUndoWords = <String>[
  '取り消し',
  '取消',
  '取消し',
  'キャンセル',
  'アンドゥ',
];

/// **それ自体で「N 点」と読む語。** 単位は要らない。
///
/// ## 入れるのは実測で効果があったものだけ
///
/// 辞書には「いってん」= `一転`、「じゅうてん」= `重点` のように、数と単位が
/// くっついた読みを持つ語が何種類かある。一時はそれを全部入れていたが、
/// **実機の音声で測ったら逆効果だった** (2026-11-25)。
///
/// | 文法 | 結果 |
/// | --- | --- |
/// | 同音語を全部入れる | **11 点が 1 点、12 点が 2 点になる** |
/// | `発展` だけ | 11 点・12 点が正しく出て、8 点も拾える |
///
/// 「じゅういちてん」が `一転` に、「じゅうにてん」が `二転` に化けていた。
/// **同音語は自分の読みに道を作るが、近い読みを奪う。**
///
/// `[unk]` を外したことで「じゅういちてん」「じゅうにてん」は `十一 点`
/// `十二 点` と素直に出るようになったので、そもそも同音語で助ける必要が
/// 無くなった。
///
/// 入れてあるのは `三転` (さんてん) `発展` (はってん) `急転` (きゅうてん) の
/// 3 つだけ。**実測でそれぞれ効果があり、しかも他を壊さなかったもの。**
/// `一転` `一天` `二転` `御殿` `七転` `重点` は外した。
///
/// ### 3 点と 9 点 (ユーザ報告 2026-11-25)
///
/// 「さんてん」「きゅうてん」の音声を測ったら、自由認識では
/// **`暗転` (7 回) と `急転` / `いう 点`** と聞こえていた。`三`/`サン` +
/// `点` には割れてくれない。
///
/// | 足した語 | 3 点 9 点 | 副作用 |
/// | --- | --- | --- |
/// | なし | 9 点が 3 回だけ | — |
/// | `暗転` + `急転` | 両方 7 回ずつ完璧 | **`アンドゥ 点` を `暗転` が奪い、取り消しが 3 点になる** |
/// | `三転` + `急転` | 両方 7 回ずつ完璧 | 無し |
///
/// `暗転` (あんてん) は「アンドゥ」と音が近い。**取り消しが点数になるのは
/// 点数が間違うより悪い**ので使わない。`三転` でも同じだけ拾える。
///
/// ### `一転` を戻すべきか (ユーザ提案 2026-11-25)
///
/// > 一転は必要かもしれませんよ。1点の認識のために。
///
/// 測った。**入れない方が良い。**
///
/// | | 1 点 | 11 点 |
/// | --- | --- | --- |
/// | `一転` なし | `一 点` / `イチ 点` で拾える | `十一 点` で拾える |
/// | `一転` あり | `一転` で拾える | **`一転` に化けて 1 点が入る** |
///
/// 「じゅういちてん」が `一転` に吸われる。1 点は `一転` が無くても拾えて
/// いるので、入れると 11 点を壊すだけになる。`一天` を足しても同じ。
///
/// ## この語は単位という歯止めが効かない
///
/// それ自体で点数になるので、**試合中に「発展」と言われると 8 点が入る。**
/// 日常会話に出る語なので危険はあるが、「はってん」が拾えないより良いと
/// 判断した。危なければここから抜けばよい。
const Map<int, List<String>> kVoiceScoreWithUnitWords = <int, List<String>>{
  3: <String>['三転'],
  8: <String>['発展'],
  9: <String>['急転'],
};

/// **点数を入れる合図。これが無ければ何も採らない** (ユーザ決定 2026-11-25)。
///
/// > 意図せず入力される誤入力が多いですね。方針変えるしかなさそうです。
/// > ウェイクワードのように数字の前に何か言うのを必須にします。
///
/// 単位を必須にしても、実機では誤入力が多かった。**試合中の会話には数字が
/// いくらでも出る**ので、形で見分けるには限界がある。
///
/// ## なぜ `ポイント` なのか
///
/// 最初は `点数` にしたが、**実機で測ったら 14 回中 3 回しか認識されなかった。**
/// 自由認識にかけると「てんすう」は `沿線` `先週` `宇宙` と聞こえており、
/// このモデルはこの音を `点数` に結び付けてくれない。
///
/// 「てんすう」の「う」が次の数字と溶けるのも悪く、`先週 イチ` のように
/// **「じゅう」が合図に吸われて 11 点が 1 点になる**ことまであった。
///
/// 候補をいくつか録ってもらって測り直した結果、**`ポイント` が一番確実**
/// だった (ユーザ決定 2026-11-25)。
///
/// ```
/// ポイント イチ  ポイント 二  ポイント サン …  ポイント 十二
/// ```
///
/// 合図も数字もきれいに取れる。雑談 27 秒では一度も出ない。
///
/// ## 合図があると、後ろは何でも安全に読める
///
/// これまでは「`発展` を入れると試合中に『発展』で 8 点が入る」のような
/// 危険と常に引き換えだった。**合図を挟むとその心配が消える** — `発展` が
/// 点数になるのは合図の直後だけなので、会話に出ても何も起きない。
///
/// `ポインツ` も合図として受ける (ユーザ要望 2026-11-25)。複数形で言っても、
/// モデルが複数形に寄せて聞いても、どちらでも通る。
///
/// ## `ポイント` は単位から外した
///
/// 合図と単位が同じ語だと「ポイント12ポイント」のような形になり、読みが
/// ややこしくなる。単位はもう必須でないので `点` だけ残した。
const List<String> kVoiceWakeWords = <String>['ポイント', 'ポインツ'];

/// 数の後ろに付いても良い語。**もう必須ではない。**
///
/// 「点数12」で入るが、「点数12点」と言っても同じに読めるようにしておく。
/// 合図が前に付いているので、ここを必須にする意味は無くなった。
///
/// `ポイント` `ポインツ` は「1 point」「12 points」を拾うため。英語で言われた
/// 音を日本語の音響モデルが聞くとこの形になる。
///
/// `本` は入れない。合図があるので危険は無くなったが、辞書に `四本` `六本`
/// が無く (`一本` だけ在る) 中途半端にしかならない。
///
/// ## `テン` を 10 の読みに入れられない理由
///
/// 音響モデルの辞書では `テン` と `点` は**別の語で読みが同じ**。両方を文法に
/// 入れると、decoder は「てん」の音に対してどちらかを選ぶことになる。
/// `テン` が選ばれると **「8 点」が `八` + `テン` = {8, 10} の 2 種類**と
/// 解釈されて捨てられる。一番よく使う言い方が壊れるので割に合わない。
///
/// ## `テン` は単位でもあり 10 の読みでもある
///
/// 音響モデルの辞書では `テン` と `点` は**別の語で読みが同じ**。
/// どちらが返るかは decoder 次第で、こちらからは選べない。
///
/// そこで**どちらにも入れて、位置で決める**ことにした
/// (ユーザ決定 2026-12-10:「ポイント テン」は 10 点で問題ない)。
///
/// - 合図の直後の `テン` → **10** (「ポイント テン」= 10 点)
/// - 数の後ろの `テン` → **単位** (「ポイント 八 テン」= 8 点)
///
/// 判定は [_readScoreAfterWake] にある。**単位かどうかを数より先に見る**
/// ので、「八 テン」が {8, 10} の 2 種類になって捨てられることはない。
const List<String> kVoiceUnitWords = <String>['点', 'テン'];

/// Vosk の recognizer に渡す語彙。
///
/// **1 語ずつ並べる。** Vosk の文法は並べた語句のどれでも何個でも続けられる
/// 形になるので、1 語ずつ入れておけば「十二 点」のような並びも出せる。
/// まとまりで入れると混ざった並びが出せない。
List<String> buildVoiceGrammar() {
  // **[kVoiceUnknownToken] は入れない。** 理由はその定義のところ。
  //
  // **重複は落とす。** `テン` は 10 の読みでもあり単位でもあるので、
  // 素直に並べると 2 回出てくる (ユーザ決定 2026-12-10)。同じ語を
  // 2 回入れても意味が無く、`words.txt` との突き合わせも読みにくくなる。
  final seen = <String>{};
  final out = <String>[];
  for (final words in kVoiceNumberWords.values) {
    out.addAll(words);
  }
  for (final words in kVoiceScoreWithUnitWords.values) {
    out.addAll(words);
  }
  out.addAll(kVoiceWakeWords);
  out.addAll(kVoiceUnitWords);
  out.addAll(kVoiceMissWords);
  out.addAll(kVoiceMissConfirmWords);
  out.addAll(kVoiceUndoWords);
  return List<String>.unmodifiable(out.where(seen.add));
}

/// 語 → 数。見つからなければ null。
int? _numberOf(String token) {
  for (final e in kVoiceNumberWords.entries) {
    if (e.value.contains(token)) return e.key;
  }
  return null;
}

/// それ自体で点数になる語 → 数。見つからなければ null。
int? _scoreWithUnitOf(String token) {
  for (final e in kVoiceScoreWithUnitWords.entries) {
    if (e.value.contains(token)) return e.key;
  }
  return null;
}

/// [_readScoreAfterWake] の結果。
class _AfterWake {
  const _AfterWake(this.values, this.next);

  /// 読めた点数。読めなければ空。
  final List<int> values;

  /// 次に見るトークンの位置。
  final int next;
}

/// 合図 (`点数`) の**直後**から点数を読む。
///
/// 合図が無いところは一切見ない。会話の中の数字を拾わないための要。
///
/// 読める形:
/// - `ミス` / `フォルト` (+ 任意で `です`)
/// - 数の並び (+ 任意で `点` / `ポイント`)
/// - それ自体で点数になる語 (`発展` など)
_AfterWake _readScoreAfterWake(List<String> tokens, int start) {
  var i = start;
  if (i >= tokens.length) return _AfterWake(const <int>[], i);
  final t = tokens[i];

  // 「点数ミス」「点数フォルト」。「です」は付いても付かなくても良い。
  if (kVoiceMissWords.contains(t)) {
    i++;
    if (i < tokens.length && kVoiceMissConfirmWords.contains(tokens[i])) i++;
    return _AfterWake(const <int>[kVoiceMiss], i);
  }

  // **合図の直後に単位が来たら 10。**
  //
  // 「ポイント テン」の「てん」を、decoder が `テン` ではなく `点` と
  // 書いて返すことがある (読みが同じなのでどちらが出るかは選べない。
  // codex 指摘 2026-12-10)。どちらで来ても 10 にする。
  //
  // **数の後ろの単位とは別の話。** そちらは下のループが単位として
  // 読み飛ばす (「八 テン」= 8 点)。ここに来るのは、合図の直後に
  // いきなり単位が来た場合だけ。
  if (kVoiceUnitWords.contains(t)) {
    return _AfterWake(const <int>[10], i + 1);
  }

  // それ自体で点数になる語 (「点数はってん」= 発展 など)。
  final withUnit = _scoreWithUnitOf(t);
  if (withUnit != null) return _AfterWake(<int>[withUnit], i + 1);

  final n = _numberOf(t);
  if (n == null) return _AfterWake(const <int>[], i);

  // **続いた数をまとめて見る。** 「じゅうに」が 2 語で返るため。
  final run = <int>[n];
  var j = i + 1;
  while (j < tokens.length) {
    // **単位が来たら数の並びは終わり。** `テン` は 10 の読みでもあるので、
    // 数として見る前にここで止める。「八 テン」は 8 点であって
    // {8, 10} の 2 種類ではない (ユーザ決定 2026-12-10)。
    if (kVoiceUnitWords.contains(tokens[j])) break;
    final m = _numberOf(tokens[j]);
    if (m == null) break;
    run.add(m);
    j++;
  }
  final tail = j < tokens.length ? tokens[j] : null;
  // それ自体で点数になる語が続く場合も、**数の並びの続きとして見る。**
  // 「じゅうにてん」が `十 二転` と返ることがある (codex 指摘 2026-11-25)。
  final tailWithUnit = tail == null ? null : _scoreWithUnitOf(tail);
  if (tailWithUnit != null) {
    final whole = <int>[...run, tailWithUnit];
    final composed = _composeNumberRun(whole);
    return _AfterWake(composed != null ? <int>[composed] : whole, j + 1);
  }
  // 単位は付いても付かなくても良い。付いていたら読み飛ばす。
  final next = (tail != null && kVoiceUnitWords.contains(tail)) ? j + 1 : j;
  final composed = _composeNumberRun(run);
  // まとめられない並び (「点数 十 三」など) は複数の値として残す。
  // あとの「1 種類だけ」の判定で捨てられる。
  return _AfterWake(composed != null ? <int>[composed] : run, next);
}

/// 続いた数の並びを 1 つの点数にまとめる。できなければ null。
///
/// **「じゅうに」が `ジュッ` + `二` の 2 語で返る**ので、繋ぎ直さないと
/// {10, 2} の 2 種類になって捨てられる…どころか、以前の実装では `ジュッ` が
/// 読み飛ばされて **2 として入っていた** (ユーザ報告 2026-11-25)。
/// 10 の読みは辞書に `十` と `ジュッ` しか無く、`ジュウ` が無いのが原因。
///
/// **繋げるのは「10 + 1」「10 + 2」だけ。** 「十 三」のような並びは点数として
/// 有り得ないので繋げず、2 種類として捨てる。英語読みが混ざった
/// 「十 ワン」も 10 + 1 = 11 になるが、ここは**言い方を選ばない**ことにした。
/// 1 語ずつ照合する文法では「じゅうワン」と「じゅういち」の区別が decoder の
/// 気分に左右されるので、拾える側に倒す方が実害が小さい。
int? _composeNumberRun(List<int> run) {
  if (run.isEmpty) return null;
  if (run.length == 1) return run.first;
  if (run.length == 2 && run[0] == 10 && (run[1] == 1 || run[1] == 2)) {
    return 10 + run[1];
  }
  return null;
}

/// 聞き取った 1 区切りをどう読んだか。
enum VoiceParseOutcome {
  /// 1 種類の点数として読めた。
  scored,

  /// 「取り消し」と読めた。
  undo,

  /// 点数として読めるものが無かった。
  none,

  /// 2 種類以上あって、どれを指しているか決められない。
  ambiguous,
}

/// [parseVoiceUtterance] の結果。
class VoiceParse {
  const VoiceParse(this.outcome, this.score, this.values);

  final VoiceParseOutcome outcome;

  /// 読めた点数。[outcome] が [VoiceParseOutcome.scored] のときだけ入る。
  final int? score;

  /// 見つかった値。**重複は畳まない** (復唱かどうかを後から見たいので)。
  final List<int> values;
}

/// 聞き取った文字列を点数に直す。
///
/// [text] は Vosk が返す語を空白で区切った文字列。
VoiceParse parseVoiceUtterance(String text) {
  final tokens = text.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
  final values = <int>[];
  var undo = false;
  // 合図の付いていない取り消し語を聞いたか。**それだけでは取り消さない。**
  var strayUndo = false;
  // 直前が「点数として採られなかった数」だったか。
  // 「3ポイント」の後ろ側を合図と取り違えないために要る。
  var prevWasBareNumber = false;
  var i = 0;
  while (i < tokens.length) {
    final t = tokens[i];
    // **合図の無い「取り消し」では取り消さない** (ユーザ決定 2026-12-11)。
    //
    // > 「取消」が効きすぎて、意図しない取消が発生していました。
    // > 「取消」ではなく「ポイント取消」で Undo が発生するように
    // > 変更して下さい。
    //
    // 点数と同じく、合図の直後にあるときだけ取り消しとして読む (下の
    // 合図の分岐)。ここに来るのは合図が前に無い取り消し語だけ。
    if (kVoiceUndoWords.contains(t)) {
      strayUndo = true;
      prevWasBareNumber = false;
      i++;
      continue;
    }
    if (kVoiceWakeWords.contains(t)) {
      // **数の直後の「ポイント」は合図ではない。**
      //
      // 会話で「3ポイント、2ポイント」と言うと `三 ポイント 二 ポイント` と
      // 返る。素直に読むと 2 つ目の数が合図の直後になり、**2 点が勝手に
      // 入る** (codex 指摘 2026-11-25)。
      //
      // 点数として採られなかった数の直後に来た合図は、英語の "N points" の
      // 後ろ側とみなして読み飛ばす。合図として使うときは前に数が来ない。
      if (prevWasBareNumber) {
        prevWasBareNumber = false;
        i++;
        continue;
      }
      i++;
      // 「ポイント 取り消し」。
      if (i < tokens.length && kVoiceUndoWords.contains(tokens[i])) {
        undo = true;
        prevWasBareNumber = false;
        i++;
        continue;
      }
      final read = _readScoreAfterWake(tokens, i);
      values.addAll(read.values);
      i = read.next;
      prevWasBareNumber = false;
      continue;
    }
    // **合図が無ければ何も読まない** (ユーザ決定 2026-11-25)。
    // 合図の直後にあるものだけを点数として見る。
    prevWasBareNumber = _numberOf(t) != null;
    i++;
  }
  final distinct = values.toSet();
  // **「8 点取り消し」は捨てる。** 点数を入れたいのか取り消したいのか
  // 決められない。取り消したいなら「ポイント 取り消し」だけ言えばよい。
  //
  // **合図の無い取り消し語が点数と並んだときも捨てる。** 取り消しには
  // ならないが、「ポイント 八 取り消し」は 8 点を入れたい発話ではない
  // (言い直している)。8 点として入れると、取り消したかったものが入る。
  if ((undo || strayUndo) && distinct.isNotEmpty) {
    return VoiceParse(VoiceParseOutcome.ambiguous, null, values);
  }
  if (undo) {
    return VoiceParse(VoiceParseOutcome.undo, null, values);
  }
  if (distinct.isEmpty) {
    return VoiceParse(VoiceParseOutcome.none, null, values);
  }
  if (distinct.length > 1) {
    return VoiceParse(VoiceParseOutcome.ambiguous, null, values);
  }
  return VoiceParse(VoiceParseOutcome.scored, distinct.first, values);
}

/// 採否の判断。
enum VoiceGateOutcome {
  /// 点数を採る。
  accepted,

  /// 取り消しを採る。
  acceptedUndo,

  /// 点数として読めなかった。
  noScore,

  /// 遠い (音量が小さい)。
  tooFar,

  /// 2 種類以上あって決められなかった。
  ambiguous,

  /// 今の投擲より前の音だった。遅れて届いた結果。
  stale,

  /// 点が入った直後なので受け付けない。
  lockedOut,
}

/// [voiceGateDecide] の結果。
class VoiceGateResult {
  const VoiceGateResult(this.outcome, this.score);

  final VoiceGateOutcome outcome;

  /// 採った点数。[accepted] のときだけ入る。
  final int? score;

  /// 点数として採ったか。
  bool get isScore => outcome == VoiceGateOutcome.accepted;

  /// 取り消しとして採ったか。
  bool get isUndo => outcome == VoiceGateOutcome.acceptedUndo;

  bool get accepted => isScore || isUndo;

  /// 捨てた理由の表示。**捨てたものも見せる。** 何が捨てられたか分からないと
  /// 調整できない。
  String get label {
    switch (outcome) {
      case VoiceGateOutcome.accepted:
        return '採用';
      case VoiceGateOutcome.acceptedUndo:
        return '取り消し';
      case VoiceGateOutcome.noScore:
        return '点数なし';
      case VoiceGateOutcome.tooFar:
        return '遠い';
      case VoiceGateOutcome.ambiguous:
        return '複数の数';
      case VoiceGateOutcome.stale:
        return '古い音';
      case VoiceGateOutcome.lockedOut:
        return '入力直後';
    }
  }
}

/// 聞き取った 1 件を採るか捨てるか。
///
/// [capturedAtMs] は**聞こえた時刻** (発話の開始)。受け取った時刻ではない。
/// [stateSinceMs] は今の投擲の状態になった時刻。
///
/// [scoreLockouts] は**値 → その値を最後に入れた時刻**。
///
/// **ロックは値ごとに持つ** (ユーザ報告 2026-11-16)。1 つの時刻で持つと、
/// 前の投擲からロックアウトの時間内に出たミスが入らない。守りたかったのは「複数人が
/// 同じ点数を口にして 2 回入る」なので、復唱 (= 同じ値) だけ止めれば足りる。
///
/// 起点は**発話の時刻ではなく、入力が成立した時刻** (codex 指摘 2026-11-15)。
/// 発話から確定までに数秒かかるので、発話の時刻を起点にすると実際には
/// ロックアウトの時間に届かない。手で入れたときも入るので、手入力の直後の読み上げも弾ける。
///
/// [undoLockoutFromMs] は最後に取り消した時刻。**取り消しは別枠。**
/// 3 人が口々に「取り消し」と言って 3 投ぶん消えるのを防ぐ。
///
/// **点が入ったら呼ぶ側が null に戻す。** 目的は「同じ投擲を二重に消さない」
/// ことなので、新しい点が入った時点で役目は終わる。残すと
/// 「取り消す → 入れ直す → また間違い → 取り消せない」になる
/// (ユーザ報告 2026-11-28)。
///
/// [db] は発話のあいだの最大音量 (dBFS)。**近くで言ったかの判断に使う。**
/// [minDb] を下回ったら採らない。測れなかった (null) ときは音量では弾かない
/// — 測れないことを理由に全部捨てると、何も入らなくなる。
///
/// [dbStale] が true は「測れたはずだが履歴が消えていて確かめられない」。
/// **これは弾く。** 近くで言った証拠が無いものを通すと遠い声が入る
/// (codex 指摘 2026-11-25)。
///
/// 単位はすべてミリ秒で、同じ時計で測った値であること。
VoiceGateResult voiceGateDecide({
  required VoiceParse parse,
  required double? capturedAtMs,
  required double stateSinceMs,
  required Map<int, double> scoreLockouts,
  required double? undoLockoutFromMs,
  double? db,
  bool dbStale = false,
  double minDb = kVoiceMinLevelDb,
  Duration lockout = kVoiceLockout,
}) {
  switch (parse.outcome) {
    case VoiceParseOutcome.none:
      return const VoiceGateResult(VoiceGateOutcome.noScore, null);
    case VoiceParseOutcome.ambiguous:
      return const VoiceGateResult(VoiceGateOutcome.ambiguous, null);
    case VoiceParseOutcome.scored:
    case VoiceParseOutcome.undo:
      break;
  }
  // **時刻が分からないものは採らない。** いつの音か分からなければ、
  // 古い音なのかロックアウト中の音なのかも判断できない。
  if (capturedAtMs == null) {
    return const VoiceGateResult(VoiceGateOutcome.stale, null);
  }
  if (capturedAtMs < stateSinceMs) {
    return const VoiceGateResult(VoiceGateOutcome.stale, null);
  }
  // **遠い声は採らない。** 取り消しも同じ。離れた所の「取り消し」で投擲が
  // 消えるのは、点数が入るより困る。
  //
  // 履歴切れで確かめられないものも弾く。**近くで言った証拠が無い。**
  if (dbStale || (db != null && db < minDb)) {
    return const VoiceGateResult(VoiceGateOutcome.tooFar, null);
  }
  if (parse.outcome == VoiceParseOutcome.undo) {
    if (undoLockoutFromMs != null &&
        capturedAtMs - undoLockoutFromMs < lockout.inMilliseconds) {
      return const VoiceGateResult(VoiceGateOutcome.lockedOut, null);
    }
    return const VoiceGateResult(VoiceGateOutcome.acceptedUndo, null);
  }
  // **同じ値だけ弾く。** 違う値は別の投擲の結果なので通す。
  final last = scoreLockouts[parse.score];
  if (last != null && capturedAtMs - last < lockout.inMilliseconds) {
    return const VoiceGateResult(VoiceGateOutcome.lockedOut, null);
  }
  return VoiceGateResult(VoiceGateOutcome.accepted, parse.score);
}

/// 点数の表示。
String voiceScoreLabel(int score) => score == kVoiceMiss ? 'ミス' : '$score 点';

/// JS から返ってきた聞き取り 1 件。
class VoiceHeard {
  const VoiceHeard({
    required this.seq,
    required this.text,
    required this.unk,
    this.conf,
    this.atMs,
    this.db,
    this.dbStale = false,
  });

  /// 通し番号。どこまで処理したかを覚えるのに使う。
  final int seq;

  /// 聞き取った語を空白で区切った文字列。
  final String text;

  /// `[unk]` が混じっていたか。
  ///
  /// **いまは常に false。** `[unk]` を文法から外したので decoder が返さない
  /// (理由は [kVoiceUnknownToken])。JS 側との受け渡しの形は残してある。
  final bool unk;

  /// 語ごとの確信度のうち最も低い値。
  final double? conf;

  /// 聞こえた時刻 (`performance.now()` 基準)。
  final double? atMs;

  /// 発話のあいだの最大音量 (dBFS)。0 が振り切れ、小さいほど遠い。
  /// 測れなければ null。
  final double? db;

  /// 音量の履歴が消えていて**確かめられなかった**か。
  ///
  /// [db] が null になる理由は 2 つある。「そもそも測れなかった」のと
  /// 「測れたはずだが履歴が消えていた」。前者は音量で弾かないが、**後者は
  /// 弾く** — 近くで言った証拠が無いものを通すと、遠い声が入る
  /// (codex 指摘 2026-11-25)。
  final bool dbStale;
}

double? _toDouble(Object? v) {
  if (v is num) return v.toDouble();
  return null;
}

/// `voiceScoreStatus()` の返り値から聞き取りの一覧を取り出す。
List<VoiceHeard> voiceHeardFrom(Map<String, dynamic> status) {
  final raw = status['records'];
  if (raw is! List) return const <VoiceHeard>[];
  final out = <VoiceHeard>[];
  for (final r in raw) {
    if (r is! Map) continue;
    final seq = r['seq'];
    final text = r['text'];
    if (seq is! num || text is! String) continue;
    out.add(
      VoiceHeard(
        seq: seq.toInt(),
        text: text,
        unk: r['unk'] == true,
        conf: _toDouble(r['conf']),
        atMs: _toDouble(r['atMs']),
        db: _toDouble(r['db']),
        dbStale: r['dbStale'] == true,
      ),
    );
  }
  out.sort((a, b) => a.seq.compareTo(b.seq));
  return out;
}

/// 返事に入っている「何代目の認識か」。分からなければ null。
///
/// **代が変わったら、その返事の聞き取りは使ってはいけない。**
/// 聞き取りは `sinceSeq` (前回までに処理した通し番号) で絞って取っているが、
/// 張り直すと通し番号は 0 に戻る。古いカーソルで絞られた返事は**先頭が
/// 欠けている**可能性がある (codex 指摘 2026-11-17)。
///
/// 例: 古いカーソルが 1 で、新しい代に seq=1,2 がある。`sinceSeq=1` で絞ると
/// seq=2 だけが返る。これを処理するとカーソルが 2 に進み、**seq=1 は
/// 二度と取れない。**
///
/// 正しい手順は「代が変わったらカーソルを 0 に戻し、**この返事は捨てて**
/// 次の往復で取り直す」。
int? voiceSessionOf(Map<String, dynamic> status) {
  final s = status['session'];
  if (s is num) return s.toInt();
  return null;
}

/// 状態の 1 行表示。実機で何が起きているかを見るためのもの。
String? voiceStatusLine(Map<String, dynamic> status) {
  final st = status['status'];
  if (st is! String || st.isEmpty) return null;
  final label = switch (st) {
    'idle' => '停止中',
    'loading' => '準備中',
    'downloading' => 'モデル取得中',
    'starting' => '開始中',
    'listening' => '聞き取り中',
    'blocked' => 'BGM と同時には使えません',
    'unsupported' => 'この環境では使えません',
    'error' => 'エラー',
    _ => st,
  };
  final err = status['error'];
  final heard = status['heard'];
  final scored = status['scored'];
  final unk = status['unk'];
  final parts = <String>[label];
  if (st == 'listening' && heard is num) {
    parts.add('区切り $heard / 点数 ${scored ?? 0} / 対象外 ${unk ?? 0}');
  }
  if (err is String && err.isNotEmpty) parts.add(err);
  return parts.join(' · ');
}
