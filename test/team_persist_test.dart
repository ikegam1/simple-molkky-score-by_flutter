// チーム設定のテスト。
//
// **チームの組み方はプレイヤー入力ダイアログの中にある**
// (ユーザ要望 2026-12-03: 名前を入れた流れでそのまま振り分けたい)。
// なのでダイアログを開いたまま操作する。
//
// **名簿だけ残って割り当てが消えると、開き直すたびに組み直すことになる。**
//
// 名簿の読み込みは Firebase の認証より後ろにあり、テストでは走り切らない。
// なので**画面から人を入れて**確かめる (本物の操作と同じ順序になる)。
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_molkky_score/main.dart';
import 'package:simple_molkky_score/ui/app_colors.dart';

Future<void> pumpWithPlayers(WidgetTester tester, List<String> names) async {
  // **明示的に「切」で始める。** 前のテストの保存 (非同期) が遅れて
  // 届くことがあり、空の初期値だけだと状態が漏れる。
  SharedPreferences.setMockInitialValues(<String, Object>{'team_mode': false});
  tester.view.physicalSize = const Size(420, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const MaterialApp(home: SetupScreen()));
  await tester.pumpAndSettle();

  await tester.tap(find.byIcon(Icons.person_add_alt));
  await tester.pumpAndSettle();
  for (final n in names) {
    await tester.enterText(find.byType(TextField), n);
    await tester.tap(find.byIcon(Icons.add_circle));
    await tester.pumpAndSettle();
  }
  // **閉じない。** チームの設定はこのダイアログの中にある。
}

/// チーム戦のチェックボックス。
///
/// **ダイアログの中に限定する。** 後ろのトップ画面にも投げ順ルーレットの
/// チェックボックスがあり、木の順ではそちらが先に来る。
Finder teamCheckbox() =>
    find
        .descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(Checkbox),
        )
        .first;

/// ダイアログの中の数え上げ。
int countInDialog(WidgetTester tester, Finder f) =>
    find
        .descendant(of: find.byType(AlertDialog), matching: f)
        .evaluate()
        .length;

/// チーム戦を望む状態にする。
///
/// **前のテストの保存が遅れて届くことがある**ので、いまの状態を読んでから
/// 必要なときだけ押す。
Future<void> setTeamMode(WidgetTester tester, bool on) async {
  final cb = tester.widget<Checkbox>(teamCheckbox());
  if ((cb.value ?? false) != on) {
    // ダイアログの中はスクロールする。見える所まで持ってくる。
    await tester.ensureVisible(teamCheckbox());
    await tester.pumpAndSettle();
    await tester.tap(teamCheckbox());
    await tester.pumpAndSettle();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupFirebaseCoreMocks();
  setUpAll(() async => Firebase.initializeApp());

  testWidgets('**1 人でもチーム戦のチェックは出る**', (tester) async {
    // 以前は 2 人入れるまで出していなかったが、**見当たらないと
    // 探してしまう** (ユーザ要望 2026-12-07)。人がいないままでは
    // 始められない (開始時に弾く)。
    await pumpWithPlayers(tester, ['A']);
    expect(find.text('チーム戦'), findsOneWidget);
  });

  testWidgets('2 人以上でもチーム戦が出る', (tester) async {
    await pumpWithPlayers(tester, ['A', 'B']);
    expect(find.text('チーム戦'), findsOneWidget);
  });

  testWidgets('**入れたらチーム数と割り当てが保存される**', (tester) async {
    await pumpWithPlayers(tester, ['A', 'B', 'C']);
    await setTeamMode(tester, true);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('team_mode'), isTrue);
    expect(prefs.getInt('team_count'), 2);
    final assign = prefs.getString('team_assign')!;
    // 既定は交互に振り分ける。
    expect(assign, contains(':0'));
    expect(assign, contains(':1'));
  });

  testWidgets('切ると保存も切れる', (tester) async {
    await pumpWithPlayers(tester, ['A', 'B']);
    await setTeamMode(tester, true);
    await setTeamMode(tester, false);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('team_mode'), isFalse);
  });

  testWidgets('**チーム戦を入れると各行にチームの選択が出る**', (tester) async {
    await pumpWithPlayers(tester, ['A', 'B']);
    // **数で見ないで差分で見る。** DropdownButtonFormField は中で
    // DropdownButton を作るので、試合形式などの 3 つも引っかかる。
    final before = countInDialog(tester, find.byType(DropdownButton<int>));
    await setTeamMode(tester, true);
    final after = countInDialog(tester, find.byType(DropdownButton<int>));
    expect(after - before, 3, reason: 'チーム数 + 2 人ぶんの選択が出るはず');
  });

  testWidgets('**自己ターンモードはチーム戦では選べない**', (tester) async {
    // 「1 人が連続で投げる」モードなのでチームと噛み合わない。
    await pumpWithPlayers(tester, ['A', 'B']);
    await setTeamMode(tester, true);
    // 試合形式はトップ画面にあるので、いちど閉じてから開く。
    await tester.tap(find.text('閉じる'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<int>).first);
    await tester.pumpAndSettle();
    final selfTurnText = find.textContaining('セルフ5ターン');
    expect(selfTurnText, findsWidgets, reason: '自己ターンの選択肢が消えている');
    final styles =
        tester
            .widgetList<Text>(selfTurnText)
            .map((e) => e.style?.color)
            .toList();
    expect(
      // 選べない項目は控えめな文字色 (デザインシステムの inkMuted)。
      styles.any((c) => c == AppColors.light.inkMuted),
      isTrue,
      reason: 'チーム戦なのに自己ターンが選べる',
    );
  });
}
