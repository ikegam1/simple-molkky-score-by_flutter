import 'dart:io';
import 'dart:math' as math;

import 'package:simple_molkky_score/logic/theme_mode_pref.dart';
import 'package:simple_molkky_score/ui/app_colors.dart';
import 'package:simple_molkky_score/ui/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// WCAG のコントラスト比。
double contrast(Color a, Color b) {
  double lum(Color c) {
    double ch(double v) =>
        v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4) * 1.0;
    return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
  }

  final la = lum(a);
  final lb = lum(b);
  final hi = math.max(la, lb);
  final lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  for (final entry
      in <String, AppColors>{
        'ライト': AppColors.light,
        'ダーク': AppColors.dark,
      }.entries) {
    final c = entry.value;
    group('${entry.key}: 文字と背景の組が読める (4.5:1 以上)', () {
      final pairs = <String, (Color, Color)>{
        '本文 / 面': (c.ink, c.surface),
        '本文 / 地': (c.ink, c.page),
        '補足 / 面': (c.inkSecondary, c.surface),
        '補足 / 地': (c.inkSecondary, c.page),
        '控えめ / 面': (c.inkMuted, c.surface),
        '控えめ / 沈んだ面': (c.inkMuted, c.surfaceMuted),
        '緑の文字 / 面': (c.accentInk, c.surface),
        '主ボタン': (c.onAccent, c.accent),
        '淡い緑': (c.accentSoftInk, c.accentSoft),
        '成功の文字 / 面': (c.successInk, c.surface),
        '成功の文字 / 淡い緑': (c.successInk, c.successSoft),
        '成功の帯 (スナックバー)': (c.onAccent, c.success),
        '危険の文字 / 面': (c.dangerInk, c.surface),
        '危険の文字 / 淡い赤': (c.danger, c.dangerSoft),
        '危険ボタン': (c.onDanger, c.danger),
        '注意の文字 / 淡い橙': (c.warningInk, c.warningSoft),
        '注意ボタン': (c.onWarning, c.warning),
        '情報の文字 / 淡い青': (c.infoInk, c.infoSoft),
        '情報の文字 / 面': (c.info, c.surface),
        '点数ボタン': (c.keyInk, c.key),
        '点数ボタン (押下)': (c.keyPressedInk, c.keyPressed),
        '現在ターン': (c.ink, c.turnHighlight),
        '現在ターンの名前': (c.accentInk, c.turnHighlight),
        '合計の列': (c.ink, c.totalColumn),
        '反転 (スナックバー)': (c.inkInverse, c.ink),
      };
      for (final p in pairs.entries) {
        test(p.key, () {
          final ratio = contrast(p.value.$1, p.value.$2);
          expect(ratio, greaterThanOrEqualTo(4.5), reason: '$ratio');
        });
      }
    });

    test('${entry.key}: 星の中の数字が読める', () {
      expect(contrast(FixedColors.onStar, c.gold), greaterThanOrEqualTo(4.5));
    });

    // スコア表は現在ターンの行を背景色だけで示すので、ほかの行
    // (面・合計の列) と明るさで見分けられること (codex 指摘)。
    test('${entry.key}: 現在ターンの行がほかの行と見分けられる', () {
      expect(contrast(c.turnHighlight, c.surface), greaterThanOrEqualTo(1.2));
      expect(
        contrast(c.turnHighlight, c.totalColumn),
        greaterThanOrEqualTo(1.15),
      );
    });

    test('${entry.key}: 操作の枠や印が見分けられる (3:1 以上)', () {
      expect(contrast(c.accentBorder, c.surface), greaterThanOrEqualTo(3));
      expect(contrast(c.danger, c.surface), greaterThanOrEqualTo(3));
      expect(
        contrast(c.keyPressedBorder, c.keyPressed),
        greaterThanOrEqualTo(2),
      );
    });
  }

  test('テーマに色のトークンが入っている', () {
    expect(AppTheme.light.extension<AppColors>(), AppColors.light);
    expect(AppTheme.dark.extension<AppColors>(), AppColors.dark);
    expect(AppTheme.light.brightness, Brightness.light);
    expect(AppTheme.dark.brightness, Brightness.dark);
    expect(AppTheme.light.scaffoldBackgroundColor, AppColors.light.page);
    expect(AppTheme.dark.scaffoldBackgroundColor, AppColors.dark.page);
  });

  testWidgets('context.colors はテーマの明暗に追従する', (tester) async {
    late AppColors got;
    Widget app(ThemeMode mode) => MaterialApp(
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: mode,
      home: Builder(
        builder: (context) {
          got = context.colors;
          return const SizedBox();
        },
      ),
    );
    await tester.pumpWidget(app(ThemeMode.light));
    expect(got.page, AppColors.light.page);
    await tester.pumpWidget(app(ThemeMode.dark));
    await tester.pumpAndSettle();
    expect(got.page, AppColors.dark.page);
  });

  group('画面の明暗の設定', () {
    test('未設定・読めない値はライト', () {
      expect(parseThemeMode(null), ThemeMode.light);
      expect(parseThemeMode(''), ThemeMode.light);
      expect(parseThemeMode('purple'), ThemeMode.light);
    });
    test('保存した値が戻る', () {
      for (final m in ThemeMode.values) {
        expect(parseThemeMode(themeModeToPref(m)), m);
      }
    });
    test('ライト → ダーク → 端末に合わせる → ライト と回る', () {
      expect(nextThemeMode(ThemeMode.light), ThemeMode.dark);
      expect(nextThemeMode(ThemeMode.dark), ThemeMode.system);
      expect(nextThemeMode(ThemeMode.system), ThemeMode.light);
    });
  });

  // **直書きを増やさない。** 色は lib/ui/ のトークンから引く。
  // 例外 (テーマに関係なく同じ色) は FixedColors に集めてある。
  test('main.dart に色の直書きがない', () {
    final src = File('lib/main.dart').readAsLinesSync();
    final offenders = <String>[];
    for (var i = 0; i < src.length; i++) {
      final line = src[i];
      if (line.trimLeft().startsWith('//')) continue;
      final code = line.split('//').first;
      final hasColors = RegExp(
        r'(?<![A-Za-z])Colors\.(?!transparent\b)\w',
      ).hasMatch(code);
      final hasHex = RegExp(r'Color\(0x').hasMatch(code);
      if (hasColors || hasHex) offenders.add('${i + 1}: ${line.trim()}');
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });
}
