import 'package:simple_molkky_score/logic/voice_score.dart';
import 'package:flutter_test/flutter_test.dart';

/// 声でスコアの判定のテスト。
///
/// **間違うと、言っていない点数が勝手に入る。** 試合の記録が壊れるので、
/// 「採る」側より「捨てる」側を厚く確かめる。
void main() {
  group('文法', () {
    test('**[unk] は入れない** (実測で決定 2026-11-25)', () {
      // 当初は「語彙を点数だけに絞ると雑談も数字に化ける」と考えて入れて
      // いたが、実機の音声で測ったら**本物の数字まで吸い込んでいた。**
      // 4・6・11・12 が落ちていたのはこれが原因。
      //
      // 外しても雑談の誤入力は増えない (実測 0 件)。数字自体は出るが、
      // 後ろに単位が付かないので弾かれる。[unk] の役目は、単位を必須に
      // したことで既に果たされていた。
      expect(buildVoiceGrammar(), isNot(contains(kVoiceUnknownToken)));
    });

    test('0〜12 のすべてに語がある', () {
      final grammar = buildVoiceGrammar();
      for (var n = 0; n <= kVoiceMaxScore; n++) {
        expect(kVoiceNumberWords[n], isNotNull, reason: '$n の語が無い');
        for (final w in kVoiceNumberWords[n]!) {
          expect(grammar, contains(w), reason: '$w が文法に無い');
        }
      }
    });

    test('単位語とミスの語も文法に入っている', () {
      final grammar = buildVoiceGrammar();
      for (final w in kVoiceUnitWords) {
        expect(grammar, contains(w));
      }
      for (final w in kVoiceMissWords) {
        expect(grammar, contains(w));
      }
    });

    test('**`ポイント` は単位ではなく合図**', () {
      // 合図と単位が同じ語だと「ポイント12ポイント」のような形になる。
      // 単位はもう必須でないので `点` と `テン` だけ残した
      // (`テン` は位置で 10 にも単位にもなる。2026-12-10)。
      expect(kVoiceUnitWords, <String>['点', 'テン']);
      expect(kVoiceWakeWords, containsAll(<String>['ポイント', 'ポインツ']));
    });

    test('**`本` を単位から外した** (ユーザ報告 2026-11-25)', () {
      // 単位が必須になった今、`本` は誤入力の入口になる。
      // 「一本道」「3 本目」「2 本くらい」がそのまま点数として通る。
      expect(kVoiceUnitWords, isNot(contains('本')));
      expect(buildVoiceGrammar(), isNot(contains('本')));
    });

    test('**読みの揺れを拾える**', () {
      // 七 = しち / なな、九 = きゅう / きゅー。漢字の見出しが片方の読みしか
      // 持っていなくても取りこぼさないよう、カタカナ表記を併記してある。
      expect(kVoiceNumberWords[4], contains('ヨン'));
      expect(kVoiceNumberWords[7], containsAll(<String>['シチ', 'ナナ']));
      expect(kVoiceNumberWords[9], containsAll(<String>['キュウ', 'キュー']));
    });

    test('**同音語は実測で効いたものだけ** (2026-11-25)', () {
      // 同音語を足すと自分の読みに道を作るが、近い読みを奪う。
      // 実測で `一転` は 11 点を 1 点に、`二転` は 12 点を 2 点にしていた。
      // 入れてあるのは、効果があって他を壊さなかった 3 つだけ。
      expect(kVoiceScoreWithUnitWords, <int, List<String>>{
        3: <String>['三転'],
        8: <String>['発展'],
        9: <String>['急転'],
      });
      final grammar = buildVoiceGrammar();
      for (final w in kVoiceScoreWithUnitWords.values.expand((e) => e)) {
        expect(grammar, contains(w), reason: '$w が文法に無い');
      }
    });

    test('**`一転` を入れない** (ユーザ提案への実測回答 2026-11-25)', () {
      // 「一転は必要かもしれませんよ。1点の認識のために」に対して測った。
      // 1 点は `一 点` / `イチ 点` で拾えており、`一転` を入れると
      // 「じゅういちてん」が吸われて **11 点が 1 点になる。**
      expect(buildVoiceGrammar(), isNot(contains('一転')));
      expect(buildVoiceGrammar(), isNot(contains('一天')));
      // 1 点は数 + 単位で読める。
      expect(parseVoiceUtterance('ポイント 一').score, 1);
      expect(parseVoiceUtterance('ポイント イチ').score, 1);
      // 11 点も読める。
      expect(parseVoiceUtterance('ポイント 十一').score, 11);
    });

    test('**`N点` の見出しは辞書に無い**', () {
      // これが前提。あれば素直に `一点` を文法に入れれば済んだ。
      // (`dart run tool/check_voice_grammar.dart` で確認済み)
      final grammar = buildVoiceGrammar();
      for (final w in <String>['一点', '二点', '八点', '十点', '零点']) {
        expect(grammar, isNot(contains(w)), reason: '$w は辞書に無いのに入れている');
      }
    });

    test('**促音の形は入れない** (実測で決定 2026-11-25)', () {
      // `イッ` が `一 点` の邪魔をして 1 点が拾えなくなっていた。
      // これらが必要に見えたのは [unk] が数字を食っていたせい。
      final all = kVoiceNumberWords.values.expand((e) => e).toList();
      for (final w in <String>['イッ', 'ハッ', 'ジュッ']) {
        expect(all, isNot(contains(w)), reason: '$w が入っている');
      }
    });

    group('`テン` は位置で意味が変わる', () {
      // 辞書では `テン` と `点` は**別の語で読みが同じ**。どちらが返るかは
      // decoder 次第で選べないので、**どちらにも入れて位置で決める**
      // (ユーザ決定 2026-12-10:「ポイント テン」は 10 点で問題ない)。

      test('**合図の直後なら 10**', () {
        expect(parseVoiceUtterance('ポイント テン').score, 10);
      });

      test('**`点` と書かれて返っても 10** (読みが同じで選べない)', () {
        // 「ポイント テン」の「てん」を decoder が `点` と書くことがある
        // (codex 指摘 2026-12-10)。どちらで来ても同じに読む。
        expect(parseVoiceUtterance('ポイント 点').score, 10);
      });

      test('**数の後ろなら単位** (「八 テン」は 8 点)', () {
        // ここを取り違えると {8, 10} の 2 種類になって捨てられる。
        // 一番よく使う言い方が壊れるので、必ず押さえる。
        expect(parseVoiceUtterance('ポイント 八 テン').score, 8);
        expect(parseVoiceUtterance('ポイント 一 テン').score, 1);
        expect(parseVoiceUtterance('ポイント 十二 テン').score, 12);
      });

      test('「テン テン」は 10 点', () {
        expect(parseVoiceUtterance('ポイント テン テン').score, 10);
      });

      test('`点` はこれまでどおり単位', () {
        expect(parseVoiceUtterance('ポイント 八 点').score, 8);
        expect(parseVoiceUtterance('ポイント 十 点').score, 10);
      });

      test('文法にも入っている', () {
        expect(buildVoiceGrammar(), contains('テン'));
      });

      test('単位が無くても今までどおり読める', () {
        expect(parseVoiceUtterance('ポイント 八').score, 8);
      });
    });

    test('**1 モーラの語を入れていない**', () {
      // 文法に入れた語の同音異義語は [unk] に落ちずにその語へ寄せられる。
      // 短いほど他の音と区別が付かない。漢字の見出しが読みを持っているので
      // 足しても読みは増えず、誤りだけが増える。
      final all = kVoiceNumberWords.values.expand((e) => e).toList();
      for (final w in <String>['シ', 'ク', 'ニ', 'ゴ']) {
        expect(all, isNot(contains(w)), reason: '$w が入っている');
      }
    });

    test('**ミスの語を絞った** (ユーザ報告 2026-11-25)', () {
      // 「意図しない値が勝手に入力される。特にミス」。
      expect(kVoiceMissWords, <String>['ミス', 'フォルト', 'フォールト']);
      for (final w in <String>['アウト', 'ハズレ', 'ノーカウント', 'ゼロ', '零']) {
        expect(kVoiceMissWords, isNot(contains(w)), reason: '$w が入っている');
      }
    });

    test('**「です」が文法に入っている** (ユーザ 2026-11-25)', () {
      // 「『ミス』『フォルト』は自然と拾ってしまうので『です』をつけたかった」。
      // 数に「点」が要るのと同じ形で歯止めをかける。
      expect(kVoiceMissConfirmWords, containsAll(<String>['です', 'ですね']));
      for (final w in kVoiceMissConfirmWords) {
        expect(buildVoiceGrammar(), contains(w));
      }
    });

    test('重複した語が無い', () {
      final grammar = buildVoiceGrammar();
      expect(grammar.toSet().length, grammar.length);
    });

    test('**語彙を固定する**', () {
      // 全部が vosk-model-small-ja-0.22 の words.txt に在ることを
      // `dart run tool/check_voice_grammar.dart` で確認済み。
      // **辞書に無い語を足しても拾えない。** 語を変えたらモデルと
      // 突き合わせ直すこと。ここで固定しておくことで、うっかり
      // 増やしたときに気付ける。
      expect(buildVoiceGrammar(), <String>[
        '零',
        'レイ',
        'ゼロ',
        '一',
        'イチ',
        'ワン',
        '二',
        'ツー',
        '三',
        'サン',
        'スリー',
        '四',
        'ヨン',
        'フォー',
        '五',
        'ファイブ',
        'ファイヴ',
        '六',
        'ロク',
        'シックス',
        '七',
        'ナナ',
        'シチ',
        'セブン',
        'セヴン',
        '八',
        'ハチ',
        'エイト',
        '九',
        'キュウ',
        'キュー',
        'ナイン',
        '十',
        'テン',
        '十一',
        'イレブン',
        '十二',
        'トゥウェルブ',
        '三転',
        '発展',
        '急転',
        'ポイント',
        'ポインツ',
        '点',
        'ミス',
        'フォルト',
        'フォールト',
        'です',
        'ですね',
        '取り消し',
        '取消',
        '取消し',
        'キャンセル',
        'アンドゥ',
      ]);
    });

    test('取り消しの語も文法に入っている', () {
      final grammar = buildVoiceGrammar();
      for (final w in kVoiceUndoWords) {
        expect(grammar, contains(w));
      }
    });

    test('**普段の会話に出る語を取り消しに入れていない**', () {
      // 誤って拾うと投擲が消えるので、点数より慎重に選ぶ。
      for (final w in <String>['やり直し', '違う', '間違い', '戻す', '戻して', '消す']) {
        expect(kVoiceUndoWords, isNot(contains(w)), reason: '$w が入っている');
      }
    });
  });

  group('合図「ポイント」が要る (ユーザ決定 2026-11-25)', () {
    int? scoreOf(String text) => parseVoiceUtterance(text).score;

    test('**「ポイント12」で入る**', () {
      expect(scoreOf('ポイント 十二'), 12);
      expect(scoreOf('ポイント 四'), 4);
      expect(scoreOf('ポイント ミス'), kVoiceMiss);
      expect(scoreOf('ポイント フォルト'), kVoiceMiss);
    });

    test('**合図が無ければ何も採らない**', () {
      // 「意図せず入力される誤入力が多い」ため、合図を必須にした。
      // 試合中の会話には数字がいくらでも出るので、形で見分けるには限界が
      // あった。
      for (final t in <String>[
        '十二 点',
        '八',
        'ミス です',
        'ミス',
        '発展',
        '十二',
        '四 ポイント',
      ]) {
        expect(
          parseVoiceUtterance(t).outcome,
          VoiceParseOutcome.none,
          reason: '「$t」が合図なしで通っている',
        );
      }
    });

    test('**単位は付けても付けなくても良い**', () {
      // 「これまでのように「〇点」の点はいらないです」。
      expect(scoreOf('ポイント 十二'), 12);
      expect(scoreOf('ポイント 十二 点'), 12);
      expect(scoreOf('ポイント 四 ポイント'), 4);
      // ミスの「です」も同じ。
      expect(scoreOf('ポイント ミス'), kVoiceMiss);
      expect(scoreOf('ポイント ミス です'), kVoiceMiss);
    });

    test('**合図の直後だけを読む**', () {
      // 周りの言葉は見ない。
      expect(scoreOf('[unk] ポイント 八 [unk]'), 8);
      // 合図より前の数字は読まない。
      // **数の直後の「ポイント」は合図ではない**ので、これは何も入らない
      // (codex 指摘 2026-11-25)。
      expect(parseVoiceUtterance('六 ポイント 八').outcome, VoiceParseOutcome.none);
    });

    test('合図だけでは何も入らない', () {
      expect(parseVoiceUtterance('ポイント').outcome, VoiceParseOutcome.none);
      expect(parseVoiceUtterance('ポイント [unk]').outcome, VoiceParseOutcome.none);
    });

    test('**合図があれば同音語も安全に読める**', () {
      // 合図の直後以外では何も起きないので、`発展` のような日常語を
      // 入れても会話で誤入力にならない。
      expect(scoreOf('ポイント 発展'), 8);
      expect(scoreOf('ポイント 三転'), 3);
      expect(scoreOf('ポイント 急転'), 9);
      // 合図が無ければ無視される。
      expect(parseVoiceUtterance('発展').outcome, VoiceParseOutcome.none);
    });

    test('**数の直後の「ポイント」は合図ではない** (codex 指摘 2026-11-25)', () {
      // 会話で「3ポイント、2ポイント」と言うと `三 ポイント 二 ポイント` と
      // 返る。素直に読むと 2 つ目の数が合図の直後になり、**2 点が勝手に
      // 入る。** 英語の "N points" の後ろ側とみなして読み飛ばす。
      expect(
        parseVoiceUtterance('三 ポイント 二 ポイント').outcome,
        VoiceParseOutcome.none,
      );
      expect(parseVoiceUtterance('三 ポイント').outcome, VoiceParseOutcome.none);
      expect(parseVoiceUtterance('六 ポインツ 八').outcome, VoiceParseOutcome.none);
      // **採られた数の直後は合図として生きる。**
      // 「ポイント8 ポイント6」は 2 回の呼び上げ。
      expect(
        parseVoiceUtterance('ポイント 八 ポイント 六').outcome,
        VoiceParseOutcome.ambiguous,
      );
      expect(scoreOf('ポイント 八 ポイント 八'), 8);
      // 数でない語の直後は合図として生きる。
      expect(scoreOf('[unk] ポイント 八'), 8);
    });

    test('合図が文法に入っている', () {
      expect(kVoiceWakeWords, <String>['ポイント', 'ポインツ']);
      for (final w in kVoiceWakeWords) {
        expect(buildVoiceGrammar(), contains(w));
      }
    });
  });

  group('聞き取り → 点数', () {
    int? scoreOf(String text) => parseVoiceUtterance(text).score;

    test('数の読みの揺れ', () {
      expect(scoreOf('ポイント 八'), 8);
      expect(scoreOf('ポイント ハチ'), 8);
      expect(scoreOf('ポイント ヨン'), 4);
      expect(scoreOf('ポイント シチ'), 7);
      expect(scoreOf('ポイント ナナ'), 7);
      expect(scoreOf('ポイント キュー'), 9);
    });

    test('**「じゅうにてん」が 12 になる** (ユーザ報告 2026-11-25)', () {
      // 当初は「じゅうに」が 2 になっていた。原因は [unk] が数字を食って
      // いたことで、外したら `十二 点` と 1 語で出るようになった。
      expect(scoreOf('ポイント 十二'), 12);
      expect(scoreOf('ポイント 十一'), 11);
      // 2 語に割れて返っても繋ぐ。
      expect(scoreOf('ポイント 十 二'), 12);
      expect(scoreOf('ポイント 十 一'), 11);
      expect(scoreOf('ポイント 十 二'), isNot(2));
    });

    test('**「十 二」も繋げる**', () {
      expect(scoreOf('ポイント 十 二'), 12);
      expect(scoreOf('ポイント 十 一'), 11);
      expect(scoreOf('ポイント 十 イチ'), 11);
    });

    test('繋げるのは 11 と 12 だけ', () {
      // 「十 三」は点数として有り得ないので繋げない。{10, 3} で捨てる。
      expect(
        parseVoiceUtterance('ポイント 十 三').outcome,
        VoiceParseOutcome.ambiguous,
      );
      // 「二 十」も繋げない。
      expect(
        parseVoiceUtterance('ポイント 二 十').outcome,
        VoiceParseOutcome.ambiguous,
      );
    });

    test('ミスの言い方', () {
      // 基本は「れいてん」「ぜろてん」。
      expect(scoreOf('ポイント 零'), kVoiceMiss);
      expect(scoreOf('ポイント レイ'), kVoiceMiss);
      expect(scoreOf('ポイント ゼロ'), kVoiceMiss);
      // 「です」は付けても付けなくても良い。
      expect(scoreOf('ポイント ミス'), kVoiceMiss);
      expect(scoreOf('ポイント ミス です'), kVoiceMiss);
      expect(scoreOf('ポイント ミス ですね'), kVoiceMiss);
      expect(scoreOf('ポイント フォルト です'), kVoiceMiss);
      expect(scoreOf('ポイント フォールト です'), kVoiceMiss);
    });

    test('**「ミス」だけでは入らない** (ユーザ 2026-11-25)', () {
      // 「『ミス』『フォルト』は自然と拾ってしまうので『です』をつけたかった」。
      // 会話の中の「ミス」をそのまま拾わないため。
      expect(parseVoiceUtterance('ミス').outcome, VoiceParseOutcome.none);
      expect(parseVoiceUtterance('フォルト').outcome, VoiceParseOutcome.none);
      expect(
        parseVoiceUtterance('[unk] ミス [unk]').outcome,
        VoiceParseOutcome.none,
      );
    });

    test('「です」が数の後ろに来ても害が無い', () {
      // 「8 点です」。単位は「点」なので、「です」は読み飛ばされる。
      expect(scoreOf('ポイント 八 点 です'), 8);
    });

    test('**「ゼロ」だけでは入らない** (ユーザ報告 2026-11-25)', () {
      // 「意図しない値が勝手に入力される。特にミス」。
      expect(parseVoiceUtterance('ゼロ').outcome, VoiceParseOutcome.none);
      expect(parseVoiceUtterance('零').outcome, VoiceParseOutcome.none);
    });

    test('**周りの言葉が混ざっても採る**', () {
      // 「今のは 12 点です」は採ってほしい。周りの言葉は [unk] に落ちる。
      expect(scoreOf('[unk] ポイント 十二 点 [unk]'), 12);
      expect(scoreOf('[unk] ポイント ミス です [unk]'), kVoiceMiss);
      expect(scoreOf('[unk] ポイント 零 点 [unk]'), kVoiceMiss);
    });

    test('**2 種類以上あれば捨てる**', () {
      // 「8 点か 6 点のどちらかが欲しいな」はスルー。
      final p = parseVoiceUtterance('[unk] ポイント 八 [unk] ポイント 六 [unk]');
      expect(p.outcome, VoiceParseOutcome.ambiguous);
      expect(p.score, isNull);
    });

    test('**同じ値の繰り返しは採る**', () {
      // 復唱は確認であって、迷っているのではない。
      final p = parseVoiceUtterance('ポイント 十二 ポイント 十二');
      expect(p.outcome, VoiceParseOutcome.scored);
      expect(p.score, 12);
    });

    test('数を数えているのは捨てる', () {
      // 単位が無いので、そもそも点数にならない。
      expect(parseVoiceUtterance('一 二 三').outcome, VoiceParseOutcome.none);
      // 単位が付いていても 2 種類以上なら捨てる。
      expect(
        parseVoiceUtterance('ポイント 一 二 三').outcome,
        VoiceParseOutcome.ambiguous,
      );
    });

    test('ミスと数が混ざれば捨てる', () {
      expect(
        parseVoiceUtterance('ポイント 八 ポイント ミス です').outcome,
        VoiceParseOutcome.ambiguous,
      );
    });

    test('**読める点数は 0〜12 だけ**', () {
      for (final e in kVoiceNumberWords.entries) {
        for (final w in e.value) {
          final n = scoreOf('ポイント $w');
          expect(n, e.key, reason: w);
          expect(n, inInclusiveRange(kVoiceMiss, kVoiceMaxScore), reason: w);
        }
      }
      for (final e in kVoiceScoreWithUnitWords.entries) {
        for (final w in e.value) {
          final n = scoreOf('ポイント $w');
          expect(n, e.key, reason: w);
          expect(n, inInclusiveRange(kVoiceMiss, kVoiceMaxScore), reason: w);
        }
      }
    });

    test('空白が連続しても読める', () {
      expect(scoreOf('  ポイント   八   点  '), 8);
    });

    test('**「はってん」を読める** (ユーザ報告 2026-11-25)', () {
      // 辞書に `八点` の見出しが無く、促音は次の子音と一体なので
      // `ハッ` + `点` では音が合わない。同じ読みの `発展` で拾う。
      expect(scoreOf('ポイント 発展'), 8);
      // 周りの言葉が混ざっても読める。
      expect(scoreOf('[unk] ポイント 発展 [unk]'), 8);
    });

    test('**実機で確かめた並びを読める** (2026-11-25)', () {
      // 実際の音声を認識させて得られた出力をそのまま流す。
      expect(scoreOf('ポイント 一'), 1);
      expect(scoreOf('ポイント イチ'), 1);
      expect(scoreOf('ポイント ヨン'), 4);
      expect(scoreOf('ポイント 六'), 6);
      expect(scoreOf('ポイント キュー'), 9);
      expect(scoreOf('ポイント 九'), 9);
      expect(scoreOf('ポイント 十'), 10);
      expect(scoreOf('ポイント 十一'), 11);
      expect(scoreOf('ポイント 十二'), 12);
      expect(scoreOf('ポイント ミス です'), kVoiceMiss);
      expect(scoreOf('ポイント フォルト です'), kVoiceMiss);
      expect(parseVoiceUtterance('ポイント アンドゥ').outcome, VoiceParseOutcome.undo);
    });

    test('**1 区切りに 2 種類あると両方捨てる** (実測で見つかった制限)', () {
      // 続けて言うと `ポイント ヨン ポイント ロク` が 1 区切りで返り、
      // 「2 種類以上は捨てる」ルールで両方消える。実際の試合では 1 投ごとに
      // 間が空くので起きないはずだが、**続けて言うと両方消える。**
      //
      // ユーザ決定 2026-11-25:「2種類以上の数字があった場合はこれまで通りで
      // よいです」。間違った点数が入るより、入らない方が良い。
      expect(
        parseVoiceUtterance('ポイント ヨン ポイント ロク').outcome,
        VoiceParseOutcome.ambiguous,
      );
    });

    test('繋がらない並びは捨てる (単位込み語でも)', () {
      // 「じゅう はってん」「ご はってん」は点数として有り得ない。
      expect(
        parseVoiceUtterance('ポイント 十 発展').outcome,
        VoiceParseOutcome.ambiguous,
      );
      expect(
        parseVoiceUtterance('ポイント 五 発展').outcome,
        VoiceParseOutcome.ambiguous,
      );
    });

    test('それ自体で点数になる語に単位は要らない', () {
      expect(
        parseVoiceUtterance('ポイント 発展').outcome,
        VoiceParseOutcome.scored,
        reason: '単位を要求してしまっている',
      );
    });

    test('それ自体で点数になる語も、2 種類あれば捨てる', () {
      expect(
        parseVoiceUtterance('ポイント 発展 ポイント 五').outcome,
        VoiceParseOutcome.ambiguous,
      );
      expect(
        parseVoiceUtterance('ポイント 一 ポイント 発展').outcome,
        VoiceParseOutcome.ambiguous,
      );
    });

    test('それ自体で点数になる語の繰り返しは採る', () {
      expect(scoreOf('ポイント 発展 ポイント 発展'), 8);
    });

    test('**「ポイント 取り消し」で取り消す** (ユーザ決定 2026-12-11)', () {
      for (final wake in kVoiceWakeWords) {
        for (final w in kVoiceUndoWords) {
          expect(
            parseVoiceUtterance('$wake $w').outcome,
            VoiceParseOutcome.undo,
            reason: '$wake $w',
          );
        }
      }
      // 周りの言葉が混ざっても読める。
      expect(
        parseVoiceUtterance('[unk] ポイント 取り消し [unk]').outcome,
        VoiceParseOutcome.undo,
      );
    });

    test('**合図の無い「取り消し」では取り消さない** (ユーザ決定 2026-12-11)', () {
      // 「取消」が効きすぎて、意図しない取り消しが起きていた。
      for (final w in kVoiceUndoWords) {
        expect(
          parseVoiceUtterance(w).outcome,
          VoiceParseOutcome.none,
          reason: w,
        );
      }
      expect(
        parseVoiceUtterance('[unk] 取り消し [unk]').outcome,
        VoiceParseOutcome.none,
      );
      // 合図の無い数と混ざっても同じ。
      expect(parseVoiceUtterance('取り消し 八').outcome, VoiceParseOutcome.none);
    });

    test('**数の後ろの「ポイント 取り消し」は合図ではない**', () {
      // 「3ポイント」の後ろ側。合図として使うときは前に数が来ない。
      expect(
        parseVoiceUtterance('三 ポイント 取り消し').outcome,
        VoiceParseOutcome.none,
      );
    });

    test('**「8 点取り消し」は捨てる**', () {
      // 点数を入れたいのか取り消したいのか決められない。
      expect(
        parseVoiceUtterance('ポイント 八 ポイント 取り消し').outcome,
        VoiceParseOutcome.ambiguous,
      );
      expect(
        parseVoiceUtterance('ポイント 取り消し ポイント ミス です').outcome,
        VoiceParseOutcome.ambiguous,
      );
      // **合図の無い取り消し語でも、点数と並んだら捨てる。** 取り消しには
      // ならないが、言い直している発話を 8 点として入れてはいけない。
      expect(
        parseVoiceUtterance('ポイント 八 取り消し').outcome,
        VoiceParseOutcome.ambiguous,
      );
      expect(
        parseVoiceUtterance('取り消し ポイント ミス です').outcome,
        VoiceParseOutcome.ambiguous,
      );
    });

    test('取り消しのときは点数を返さない', () {
      expect(parseVoiceUtterance('ポイント 取り消し').score, isNull);
    });
  });

  group('採否 (時刻の判断)', () {
    VoiceGateResult decide({
      required String text,
      double? capturedAtMs = 10000,
      double stateSinceMs = 5000,
      Map<int, double>? scoreLockouts,
      double? undoLockoutFromMs,
      double? db,
      bool dbStale = false,
    }) => voiceGateDecide(
      parse: parseVoiceUtterance(text),
      capturedAtMs: capturedAtMs,
      stateSinceMs: stateSinceMs,
      scoreLockouts: scoreLockouts ?? const <int, double>{},
      undoLockoutFromMs: undoLockoutFromMs,
      db: db,
      dbStale: dbStale,
    );

    test('普通に聞こえたものは採る', () {
      final r = decide(text: 'ポイント 八');
      expect(r.accepted, isTrue);
      expect(r.score, 8);
    });

    test('ポイントとして読めなければ採らない', () {
      expect(decide(text: '[unk]').outcome, VoiceGateOutcome.noScore);
    });

    test('**単位が無ければ採らない** (ユーザ決定 2026-11-25)', () {
      final r = decide(text: '八');
      expect(r.outcome, VoiceGateOutcome.noScore);
      expect(r.accepted, isFalse);
      expect(r.score, isNull);
    });

    test('2 種類あれば採らない', () {
      expect(decide(text: 'ポイント 八 ポイント 六').outcome, VoiceGateOutcome.ambiguous);
    });

    test('**今の投擲より前に聞こえた音は捨てる**', () {
      // 認識が確定する前に手で入力して投擲者が進むと、遅れて届いた結果が
      // 次の人の点数として入ってしまう (codex 指摘 2026-11-15)。
      final r = decide(text: 'ポイント 八', capturedAtMs: 4999, stateSinceMs: 5000);
      expect(r.outcome, VoiceGateOutcome.stale);
      expect(r.score, isNull);
    });

    test('状態が変わった瞬間の音は採る', () {
      expect(
        decide(text: 'ポイント 八', capturedAtMs: 5000, stateSinceMs: 5000).accepted,
        isTrue,
      );
    });

    test('**時刻が分からないものは採らない**', () {
      // いつの音か分からなければ、古い音なのかロックアウト中の音なのかも
      // 判断できない。
      expect(
        decide(text: 'ポイント 八', capturedAtMs: null).outcome,
        VoiceGateOutcome.stale,
      );
    });

    test('同じ値が入った直後は受け付けない', () {
      final r = decide(
        text: 'ポイント 八',
        capturedAtMs: 10000,
        scoreLockouts: <int, double>{8: 9000},
      );
      expect(r.outcome, VoiceGateOutcome.lockedOut);
    });

    test('ロックアウトは 5 秒 (ユーザ決定 2026-12-11: 10 秒から短縮)', () {
      expect(kVoiceLockout, const Duration(seconds: 5));
      // 4.999 秒後はまだ駄目。
      expect(
        decide(
          text: 'ポイント 八',
          capturedAtMs: 14999,
          scoreLockouts: <int, double>{8: 10000},
        ).outcome,
        VoiceGateOutcome.lockedOut,
      );
      // 5 秒後は通る。
      expect(
        decide(
          text: 'ポイント 八',
          capturedAtMs: 15000,
          scoreLockouts: <int, double>{8: 10000},
        ).accepted,
        isTrue,
      );
    });

    test('**違う値は即座に受け付ける**', () {
      // ユーザ報告 2026-11-16: 1 つの時刻で持つと、前の投擲から 10 秒以内に
      // 出たミスが入らない。守りたかったのは「複数人が同じ点数を口にして
      // 2 回入る」なので、復唱 (= 同じ値) だけ止めれば足りる。
      final locks = <int, double>{8: 10000};
      expect(
        decide(
          text: 'ポイント ミス',
          capturedAtMs: 10100,
          scoreLockouts: locks,
        ).accepted,
        isTrue,
        reason: '8 点の直後のミスが入らない',
      );
      expect(
        decide(
          text: 'ポイント 三',
          capturedAtMs: 10100,
          scoreLockouts: locks,
        ).accepted,
        isTrue,
      );
    });

    test('**ミスの直後の点数も受け付ける**', () {
      final locks = <int, double>{kVoiceMiss: 10000};
      expect(
        decide(
          text: 'ポイント 八',
          capturedAtMs: 10100,
          scoreLockouts: locks,
        ).accepted,
        isTrue,
      );
      // ミスの復唱は止める。
      expect(
        decide(
          text: 'ポイント ミス',
          capturedAtMs: 10100,
          scoreLockouts: locks,
        ).outcome,
        VoiceGateOutcome.lockedOut,
      );
    });

    test('**ロックアウト中に聞こえた復唱は、解除後に届いても捨てる**', () {
      // 受け取った時刻で見ていると、ここが通ってしまい 2 回入る
      // (codex 指摘 2026-11-15)。聞こえた時刻で見るので捨てられる。
      final r = decide(
        text: 'ポイント 八',
        capturedAtMs: 10500, // 点が入った 0.5 秒後に言われた
        scoreLockouts: <int, double>{8: 10000},
      );
      expect(r.outcome, VoiceGateOutcome.lockedOut);
    });

    test('**起点は「点が入った時刻」で、発話の時刻ではない**', () {
      // 発話から確定までに数秒かかる。発話の時刻を起点にすると、
      // その数秒後の復唱が通って 2 回入る (codex 指摘 2026-11-15)。
      //
      // 発話 10000 → 確定 13000 (= 点が入った時刻) のとき、
      // 16000 に言われた復唱はまだロックアウト (5 秒) 内。
      expect(
        decide(
          text: 'ポイント 八',
          capturedAtMs: 16000,
          scoreLockouts: <int, double>{8: 13000},
        ).outcome,
        VoiceGateOutcome.lockedOut,
      );
      // 発話時刻 (10000) を起点にしていたら通ってしまう。
      expect(
        decide(
          text: 'ポイント 八',
          capturedAtMs: 16000,
          scoreLockouts: <int, double>{8: 10000},
        ).accepted,
        isTrue,
        reason: 'このテストの前提が崩れている',
      );
    });

    test('**手で入れた直後の読み上げも弾ける**', () {
      // 手入力でも起点が入るので、「手で入れた直後の読み上げが次の人の
      // 点数になる」が起きない (codex 指摘 2026-11-15)。
      expect(
        decide(
          text: 'ポイント 八',
          capturedAtMs: 10100,
          stateSinceMs: 10000,
          scoreLockouts: <int, double>{8: 10000},
        ).outcome,
        VoiceGateOutcome.lockedOut,
      );
    });

    test('**取り消しは点数のロック中でも通る**', () {
      // 間違って入った直後こそロック中。ここで通らないと声で直せない
      // (ユーザ要望 2026-11-16)。
      final r = decide(
        text: 'ポイント 取り消し',
        capturedAtMs: 10100,
        scoreLockouts: <int, double>{8: 10000, kVoiceMiss: 10000},
      );
      expect(r.outcome, VoiceGateOutcome.acceptedUndo);
      expect(r.isUndo, isTrue);
      expect(r.isScore, isFalse);
      expect(r.score, isNull);
    });

    test('**取り消しの復唱は弾く**', () {
      // 3 人が口々に「取り消し」と言って 3 投ぶん消えないようにする。
      expect(
        decide(
          text: 'ポイント 取り消し',
          capturedAtMs: 10500,
          undoLockoutFromMs: 10000,
        ).outcome,
        VoiceGateOutcome.lockedOut,
      );
      // 5 秒後は通る。
      expect(
        decide(
          text: 'ポイント 取り消し',
          capturedAtMs: 15000,
          undoLockoutFromMs: 10000,
        ).isUndo,
        isTrue,
      );
    });

    test('**点が入ったら取り消しのロックは解ける** (ユーザ報告 2026-11-28)', () {
      // 「修正を2度繰り返したときに『取り消し』が入力直後だからと
      // 無視された」。
      //
      // 取り消しのロックは「同じ投擲を二重に消さない」ためのもの。
      // 新しい点が入った時点で役目は終わる。呼ぶ側 (_voiceNoteStateChanged)
      // が null に戻すので、ここでは「null なら通る」ことを固定する。
      expect(
        decide(
          text: 'ポイント 取り消し',
          capturedAtMs: 10500,
          undoLockoutFromMs: null,
        ).isUndo,
        isTrue,
      );
      // 解かれていなければ弾かれたままなので、解く側の責任だと分かる。
      expect(
        decide(
          text: 'ポイント 取り消し',
          capturedAtMs: 10500,
          undoLockoutFromMs: 10000,
        ).outcome,
        VoiceGateOutcome.lockedOut,
      );
    });

    test('**点数と取り消しのロックは独立**', () {
      // 点数を入れても取り消しのロックは解けないし、逆も同じ。
      expect(
        decide(
          text: 'ポイント 八',
          capturedAtMs: 10100,
          undoLockoutFromMs: 10000,
        ).accepted,
        isTrue,
        reason: '取り消しのロックが点数を止めている',
      );
      expect(
        decide(
          text: 'ポイント 取り消し',
          capturedAtMs: 10100,
          scoreLockouts: <int, double>{8: 10000},
        ).accepted,
        isTrue,
        reason: 'ポイントのロックが取り消しを止めている',
      );
    });

    test('取り消しも古い音なら捨てる', () {
      // 確定前に状態が変わっていたら、別の投擲を消してしまう。
      expect(
        decide(
          text: 'ポイント 取り消し',
          capturedAtMs: 4999,
          stateSinceMs: 5000,
        ).outcome,
        VoiceGateOutcome.stale,
      );
      expect(
        decide(text: 'ポイント 取り消し', capturedAtMs: null).outcome,
        VoiceGateOutcome.stale,
      );
    });

    test('**合図の無い「取り消し」はゲートでも採らない**', () {
      final r = decide(text: '取り消し');
      expect(r.isUndo, isFalse);
      expect(r.accepted, isFalse);
    });

    test('「8 点取り消し」はゲートでも採らない', () {
      expect(decide(text: 'ポイント 八 取り消し').outcome, VoiceGateOutcome.ambiguous);
    });

    test('**遠い声は採らない** (ユーザ要望 2026-11-25)', () {
      // 「1m より離れたら拾わない方が良い」。距離は測れないので音量で見る。
      final r = decide(text: 'ポイント 八', db: kVoiceMinLevelDb - 1);
      expect(r.outcome, VoiceGateOutcome.tooFar);
      expect(r.accepted, isFalse);
      expect(r.score, isNull);
      expect(r.label, '遠い');
    });

    test('しきい値ちょうどは採る', () {
      expect(decide(text: 'ポイント 八', db: kVoiceMinLevelDb).accepted, isTrue);
      expect(decide(text: 'ポイント 八', db: 0).accepted, isTrue);
    });

    test('**取り消しも遠ければ採らない**', () {
      // 離れた所の「取り消し」で投擲が消えるのは、点数が入るより困る。
      expect(
        decide(text: 'ポイント 取り消し', db: kVoiceMinLevelDb - 1).outcome,
        VoiceGateOutcome.tooFar,
      );
    });

    test('**音量が測れないときは音量では弾かない**', () {
      // 測れないことを理由に全部捨てると、何も入らなくなる。
      expect(decide(text: 'ポイント 八', db: null).accepted, isTrue);
    });

    test('**履歴切れで確かめられないものは弾く** (codex 指摘 2026-11-25)', () {
      // db が null になる理由は 2 つある。「そもそも測れなかった」のと
      // 「測れたはずだが履歴が消えていた」。後者を通すと遠い声が入る。
      final r = decide(text: 'ポイント 八', db: null, dbStale: true);
      expect(r.outcome, VoiceGateOutcome.tooFar);
      expect(r.accepted, isFalse);
    });

    test('履歴切れは音量が付いていても弾く', () {
      // 頭の方が消えていると、いちばん大きかったところを取り逃がしている
      // 可能性がある。数字を信用しない。
      expect(
        decide(text: 'ポイント 八', db: 0, dbStale: true).outcome,
        VoiceGateOutcome.tooFar,
      );
    });

    test('しきい値は呼び出し側から変えられる', () {
      // 実機で合わせる前提なので、テストでも動かせるようにしておく。
      expect(
        voiceGateDecide(
          parse: parseVoiceUtterance('ポイント 八'),
          capturedAtMs: 10000,
          stateSinceMs: 5000,
          scoreLockouts: const <int, double>{},
          undoLockoutFromMs: null,
          db: -40,
          minDb: -60,
        ).accepted,
        isTrue,
      );
    });

    test('**音量で弾くのは「点数として読めた」あと**', () {
      // 点数でないものを「遠い」と出しても分かりにくい。
      expect(decide(text: '[unk]', db: -90).outcome, VoiceGateOutcome.noScore);
      expect(
        decide(text: 'ポイント 八 ポイント 六', db: -90).outcome,
        VoiceGateOutcome.ambiguous,
      );
    });

    test('捨てた理由に表示がある', () {
      for (final o in VoiceGateOutcome.values) {
        expect(VoiceGateResult(o, null).label, isNotEmpty);
      }
    });
  });

  group('表示', () {
    test('0 はミス', () {
      expect(voiceScoreLabel(kVoiceMiss), 'ミス');
    });

    test('1 以上は点数', () {
      expect(voiceScoreLabel(1), '1 点');
      expect(voiceScoreLabel(12), '12 点');
    });
  });

  group('JS からの受け取り', () {
    test('records を読める', () {
      final list = voiceHeardFrom(<String, dynamic>{
        'records': <dynamic>[
          <String, dynamic>{
            'seq': 2,
            'text': '八 本',
            'unk': false,
            'conf': 0.93,
            'atMs': 12345.5,
            'db': -12.5,
            'dbStale': false,
          },
          <String, dynamic>{'seq': 1, 'text': '[unk]', 'unk': true},
        ],
      });
      // 通し番号の順に並べる。
      expect(list.map((e) => e.seq), <int>[1, 2]);
      expect(list[1].text, '八 本');
      expect(list[1].conf, 0.93);
      expect(list[1].atMs, 12345.5);
      expect(list[1].db, -12.5);
      expect(list[1].dbStale, isFalse);
      expect(list[0].unk, isTrue);
      expect(list[0].atMs, isNull);
      expect(list[0].db, isNull);
      // 値が無ければ false に倒す (従来どおりの扱い)。
      expect(list[0].dbStale, isFalse);
    });

    test('**壊れた形でも落ちない**', () {
      // JS から来る値なので、形を信用しない。
      expect(voiceHeardFrom(<String, dynamic>{}), isEmpty);
      expect(voiceHeardFrom(<String, dynamic>{'records': 'x'}), isEmpty);
      expect(
        voiceHeardFrom(<String, dynamic>{
          'records': <dynamic>[
            1,
            null,
            <String, dynamic>{'seq': 'x', 'text': 'y'},
            <String, dynamic>{'seq': 1},
          ],
        }),
        isEmpty,
      );
    });

    test('**代 (session) を読める**', () {
      expect(voiceSessionOf(<String, dynamic>{'session': 3}), 3);
      expect(voiceSessionOf(<String, dynamic>{'session': 3.0}), 3);
      // 分からないときは null。従来通りの扱いに倒す。
      expect(voiceSessionOf(<String, dynamic>{}), isNull);
      expect(voiceSessionOf(<String, dynamic>{'session': 'x'}), isNull);
      expect(voiceSessionOf(<String, dynamic>{'session': null}), isNull);
    });

    test('状態の 1 行表示', () {
      expect(voiceStatusLine(<String, dynamic>{'status': 'idle'}), '停止中');
      expect(
        voiceStatusLine(<String, dynamic>{
          'status': 'listening',
          'heard': 10,
          'scored': 3,
          'unk': 7,
        }),
        '聞き取り中 · 区切り 10 / 点数 3 / 対象外 7',
      );
      expect(
        voiceStatusLine(<String, dynamic>{'status': 'blocked'}),
        'BGM と同時には使えません',
      );
      expect(
        voiceStatusLine(<String, dynamic>{'status': 'error', 'error': 'x'}),
        'エラー · x',
      );
      expect(voiceStatusLine(<String, dynamic>{}), isNull);
    });
  });
}
