import 'package:simple_molkky_score/main.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

/// iOS 版のヘルプに Android 固有の説明 (Gboard・Android の設定) を出さない
/// (App Store 審査ガイドライン 2.3.10。利用者の判断 2026-12-15)。
void main() {
  // ヘルプの項目は RichText で描く (太字の指定があるため)。中の文字で探す。
  Finder textContaining(String s) => find.byWidgetPredicate(
    (w) => w is RichText && w.text.toPlainText().contains(s),
  );

  Future<void> pumpHelp(WidgetTester tester, Locale locale) async {
    tester.view.physicalSize = const Size(800, 20000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: const [
          L10nDelegate(),
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('ja'), Locale('en')],
        home: const HelpPage(),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final locale in const [Locale('ja'), Locale('en')]) {
    testWidgets('iOS ではヘルプに Android・Gboard が出ない ($locale)', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        await pumpHelp(tester, locale);
        expect(textContaining('Android'), findsNothing);
        expect(textContaining('Gboard'), findsNothing);
        // 横向きの文字入力の説明そのものは出る。
        expect(
          textContaining(
            locale.languageCode == 'ja'
                ? '横向きで文字を入れると'
                : 'When you type in landscape',
          ),
          findsOneWidget,
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
      // ブラウザで走らせると kIsWeb が true になり、Web 向けに出すので外す。
    }, skip: kIsWeb);

    testWidgets('Android ではヘルプに Gboard の説明が出る ($locale)', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        await pumpHelp(tester, locale);
        expect(textContaining('Gboard'), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
}
