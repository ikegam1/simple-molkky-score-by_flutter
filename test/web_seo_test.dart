// 検索エンジンから見えるものを固定するテスト。
//
// **Search Console で「登録済み 0 / 未登録 17」が続いていた**
// (ユーザ報告 2026-12-07)。理由は「検出 - インデックス未登録」と
// 「クロール済み - インデックス未登録」の 2 つ。
//
// 分かったことが 2 つある。
//
// ① **`guide.html` がどこからもリンクされていなかった。** 中身は 23KB
//    あって、本来いちばん拾われるべきページ。sitemap には載っているが、
//    **リンクの無いページは後回しにされる**。ここで直した。
//
// ② トップは Flutter 起動後に静的な文章を `display: none` で消している。
//    検索エンジンは JS を動かしたあとの画面も見るので不利だが、
//    **下にずらして残すことはできない** — Flutter は full-page 埋め込みの
//    とき body に `position: fixed; overflow: hidden` を掛けるので、
//    ずらした先には誰も辿り着けない (codex 指摘 2026-12-07)。
//    直すなら `hostElement` を指定して full-page をやめる必要がある。
//
// 戻ると気付けないので、実装を読んで固定する。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  String read(String path) => File(path).readAsStringSync();

  group('トップページ', () {
    test('**静的な文章がある** (クローラーが最初に読む)', () {
      // 起動後は消えるが、**クローラーは生の HTML からリンクも文章も
      // 拾う**。ここが空だと、最初の 1 回から何も渡せなくなる。
      final src = read('web/index.html');
      expect(src.contains('id="pre-content"'), isTrue);
      expect(src.contains('<h1>'), isTrue);
    });

    test('**`guide.html` と `privacy.html` へのリンクがある**', () {
      // リンクが 1 本も無いページは、sitemap に載せても後回しにされる。
      final src = read('web/index.html');
      expect(src.contains('href="guide.html"'), isTrue);
      expect(src.contains('href="privacy.html"'), isTrue);
    });

    test('説明文と canonical がある', () {
      final src = read('web/index.html');
      expect(src.contains('<meta name="description"'), isTrue);
      expect(src.contains('rel="canonical"'), isTrue);
    });
  });

  group('言い回し', () {
    test('**「サバイバル」とは呼ばない**', () {
      // 3 ミス失格はモルックの普通のルールで、別の遊び方のように
      // 聞こえる名前を付けると誤解を招く (ユーザ指摘 2026-12-07)。
      // 「試合形式の 1 つ」と読めてしまうのが特に悪い。
      for (final path in <String>[
        'web/index.html',
        'web/guide.html',
        'README.md',
      ]) {
        expect(
          read(path).contains('サバイバル'),
          isFalse,
          reason: '$path に「サバイバル」が残っている',
        );
      }
    });
  });

  group('クロールの入口', () {
    test('robots.txt が sitemap を指している', () {
      final src = read('web/robots.txt');
      expect(src.contains('Sitemap:'), isTrue);
      expect(src.contains('sitemap.xml'), isTrue);
    });

    test('sitemap に主要なページが載っている', () {
      final src = read('web/sitemap.xml');
      for (final page in <String>['/', 'guide.html', 'privacy.html']) {
        expect(src.contains(page), isTrue, reason: '$page が sitemap に無い');
      }
    });
  });
}
