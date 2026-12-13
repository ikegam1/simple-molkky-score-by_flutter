import 'dart:convert';

import 'package:simple_molkky_score/models/game_models.dart';
import 'package:flutter_test/flutter_test.dart';

/// 試合の入力元の数 (利用状況の統計で使う。ユーザ要望 2026-12-14)。
void main() {
  MolkkyMatch newMatch() => MolkkyMatch(
    players: <Player>[
      Player(id: 'p1', name: 'あ', initialOrder: 0),
      Player(id: 'p2', name: 'い', initialOrder: 1),
    ],
    limit: 1,
    type: MatchType.fixedSets,
  );

  MolkkyMatch roundTrip(Map<String, dynamic> j) =>
      MolkkyMatch.fromJson(jsonDecode(jsonEncode(j)) as Map<String, dynamic>);

  group('入力元の数', () {
    test('新しい試合は 0 から数え、中断・再開で残る', () {
      final m = newMatch();
      expect(m.remoteInputs, 0);
      m.countRemoteInput();
      m.countRemoteInput();
      expect(roundTrip(m.toJson()).remoteInputs, 2);
    });

    test('**古い版で始めた試合は null (数えていない)。数えても null のまま**', () {
      final j = newMatch().toJson()..remove('remoteInputs');
      final back = roundTrip(j);
      expect(back.remoteInputs, isNull);
      back.countRemoteInput();
      expect(back.remoteInputs, isNull);
    });
  });
}
