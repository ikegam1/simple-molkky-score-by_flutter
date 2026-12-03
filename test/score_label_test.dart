// サマリー行の見出しのテスト。
//
// **1 文字では見分けが付かないことがある** (ユーザ要望 2026-12-03)。
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_molkky_score/logic/score_label.dart';

void main() {
  test('**1 文字目と、2〜3 文字目に分ける**', () {
    final l = shortNameLabel('ホシノ');
    expect(l.head, 'ホ');
    expect(l.tail, 'シノ');
  });

  test('**頭が同じでも見分けが付く**', () {
    // これが目的。1 文字だと両方「ホ」になる。
    expect(shortNameLabel('ホシノ').tail, 'シノ');
    expect(shortNameLabel('ホリ').tail, 'リ');
  });

  test('4 文字以上は 3 文字で切る', () {
    final l = shortNameLabel('マスラオさん');
    expect(l.head, 'マ');
    expect(l.tail, 'スラ');
  });

  test('1 文字なら添え字は空', () {
    final l = shortNameLabel('A');
    expect(l.head, 'A');
    expect(l.tail, '');
  });

  test('空文字でも落ちない', () {
    final l = shortNameLabel('');
    expect(l.head, '');
    expect(l.tail, '');
  });

  test('**絵文字を割らない**', () {
    // substring で切るとサロゲートペアの途中で割れて文字化けする。
    final l = shortNameLabel('😀🇯🇵あ');
    expect(l.head, '😀');
    expect(l.tail, '🇯🇵あ');
  });

  test('チーム名ではなくメンバーの名前を渡す前提', () {
    // 'ホシノ/DSK' のような表示名から作る。
    final l = shortNameLabel('ホシノ/DSK');
    expect(l.head, 'ホ');
    expect(l.tail, 'シノ');
  });
}
