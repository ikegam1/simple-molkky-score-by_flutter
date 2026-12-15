// ヘルプページの Tips に、子機からの入力と前の投擲の訂正が載っているか
// (ユーザ要望 2026-12-15)。機能を足したらヘルプも直す決まり。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final src = File('lib/main.dart').readAsStringSync();
  final guide = File('web/guide.html').readAsStringSync();

  test('アプリのヘルプ (日本語・英語) に載っている', () {
    expect(src.contains('スコア表の点数を長押しすると、このセットの前の投擲を訂正できます'), isTrue);
    expect(src.contains('そのスマホ (子機) から点数を入れられます'), isTrue);
    expect(
      src.contains('Long-press a score in the score table to fix'),
      isTrue,
    );
    expect(src.contains('Input from another phone'), isTrue);
  });

  test('web の使い方ページにも載っていて、目次から飛べる', () {
    expect(guide.contains('<h3>前の投擲を直す</h3>'), isTrue);
    expect(guide.contains('<h2 id="remote">'), isTrue);
    expect(guide.contains('<a href="#remote">'), isTrue);
  });
}
