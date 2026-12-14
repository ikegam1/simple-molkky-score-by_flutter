// スコア表の累計列 (ユーザ確認 2026-12-15: 37 点ルール後の 25 点が出ない)。
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_molkky_score/logic/game_logic.dart';
import 'package:simple_molkky_score/logic/running_total.dart';
import 'package:simple_molkky_score/main.dart';
import 'package:simple_molkky_score/models/game_models.dart';

MolkkyMatch newMatch() => MolkkyMatch(
  players: <Player>[
    Player(id: 'p1', name: 'りお', initialOrder: 0),
    Player(id: 'p2', name: 'マスラオ', initialOrder: 1),
  ],
  limit: 3,
  type: MatchType.raceTo,
);

/// -37 は 37 点ルール。
Player play(MolkkyMatch m, List<int> throws) {
  final p = m.players.first;
  for (final x in throws) {
    if (x == -37) {
      GameLogic.processThrow(p, <int>[], m, hillu37: true);
    } else {
      GameLogic.processThrow(p, x == 0 ? <int>[] : <int>[x], m);
    }
  }
  return p;
}

List<int> totals(Player p) => <int>[
  for (var t = 1; t <= p.scoreHistory.length; t++)
    runningTotalAfter(p, t, target: 50, burstReset: 25),
];

void main() {
  test('通常とバースト', () {
    final p = play(newMatch(), [12, 12, 12, 10, 5, 3]);
    expect(totals(p), <int>[12, 24, 36, 46, 25, 28]);
  });

  test('37 点ルールで 25 点に戻ったことが出る', () {
    final p = play(newMatch(), [12, 12, 12, 2, -37, 3]);
    expect(totals(p), <int>[12, 24, 36, 38, 25, 28]);
  });

  test('3 ミス失格で 0 点になったことが出る', () {
    final p = play(newMatch(), [12, 0, 0, 0]);
    expect(totals(p), <int>[12, 12, 12, 0]);
  });

  test('システムが補完した最後の 1 投があっても、前の累計は正しい', () {
    final m = newMatch();
    final p = play(m, [12, 12, 2, -37]); // 38 → 25
    // 生存者 1 人: 残りを埋めて 50 に。
    final needed = m.targetScore - p.currentScore;
    p.currentScore = m.targetScore;
    p.scoreHistory.add(needed);
    expect(totals(p), <int>[12, 24, 26, 25, 50]);
  });

  test('控えが 1 件欠けた古いデータは、補完と取り違えずに足し直す', () {
    final p =
        Player(id: 'p', name: 'x', initialOrder: 0)
          ..scoreHistory = <int>[12, 5, 6]
          ..scoreSnapshot = <int>[12, 17]
          ..currentScore = 23;
    expect(totals(p), <int>[12, 17, 23]);
  });

  test('控えが無い古いデータは足し直す', () {
    final p =
        Player(id: 'p', name: 'x', initialOrder: 0)
          ..scoreHistory = <int>[12, 12, 12, 10, 5]
          ..currentScore = 25;
    expect(totals(p), <int>[12, 24, 36, 46, 25]);
  });

  group('画面', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupFirebaseCoreMocks();
    setUpAll(() async => Firebase.initializeApp());

    testWidgets('37 点ルールのあと、スコア表の累計が 25 になる', (tester) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final match = newMatch();
      await tester.pumpWidget(
        MaterialApp(home: GameScreen(match: match, appUserId: 'u1')),
      );
      await tester.pumpAndSettle();
      Future<void> key(String label) async {
        await tester.tap(find.text(label).last);
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
      }

      // りお 12,12,12,2 (38) / マスラオ 1,1,1,1
      for (final x in <String>['12', '1', '12', '1', '12', '1', '2', '1']) {
        await key(x);
      }
      expect(match.players.first.currentScore, 38);
      // 5 ターン目: りおの番を、37 点ルール (長押しで p1-5 のセルを訂正)
      // ではなく、そのまま 0 を長押し+上フリックで入れる。
      final g = await tester.startGesture(
        tester.getCenter(find.text('0(fault)').last),
      );
      await tester.pump(const Duration(milliseconds: 700));
      await g.moveBy(const Offset(0, -15));
      await tester.pump();
      await g.moveBy(const Offset(0, -25));
      await tester.pump();
      await g.up();
      await tester.pumpAndSettle();
      expect(match.players.first.currentScore, 25);

      final cellRow = find.ancestor(
        of: find.byKey(const ValueKey<String>('score-cell-p1-5')),
        matching: find.byType(Row),
      );
      expect(
        find.descendant(of: cellRow.first, matching: find.text('25')),
        findsOneWidget,
        reason: '累計が足し算のまま (38) になっている',
      );
      expect(
        find.descendant(of: cellRow.first, matching: find.text('38')),
        findsNothing,
      );
    });
  });
}
