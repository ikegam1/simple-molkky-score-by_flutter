// スコア表から過去の 1 投を訂正する (ユーザ要望 2026-12-15)。
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_molkky_score/logic/game_logic.dart';
import 'package:simple_molkky_score/logic/throw_edit.dart';
import 'package:simple_molkky_score/main.dart';
import 'package:simple_molkky_score/models/game_models.dart';

MolkkyMatch newMatch({MatchType type = MatchType.raceTo}) => MolkkyMatch(
  players: <Player>[
    Player(id: 'p1', name: 'りお', initialOrder: 0),
    Player(id: 'p2', name: 'マスラオ', initialOrder: 1),
  ],
  limit: 3,
  type: type,
);

/// [throws] を順に投げる。-37 は 37 点ルール。
Player play(MolkkyMatch m, List<int> throws, {int? hyakinSet1}) {
  final p = m.players.first;
  for (final x in throws) {
    if (hyakinSet1 != null) {
      GameLogic.processHyakinSet2Throw(
        p,
        x == 0 ? <int>[] : <int>[x],
        m,
        hyakinSet1,
      );
    } else if (x == -37) {
      GameLogic.processThrow(p, <int>[], m, hillu37: true);
    } else {
      GameLogic.processThrow(p, x == 0 ? <int>[] : <int>[x], m);
    }
  }
  return p;
}

/// 訂正した結果は、最初から正しく投げた場合と同じになる。
void expectSameAs(ThrowEditResult r, Player expected) {
  expect(r.scoreHistory, expected.scoreHistory);
  expect(r.scoreSnapshot, expected.scoreSnapshot);
  expect(r.missSnapshot, expected.missSnapshot);
  expect(r.currentScore, expected.currentScore);
  expect(r.consecutiveMisses, expected.consecutiveMisses);
  expect(r.isDisqualified, expected.isDisqualified);
}

