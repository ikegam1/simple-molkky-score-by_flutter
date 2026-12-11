import 'package:flutter/material.dart';

/// 画面の明暗の設定 (SharedPreferences に保存する)。
///
/// **既定はライト。** 未設定・読めない値もライトにする
/// (ダークは選んだ人だけ。屋外の日なたではライトのほうが読みやすい)。
const String kThemeModePrefsKey = 'theme_mode';

ThemeMode parseThemeMode(String? raw) {
  switch (raw) {
    case 'dark':
      return ThemeMode.dark;
    case 'system':
      return ThemeMode.system;
    case 'light':
    default:
      return ThemeMode.light;
  }
}

String themeModeToPref(ThemeMode mode) {
  switch (mode) {
    case ThemeMode.dark:
      return 'dark';
    case ThemeMode.system:
      return 'system';
    case ThemeMode.light:
      return 'light';
  }
}

/// 設定ボタンを押すたびに ライト → ダーク → 端末に合わせる → ライト と回す。
ThemeMode nextThemeMode(ThemeMode mode) {
  switch (mode) {
    case ThemeMode.light:
      return ThemeMode.dark;
    case ThemeMode.dark:
      return ThemeMode.system;
    case ThemeMode.system:
      return ThemeMode.light;
  }
}
