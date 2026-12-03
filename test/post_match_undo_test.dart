import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_molkky_score/logic/post_match_undo.dart';
import 'package:simple_molkky_score/models/game_models.dart';

/// 試合終了時のフローを再現するヘルパー。
/// 実際のコード（main.dart）で起きていることをテスト用に再現する:
///   1. 勝者の setsWon を +1
///   2. 勝利ターンを currentSetRecord に追加
///   3. finalizeCurrentSetIfNeeded() を呼ぶ（completedSets と setFinalScores 更新）
void _simulateMatchEnd(
  MolkkyMatch match, {
  required Player? winner,
  required TurnRecord lastTurn,
}) {
  if (winner != null) winner.setsWon++;
  match.currentSetRecord.turns.add(lastTurn);
  match.finalizeCurrentSetIfNeeded();
}

void main() {
  group('PostMatchSnapshot + applyPostMatchUndo', () {
    late Player alice;
    late Player bob;
    late MolkkyMatch match;

    setUp(() {
      alice = Player(id: 'a', name: 'Alice', initialOrder: 0);
      bob = Player(id: 'b', name: 'Bob', initialOrder: 1);
      match = MolkkyMatch(
        players: [alice, bob],
        limit: 1, // 1セット先取（即試合終了）
        type: MatchType.fixedSets,
      );
    });

    test('1セット先取: 勝者のsetsWonと最終セットが正しく巻き戻される', () {
      // Alice が最終ターンで勝利する直前の状態
      alice.currentScore = 50;
      alice.scoreHistory.addAll([12, 12, 12, 12, 2]);
      alice.scoreSnapshot.addAll([0, 12, 24, 36, 48]);
      alice.matchScoreHistory.addAll([12, 12, 12, 12, 2]);
      bob.currentScore = 30;
      bob.scoreHistory.addAll([10, 10, 10]);
      bob.scoreSnapshot.addAll([0, 10, 20]);
      bob.matchScoreHistory.addAll([10, 10, 10]);

      // 試合終了処理を再現
      _simulateMatchEnd(
        match,
        winner: alice,
        lastTurn: TurnRecord(5, {alice.id: 2}),
      );

      // 終了処理後の確認
      expect(alice.setsWon, 1, reason: '試合終了で setsWon が +1 されている');
      expect(alice.setFinalScores, [
        50,
      ], reason: 'finalize で setFinalScores が追加されている');
      expect(bob.setFinalScores, [30]);
      expect(match.completedSets.length, 1);

      // 試合終了直前の状態をスナップショット（setWinner=alice）
      final snap = PostMatchSnapshot.capture(
        match: match,
        currentTurnInSet: 5,
        setWinner: alice,
      );

      // Undo を適用
      final result = applyPostMatchUndo(match, snap);

      // setsWon が 0 に戻ること（バグ報告: 増え続ける不具合の修正）
      expect(alice.setsWon, 0, reason: 'setsWonが+1分巻き戻されるべき');
      expect(bob.setsWon, 0);

      // setFinalScores が空に戻ること（重複追加を防ぐ）
      expect(alice.setFinalScores, isEmpty);
      expect(bob.setFinalScores, isEmpty);

      // completedSets から最終セットが除去されること
      expect(match.completedSets, isEmpty);

      // 勝利ターンが取り消されて、Aliceのスコアが直前に戻ること
      expect(alice.currentScore, 48, reason: '勝利投擲(+2)が取り消されて48に戻る');
      expect(alice.scoreHistory, [12, 12, 12, 12]);

      // currentTurnInSet と currentPlayerIndex が勝利ターン開始位置
      expect(result.currentTurnInSet, 5);
      expect(result.currentPlayerIndex, 0);
    });

    test('引き分け終了時はsetsWon変化なし、setFinalScoresは巻き戻し', () {
      // 引き分けに至る直前の状態
      alice.currentScore = 25;
      alice.scoreHistory.addAll([12, 13]);
      alice.scoreSnapshot.addAll([0, 12]);
      alice.matchScoreHistory.addAll([12, 13]);
      bob.currentScore = 25;
      bob.scoreHistory.addAll([10, 15]);
      bob.scoreSnapshot.addAll([0, 10]);
      bob.matchScoreHistory.addAll([10, 15]);

      // 引き分け処理（winner=null、最終ターン追加、finalize）
      _simulateMatchEnd(
        match,
        winner: null,
        lastTurn: TurnRecord(2, {alice.id: 13, bob.id: 15}),
      );

      // 引き分けスナップショット
      final snap = PostMatchSnapshot.capture(match: match, currentTurnInSet: 2);

      final result = applyPostMatchUndo(match, snap);

      // setsWon は変化なし
      expect(alice.setsWon, 0);
      expect(bob.setsWon, 0);

      // setFinalScores が空に戻る
      expect(alice.setFinalScores, isEmpty);
      expect(bob.setFinalScores, isEmpty);

      // 勝利ターン投擲が取り消されて、スコアが直前に戻る
      expect(alice.currentScore, 12);
      expect(bob.currentScore, 10);

      expect(result.currentTurnInSet, 2);
      expect(result.currentPlayerIndex, 0);
    });

    test('複数セット試合: 2セット先取で2セット目に勝利→過去セットは保持', () {
      final m = MolkkyMatch(
        players: [alice, bob],
        limit: 2,
        type: MatchType.fixedSets,
      );

      // 1セット目は alice 勝利済み（completedSets / setFinalScores に保存済み）
      final pastSet = SetRecord(1, alice.id, [alice.id, bob.id]);
      pastSet.turns.add(TurnRecord(4, {alice.id: 14, bob.id: 8}));
      pastSet.finalCumulativeScores[alice.id] = 50;
      pastSet.finalCumulativeScores[bob.id] = 40;
      m.completedSets.add(pastSet);
      alice.setFinalScores.add(50);
      bob.setFinalScores.add(40);
      alice.setsWon = 1;

      // 2セット目: alice が再度勝利する直前
      m.currentSetIndex = 2;
      m.currentSetRecord = SetRecord(2, alice.id, [alice.id, bob.id]);
      alice.currentScore = 50;
      alice.scoreHistory.addAll([12, 12, 12, 14]);
      alice.scoreSnapshot.addAll([0, 12, 24, 36]);
      bob.currentScore = 18;
      bob.scoreHistory.addAll([8, 10]);
      bob.scoreSnapshot.addAll([0, 8]);

      // 2セット目終了処理
      _simulateMatchEnd(
        m,
        winner: alice,
        lastTurn: TurnRecord(4, {alice.id: 14}),
      );

      // 試合終了後の状態確認
      expect(alice.setsWon, 2);
      expect(alice.setFinalScores, [50, 50]);
      expect(bob.setFinalScores, [40, 18]);
      expect(m.completedSets.length, 2);

      // スナップショット & Undo
      final snap = PostMatchSnapshot.capture(
        match: m,
        currentTurnInSet: 4,
        setWinner: alice,
      );
      applyPostMatchUndo(m, snap);

      // alice.setsWon が 2 → 1 に戻る（過去セット分は残る）
      expect(alice.setsWon, 1);
      // setFinalScores も最新セット分が取り消される（過去セット分は残る）
      expect(alice.setFinalScores, [50]);
      expect(bob.setFinalScores, [40]);
      // completedSets から2セット目分のみ除去
      expect(m.completedSets.length, 1);
      expect(m.completedSets.first.setNumber, 1);
      // 勝利ターンが取り消されて、Aliceのスコアが直前に戻る
      expect(alice.currentScore, 36);
    });

    test('Bob勝利時はBobのsetsWonのみ-1される', () {
      bob.currentScore = 50;
      bob.scoreHistory.addAll([12, 12, 12, 12, 2]);
      bob.scoreSnapshot.addAll([0, 12, 24, 36, 48]);
      bob.matchScoreHistory.addAll([12, 12, 12, 12, 2]);
      alice.currentScore = 40;
      alice.scoreHistory.addAll([12, 12, 12, 4]);
      alice.scoreSnapshot.addAll([0, 12, 24, 36]);
      alice.matchScoreHistory.addAll([12, 12, 12, 4]);

      _simulateMatchEnd(
        match,
        winner: bob,
        lastTurn: TurnRecord(5, {bob.id: 2, alice.id: 4}),
      );

      final snap = PostMatchSnapshot.capture(
        match: match,
        currentTurnInSet: 5,
        setWinner: bob,
      );
      applyPostMatchUndo(match, snap);

      // Bob は setsWon が 0 に戻る、Alice は変化なし
      expect(bob.setsWon, 0);
      expect(alice.setsWon, 0);
      // Bob のスコアは勝利投擲(+2)を取り消し
      expect(bob.currentScore, 48);
      // Alice のスコアも投擲(+4)を取り消し
      expect(alice.currentScore, 36);
      // setFinalScores は両方空に
      expect(alice.setFinalScores, isEmpty);
      expect(bob.setFinalScores, isEmpty);
    });

    test('**3 ミスで決着した試合を戻すと、失格が解けて入力できる**', () {
      // ユーザ報告 2026-12-03:
      // 「3 ミスで試合が決着した後、それが間違いで戻したとします。
      //   3 ミスした選手が無効のままになっていて入力できなくなる」
      //
      // 原因: 決着時のスナップショットは**失格した後**の状態なので、
      // 投擲を取り消すところでミス回数と失格を戻さないと失格が残る。
      // 自動計算の枝では戻していたのに、手で投げた枝だけ抜けていた。
      alice.currentScore = 30;
      alice.scoreHistory.addAll([10, 10, 10]);
      alice.scoreSnapshot.addAll([0, 10, 20]);
      alice.missSnapshot.addAll([0, 0, 0]);
      alice.matchScoreHistory.addAll([10, 10, 10]);

      // Bob が 3 回続けてミスして失格 → 決着
      bob.currentScore = 20;
      bob.scoreHistory.addAll([20, 0, 0, 0]);
      bob.scoreSnapshot.addAll([0, 20, 20, 20]);
      bob.missSnapshot.addAll([0, 0, 1, 2]); // 3 投目の前は 2 回
      bob.matchScoreHistory.addAll([20, 0, 0, 0]);
      bob.consecutiveMisses = 3;
      bob.isDisqualified = true;

      _simulateMatchEnd(
        match,
        winner: alice,
        lastTurn: TurnRecord(4, {alice.id: 10, bob.id: 0}),
      );
      final snap = PostMatchSnapshot.capture(
        match: match,
        currentTurnInSet: 4,
        setWinner: alice,
      );

      applyPostMatchUndo(match, snap);

      expect(bob.isDisqualified, isFalse, reason: '失格が解けていない = 入力できない');
      expect(bob.consecutiveMisses, 2, reason: '3 投目の前の値に戻るべき');
    });

    test('**チーム戦: 決着を戻すと投げる人の位置も戻る**', () {
      // 投げ順が戻らないと、戻したあと別の人が投げることになる。
      bob.members = const [
        TeamMember(id: 'b-0', name: 'A'),
        TeamMember(id: 'b-1', name: 'B'),
      ];
      bob.scoreHistory.addAll([5, 5]);
      bob.scoreSnapshot.addAll([0, 5]);
      bob.missSnapshot.addAll([0, 0]);
      bob.throwerSnapshot.addAll([0, 1]);
      bob.throwerIndex = 0; // 2 投して一周した
      bob.currentScore = 10;
      bob.matchScoreHistory.addAll([5, 5]);
      alice.currentScore = 50;
      alice.scoreHistory.add(50);
      alice.scoreSnapshot.add(0);
      alice.missSnapshot.add(0);
      alice.matchScoreHistory.add(50);

      _simulateMatchEnd(
        match,
        winner: alice,
        lastTurn: TurnRecord(
          2,
          {alice.id: 50, bob.id: 5},
          throwerIds: {bob.id: 'b-1'},
        ),
      );
      applyPostMatchUndo(
        match,
        PostMatchSnapshot.capture(
          match: match,
          currentTurnInSet: 2,
          setWinner: alice,
        ),
      );

      expect(bob.currentThrower!.name, 'B', reason: '2 投目を投げた人に戻るべき');
      expect(bob.throwerSnapshot, [0]);
    });

    test('2 ミスまでなら戻しても失格にならない', () {
      bob.scoreHistory.addAll([0, 0]);
      bob.scoreSnapshot.addAll([0, 0]);
      bob.missSnapshot.addAll([0, 1]);
      bob.matchScoreHistory.addAll([0, 0]);
      bob.consecutiveMisses = 2;
      alice.currentScore = 50;
      alice.scoreHistory.add(50);
      alice.scoreSnapshot.add(0);
      alice.missSnapshot.add(0);
      alice.matchScoreHistory.add(50);

      _simulateMatchEnd(
        match,
        winner: alice,
        lastTurn: TurnRecord(2, {alice.id: 50, bob.id: 0}),
      );
      applyPostMatchUndo(
        match,
        PostMatchSnapshot.capture(
          match: match,
          currentTurnInSet: 2,
          setWinner: alice,
        ),
      );
      expect(bob.isDisqualified, isFalse);
      expect(bob.consecutiveMisses, 1);
    });
  });

  // ───────────────────────────────────────────────────────────
  // **本番で動くのはこのファイルではない。**
  //
  // main.dart の _undoToPreviousSet が同じ処理を**自前で持っている**
  // (applyPostMatchUndo は import されていない)。つまり上のテストを
  // いくら通しても、利用者が踏む経路は守れていない。
  //
  // 実際このズレのせいで「3 ミスで決着 → 戻す → 失格のままで入力
  // できない」が残っていた (ユーザ報告 2026-12-03)。両方直したので、
  // **片方だけ戻ってしまわないよう main.dart の中身も見る。**
  //
  // 本筋は main.dart から applyPostMatchUndo を呼ぶように寄せることだが、
  // 影響範囲が大きいので、まずはここで食い違いを検出する。
  // ───────────────────────────────────────────────────────────
  group('main.dart 側のコピー', () {
    String mainDart() => File('lib/main.dart').readAsStringSync();

    test('**決着後の巻き戻しでミス回数と失格を戻している**', () {
      final src = mainDart();
      final i = src.indexOf('void _undoToPreviousSet()');
      expect(i, greaterThan(0), reason: '_undoToPreviousSet が見つからない');
      // 関数の中だけを見る (次の "\n  void " まで)。
      final end = src.indexOf('\n  void ', i + 10);
      final body = src.substring(i, end > 0 ? end : src.length);
      expect(
        body.contains('p.missSnapshot.removeLast()'),
        isTrue,
        reason: 'ミス回数を戻していない → 3 ミスした人が失格のままになる',
      );
      expect(
        body.contains('p.isDisqualified = p.consecutiveMisses >='),
        isTrue,
        reason: '失格を計算し直していない',
      );
    });
  });
}
