// 投げ順ルーレットのテスト (画面側)。
//
// **チーム戦は「チーム」を単位に回す。**
// 以前は名簿 (個人) を混ぜていた。ところがそのあとの `buildTeams` が
// チーム 1, 2, … の順で組み直すので、**混ぜてもチームの先攻後攻は
// 変わらなかった** (常にチーム 1 が先攻)。変わるのはチーム内の並びだけで、
// 人数の違うチーム同士だとなおさら不公平になる (ユーザ報告 2026-12-03)。
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_molkky_score/main.dart';

Future<void> pumpSetup(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  tester.view.physicalSize = const Size(420, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const MaterialApp(home: SetupScreen()));
  await tester.pumpAndSettle();
}

/// 名簿に 3 人入れて、**人数の違う 2 チーム** (2 人 / 1 人) にする。
///
/// 人数差があるほど、個人を混ぜるやり方の不公平がはっきりする。
Future<void> addThreePlayersAsTeams(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.person_add_alt));
  await tester.pumpAndSettle();
  for (final n in ['アア', 'イイ', 'ウウ']) {
    await tester.enterText(find.byType(TextField), n);
    await tester.tap(find.byIcon(Icons.add_circle));
    await tester.pumpAndSettle();
  }
  // チーム戦のチェックボックス (ダイアログの中にある方)。
  final cb =
      find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(Checkbox),
          )
          .first;
  await tester.ensureVisible(cb);
  await tester.pumpAndSettle();
  if (!(tester.widget<Checkbox>(cb).value ?? false)) {
    await tester.tap(cb);
    await tester.pumpAndSettle();
  }
  await tester.tap(find.widgetWithText(TextButton, '閉じる'));
  await tester.pumpAndSettle();
}

/// トップ画面の「投げ順ルーレット」を ON にする。
Future<void> enableRoulette(WidgetTester tester) async {
  final row = find.ancestor(
    of: find.text('投げ順ルーレット'),
    matching: find.byType(Row),
  );
  final cb = find.descendant(of: row.first, matching: find.byType(Checkbox));
  await tester.ensureVisible(cb.first);
  await tester.pumpAndSettle();
  if (!(tester.widget<Checkbox>(cb.first).value ?? false)) {
    await tester.tap(cb.first);
    await tester.pumpAndSettle();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupFirebaseCoreMocks();
  setUpAll(() async => Firebase.initializeApp());

  testWidgets('**チーム戦のルーレットにはチームが並ぶ** (個人ではない)', (tester) async {
    await pumpSetup(tester);
    await addThreePlayersAsTeams(tester);
    await enableRoulette(tester);

    await tester.tap(find.text('ゲーム開始'));
    await tester.pumpAndSettle();

    // チーム名の画面 (ユーザ要望 2026-12-03)。そのまま開始する。
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('ゲーム開始'),
      ),
    );
    await tester.pump();
    // ダイアログが閉じるのを待つ。ルーレットは回り続けるので
    // pumpAndSettle は使えない (自動で次の画面に行ってしまう)。
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('投げ順ルーレット'), findsWidgets, reason: 'ルーレットが出ていない');
    // 回している途中でも、並んでいるのはチーム。
    expect(find.text('チーム1'), findsOneWidget);
    expect(find.text('チーム2'), findsOneWidget);
    // 個人名で回っていたのが元の不具合。
    expect(find.text('アア'), findsNothing, reason: '個人を混ぜている');
  });
}
