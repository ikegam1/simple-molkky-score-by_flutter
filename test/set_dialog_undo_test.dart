// セット間ダイアログの「戻る」のテスト。
//
// **押し間違えても戻れるように** (ユーザ要望 2026-12-03)。
// 以前はここを逃すと、次のセットに入るまで取り消せなかった。
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_molkky_score/main.dart';
import 'package:simple_molkky_score/models/game_models.dart';

/// あと 12 点でセットが取れる状態。
MolkkyMatch nearWinMatch() {
  final players = <Player>[
    Player(id: 'p1', name: 'りお', initialOrder: 0)..currentScore = 38,
    Player(id: 'p2', name: 'マスラオ', initialOrder: 1),
  ];
  return MolkkyMatch(players: players, limit: 3, type: MatchType.raceTo);
}

Future<void> pumpGame(WidgetTester tester, MolkkyMatch match) async {
  tester.view.physicalSize = const Size(420, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(home: GameScreen(match: match, appUserId: 'u1')),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupFirebaseCoreMocks();
  setUpAll(() async => Firebase.initializeApp());

  testWidgets('**セット間のダイアログから戻せる**', (tester) async {
    final match = nearWinMatch();
    await pumpGame(tester, match);

    // 12 を倒して 50 ちょうど → セット終了。
    await tester.tap(find.text('12'));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsOneWidget, reason: 'セットが終わっていない');
    expect(match.players.first.setsWon, 1);

    // 赤い「戻る」。
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text(' 戻る')),
    );
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing, reason: 'ダイアログが残っている');
    expect(match.players.first.currentScore, 38, reason: '点が戻っていない');
    expect(match.players.first.setsWon, 0, reason: '勝数が戻っていない');
    expect(match.completedSets, isEmpty, reason: 'セットが確定したまま');
  });
}
