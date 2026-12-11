import 'package:flutter/material.dart';

import 'app_colors.dart';
import 'app_tokens.dart';

/// アプリ全体のテーマ。トークン ([AppColors] / [AppRadius] など) から組む。
///
/// 部品 (ボタン・カード・ダイアログ・入力欄...) の見た目はここで決め、
/// 画面側では `style:` を極力書かない。書くときもトークンだけを使う。
/// アプリ全体の文字。
///
/// **部品のテーマで TextStyle を渡すときも必ず付ける。** ボタンなどは
/// テーマの文字スタイルを丸ごと置き換えるので、付け忘れると端末の既定の
/// フォントになり、Android では漢字が中国語の字形で出る (2026-12-11 に
/// ボタンで発覚。test/app_theme_test.dart で検査)。
const String kAppFontFamily = 'NotoSansJP';

abstract final class AppTheme {
  static ThemeData get light => _build(AppColors.light, Brightness.light);
  static ThemeData get dark => _build(AppColors.dark, Brightness.dark);

  static ThemeData _build(AppColors c, Brightness brightness) {
    final scheme = ColorScheme(
      brightness: brightness,
      primary: c.accent,
      onPrimary: c.onAccent,
      primaryContainer: c.accentSoft,
      onPrimaryContainer: c.accentSoftInk,
      secondary: c.info,
      onSecondary: c.surface,
      secondaryContainer: c.infoSoft,
      onSecondaryContainer: c.infoInk,
      tertiary: c.special,
      onTertiary: c.surface,
      tertiaryContainer: c.specialSoft,
      onTertiaryContainer: c.special,
      error: c.danger,
      onError: c.onDanger,
      errorContainer: c.dangerSoft,
      onErrorContainer: c.dangerInk,
      surface: c.surface,
      onSurface: c.ink,
      onSurfaceVariant: c.inkSecondary,
      surfaceContainerLowest: c.surface,
      surfaceContainerLow: c.surface,
      surfaceContainer: c.surfaceMuted,
      surfaceContainerHigh: c.surfaceMuted,
      surfaceContainerHighest: c.surfaceSunken,
      outline: c.borderStrong,
      outlineVariant: c.border,
      shadow: c.shadow,
      scrim: c.scrim,
      inverseSurface: c.ink,
      onInverseSurface: c.inkInverse,
      inversePrimary: c.accentSoft,
      surfaceTint: Colors.transparent,
    );

    const buttonShape = RoundedRectangleBorder(
      borderRadius: AppRadius.buttonAll,
    );
    const buttonText = TextStyle(
      fontFamily: kAppFontFamily,
      fontWeight: AppWeight.semibold,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      extensions: <ThemeExtension<dynamic>>[c],
      // CJK 統合漢字 (「直」「近」など) が中国語字形にフォールバック
      // する問題を防ぐため、日本語グリフを明示的に持つ Noto Sans JP を
      // アプリ全体の既定フォントに指定する。
      // 個別に `fontFamily: 'Courier'` を指定している TextStyle (法務ページの
      // URL 表示等) はそのまま等幅フォント側にフォールバックする。
      fontFamily: kAppFontFamily,
      scaffoldBackgroundColor: c.page,
      canvasColor: c.page,
      dividerColor: c.border,
      dividerTheme: DividerThemeData(color: c.border, space: 1, thickness: 1),
      iconTheme: IconThemeData(color: c.inkSecondary),
      appBarTheme: AppBarTheme(
        backgroundColor: c.surface,
        foregroundColor: c.ink,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        shape: Border(bottom: BorderSide(color: c.border)),
        iconTheme: IconThemeData(color: c.ink),
        actionsIconTheme: IconThemeData(color: c.ink),
        titleTextStyle: TextStyle(
          fontFamily: kAppFontFamily,
          fontSize: 20,
          fontWeight: AppWeight.bold,
          color: c.ink,
        ),
      ),
      cardTheme: CardThemeData(
        color: c.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: const EdgeInsets.all(AppSpace.xs),
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.cardAll,
          side: BorderSide(color: c.border),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.sheetAll),
        titleTextStyle: TextStyle(
          fontFamily: kAppFontFamily,
          fontSize: 20,
          fontWeight: AppWeight.bold,
          color: c.ink,
        ),
        contentTextStyle: TextStyle(
          fontFamily: kAppFontFamily,
          fontSize: 15,
          height: 1.5,
          color: c.ink,
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppRadius.sheet),
          ),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: c.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.cardAll,
          side: BorderSide(color: c.border),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: c.ink,
        contentTextStyle: TextStyle(
          fontFamily: kAppFontFamily,
          color: c.inkInverse,
        ),
        actionTextColor: c.accentSoft,
        behavior: SnackBarBehavior.floating,
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.cardAll),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: c.accent,
          foregroundColor: c.onAccent,
          disabledBackgroundColor: c.surfaceSunken,
          disabledForegroundColor: c.inkMuted,
          elevation: 0,
          shape: buttonShape,
          textStyle: buttonText,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: c.accent,
          foregroundColor: c.onAccent,
          disabledBackgroundColor: c.surfaceSunken,
          disabledForegroundColor: c.inkMuted,
          shape: buttonShape,
          textStyle: buttonText,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: c.ink,
          side: BorderSide(color: c.borderStrong),
          shape: buttonShape,
          textStyle: buttonText,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: c.accentInk,
          shape: buttonShape,
          textStyle: buttonText,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(foregroundColor: c.ink),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: c.surfaceMuted,
        labelStyle: TextStyle(
          fontFamily: kAppFontFamily,
          color: c.inkSecondary,
        ),
        hintStyle: TextStyle(fontFamily: kAppFontFamily, color: c.inkMuted),
        border: OutlineInputBorder(
          borderRadius: AppRadius.cardAll,
          borderSide: BorderSide(color: c.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: AppRadius.cardAll,
          borderSide: BorderSide(color: c.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: AppRadius.cardAll,
          borderSide: BorderSide(color: c.accentBorder, width: 2),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: c.surfaceMuted,
        selectedColor: c.accentSoft,
        side: BorderSide(color: c.border),
        labelStyle: TextStyle(fontFamily: kAppFontFamily, color: c.ink),
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.chipAll),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? c.onAccent : c.inkMuted,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? c.accent : c.surfaceSunken,
        ),
        trackOutlineColor: WidgetStateProperty.resolveWith(
          (s) =>
              s.contains(WidgetState.selected)
                  ? Colors.transparent
                  : c.borderStrong,
        ),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? c.accent : null,
        ),
        checkColor: WidgetStatePropertyAll<Color>(c.onAccent),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? c.accent : c.inkSecondary,
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: c.accent),
      listTileTheme: ListTileThemeData(
        iconColor: c.inkSecondary,
        textColor: c.ink,
      ),
      dataTableTheme: DataTableThemeData(
        headingTextStyle: TextStyle(
          fontFamily: kAppFontFamily,
          color: c.inkSecondary,
          fontWeight: AppWeight.semibold,
        ),
        dataTextStyle: TextStyle(fontFamily: kAppFontFamily, color: c.ink),
        dividerThickness: 1,
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: c.ink,
          borderRadius: AppRadius.chipAll,
        ),
        textStyle: TextStyle(fontFamily: kAppFontFamily, color: c.inkInverse),
      ),
    );
  }
}
