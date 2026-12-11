import 'package:flutter/widgets.dart';

/// デザインシステムの「形」のトークン (角丸・余白・文字の大きさ)。
///
/// 色は [AppColors] (ライト/ダークで値が変わる) に、それ以外の
/// 明暗で変わらない値はここに置く。**画面側で数字を直書きしない。**
/// 変えたいときはここを直せば全画面に効く。
///
/// 方向性は Juice-1 の案 (2026-12-11) から取った。白〜淡い青緑の面に
/// 芝の緑 1 色、角は柔らかく、数字は太く。
abstract final class AppRadius {
  /// 履歴のチップなど、小さな部品。
  static const double chip = 7;

  /// 点数ボタン。
  static const double key = 11;

  /// カード・パネル・入力欄。
  static const double card = 14;

  /// ダイアログ・シート。
  static const double sheet = 20;

  /// ボタン (塗り・枠線)。
  static const double button = 12;

  static const BorderRadius chipAll = BorderRadius.all(Radius.circular(chip));
  static const BorderRadius keyAll = BorderRadius.all(Radius.circular(key));
  static const BorderRadius cardAll = BorderRadius.all(Radius.circular(card));
  static const BorderRadius sheetAll = BorderRadius.all(Radius.circular(sheet));
  static const BorderRadius buttonAll = BorderRadius.all(
    Radius.circular(button),
  );
}

/// 余白。4 の倍数で揃える。
abstract final class AppSpace {
  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
}

/// 文字の太さ。日本語は Noto Sans JP のまま、数字は太く見せる。
abstract final class AppWeight {
  static const FontWeight regular = FontWeight.w400;
  static const FontWeight medium = FontWeight.w500;
  static const FontWeight semibold = FontWeight.w600;
  static const FontWeight bold = FontWeight.w700;

  /// 点数ボタンや合計点など、遠目に読む数字。
  static const FontWeight numeral = FontWeight.w800;
}

/// 数字の桁を揃える (点数が 9 → 10 で横に揺れない)。
const List<FontFeature> kTabularFigures = <FontFeature>[
  FontFeature.tabularFigures(),
];
