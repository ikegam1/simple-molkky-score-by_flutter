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
    final undo = src.substring(src.indexOf('  bool _undo() {'));
    expect(undo.substring(0, 1600), contains('_inputSeq++'));
  });

  test('**OBS 用のライブ表示ページはボタンを持たない** (入力用は別ページ)', () {
    final src = File('lib/pages/live_display_page.dart').readAsStringSync();
    expect(src, isNot(contains('RemoteCommand')));
    expect(src, isNot(contains('sendCommand')));
    final main = File('lib/main.dart').readAsStringSync();
    expect(main, contains('token: _remoteTokenFromUrl!,'));
    expect(main, contains('home: LiveDisplayPage(liveId: _liveIdFromUrl!)'));
  });

  test('**試合画面を離れたら URL を控え、次の試合画面で付け替える** (つなぎ)', () {
    final src = File('lib/main.dart').readAsStringSync();
    final dispose = src.substring(
      src.indexOf('  void dispose() {\n    _remoteSub?.cancel();'),
    );
    expect(
      dispose.substring(0, 1200),
      contains('_remoteService.release(token)'),
    );
    expect(
      dispose.substring(0, 1200),
      contains('RemoteTokenCarry.pending = RemoteTokenCarry('),
    );
    expect(src, contains('RemoteTokenCarry.take(DateTime.now())'));
    final reattach = src.substring(
      src.indexOf('Future<void> _reattachRemote('),
    );
    final body = reattach.substring(0, 2000);
    // 止める書き込みを待つ → 残りを消す → 付け替える、の順。
    final a = body.indexOf('await carry.release');
    final b = body.indexOf('clearCommands(carry.token)');
    final c = body.indexOf('_remoteService.reattach(');
    final d = body.indexOf('.watchCommands(carry.token)');
    expect(a, greaterThan(0));
    expect(b, greaterThan(a));
    expect(c, greaterThan(b));
    expect(d, greaterThan(c));
    expect(body, contains('_remoteTokenReused = true'));
    expect(body, contains('generateRemoteSession()'));
    // 付け替えの途中で閉じたら、付け替えが終わってから止める。
    expect(dispose.substring(0, 2000), contains('_reattachFuture'));
    // 親機の判定に、いまの試合と付け替えの有無を渡す。
    final host = src.substring(
      src.indexOf('RemoteHostState _remoteHostState()'),
    );
    expect(host.substring(0, 1500), contains('session: _remoteSession'));
    expect(
      host.substring(0, 1500),
      contains('tokenReused: _remoteTokenReused'),
    );
  });

  test('**ライブ表示の ID は 1 か所 (_ensureLiveId) からだけ発行する**', () {
    final src = File('lib/main.dart').readAsStringSync();
    // 定義 1 回 + _ensureLiveId からの呼び出し 1 回だけ。
    expect('_issueLiveId()'.allMatches(src).length, 2);
    expect(src, contains('_liveIdIssuing ??= _issueLiveId()'));
  });

  test('**子機の入力は入れる前に数える** (入れる処理の中で保存されるため)', () {
    final src = File('lib/main.dart').readAsStringSync();
    final start = src.indexOf('void _onRemoteCommands(');
    final body = src.substring(
      start,
      src.indexOf('Future<void> _onRemoteButtonTap', start),
    );
    final count = body.indexOf('widget.match.countRemoteInput();');
    expect(count, greaterThan(0));
    expect(count, lessThan(body.indexOf('_submitScoreKey(cmd.value')));
  });

  test('試合記録に入力元の数を書く (通常とセルフの 2 か所)', () {
    final src = File('lib/main.dart').readAsStringSync();
    expect(
      RegExp(
        "'remoteInputs': widget.match.remoteInputs",
      ).allMatches(src).length,
      2,
    );
  });

  test('**使ったのが途中経過に入っていなければ書き直す** (2 セット目で初めて使って中断した試合)', () {
    final src = File('lib/main.dart').readAsStringSync();
    final start = src.indexOf('void _syncInputUse(');
    expect(start, greaterThan(0));
    final body = src.substring(
      start,
      src.indexOf('void _saveInterimResult', start),
    );
    // 決着した試合は未完了で上書きしない。
    expect(body, contains('if (widget.match.isMatchOver) return;'));
    expect(body, contains('!_remoteUseSaved'));
    // 書いた中身に使ったことが入っているかを覚える。
    expect(
      src,
      contains("_remoteUseSaved = (data['remoteInputs'] as int? ?? 0) > 0;"),
    );
    final remote = src.substring(
      src.indexOf('void _onRemoteCommands('),
      src.indexOf('Future<void> _onRemoteButtonTap'),
    );
    expect('_syncInputUse();'.allMatches(remote).length, 2);
    // 取り消しは、取り消せたときだけあとから数え、中断データを書き直す。
    final undo = remote.indexOf('if (_undo()) {');
    expect(undo, greaterThan(0));
    expect(
      remote.indexOf('widget.match.countRemoteInput();', undo),
      greaterThan(undo),
    );
    expect(remote, contains('decision = RemoteDecision.nothingToUndo;'));
  });
}
