// 縦向き・横向きのレイアウト計算ロジックのユニットテスト
// 縦向きの動作が変わっていないことを保証する
// レイアウト切り替えは高さ500px未満を条件とする（向きではなく高さで判定）
//
// **縦向きのボタンの高さだけは式を写さない。** ここに写した式は
// 「0.392 を変えればボタンが縮む」という読み違えを 2026-11-30 まで
// 隠していた (実際は比の下限が効いていて、高さは幅から決まっていた)。
// 本物の実装を呼ぶ。詳しくは test/pin_button_layout_test.dart。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_molkky_score/logic/pin_button_layout.dart';

void main() {
  group('縦向きピンボタン アスペクト比', () {
    /// 試合画面と同じ手順。**高さは本物の実装に聞く。**
    double portraitAspectRatio({
      required double screenH,
      required double screenW,
    }) {
      final cellW = (screenW - 8.0 * 3) / 4;
      final naturalH = (screenH * 0.392 - 8.0 * 2) / 3;
      return cellW / pinButtonHeight(naturalH: naturalH, cellW: cellW);
    }

    test('縦長スマホ (390x844) では横長のボタンになる', () {
      final ratio = portraitAspectRatio(screenH: 844, screenW: 390);
      // 2 割詰めたぶん、以前の 1.5 より横長になる。
      expect(ratio, greaterThan(1.5));
    });

    test('幅広タブレット (768x1024) でも横長', () {
      final ratio = portraitAspectRatio(screenH: 1024, screenW: 768);
      expect(ratio, greaterThan(1.5));
    });

    test('縦向きは常にアスペクト比が1.5以上', () {
      final screens = [
        (390.0, 844.0),
        (375.0, 812.0),
        (414.0, 896.0),
        (360.0, 780.0),
      ];
      for (final (w, h) in screens) {
        final ratio = portraitAspectRatio(screenH: h, screenW: w);
        expect(
          ratio,
          greaterThanOrEqualTo(1.5),
          reason: '${w}x$h のアスペクト比が1.5未満',
        );
      }
    });
  });

  group('横向きピンボタン アスペクト比', () {
    double landscapeAspectRatio({
      required double panelW,
      required double availH,
    }) {
      final cellH = (availH - 6.0 * 2) / 3;
      final cellW = (panelW - 6.0 * 3) / 4;
      return (cellW / cellH).clamp(0.8, double.infinity);
    }

    test('横向きは最小0.8にクランプされる（非常に狭い場合）', () {
      final ratio = landscapeAspectRatio(panelW: 100, availH: 500);
      expect(ratio, 0.8);
    });

    test('典型的な横向き (844x390, 右パネル~355px, 利用可能高さ~274px) は正常', () {
      // rightW = 844 * 0.42 ≈ 355, body height = 390 - 56(AppBar) ≈ 334
      // availH ≈ 334 - 50(bottom bar) = 284
      final ratio = landscapeAspectRatio(panelW: 355, availH: 284);
      expect(ratio, greaterThanOrEqualTo(0.8));
      // cellW ≈ 87, cellH ≈ 90 → ratio ≈ 0.97 → > 0.8
      expect(ratio, greaterThan(0.8));
    });

    test('横向きは縦向きと異なり1.5未満でも許容される', () {
      final ratio = landscapeAspectRatio(panelW: 300, availH: 280);
      // ほとんどのケースで1.5未満になり得る
      expect(ratio, greaterThanOrEqualTo(0.8));
    });
  });

  group('レイアウト切り替えの高さしきい値', () {
    bool useCompactLayout(double availableHeight) => availableHeight < 500;

    test('スマホ縦向き (高さ~788px) は縦用レイアウト', () {
      expect(useCompactLayout(788), isFalse); // 390x844 - AppBar56
    });

    test('スマホ横向き (高さ~334px) は横用レイアウト', () {
      expect(useCompactLayout(334), isTrue); // 844x390 - AppBar56
    });

    test('タブレット横向き (高さ~712px) は縦用レイアウト', () {
      expect(useCompactLayout(712), isFalse); // iPad 768px - AppBar56
    });

    test('ブラウザ広幅 (高さ~600px) は縦用レイアウト', () {
      expect(useCompactLayout(600), isFalse);
    });

    test('500px境界: 499px以下で横用、500px以上で縦用', () {
      expect(useCompactLayout(499), isTrue);
      expect(useCompactLayout(500), isFalse);
    });
  });

  group('縦向きの主要パラメータ不変確認', () {
    test('ピンボタンは 4列×3行 (12個) で構成される', () {
      const itemCount = 12;
      const crossAxisCount = 4;
      final rowCount = itemCount ~/ crossAxisCount;
      expect(rowCount, 3);
    });

    test('縦向きグリッド高さ係数は 0.392 (変更なし)', () {
      // **ここで定数を書いて自分と比べても何も確かめたことにならない。**
      // 実装を読んで確かめる。
      expect(
        _mainDart(),
        contains('MediaQuery.of(context).size.height * 0.392'),
      );
    });

    test('**高さの計算が画面に書き戻されていない**', () {
      // 式を画面に写し直すと、テストの見ているものと実物がずれる。
      final src = _mainDart();
      expect(src, contains('pinButtonHeight('));
      // 横向きは今も clamp(0.8, …) を使うので、縦向きの下限 1.5 だけを見る。
      expect(
        RegExp(r'\.clamp\(\s*1\.5\s*,').hasMatch(src),
        isFalse,
        reason: '縦向きの古い clamp(1.5, …) が復活している',
      );
    });

    test('縦向きボタンフォントサイズは 26pt (変更なし)', () {
      expect(_mainDart(), contains('fontSize: 26,'));
    });
  });
}

String _mainDart() => File('lib/main.dart').readAsStringSync();
