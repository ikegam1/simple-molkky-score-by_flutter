// チーム名を決める画面のテスト。
//
// **チーム戦でゲーム開始を押した直後に挟む** (ユーザ要望 2026-12-03)。
// 既定は「チーム1」「チーム2」で、そのまま開始できる。誰が入っているかも
// 並べる (割り当てを変えるのはここではしない)。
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

/// 名簿に 3 人入れる。`team` が true なら 2 チーム (2 人 / 1 人) にする。
Future<void> addThreePlayers(WidgetTester tester, {required bool team}) async {
  await tester.tap(find.byIcon(Icons.person_add_alt));
  await tester.pumpAndSettle();
  for (final n in ['アア', 'イイ', 'ウウ']) {
    await tester.enterText(find.byType(TextField), n);
    await tester.tap(find.byIcon(Icons.add_circle));
    await tester.pumpAndSettle();
  }
  final cb =
      find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(Checkbox),
          )
          .first;
  await tester.ensureVisible(cb);
  await tester.pumpAndSettle();
  if ((tester.widget<Checkbox>(cb).value ?? false) != team) {
    await tester.tap(cb);
    await tester.pumpAndSettle();
  }
  await tester.tap(find.widgetWithText(TextButton, '閉じる'));
  await tester.pumpAndSettle();
}

/// トップ画面の「投げ順ルーレット」を ON にする。
///
/// 付けた名前が試合に渡ったことは**ルーレットの並び**で見る
/// (試合画面のヘッダはメンバー名なので、そこには出ない)。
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

