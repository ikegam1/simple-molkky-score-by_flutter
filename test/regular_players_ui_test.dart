// 「いつものプレイヤー」の画面のテスト (ユーザ要望 2026-12-07)。
//
// **履歴とは別物。** 履歴は打った名前を自動で覚えたもので増え続ける。
// こちらは自分で登録した顔ぶれなので、**消えると戻せない**。
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_molkky_score/main.dart';

Future<void> pumpSetup(
  WidgetTester tester, {
  List<String> regulars = const <String>[],
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{
    if (regulars.isNotEmpty) 'regular_players_v1': regulars,
  });
  tester.view.physicalSize = const Size(420, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const MaterialApp(home: SetupScreen()));
  await tester.pumpAndSettle();
}

Future<void> openEntry(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.person_add_alt));
  await tester.pumpAndSettle();
}

/// ダイアログの中だけを見る。
Finder inDialog(Finder f) =>
    find.descendant(of: find.byType(AlertDialog), matching: f);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupFirebaseCoreMocks();
  setUpAll(() async => Firebase.initializeApp());

  testWidgets('**登録が無いときは「登録する」だけ**', (tester) async {
    await pumpSetup(tester);
    await openEntry(tester);

    expect(inDialog(find.text('いつものプレイヤー')), findsOneWidget);
    expect(inDialog(find.text('登録する')), findsOneWidget);
    expect(inDialog(find.text('追加・編集')), findsNothing);
  });

  testWidgets('**登録があれば名前が並び、「追加・編集」も出る**', (tester) async {
    await pumpSetup(tester, regulars: <String>['マスラオ', 'ホシノ']);
    await openEntry(tester);

    expect(inDialog(find.text('マスラオ')), findsOneWidget);
    expect(inDialog(find.text('ホシノ')), findsOneWidget);
    expect(inDialog(find.text('追加・編集')), findsOneWidget);
    expect(inDialog(find.text('登録する')), findsNothing);
  });

  testWidgets('**名前を押すとその人が試合に入る** (案A)', (tester) async {
    await pumpSetup(tester, regulars: <String>['マスラオ', 'ホシノ']);
    await openEntry(tester);

    await tester.tap(inDialog(find.text('マスラオ')));
    await tester.pumpAndSettle();

    // 「追加済み (1人)」になり、チップが出る。
    expect(inDialog(find.textContaining('追加済み')), findsOneWidget);
    expect(inDialog(find.widgetWithText(Chip, 'マスラオ')), findsOneWidget);
  });

  testWidgets('**もう入っている人は押しても増えない**', (tester) async {
    await pumpSetup(tester, regulars: <String>['マスラオ']);
    await openEntry(tester);

    await tester.tap(inDialog(find.text('マスラオ')));
    await tester.pumpAndSettle();

    // チップは 1 つだけ (二重に入っていない)。
    expect(inDialog(find.widgetWithText(Chip, 'マスラオ')), findsOneWidget);

    // いつものプレイヤー側は**取り消し線**になって押せない。
    final struck = tester
        .widgetList<Text>(find.text('マスラオ'))
        .where((w) => w.style?.decoration == TextDecoration.lineThrough);
    expect(struck, hasLength(1), reason: '入っている人に取り消し線が付いていない');

    // もう一度押しても増えない (押せないので変わらない)。
    await tester.tap(inDialog(find.text('マスラオ')).first, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(inDialog(find.widgetWithText(Chip, 'マスラオ')), findsOneWidget);
  });

  testWidgets('**管理画面で追加できる**', (tester) async {
    await pumpSetup(tester);
    await openEntry(tester);

    await tester.tap(inDialog(find.text('登録する')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, 'マスラオ');
    await tester.pumpAndSettle();
    await tester.tap(inDialog(find.byIcon(Icons.add_circle)));
    await tester.pumpAndSettle();

    expect(inDialog(find.text('マスラオ')), findsOneWidget);
  });

  testWidgets('**管理画面で消せる**', (tester) async {
    await pumpSetup(tester, regulars: <String>['マスラオ']);
    await openEntry(tester);

    await tester.tap(inDialog(find.text('追加・編集')));
    await tester.pumpAndSettle();
    await tester.tap(inDialog(find.byIcon(Icons.delete_outline)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('消す').last);
    await tester.pumpAndSettle();

    expect(find.text('まだ登録がありません'), findsOneWidget);
  });

  testWidgets('**試合に入れられない長さには改名できない**', (tester) async {
    // 入力欄の `maxLength` は書記素で数えるが、試合に入れるときの判定は
    // UTF-16 の長さ。**絵文字だと食い違う** (codex 指摘 2026-12-07)。
    // 長いまま保存すると「名簿にはあるのに試合に入れられない人」ができる。
    await pumpSetup(tester, regulars: <String>['マスラオ']);
    await openEntry(tester);

    await tester.tap(inDialog(find.text('追加・編集')));
    await tester.pumpAndSettle();
    await tester.tap(inDialog(find.byIcon(Icons.edit)));
    await tester.pumpAndSettle();

    // 絵文字 11 個 = 書記素 11 だが UTF-16 では 22。
    await tester.enterText(find.byType(TextField).last, '🙂' * 11);
    await tester.pumpAndSettle();
    await tester.tap(find.text('決定'));
    await tester.pumpAndSettle();

    expect(find.text('マスラオ'), findsWidgets, reason: '長すぎる名前で上書きされた');
    expect(find.text('🙂' * 11), findsNothing);
  });

  testWidgets('**閉じるとプレイヤー追加のダイアログに戻る**', (tester) async {
    // ユーザ要望: 管理画面を開くときは閉じてよいが、戻り先は追加ダイアログ。
    await pumpSetup(tester, regulars: <String>['マスラオ']);
    await openEntry(tester);

    await tester.tap(inDialog(find.text('追加・編集')));
    await tester.pumpAndSettle();
    await tester.tap(inDialog(find.text('閉じる')));
    await tester.pumpAndSettle();

    // トップ画面のボタンにも同じ文字があるので、ダイアログの中で見る。
    expect(
      inDialog(find.text('プレイヤーを追加')),
      findsOneWidget,
      reason: '追加ダイアログに戻っていない',
    );
  });

  testWidgets('**登録があれば、3 秒待っても履歴は勝手に出さない**', (tester) async {
    // ユーザ要望 2026-12-07。すぐ下に自分で選んだ顔ぶれが並ぶので、
    // そこに履歴が重なると邪魔になる。
    SharedPreferences.setMockInitialValues(<String, Object>{
      'regular_players_v1': <String>['マスラオ'],
      'player_name_history_v1': <String>[
        '{"name":"ダイスケ","aliases":[],"count":5,'
            '"lastUsedAt":"2026-12-06T10:00:00.000"}',
      ],
    });
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: SetupScreen()));
    await tester.pumpAndSettle();
    await openEntry(tester);

    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    expect(find.text('ダイスケ'), findsNothing, reason: '履歴が勝手に出ている');
  });

  testWidgets('**打ち始めたときの候補はそのまま出る**', (tester) async {
    // 勝手に出さないだけで、探しているときは出す。
    SharedPreferences.setMockInitialValues(<String, Object>{
      'regular_players_v1': <String>['マスラオ'],
      'player_name_history_v1': <String>[
        '{"name":"ダイスケ","aliases":[],"count":5,'
            '"lastUsedAt":"2026-12-06T10:00:00.000"}',
      ],
    });
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: SetupScreen()));
    await tester.pumpAndSettle();
    await openEntry(tester);

    await tester.enterText(find.byType(TextField).first, 'ダ');
    await tester.pumpAndSettle();

    expect(find.text('ダイスケ'), findsOneWidget, reason: '打っても候補が出ない');
  });

  testWidgets('**チーム戦のチェックは、誰もいなくても出る**', (tester) async {
    // 2 人入れるまで出さない作りだった。**見当たらないと探してしまう**
    // (ユーザ要望 2026-12-07)。
    await pumpSetup(tester);
    await openEntry(tester);

    expect(inDialog(find.text('チーム戦')), findsOneWidget);
  });

  testWidgets('**チーム戦にするとシャッフルが出て、押すと組が変わりうる**', (tester) async {
    await pumpSetup(tester);
    await openEntry(tester);
    for (final n in <String>['アア', 'イイ', 'ウウ', 'エエ']) {
      await tester.enterText(find.byType(TextField).first, n);
      await tester.tap(inDialog(find.byIcon(Icons.add_circle)));
      await tester.pumpAndSettle();
    }
    // 個人戦のうちは出ない。
    expect(inDialog(find.byIcon(Icons.shuffle)), findsNothing);

    final cb = inDialog(find.byType(Checkbox)).first;
    await tester.ensureVisible(cb);
    await tester.pumpAndSettle();
    await tester.tap(cb);
    await tester.pumpAndSettle();

    expect(inDialog(find.byIcon(Icons.shuffle)), findsOneWidget);

    // 押しても落ちない。全員にチームが付いたまま。
    await tester.ensureVisible(inDialog(find.byIcon(Icons.shuffle)));
    await tester.pumpAndSettle();
    await tester.tap(inDialog(find.byIcon(Icons.shuffle)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // 4 人ぶんのチーム選択 + チーム数の選択で 5 つ。
    expect(inDialog(find.byType(DropdownButton<int>)), findsNWidgets(5));
  });

  testWidgets('**チーム戦を先に入れてから人を足しても、両チームに散る**', (tester) async {
    // チェックボックスを先に入れられるようにしたので、この順が通る
    // ようになった。振り分けないと**全員がチーム 1** になり、空の
    // チームができて開始できない (codex 指摘 2026-12-07)。
    await pumpSetup(tester);
    await openEntry(tester);

    final cb = inDialog(find.byType(Checkbox)).first;
    await tester.ensureVisible(cb);
    await tester.pumpAndSettle();
    await tester.tap(cb);
    await tester.pumpAndSettle();

    for (final n in <String>['アア', 'イイ']) {
      await tester.enterText(find.byType(TextField).first, n);
      await tester.tap(inDialog(find.byIcon(Icons.add_circle)));
      await tester.pumpAndSettle();
    }

    // 2 人ぶんのチーム選択 (+ チーム数) が出て、値が 1 と 2 に分かれる。
    final pickers =
        tester
            .widgetList<DropdownButton<int>>(
              inDialog(find.byType(DropdownButton<int>)),
            )
            .toList();
    // 先頭はチーム数の選択なので、残りがプレイヤーぶん。
    final assigned = pickers.skip(1).map((e) => e.value).toSet();
    expect(assigned, <int>{0, 1}, reason: '全員が同じチームになっている');
  });
}
