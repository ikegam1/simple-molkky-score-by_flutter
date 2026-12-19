// 中断された試合の再開導線のテスト。
//
// **試合の途中でトップに戻ったら「中断された試合を再開する」が出る**
// (live と同じ動き。ユーザ報告 2026-12-19: score ではふつうに始めた試合
// だと出ず、アプリを開き直すまで再開できなかった)。
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_molkky_score/main.dart';
import 'package:simple_molkky_score/models/game_models.dart';

MolkkyMatch _match() => MolkkyMatch(
  players: <Player>[
    Player(id: 'p1', name: 'A', initialOrder: 0),
    Player(id: 'p2', name: 'B', initialOrder: 1),
  ],
  limit: 1,
  type: MatchType.fixedSets,
);

Future<void> _pumpTop(WidgetTester tester) async {
  tester.view.physicalSize = const Size(420, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      navigatorObservers: <NavigatorObserver>[appRouteObserver],
      home: const SetupScreen(),
    ),
  );
  await tester.pumpAndSettle();
}

/// トップの上に画面を 1 枚重ねる (試合画面の代わり)。
Future<NavigatorState> _pushOver(WidgetTester tester) async {
  final nav = tester.state<NavigatorState>(find.byType(Navigator));
  nav.push(
    MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('game'))),
  );
  await tester.pumpAndSettle();
  return nav;
}

final _card = find.textContaining('中断された試合があります');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupFirebaseCoreMocks();
  setUpAll(() async => Firebase.initializeApp());

  testWidgets('**試合の途中でトップに戻ると、再開の導線が出る**', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await _pumpTop(tester);
    expect(_card, findsNothing);

    final nav = await _pushOver(tester);
    // 試合画面で 1 投入った (保存された)
    await tester.runAsync(
      () => saveMatchSnapshot(match: _match(), appUserId: 'u'),
    );
    nav.pop();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(_card, findsOneWidget);
  });

  testWidgets('**試合を終えて戻ったら、再開の導線は消える**', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await tester.runAsync(
      () => saveMatchSnapshot(match: _match(), appUserId: 'u'),
    );
    await _pumpTop(tester);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(_card, findsOneWidget);

    final nav = await _pushOver(tester);
    // 試合が終わって中断データが消えた。**消し終わるのを待たずに**戻る
    // (本物の「トップへ戻る」と同じ)。
    clearMatchSnapshot();
    nav.pop();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(_card, findsNothing);
  });

  testWidgets('**本物のアプリでもトップに見張りが付いている**', (tester) async {
    // テストの MaterialApp は見張りを自分で付けているので、本番の登録が
    // 抜けても上の 2 本は通ってしまう (codex 指摘 2026-12-19)。
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await tester.pumpWidget(const EasyMolkkyApp());
    await tester.pump();
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.navigatorObservers, contains(appRouteObserver));
  });
}
