// スコアのサマリー行に出す短い見出し。
//
// **1 文字では見分けが付かないことがある** (ユーザ要望 2026-12-03)。
// 「ホシノ」と「ホリ」のように頭が同じだと、どちらか分からない。
// なので 1 文字目に加えて **2〜3 文字目を小さく添える**。
//
// チーム戦では**チーム名ではなくメンバーの名前**を使う。
// 「チーム1」の頭を取ると全チームが「チ」になってしまう。
library;

import 'package:characters/characters.dart';

/// サマリー行の見出し。[head] を大きめ、[tail] を小さく出す。
class ShortNameLabel {
  final String head;
  final String tail;
  const ShortNameLabel(this.head, this.tail);
}

/// [name] から見出しを作る。
///
/// **文字数は書記素で数える。** 絵文字や結合文字を `substring` で切ると
/// 途中で割れて文字化けする。
ShortNameLabel shortNameLabel(String name) {
  final cs = name.characters;
  if (cs.isEmpty) return const ShortNameLabel('', '');
  return ShortNameLabel(cs.first, cs.skip(1).take(2).toString());
}
