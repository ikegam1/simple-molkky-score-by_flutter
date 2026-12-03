// 結果カードに個人別が出るかのテスト。
//
// **個人戦のときは出さない。** 出すと、1 人 1 行の同じ内容が
// 2 つ並ぶだけになる。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_molkky_score/models/game_models.dart';
import 'package:simple_molkky_score/widgets/match_result_card.dart';

Player team(String id, List<String> names) {
  final p = Player(id: id, name: id, initialOrder: 0);
  p.members = [
    for (var i = 0; i < names.length; i++)
      TeamMember(id: '$id-m$i', name: names[i]),
  ];
  return p;
}

SetRecord setWith(List<TurnRecord> turns) {
  final s = SetRecord(1, 't1', const ['t1']);
  s.turns.addAll(turns);
  return s;
}

Future<void> pumpCard(
  WidgetTester tester, {
  required List<Player> players,
  required List<SetRecord> sets,
}) async {
  tester.view.physicalSize = const Size(500, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: SingleChildScrollView(
        child: MatchResultCard(
          players: players,
          sets: sets,
          isMatchDraw: false,
          winnerName: 'チーム1',
          matchTypeName: '1セット',
          playedAt: DateTime(2026, 12, 3),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('**チーム戦では個人別が出る**', (tester) async {
    final t = team('t1', ['たけし', 'マスラオ']);
    await pumpCard(
      tester,
      players: [t],
      sets: [
        setWith([
          TurnRecord(1, {'t1': 12}, throwerIds: {'t1': 't1-m0'}),
          TurnRecord(2, {'t1': 0}, throwerIds: {'t1': 't1-m1'}),
        ]),
      ],
    );
    expect(find.text('個人別'), findsOneWidget);
    expect(find.text('たけし'), findsWidgets);
    expect(find.text('マスラオ'), findsWidgets);
  });

  testWidgets('**個人戦では出さない**', (tester) async {
    final p = Player(id: 'p1', name: 'X', initialOrder: 0);
    await pumpCard(tester, players: [p], sets: [setWith(const [])]);
    expect(find.text('個人別'), findsNothing);
  });

  testWidgets('**投げていない人は「—」で出る**', (tester) async {
    final t = team('t1', ['たけし', 'マスラオ']);
    await pumpCard(
      tester,
      players: [t],
      sets: [
        setWith([
          TurnRecord(1, {'t1': 6}, throwerIds: {'t1': 't1-m0'}),
        ]),
      ],
    );
    // マスラオは 0 投 → 平均とミス率が「—」。
    expect(find.text('—'), findsNWidgets(2));
  });
}