/// ダイアログの中の「ゲーム開始」。トップ画面にも同じ文字があるので限定する。
Finder startInDialog() =>
    find.descendant(of: find.byType(AlertDialog), matching: find.text('ゲーム開始'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupFirebaseCoreMocks();
  setUpAll(() async => Firebase.initializeApp());

  testWidgets('**チーム戦だと、開始の直後にチーム名の画面が出る**', (tester) async {
    await pumpSetup(tester);
    await addThreePlayers(tester, team: true);

    await tester.tap(find.text('ゲーム開始'));
    await tester.pumpAndSettle();

    expect(find.text('チーム名'), findsOneWidget);
    // 既定の名前が入っていて、そのまま始められる。
    expect(find.widgetWithText(TextField, 'チーム1'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'チーム2'), findsOneWidget);
    // **誰がそのチームか**も出す。
    expect(find.text('アア/ウウ'), findsOneWidget);
    expect(find.text('イイ'), findsWidgets);
  });

  testWidgets('**個人戦では出ない** (そのまま始まる)', (tester) async {
    await pumpSetup(tester);
    await addThreePlayers(tester, team: false);

    await tester.tap(find.text('ゲーム開始'));
    await tester.pumpAndSettle();

    expect(find.text('チーム名'), findsNothing);
    expect(find.byType(GameScreen), findsOneWidget, reason: '試合が始まっていない');
  });

  testWidgets('**そのまま開始できる** (既定の名前で始まる)', (tester) async {
    await pumpSetup(tester);
    await addThreePlayers(tester, team: true);

    await tester.tap(find.text('ゲーム開始'));
    await tester.pumpAndSettle();
    await tester.tap(startInDialog());
    await tester.pumpAndSettle();

    expect(find.byType(GameScreen), findsOneWidget, reason: '試合が始まっていない');
  });

  testWidgets('**付けた名前が試合に渡る**', (tester) async {
    await pumpSetup(tester);
    await addThreePlayers(tester, team: true);
    await enableRoulette(tester);

    await tester.tap(find.text('ゲーム開始'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '赤組');
    await tester.pumpAndSettle();
    await tester.tap(startInDialog());
    await tester.pump();
    // ダイアログが閉じるのを待つ。ルーレットは回り続けるので
    // pumpAndSettle は使えない (自動で次の画面に行ってしまう)。
    await tester.pump(const Duration(milliseconds: 400));

    // ルーレットに**付けた名前**が並ぶ。
    expect(find.text('赤組'), findsOneWidget, reason: '付けた名前が渡っていない');
    expect(find.text('チーム2'), findsOneWidget, reason: '変えていない方は既定のまま');
  });

  testWidgets('**`DRAW` という名前は使わせない**', (tester) async {
    // 戦績は勝者の欄が `DRAW` かどうかで引き分けを見分けている。
    // この名前のチームが勝つと、引き分けとして記録される
    // (codex 指摘 2026-12-03)。
    await pumpSetup(tester);
    await addThreePlayers(tester, team: true);
    await enableRoulette(tester);

    await tester.tap(find.text('ゲーム開始'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'DRAW');
    await tester.pumpAndSettle();
    await tester.tap(startInDialog());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('DRAW'), findsNothing, reason: '予約語が通っている');
    expect(find.text('チーム1'), findsOneWidget, reason: '既定に戻していない');
  });

  testWidgets('**チーム戦の使い方を出せる**', (tester) async {
    // チーム戦は「誰が投げるか」と「点がチーム単位」が分からないと
    // 戸惑う (ユーザ要望 2026-12-07)。
    await pumpSetup(tester);
    await addThreePlayers(tester, team: true);

    // tips はプレイヤー追加ダイアログの中 (チーム戦の行) にある。
    // **ダイアログの中に限定する** — トップ画面にも「?」がある。
    await tester.tap(find.byIcon(Icons.person_add_alt));
    await tester.pumpAndSettle();
    final tips =
        find
            .descendant(
              of: find.byType(AlertDialog),
              matching: find.byIcon(Icons.help_outline),
            )
            .first;
    await tester.ensureVisible(tips);
    await tester.pumpAndSettle();
    await tester.tap(tips);
    await tester.pumpAndSettle();

    // **「設定のしかた」を出す** (ユーザ指摘 2026-12-07)。
    // 遊び方はやれば分かるので、分かりにくい設定の方を案内する。
    expect(find.text('チーム戦の設定のしかた'), findsWidgets);
    expect(find.textContaining('名前の右にある数字'), findsOneWidget);
    expect(find.textContaining('チームの数'), findsOneWidget);
  });

  testWidgets('**チーム名の入力でも履歴から候補が出る**', (tester) async {
    // ユーザ要望 2026-12-07。一度使った名前を次から選べる。
    SharedPreferences.setMockInitialValues(<String, Object>{
      'team_name_history_v1': <String>[
        '{"name":"赤組","aliases":[],"count":3,'
            '"lastUsedAt":"2026-12-06T10:00:00.000"}',
      ],
    });
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: SetupScreen()));
    await tester.pumpAndSettle();
    await addThreePlayers(tester, team: true);

    await tester.tap(find.text('ゲーム開始'));
    await tester.pumpAndSettle();
    // 1 つ目の欄を触ると、履歴が候補に出る。
    await tester.tap(find.byType(TextField).first);
    await tester.pumpAndSettle();

    expect(find.text('赤組'), findsOneWidget, reason: '候補が出ていない');

    // 選ぶと入力欄に入る。
    await tester.tap(find.text('赤組'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField).first).controller?.text,
      '赤組',
    );
  });

  testWidgets('**狭い画面でもチーム戦の行がはみ出さない**', (tester) async {
    // 360px の端末 + 英語だと、チェックボックス + ラベル + 「?」 +
    // チーム数 が 1 行に収まらない (codex 指摘 2026-12-07)。
    // はみ出すと赤黒の縞が出て、テストも例外で落ちる。
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(locale: Locale('en'), home: SetupScreen()),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.person_add_alt));
    await tester.pumpAndSettle();
    for (final n in <String>['Alice', 'Bob', 'Carol']) {
      await tester.enterText(find.byType(TextField), n);
      await tester.tap(find.byIcon(Icons.add_circle));
      await tester.pumpAndSettle();
    }
    final cb =
        find
            .descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(Checkbox),
            )
            .first;
    await tester.ensureVisible(cb);
    await tester.pumpAndSettle();
    await tester.tap(cb);
    await tester.pumpAndSettle();

    // チーム数のドロップダウンまで出た状態で、例外が出ていないこと。
    expect(tester.takeException(), isNull, reason: '行がはみ出している');
  });

  testWidgets('**キャンセルしたら始まらない**', (tester) async {
    await pumpSetup(tester);
    await addThreePlayers(tester, team: true);

    await tester.tap(find.text('ゲーム開始'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('キャンセル'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(GameScreen), findsNothing, reason: '試合が始まってしまった');
    expect(find.text('ゲーム開始'), findsWidgets, reason: 'トップ画面に戻っていない');
  });
}
