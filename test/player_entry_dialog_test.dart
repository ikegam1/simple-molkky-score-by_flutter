// プレイヤー入力ダイアログのテスト。
//
// **守りたいのは「試合形式を見ないまま開始できない」こと。**
// 以前はトップ画面に入力欄があり、フォーカス中だけ試合形式の選択を
// 隠していた。ところがゲーム開始ボタンは出したままだったので、
// 形式を見ずに押せてしまっていた (ユーザ報告 2026-12-03)。
//
// 入力をダイアログに移したので、この画面でキーボードが出なくなり、
// 隠す理由も無くなった。**隠す条件が復活していないか**をここで見る。
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_molkky_score/main.dart';

Future<void> pumpSetup(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  tester.view.physicalSize = const Size(420, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const MaterialApp(home: SetupScreen()));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupFirebaseCoreMocks();
  setUpAll(() async => Firebase.initializeApp());

  testWidgets('**トップ画面に入力欄が無い** (キーボードが出ない)', (tester) async {
    await pumpSetup(tester);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('プレイヤーを追加するボタンがある', (tester) async {
    await pumpSetup(tester);
    expect(find.byIcon(Icons.person_add_alt), findsOneWidget);
  });

  testWidgets('**試合形式が最初から見えている**', (tester) async {
    await pumpSetup(tester);
    expect(find.byType(DropdownButtonFormField<int>), findsWidgets);
  });

  testWidgets('ボタンを押すとダイアログが開き、入力欄が出る', (tester) async {
    await pumpSetup(tester);
    await tester.tap(find.byIcon(Icons.person_add_alt));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('**1 人追加してもダイアログは閉じない** (続けて入れられる)', (tester) async {
    await pumpSetup(tester);
    await tester.tap(find.byIcon(Icons.person_add_alt));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'たけし');
    await tester.tap(find.byIcon(Icons.add_circle));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsOneWidget, reason: '閉じてしまっている');
    expect(find.widgetWithText(Chip, 'たけし'), findsOneWidget);
    // 入力欄は空に戻って、続けて打てる。
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
  });

  testWidgets('続けて 2 人目も入れられる', (tester) async {
    await pumpSetup(tester);
    await tester.tap(find.byIcon(Icons.person_add_alt));
    await tester.pumpAndSettle();
    for (final n in ['たけし', 'マスラオ']) {
      await tester.enterText(find.byType(TextField), n);
      await tester.tap(find.byIcon(Icons.add_circle));
      await tester.pumpAndSettle();
    }
    expect(find.widgetWithText(Chip, 'たけし'), findsOneWidget);
    expect(find.widgetWithText(Chip, 'マスラオ'), findsOneWidget);
  });

  testWidgets('**チップの × で名簿から外せる**', (tester) async {
    await pumpSetup(tester);
    await tester.tap(find.byIcon(Icons.person_add_alt));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'たけし');
    await tester.tap(find.byIcon(Icons.add_circle));
    await tester.pumpAndSettle();

    await tester.tap(
      find.descendant(
        of: find.byType(Chip),
        matching: find.byIcon(Icons.close),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(Chip, 'たけし'), findsNothing);
  });

  testWidgets('閉じるとトップ画面に人数が出る', (tester) async {
    await pumpSetup(tester);
    await tester.tap(find.byIcon(Icons.person_add_alt));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'たけし');
    await tester.tap(find.byIcon(Icons.add_circle));
    await tester.pumpAndSettle();
    await tester.tap(find.text('閉じる'));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    expect(find.textContaining('1人'), findsOneWidget);
  });

  testWidgets('**打っている最中にサジェストが出る**', (tester) async {
    // ユーザ報告 2026-12-03:「D と打ってもサジェストがなかった」
    // 入力欄はダイアログの中にあり、**親の setState では更新されない**。
    await pumpSetup(tester);
    await tester.tap(find.byIcon(Icons.person_add_alt));
    await tester.pumpAndSettle();

    // いちど登録して履歴を作り、外してから打ち直す。
    await tester.enterText(find.byType(TextField), 'ダイスケ');
    await tester.tap(find.byIcon(Icons.add_circle));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(Chip),
        matching: find.byIcon(Icons.close),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'ダ');
    await tester.pumpAndSettle();
    // **ダイアログの中を見る。** AppBar にも履歴アイコンがあるので、
    // 画面全体から探すと素通りする。
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('ダイスケ'),
      ),
      findsOneWidget,
      reason: '打っている最中にサジェストが出ていない',
    );
  });

  group('隠す条件が復活していないか (実装を読む)', () {
    String src() => File('lib/main.dart').readAsStringSync();

    test('**入力フォーカスで試合形式を隠していない**', () {
      // これが戻ると、またゲーム開始だけ見える状態になる。
      expect(
        src().contains('if (!_nameFocusNode.hasFocus) ...['),
        isFalse,
        reason: '縦向きで試合形式を隠す条件が復活している',
      );
      expect(
        src().contains('visible: !_nameFocusNode.hasFocus'),
        isFalse,
        reason: '横向きで試合形式を隠す条件が復活している',
      );
    });
  });
}
