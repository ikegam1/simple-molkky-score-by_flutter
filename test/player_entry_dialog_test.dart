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

  /// ダイアログの中に出ている候補の数。
  ///
  /// **チップで数えない。** 追加済みのチップにも同じ名前が出るので、
  /// 名前で探すと候補が消えても見つかってしまう。候補の行にだけある
  /// 履歴アイコンで数える (AppBar にも同じアイコンがあるので、
  /// ダイアログの中に限定する)。
  int suggestionCount(WidgetTester tester) =>
      find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.byIcon(Icons.history),
          )
          .evaluate()
          .length;

  /// 2 人入れて 1 人外す。外した方が候補に出てくる。
  Future<void> setupWithHistory(WidgetTester tester) async {
    await pumpSetup(tester);
    await tester.tap(find.byIcon(Icons.person_add_alt));
    await tester.pumpAndSettle();
    for (final n in ['ダイスケ', 'マスラオ']) {
      await tester.enterText(find.byType(TextField), n);
      await tester.tap(find.byIcon(Icons.add_circle));
      await tester.pumpAndSettle();
    }
    await tester.tap(
      find
          .descendant(
            of: find.widgetWithText(Chip, 'ダイスケ'),
            matching: find.byIcon(Icons.close),
          )
          .first,
    );
    await tester.pumpAndSettle();
  }

  testWidgets('**候補の外をタップすると引っ込む**', (tester) async {
    // ユーザ報告 2026-12-03:「ずっと表示されてると邪魔に感じる」
    await setupWithHistory(tester);
    await tester.enterText(find.byType(TextField), 'ダ');
    await tester.pumpAndSettle();
    expect(suggestionCount(tester), greaterThan(0), reason: '前提: 候補が出ている');

    // 「追加済み」の見出し (候補の外) をタップする。
    await tester.tap(find.textContaining('追加済み'));
    await tester.pumpAndSettle();
    expect(suggestionCount(tester), 0, reason: '外をタップしても消えない');
  });

  testWidgets('**引っ込めたら 3 秒たっても戻らない**', (tester) async {
    // ユーザ指示 2026-12-03:「①のパターンは意図的に消しているので、
    // 3秒経っても出ないほうがいい」
    await setupWithHistory(tester);
    await tester.enterText(find.byType(TextField), 'ダ');
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('追加済み'));
    await tester.pumpAndSettle();
    expect(suggestionCount(tester), 0);

    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(suggestionCount(tester), 0, reason: '消したのに勝手に出てきた');
  });

  testWidgets('**引っ込めたあと入力欄を触り直しても戻らない**', (tester) async {
    // 消したあとに入力欄を触っても出てこない、という振る舞いを固定する。
    //
    // **いまの実装では、引っ込めた時点でタイマーを止めているので、
    // これは二重の歯止めの方で守られている。** タイマーを回し直す経路が
    // あとから増えたときに、ここで気付けるようにしておく。
    await setupWithHistory(tester);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(suggestionCount(tester), greaterThan(0), reason: '前提: 出ている');

    await tester.tap(find.textContaining('追加済み'));
    await tester.pumpAndSettle();
    expect(suggestionCount(tester), 0);

    // 入力欄を触り直す (フォーカスが入り直してタイマーが回る)。
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(suggestionCount(tester), 0, reason: '消したのに勝手に出てきた');
  });

  testWidgets('引っ込めたあと打ち直せばまた出る', (tester) async {
    await setupWithHistory(tester);
    await tester.enterText(find.byType(TextField), 'ダ');
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('追加済み'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'ダイ');
    await tester.pumpAndSettle();
    expect(suggestionCount(tester), greaterThan(0));
  });

  testWidgets('**履歴から選んだあとも 3 秒で出し直す**', (tester) async {
    // ユーザ報告 2026-12-03:「選択した後、しばらく待っても出なくなる」
    // 追加したときにタイマーを止めていたのが原因。
    await setupWithHistory(tester);
    expect(suggestionCount(tester), 0, reason: '前提: いまは出ていない');

    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(suggestionCount(tester), greaterThan(0), reason: '3 秒待っても出ない');
  });

  testWidgets('**タイトルのあたりをタップしても引っ込む**', (tester) async {
    // ユーザ報告 2026-12-03:「領域外の意味がズレてました」。
    // タイトルや「閉じる」の横の余白も「外」。content の中だけ
    // 見ていると、そこが拾えない。
    await setupWithHistory(tester);
    await tester.enterText(find.byType(TextField), 'ダ');
    await tester.pumpAndSettle();
    expect(suggestionCount(tester), greaterThan(0), reason: '前提: 候補が出ている');

    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('プレイヤーを追加'),
      ),
    );
    await tester.pumpAndSettle();
    expect(suggestionCount(tester), 0, reason: 'タイトルを押しても消えない');
  });

  testWidgets('**「閉じる」の横の余白をタップしても引っ込む**', (tester) async {
    await setupWithHistory(tester);
    await tester.enterText(find.byType(TextField), 'ダ');
    await tester.pumpAndSettle();
    expect(suggestionCount(tester), greaterThan(0), reason: '前提: 候補が出ている');

    // ボタンの外、かつダイアログの中を狙う。
    //
    // **AlertDialog の矩形は使えない。** 画面いっぱいに広がっていて、
    // その左端を取るとバリア (= ダイアログの外) になってしまう。
    // 中身の左端として入力欄を使う。
    final field = tester.getRect(find.byType(TextField));
    final close = tester.getRect(find.widgetWithText(TextButton, '閉じる'));
    await tester.tapAt(Offset(field.left + 4, close.center.dy));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget, reason: 'ダイアログが閉じた');
    expect(suggestionCount(tester), 0, reason: '余白を押しても消えない');
  });

  testWidgets('**ダイアログの外を押したときは今までどおり閉じる**', (tester) async {
    // 引っ込める仕掛けが、バリアのタップを奪っていないこと。
    // ダイアログの外まで拾うようにすると、ここが壊れる。
    await setupWithHistory(tester);
    expect(find.byType(AlertDialog), findsOneWidget);

    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing, reason: 'バリアのタップを奪っている');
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
