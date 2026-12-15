import 'dart:io';

import 'package:simple_molkky_score/widgets/adaptive_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 背の低い画面 (横向き・キーボード表示中) のダイアログ (利用者の報告
/// 2026-12-15: 横向きでキーボードが出ると、入力欄が潰れて消えた)。
void main() {
  MediaQueryData mq(Size size, {double keyboard = 0}) =>
      MediaQueryData(size: size, viewInsets: EdgeInsets.only(bottom: keyboard));

  test('横向きのスマホ・キーボード表示中は「背が低い」', () {
    expect(isShortScreen(mq(const Size(844, 390))), isTrue);
    expect(isShortScreen(mq(const Size(390, 844))), isFalse);
    // 縦でも、小さい端末でキーボードが出ると低い。
    expect(isShortScreen(mq(const Size(375, 667), keyboard: 260)), isTrue);
  });

  test('背が低いときだけ、ダイアログの外側の余白と見出しを詰める', () {
    final base = ThemeData();
    expect(
      identical(compactDialogTheme(base, mq(const Size(390, 844))), base),
      isTrue,
    );
    final short = compactDialogTheme(base, mq(const Size(844, 390)));
    expect(
      short.dialogTheme.insetPadding,
      const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
    );
    expect(short.dialogTheme.titleTextStyle?.fontSize, 16);
  });

  testWidgets('横向きでキーボードが出ても、入力欄とボタンが見えて押せる', (tester) async {
    // Android の横向き (スクショの端末) 相当: 約 934x420、キーボード 250。
    tester.view.physicalSize = const Size(934, 420);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 250);
    addTearDown(tester.view.reset);

    final field = GlobalKey();
    var pressed = false;
    await tester.pumpWidget(
      MaterialApp(
        builder:
            (context, child) => Theme(
              data: compactDialogTheme(
                Theme.of(context),
                MediaQuery.of(context),
              ),
              child: child!,
            ),
        home: Scaffold(
          body: Builder(
            builder:
                (context) => TextButton(
                  onPressed:
                      () => showDialog<void>(
                        context: context,
                        builder:
                            (_) => AdaptiveAlertDialog(
                              title: const Text('今回の配信タイトル'),
                              content: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  TextField(
                                    key: field,
                                    decoration: const InputDecoration(
                                      labelText: '配信タイトル',
                                      border: OutlineInputBorder(),
                                      isDense: true,
                                    ),
                                  ),
                                  const Text('※ 長い注意書き\n2 行目\n3 行目'),
                                ],
                              ),
                              actions: <Widget>[
                                TextButton(
                                  onPressed: () => pressed = true,
                                  child: const Text('配信開始'),
                                ),
                              ],
                            ),
                      ),
                  child: const Text('open'),
                ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    const visibleBottom = 420 - 250.0;
    final r = tester.getRect(find.byKey(field));
    expect(r.height, greaterThan(30), reason: '入力欄が潰れている');
    expect(r.top, greaterThanOrEqualTo(0));
    expect(r.bottom, lessThanOrEqualTo(visibleBottom));
    final b = tester.getRect(find.text('配信開始'));
    expect(b.bottom, lessThanOrEqualTo(visibleBottom));
    await tester.tap(find.text('配信開始'));
    expect(pressed, isTrue);
  });

  testWidgets('キーボードが出て背が低くなっても、入力欄は作り直されない (フォーカスが外れない)', (tester) async {
    tester.view.physicalSize = const Size(934, 420);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final focus = FocusNode();
    addTearDown(focus.dispose);
    Widget app() => MaterialApp(
      // ダイアログと同じく、キーボードの余白を引かれない位置に置く
      // (Scaffold の body はキーボードぶんを差し引いた MediaQuery になる)。
      home: AdaptiveAlertDialog(
        title: const Text('t'),
        content: TextField(focusNode: focus),
      ),
    );
    // 背の高い状態 (縦) で開いてフォーカスし、キーボードぶん低くする。
    tester.view.physicalSize = const Size(420, 934);
    await tester.pumpWidget(app());
    final before = tester.state(find.byType(EditableText));
    focus.requestFocus();
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 600);
    await tester.pumpAndSettle();
    expect(
      isShortScreen(
        // Dialog の中ではキーボードの余白が引かれるので、外側で見る。
        MediaQuery.of(tester.element(find.byType(AdaptiveAlertDialog))),
      ),
      isTrue,
    );
    expect(identical(tester.state(find.byType(EditableText)), before), isTrue);
    expect(focus.hasFocus, isTrue);
  });

  testWidgets('もっと低いときは、ボタンも中身と一緒にスクロールして入力欄を残す', (tester) async {
    tester.view.physicalSize = const Size(934, 420);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.reset);
    final field = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: AdaptiveAlertDialog(
          title: const Text('今回の配信タイトル'),
          content: TextField(key: field),
          actions: <Widget>[
            TextButton(onPressed: () {}, child: const Text('配信開始')),
          ],
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    final r = tester.getRect(find.byKey(field));
    expect(r.height, greaterThan(30));
    expect(r.bottom, lessThanOrEqualTo(420 - 300.0));
    // ボタンはスクロールすれば届く。
    await tester.scrollUntilVisible(
      find.text('配信開始'),
      40,
      scrollable:
          find
              .descendant(
                of: find.byType(SingleChildScrollView),
                matching: find.byType(Scrollable),
              )
              .first,
    );
    expect(find.text('配信開始'), findsOneWidget);
  });

  group('配線', () {
    final src = File('lib/main.dart').readAsStringSync();

    test('アプリ全体 (親機・子機ページ) で背が低いときにダイアログを詰める', () {
      expect(
        RegExp('builder: _compactDialogsBuilder,').allMatches(src).length,
        3,
      );
    });

    test('文字入力のあるダイアログは AdaptiveAlertDialog', () {
      // プレイヤー追加・チーム名・常連・名前の変更。
      expect(
        RegExp(r'AdaptiveAlertDialog\(').allMatches(src).length,
        greaterThanOrEqualTo(4),
      );
      for (final title in <String>[
        "Text(t.get('player_entry_title'))",
        "Text(t.get('team_name_title'))",
        "Text(t.get('regular_players'))",
      ]) {
        final at = src.indexOf(title);
        expect(at, greaterThan(0), reason: title);
        final before = src.substring(at - 200, at);
        expect(before, contains('AdaptiveAlertDialog('), reason: title);
      }
    });

    test('子機入力の QR は、背が低いと横に並べて全体を見せる', () {
      expect(src, contains('content: _remoteDialogContent('));
      final at = src.indexOf('Widget _remoteDialogContent(');
      final body = src.substring(at, src.indexOf('\n  }\n', at));
      expect(body, contains('isShortScreen(mq)'));
      expect(body, contains('FittedBox(fit: BoxFit.contain, child: qr)'));
    });
  });
}
