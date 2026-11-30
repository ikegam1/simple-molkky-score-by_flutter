// 点数ボタン (1〜12) の高さのテスト。
//
// **守りたいのは「2 割詰めたぶんがスコア表に回る」こと**と、
// **詰めすぎて押せなくならない**こと。
//
// 背景: スコア表示の領域が狭すぎるという報告 (ユーザ 2026-11-30, iPhone)。
// このとき **グリッドの最大高さ (height * 0.392) を縮めても何も変わらない**
// ことが分かった。GridView は高さを `幅 / childAspectRatio` で決めており、
// スマホでは比が下限 (1.5) に張り付くので、高さは幅だけで決まっていた。
import 'package:simple_molkky_score/logic/pin_button_layout.dart';
import 'package:flutter_test/flutter_test.dart';

/// 試合画面と同じ手順で 1 マスの幅と「自然な高さ」を出す。
({double cellW, double naturalH}) metrics({
  required double screenW,
  required double screenH,
}) {
  // 縦向きパネルの左右 padding は 12 ずつ。
  final gridW = screenW - 12 * 2;
  return (
    cellW: (gridW - 8.0 * 3) / 4,
    naturalH: (screenH * 0.392 - 8.0 * 2) / 3,
  );
}

/// 詰める前 (2026-11-30 以前) の高さ。
double legacyHeight({required double screenW, required double screenH}) {
  final m = metrics(screenW: screenW, screenH: screenH);
  // clamp の下限が効いていたので、実質 min(自然な高さ, 幅 / 1.5)。
  return m.cellW / (m.cellW / m.naturalH).clamp(1.5, double.infinity);
}

double currentHeight({required double screenW, required double screenH}) {
  final m = metrics(screenW: screenW, screenH: screenH);
  return pinButtonHeight(naturalH: m.naturalH, cellW: m.cellW);
}

void main() {
  // 実機・よくある画面 (論理 pt)。
  const screens = <(String, double, double)>[
    ('iPhone 14 / 15 (390x844)', 390, 844),
    ('iPhone SE (375x667)', 375, 667),
    ('iPhone Pro Max (430x932)', 430, 932),
    ('Android 標準 (360x800)', 360, 800),
    ('Android 小さめ (320x690)', 320, 690),
    ('iPad (768x1024)', 768, 1024),
  ];

  group('点数ボタンの高さ', () {
    test('**押せる大きさ (44pt) を下回らない**', () {
      for (final (name, w, h) in screens) {
        expect(
          currentHeight(screenW: w, screenH: h),
          greaterThanOrEqualTo(kPinButtonMinHeight),
          reason: '$name で 44pt を切っている',
        );
      }
    });

    test('**前より高くならない** (詰めるのが目的)', () {
      for (final (name, w, h) in screens) {
        expect(
          currentHeight(screenW: w, screenH: h),
          lessThanOrEqualTo(legacyHeight(screenW: w, screenH: h) + 0.001),
          reason: '$name で前より高くなっている',
        );
      }
    });

    test('**余裕のある端末ではちょうど 2 割詰まる**', () {
      // 床 (44pt) に当たらない画面では、要望どおり 0.8 倍になる。
      for (final (name, w, h) in [screens[0], screens[2], screens[5]]) {
        final before = legacyHeight(screenW: w, screenH: h);
        final after = currentHeight(screenW: w, screenH: h);
        expect(
          after / before,
          closeTo(kPinButtonShrink, 0.001),
          reason: '$name の縮小率が 0.8 でない',
        );
      }
    });

    test('**幅の狭い端末では床で止まる** (2 割引くと押しにくい)', () {
      // 360pt 幅だと 1 マス 78pt → 2 割引くと 41.6pt で 44pt を切る。
      final after = currentHeight(screenW: 360, screenH: 800);
      expect(after, kPinButtonMinHeight);
    });

    test('**グリッド全体で 3 行ぶん空く**', () {
      // 空いたぶんはスコア表 (Expanded) に回る。要望の本体はこれ。
      final before = legacyHeight(screenW: 390, screenH: 844);
      final after = currentHeight(screenW: 390, screenH: 844);
      final freed = (before - after) * 3;
      expect(freed, greaterThan(30), reason: '空く高さが 30pt に届かない');
    });

    test('iPad でも 3 行が画面に収まる', () {
      final h = currentHeight(screenW: 768, screenH: 1024);
      expect(h * 3 + 8 * 2, lessThan(1024 * 0.392));
    });
  });

  group('高さを決める式', () {
    test('**自然な高さの方が低ければそちらを使う**', () {
      // 画面が短いときに、幅から決めた高さがはみ出さないように。
      // (床に当たらない値で見る)
      final h = pinButtonHeight(naturalH: 70, cellW: 300);
      expect(h, 70 * kPinButtonShrink);
    });

    test('**幅から決めた高さの方が低ければそちらを使う**', () {
      final h = pinButtonHeight(naturalH: 300, cellW: 90);
      expect(h, closeTo(90 / 1.5 * kPinButtonShrink, 0.001));
    });

    test('どちらも小さければ床が効く', () {
      expect(pinButtonHeight(naturalH: 10, cellW: 10), kPinButtonMinHeight);
    });
  });
}
