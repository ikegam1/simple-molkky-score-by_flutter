// 点数ボタン (1〜12) の大きさの決め方。
//
// 画面から切り離してあるのは、**画面を見ただけでは何が高さを決めている
// のか分からない**から。GridView は幅から 1 マスの幅を出し、高さを
// `幅 / childAspectRatio` で決める。試合画面には「グリッドの最大高さ」
// という変数もあるが、**それは比を求めるのに使うだけ**で、スマホでは
// 自然な比が必ず下限を下回るため、実際の高さは幅から決まっていた。
//
// ここを読み違えて「最大高さ」を縮めても、スマホでは何も変わらない。
library;

import 'dart:math' as math;

/// 2 割詰める前の高さに掛ける係数。
///
/// ユーザ要望 2026-11-30:「ボタンの縦幅も 2 割程度抑えたい」。
/// 空いたぶんはスコア表 (Expanded) の高さになる。
const double kPinButtonShrink = 0.8;

/// 詰めても割らない高さ (pt)。
///
/// **幅の狭い端末では 2 割引くとここを下回る。** 360pt 幅だと
/// 1 マスの幅が 78pt しかなく、2 割引くと 41.6pt になる。
/// Apple / Google どちらのガイドラインも押せる大きさの下限を
/// 44pt 前後に置いているので、そこで止める。
const double kPinButtonMinHeight = 44.0;

/// 自然な比のときの下限。`幅 / これ` が「詰める前の高さ」になる。
const double kPinButtonBaseAspect = 1.5;

/// 点数ボタン 1 個の高さ。
///
/// [naturalH] は「グリッドの最大高さ」から割り出した 1 マスぶんの高さ、
/// [cellW] は幅から決まる 1 マスの幅。
///
/// 元の式は `min(naturalH, cellW / 1.5)` と同じだった
/// (clamp の下限が効いていたため)。そこから [kPinButtonShrink] を掛け、
/// [kPinButtonMinHeight] で床を張る。
double pinButtonHeight({required double naturalH, required double cellW}) {
  final base = math.min(naturalH, cellW / kPinButtonBaseAspect);
  return math.max(kPinButtonMinHeight, base * kPinButtonShrink);
}