void main() {
  group('editThrow (ロジック)', () {
    test('途中の 1 投を直すと、その後の累計も直る', () {
      final m = newMatch();
      final p = play(m, [5, 8, 3, 10]);
      final o = editThrow(player: p, index: 1, newPoints: 12, match: m);
      expect(o.ok, isTrue);
      expectSameAs(o.result!, play(newMatch(), [5, 12, 3, 10]));
      expect(o.result!.currentScore, 30);
    });

    test('ミスを点に直すと、連続ミスが切れる', () {
      final m = newMatch();
      final p = play(m, [5, 0, 0]);
      expect(p.consecutiveMisses, 2);
      final o = editThrow(player: p, index: 1, newPoints: 4, match: m);
      expect(o.ok, isTrue);
      expect(o.result!.consecutiveMisses, 1);
      expectSameAs(o.result!, play(newMatch(), [5, 4, 0]));
    });

    test('訂正でバーストが起きる / 消える', () {
      final m = newMatch();
      final p = play(m, [12, 12, 12, 5, 3]); // 44
      final o = editThrow(player: p, index: 3, newPoints: 12, match: m);
      expect(o.ok, isTrue);
      expect(o.result!.bursted, isTrue);
      expect(o.result!.currentScore, 25); // 36+12=48, +3=51 → 25
      expectSameAs(o.result!, play(newMatch(), [12, 12, 12, 12, 3]));

      final m2 = newMatch();
      final q = play(m2, [12, 12, 12, 12, 3]);
      final o2 = editThrow(player: q, index: 4, newPoints: 1, match: m2);
      expect(o2.ok, isTrue);
      expect(o2.result!.bursted, isFalse);
    });

    test('37 点ルールの投擲は、ほかを直しても 37 点ルールのまま', () {
      final m = newMatch();
      final p = play(m, [12, 12, 12, 2, -37, 3]); // 38 → 25 → 28
      final o = editThrow(player: p, index: 0, newPoints: 11, match: m);
      expect(o.ok, isTrue);
      expectSameAs(o.result!, play(newMatch(), [11, 12, 12, 2, -37, 3]));
    });

    test('37 点ルールに直せる。37 点未満なら断る', () {
      final m = newMatch();
      final p = play(m, [12, 12, 12, 2, 4]);
      final o = editThrow(
        player: p,
        index: 4,
        newPoints: 0,
        newHillu37: true,
        match: m,
      );
      expect(o.ok, isTrue);
      expect(o.result!.currentScore, 25);

      final o2 = editThrow(
        player: p,
        index: 2,
        newPoints: 0,
        newHillu37: true,
        match: m,
      );
      expect(o2.rejection, ThrowEditRejection.hillu37NotAllowed);
    });

    test('前を直して 37 点ルールの時点が 37 点未満になるなら断る', () {
      final m = newMatch();
      final p = play(m, [12, 12, 12, 2, -37]);
      final o = editThrow(player: p, index: 0, newPoints: 1, match: m);
      expect(o.rejection, ThrowEditRejection.hillu37NotAllowed);
    });

    test('目標点ちょうどに届く訂正は断る (セットが終わる)', () {
      final m = newMatch();
      final p = play(m, [12, 12, 12, 10, 0]); // 46
      // 最後を 4 にすると 50 ちょうど。
      final o = editThrow(player: p, index: 4, newPoints: 4, match: m);
      expect(o.rejection, ThrowEditRejection.setWouldEnd);
      // 途中で 50 を通る訂正も断る (その時点でセットが終わっていたはず)。
      final o2 = editThrow(player: p, index: 3, newPoints: 14 - 12, match: m);
      expect(o2.ok, isTrue); // 38 → 届かない
      final p2 = play(newMatch(), [10, 10, 10, 10, 1, 5]); // 41, 46
      // 5 投目を 10 にすると 50 を通る (その後 55 → 25)。
      final o3 = editThrow(player: p2, index: 4, newPoints: 10, match: m);
      expect(o3.rejection, ThrowEditRejection.setWouldEnd);
      // 範囲外の点は受け付けない。
      final o4 = editThrow(player: p, index: 0, newPoints: 13, match: m);
      expect(o4.rejection, ThrowEditRejection.noRecord);
    });

    test('失格が変わる訂正は断る', () {
      final m = newMatch();
      final p = play(m, [5, 0, 0, 0]);
      expect(p.isDisqualified, isTrue);
      final o = editThrow(player: p, index: 2, newPoints: 3, match: m);
      expect(o.rejection, ThrowEditRejection.disqualificationChanges);

      final m2 = newMatch();
      final q = play(m2, [0, 0, 5, 0]);
      final o2 = editThrow(player: q, index: 2, newPoints: 0, match: m2);
      expect(o2.rejection, ThrowEditRejection.disqualificationChanges);
    });

    test('100均の 2 セット目は、そのセットの目標で計算する', () {
      final m = newMatch(type: MatchType.hyakin);
      // 1 セット目 30 点 → 目標 70、戻り 45。
      final p = play(m, [12, 12, 12, 12, 12, 5], hyakinSet1: 30); // 60, 65
      final o = editThrow(
        player: p,
        index: 5,
        newPoints: 11,
        match: m,
        hyakinSet1Score: 30,
      );
      expect(o.ok, isTrue);
      expect(o.result!.currentScore, 45); // 60+11=71 > 70 → 45
      expect(o.result!.bursted, isTrue);
      final o2 = editThrow(
        player: p,
        index: 5,
        newPoints: 10,
        match: m,
        hyakinSet1Score: 30,
      );
      expect(o2.rejection, ThrowEditRejection.setWouldEnd);
      final o3 = editThrow(
        player: p,
        index: 5,
        newPoints: 0,
        newHillu37: true,
        match: m,
        hyakinSet1Score: 30,
      );
      expect(o3.rejection, ThrowEditRejection.hillu37NotAllowed);
    });

    test('37 点ルールで失格したかもしれない記録は、前を直して 37 点未満になるなら断る', () {
      final m = newMatch();
      // 38 → ミス → ミス → 37 点ルール (3 ミス目) で失格。控えからはミスと
      // 見分けがつかない。
      final p = play(m, [12, 12, 12, 2, 0, 0, -37]);
      expect(p.isDisqualified, isTrue);
      final o = editThrow(player: p, index: 0, newPoints: 10, match: m);
      expect(o.rejection, ThrowEditRejection.noRecord);
      // 37 点以上のままなら直せる。
      final o2 = editThrow(player: p, index: 0, newPoints: 11, match: m);
      expect(o2.ok, isTrue);
    });

    test('控えが投擲と合わないときは断る', () {
      final m = newMatch();
      final p = play(m, [5, 8, 3]);
      p.scoreSnapshot[1] = 99;
      final o = editThrow(player: p, index: 0, newPoints: 1, match: m);
      expect(o.rejection, ThrowEditRejection.noRecord);

      final q = play(newMatch(), [5, 8]);
      q.missSnapshot.removeLast();
      final o2 = editThrow(player: q, index: 0, newPoints: 1, match: m);
      expect(o2.rejection, ThrowEditRejection.noRecord);
    });

    test('控えの数が合わない (システムが埋めた点) は断る', () {
      final m = newMatch();
      final p = play(m, [5, 8]);
      p.scoreHistory.add(37);
      final o = editThrow(player: p, index: 0, newPoints: 1, match: m);
      expect(o.rejection, ThrowEditRejection.noRecord);
    });
  });

  group('スコア表の長押し (画面)', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupFirebaseCoreMocks();
    setUpAll(() async => Firebase.initializeApp());

    Future<MolkkyMatch> pumpGame(WidgetTester tester, {int start = 0}) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final match = newMatch();
      match.players.first.currentScore = start;
      await tester.pumpWidget(
        MaterialApp(home: GameScreen(match: match, appUserId: 'u1')),
      );
      await tester.pumpAndSettle();
      return match;
    }

    Future<void> tapKey(WidgetTester tester, String label) async {
      await tester.tap(find.text(label).last);
      // ダブルタップ待ちを越える。
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
    }

    testWidgets('1 ターン目の点を長押しで直すと、累計も直り、Undo も正しく戻る', (tester) async {
      final match = await pumpGame(tester);
      final p1 = match.players[0];
      final p2 = match.players[1];
      // 1T: りお 5 / マスラオ 3、2T: りお 8 / (マスラオの番)
      await tapKey(tester, '5');
      await tapKey(tester, '3');
      await tapKey(tester, '8');
      expect(p1.currentScore, 13);

      await tester.longPress(
        find.byKey(const ValueKey<String>('score-cell-p1-1')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('throw-edit-current')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey<String>('throw-edit-10')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expect(p1.scoreHistory, <int>[10, 8]);
      expect(p1.currentScore, 18);
      expect(p1.matchScoreHistory, <int>[10, 8]);
      expect(match.currentSetRecord.turns.first.scores['p1'], 10);
      expect(p2.currentScore, 3, reason: '他の人は変わらない');

      // Undo で直前 (りおの 2 投目 8) を戻すと、訂正後の 1 投目 (10) が残る。
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pumpAndSettle();
      expect(p1.scoreHistory, <int>[10]);
      expect(p1.currentScore, 10);
    });

    testWidgets('もう一度押すと◯が付く', (tester) async {
      final match = await pumpGame(tester);
      await tapKey(tester, '5');
      await tapKey(tester, '3');
      await tester.longPress(
        find.byKey(const ValueKey<String>('score-cell-p1-1')),
      );
      await tester.pumpAndSettle();
      final key = find.byKey(const ValueKey<String>('throw-edit-7'));
      await tester.tap(key);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(key);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(match.players[0].scoreHistory, <int>[7]);
      expect(match.currentSetRecord.turns.first.scores['p1'], 7);
      expect(match.currentSetRecord.turns.first.scoreAnnotations['p1'], 1);
    });

    testWidgets('長押し+上フリックで□が付く', (tester) async {
      final match = await pumpGame(tester);
      await tapKey(tester, '5');
      await tapKey(tester, '3');
      await tester.longPress(
        find.byKey(const ValueKey<String>('score-cell-p1-1')),
      );
      await tester.pumpAndSettle();
      final g = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey<String>('throw-edit-4'))),
      );
      await tester.pump(const Duration(milliseconds: 700));
      await g.moveBy(const Offset(0, -20));
      await tester.pump();
      await g.moveBy(const Offset(0, -30));
      await tester.pump();
      await g.up();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(match.players[0].scoreHistory, <int>[4]);
      expect(match.currentSetRecord.turns.first.scoreAnnotations['p1'], 2);
    });

    testWidgets('印の付いた点をミスに直すと印も消える', (tester) async {
      final match = await pumpGame(tester);
      await tapKey(tester, '5');
      await tapKey(tester, '3');
      match.currentSetRecord.turns.first.scoreAnnotations['p1'] = 1;
      await tester.longPress(
        find.byKey(const ValueKey<String>('score-cell-p1-1')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('0(fault)').last);
      await tester.pumpAndSettle();
      expect(match.players[0].scoreHistory, <int>[0]);
      expect(match.players[0].consecutiveMisses, 1);
      expect(
        match.currentSetRecord.turns.first.scoreAnnotations.containsKey('p1'),
        isFalse,
      );
    });

    testWidgets('進行中のターンの点も直せる (ターンを閉じると記録に入る)', (tester) async {
      final match = await pumpGame(tester);
      await tapKey(tester, '5');
      await tester.longPress(
        find.byKey(const ValueKey<String>('score-cell-p1-1')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('throw-edit-9')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(match.players[0].currentScore, 9);
      await tapKey(tester, '3');
      expect(match.currentSetRecord.turns.first.scores['p1'], 9);
      expect(match.currentSetRecord.turns.first.scores['p2'], 3);
    });

    testWidgets('0 を長押し+上フリックで 37 点ルールに直せる', (tester) async {
      final match = await pumpGame(tester, start: 38);
      await tapKey(tester, '2'); // 40
      await tapKey(tester, '3');
      await tester.longPress(
        find.byKey(const ValueKey<String>('score-cell-p1-1')),
      );
      await tester.pumpAndSettle();
      final g = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey<String>('throw-edit-0'))),
      );
      await tester.pump(const Duration(milliseconds: 700));
      await g.moveBy(const Offset(0, -15));
      await tester.pump();
      await g.moveBy(const Offset(0, -25));
      await tester.pump();
      await g.up();
      await tester.pumpAndSettle();
      final p1 = match.players[0];
      expect(p1.scoreHistory, <int>[0]);
      expect(p1.currentScore, 25);
      expect(p1.consecutiveMisses, 1);
    });

    testWidgets('ダイアログ中のキー入力 (Backspace・数字) は無視する', (tester) async {
      final match = await pumpGame(tester);
      await tapKey(tester, '5');
      await tapKey(tester, '3');
      await tester.longPress(
        find.byKey(const ValueKey<String>('score-cell-p1-1')),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit7);
      await tester.pump(const Duration(milliseconds: 1500));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(match.players[0].scoreHistory, <int>[5]);
      expect(match.players[1].scoreHistory, <int>[3]);
    });

    testWidgets('キャンセルなら何も変わらない', (tester) async {
      final match = await pumpGame(tester);
      await tapKey(tester, '5');
      await tester.longPress(
        find.byKey(const ValueKey<String>('score-cell-p1-1')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('キャンセル'));
      await tester.pumpAndSettle();
      expect(match.players[0].scoreHistory, <int>[5]);
      expect(match.players[0].currentScore, 5);
    });
  });
}
