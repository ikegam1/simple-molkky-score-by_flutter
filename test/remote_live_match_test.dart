import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_molkky_score/models/live_match.dart';

void main() {
  test('**古いアプリが書いた文書も読める** (新しい項目は既定値)', () {
    final old = <String, dynamic>{
      'liveId': 'abcd2345',
      'matchId': 'm1',
      'players': [
        {
          'name': 'A',
          'currentScore': 10,
          'setsWon': 0,
          'recentThrows': [3, 7],
          'isDisqualified': false,
        },
      ],
      'currentPlayerIndex': 0,
      'currentTurnInSet': 2,
      'currentSetIndex': 1,
      'matchTypeIndex': 0,
      'isEnded': false,
      'createdAt': Timestamp.fromDate(DateTime(2026, 12, 11)),
      'expiresAt': Timestamp.fromDate(DateTime(2026, 12, 12)),
    };
    final m = LiveMatch.fromMap(old);
    expect(m.isSetFinished, isFalse);
    expect(m.currentThrowerId, isNull);
    expect(m.ownerUid, isNull);
    expect(m.players.single.consecutiveMisses, 0);
    expect(m.inputSeq, 0);
  });

  test('新しい項目を書いて読み戻せる', () {
    final m = LiveMatch(
      liveId: 'abcd2345',
      matchId: 'm1',
      players: const [
        LivePlayer(
          name: 'A',
          currentScore: 10,
          setsWon: 0,
          recentThrows: [3],
          isDisqualified: false,
          consecutiveMisses: 2,
        ),
      ],
      currentPlayerIndex: 0,
      currentTurnInSet: 2,
      currentSetIndex: 1,
      matchTypeIndex: 0,
      isEnded: false,
      createdAt: DateTime(2026, 12, 11),
      expiresAt: DateTime(2026, 12, 12),
      isSetFinished: true,
      currentThrowerId: 'mem1',
      currentThrowerName: 'たけうち',
      ownerUid: 'uid1',
      inputSeq: 9,
    );
    final back = LiveMatch.fromMap(m.toMap());
    expect(back.isSetFinished, isTrue);
    expect(back.currentThrowerId, 'mem1');
    expect(back.currentThrowerName, 'たけうち');
    expect(back.ownerUid, 'uid1');
    expect(back.inputSeq, 9);
    expect(back.players.single.consecutiveMisses, 2);
  });

  // GameScreen は Firestore を持つので、組み込みはソースで確かめる
  // (他のテストと同じやり方)。
  test('親機は子機の入力を判定してから、手で押したときと同じ処理で入れる', () {
    final src = File('lib/main.dart').readAsStringSync();
    final start = src.indexOf('void _onRemoteCommands(');
    expect(start, greaterThan(0));
    final body = src.substring(
      start,
      src.indexOf('Future<void> _onRemoteButtonTap', start),
    );
    expect(body, contains('decideRemoteCommand(cmd, _remoteHostState())'));
    expect(
      body,
      contains('_submitScoreKey(cmd.value, annotation: cmd.annotation)'),
    );
    expect(body, contains('_undo()'));
    // 処理した入力は消す。二重に処理しない印も付ける。
    expect(body, contains('deleteCommand'));
    expect(body, contains('_remoteHandled.add(doc.id)'));
    // 受け付けを止めている間は入れない。
    expect(body, contains('_remoteEnabled'));
    // 入れたか捨てたかを子機に返す。
    expect(body, contains('.ack(token, doc.id, applied: applied)'));
  });

  test('**投擲と取り消しのたびに通し番号を進める**', () {
    final src = File('lib/main.dart').readAsStringSync();
    final submit = src.substring(src.indexOf('void _submitThrow({'));
    expect(submit.substring(0, 400), contains('_inputSeq++'));
    final undo = src.substring(src.indexOf('  void _undo() {'));
    expect(undo.substring(0, 1200), contains('_inputSeq++'));
  });

  test('**OBS 用のライブ表示ページはボタンを持たない** (入力用は別ページ)', () {
    final src = File('lib/pages/live_display_page.dart').readAsStringSync();
    expect(src, isNot(contains('RemoteCommand')));
    expect(src, isNot(contains('sendCommand')));
    final main = File('lib/main.dart').readAsStringSync();
    expect(main, contains('home: RemotePadPage(token: _remoteTokenFromUrl!)'));
    expect(main, contains('home: LiveDisplayPage(liveId: _liveIdFromUrl!)'));
  });
}
