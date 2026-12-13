import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_molkky_score/logic/remote_input.dart';

void main() {
  const host = RemoteHostState(
    setIndex: 1,
    turn: 3,
    playerIndex: 2,
    throwerId: null,
    isSetFinished: false,
    isEnded: false,
    waitingSecondDigit: false,
    seq: 5,
  );

  RemoteCommand cmd({
    RemoteCommandType type = RemoteCommandType.score,
    int value = 7,
    int set = 1,
    int turn = 3,
    int player = 2,
    String? thrower,
    int seq = 5,
    String? session,
  }) => RemoteCommand(
    type: type,
    value: value,
    expectedSet: set,
    expectedTurn: turn,
    expectedPlayerIndex: player,
    expectedThrowerId: thrower,
    expectedSeq: seq,
    expectedSession: session,
  );

  RemoteHostState withHost({
    int setIndex = 1,
    int turn = 3,
    int playerIndex = 2,
    String? throwerId,
    bool isSetFinished = false,
    bool isEnded = false,
    bool waitingSecondDigit = false,
    int seq = 5,
    bool hostDialogOpen = false,
    String? session,
    bool tokenReused = false,
  }) => RemoteHostState(
    setIndex: setIndex,
    turn: turn,
    playerIndex: playerIndex,
    throwerId: throwerId,
    isSetFinished: isSetFinished,
    isEnded: isEnded,
    waitingSecondDigit: waitingSecondDigit,
    seq: seq,
    hostDialogOpen: hostDialogOpen,
    session: session,
    tokenReused: tokenReused,
  );

  group('入れるか捨てるか', () {
    test('見ていた状態と同じなら点数を入れる', () {
      expect(decideRemoteCommand(cmd(), host), RemoteDecision.applyScore);
      expect(
        decideRemoteCommand(cmd(value: 0), host),
        RemoteDecision.applyScore,
        reason: 'ミス (0) も点数として入れる',
      );
    });

    test('**2 台で同時に押すと、先に届いた方だけ入る**', () {
      // 1 件目が入ると親機の番が進む。2 件目は古い状態を見て押したもの。
      expect(decideRemoteCommand(cmd(), host), RemoteDecision.applyScore);
      final after = withHost(playerIndex: 3, seq: 6);
      expect(decideRemoteCommand(cmd(value: 5), after), RemoteDecision.stale);
    });

    test('**2 台で同時に取り消しても、1 投ぶんしか消えない**', () {
      final undo = cmd(type: RemoteCommandType.undo, value: 0);
      expect(decideRemoteCommand(undo, host), RemoteDecision.applyUndo);
      // 1 件目の取り消しで親機は 1 つ前の番に戻る。
      final after = withHost(playerIndex: 1, seq: 6);
      expect(decideRemoteCommand(undo, after), RemoteDecision.stale);
    });

    test('**取り消しで状態が戻っても、取り消す前に押された入力は入らない**', () {
      // 親機: 7 点が入って番が進む (seq 5→6) → 取り消して元の番に戻る
      // (seq 6→7)。セット・ターン・番は押した時と同じに戻るが、通し番号は
      // 戻らないので、遅れて届いた古い入力は捨てられる (codex 指摘)。
      final backToSameTurn = withHost(seq: 7);
      expect(decideRemoteCommand(cmd(), backToSameTurn), RemoteDecision.stale);
    });

    test('**親機でダイアログが開いている間は受けない** (投げ順の変更など)', () {
      expect(
        decideRemoteCommand(cmd(), withHost(hostDialogOpen: true)),
        RemoteDecision.busy,
      );
    });

    test('セット・ターン・番のどれかが違えば捨てる', () {
      expect(decideRemoteCommand(cmd(set: 2), host), RemoteDecision.stale);
      expect(decideRemoteCommand(cmd(turn: 2), host), RemoteDecision.stale);
      expect(decideRemoteCommand(cmd(player: 0), host), RemoteDecision.stale);
    });

    test('チーム戦では投げるメンバーまで合わせる', () {
      final team = withHost(throwerId: 'm2');
      expect(
        decideRemoteCommand(cmd(thrower: 'm2'), team),
        RemoteDecision.applyScore,
      );
      expect(
        decideRemoteCommand(cmd(thrower: 'm1'), team),
        RemoteDecision.stale,
      );
    });

    test('セットの確定待ち・試合終了の間は受けない', () {
      expect(
        decideRemoteCommand(cmd(), withHost(isSetFinished: true)),
        RemoteDecision.busy,
      );
      expect(
        decideRemoteCommand(cmd(), withHost(isEnded: true)),
        RemoteDecision.busy,
      );
    });

    test('**親機で「1」を押して 2 桁目を待っている間は受けない**', () {
      // 入れると、親機で打っている途中の 1 が黙って消える。
      final waiting = withHost(waitingSecondDigit: true);
      expect(decideRemoteCommand(cmd(), waiting), RemoteDecision.busy);
      expect(
        decideRemoteCommand(cmd(type: RemoteCommandType.undo), waiting),
        RemoteDecision.busy,
      );
    });

    test('**セット最初の投擲の前の取り消しは受けない** (親機にダイアログを出させない)', () {
      final first = withHost(turn: 1, playerIndex: 0);
      expect(
        decideRemoteCommand(
          cmd(type: RemoteCommandType.undo, turn: 1, player: 0),
          first,
        ),
        RemoteDecision.nothingToUndo,
      );
    });
  });

  group('届いたデータの読み取り', () {
    test('書いたものが読める', () {
      final c = cmd(thrower: 'm1');
      final back = RemoteCommand.fromMap(c.toMap())!;
      expect(back.type, c.type);
      expect(back.value, c.value);
      expect(back.expectedSet, c.expectedSet);
      expect(back.expectedTurn, c.expectedTurn);
      expect(back.expectedPlayerIndex, c.expectedPlayerIndex);
      expect(back.expectedThrowerId, 'm1');
      expect(back.expectedSeq, 5);
    });

    test('おかしなものは捨てる', () {
      final ok = cmd().toMap();
      expect(RemoteCommand.fromMap({...ok, 'type': 'hack'}), isNull);
      expect(RemoteCommand.fromMap({...ok, 'value': 13}), isNull);
      expect(RemoteCommand.fromMap({...ok, 'value': -1}), isNull);
      expect(RemoteCommand.fromMap({...ok, 'value': '7'}), isNull);
      expect(RemoteCommand.fromMap({...ok, 'expectedTurn': null}), isNull);
      expect(RemoteCommand.fromMap({...ok, 'expectedThrowerId': 3}), isNull);
      expect(RemoteCommand.fromMap({...ok}..remove('expectedSeq')), isNull);
    });
  });

  group('入力用 URL', () {
    test('合言葉は推測されにくい長さで、毎回違う', () {
      final a = generateRemoteToken(Random(1));
      final b = generateRemoteToken(Random(2));
      expect(a.length, kRemoteTokenLength);
      expect(a, isNot(b));
      expect(RegExp(r'^[A-Za-z0-9]+$').hasMatch(a), isTrue);
    });

    test('URL から合言葉を取り出せる', () {
      final t = generateRemoteToken(Random(3));
      final url = remoteInputUrl(t);
      expect(url, endsWith('#/remote/$t'));
      expect(parseRemoteToken('/remote/$t'), t);
      expect(parseRemoteToken('remote/$t/'), t);
    });

    test('**OBS 用のライブ表示 URL は入力用として扱わない**', () {
      expect(parseRemoteToken('/live/abcd2345'), isNull);
      expect(parseRemoteToken('/remote/short'), isNull);
      expect(parseRemoteToken(''), isNull);
    });
  });

  group('投擲の印 (長押し+フリック)', () {
    test('向きで決まる (親機と同じ)', () {
      expect(annotationFromFlick(0, -40), 2);
      expect(annotationFromFlick(0, 40), 1);
      expect(annotationFromFlick(-40, 0), 3);
      expect(annotationFromFlick(40, 0), 4);
      expect(annotationFromFlick(5, 5), 0, reason: '少ししか動かしていない');
    });

    test('印を送って読み戻せる。古い子機ページ (印なし) も読める', () {
      final c = RemoteCommand(
        type: RemoteCommandType.score,
        value: 7,
        expectedSet: 1,
        expectedTurn: 3,
        expectedPlayerIndex: 2,
        expectedSeq: 5,
        annotation: 2,
      );
      expect(RemoteCommand.fromMap(c.toMap())!.annotation, 2);
      final old = c.toMap()..remove('annotation');
      expect(RemoteCommand.fromMap(old)!.annotation, 0);
      expect(RemoteCommand.fromMap({...c.toMap(), 'annotation': 5}), isNull);
    });

    test('ミスと取り消しに印は付かない', () {
      final miss = RemoteCommand(
        type: RemoteCommandType.score,
        value: 0,
        expectedSet: 1,
        expectedTurn: 1,
        expectedPlayerIndex: 0,
        expectedSeq: 0,
        annotation: 3,
      );
      expect(RemoteCommand.fromMap(miss.toMap())!.annotation, 0);
    });
  });

  group('同じ入力用 URL を次の試合に付け替える', () {
    test('**前の回に押した入力は、新しい回に入らない**', () {
      // 新しい試合は通し番号が 0 から。中断した試合の再開は liveId も同じ。
      // 番号・セット・番がたまたま合っても、回が違えば捨てる。
      final h = withHost(session: 'NEW', tokenReused: true);
      expect(decideRemoteCommand(cmd(session: 'OLD'), h), RemoteDecision.stale);
      expect(
        decideRemoteCommand(cmd(session: 'NEW'), h),
        RemoteDecision.applyScore,
      );
    });

    test('付け替えたあとは、どの回か分からない入力 (古い子機ページ) を入れない', () {
      expect(
        decideRemoteCommand(cmd(), withHost(session: 'NEW', tokenReused: true)),
        RemoteDecision.stale,
      );
      expect(
        decideRemoteCommand(cmd(), withHost(session: 'NEW')),
        RemoteDecision.applyScore,
        reason: '付け替えていなければ今までどおり',
      );
    });

    test('expectedSession を送り・読み取る', () {
      final m = cmd(session: 'S1').toMap();
      expect(m['expectedSession'], 'S1');
      expect(RemoteCommand.fromMap(m)!.expectedSession, 'S1');
      expect(cmd().toMap().containsKey('expectedSession'), isFalse);
      expect(RemoteCommand.fromMap({...m, 'expectedSession': 5}), isNull);
    });

    test('回の ID は毎回違う', () {
      expect(generateRemoteSession(), isNot(generateRemoteSession()));
      expect(generateRemoteSession(), hasLength(12));
    });

    test('**離れてから 3 分以内・期限内なら使い回す**', () {
      final t0 = DateTime(2026, 12, 13, 10);
      RemoteTokenCarry carry({DateTime? expires}) => RemoteTokenCarry(
        token: 'T',
        expiresAt: expires ?? t0.add(const Duration(hours: 24)),
        releasedAt: t0,
      );
      expect(carry().canReuse(t0.add(const Duration(minutes: 3))), isTrue);
      expect(
        carry().canReuse(t0.add(const Duration(minutes: 3, seconds: 1))),
        isFalse,
      );
      expect(
        carry(
          expires: t0.add(const Duration(minutes: 1)),
        ).canReuse(t0.add(const Duration(minutes: 2))),
        isFalse,
        reason: 'URL の期限が切れていたら使わない',
      );
    });

    test('控えは 1 回しか取り出せない', () {
      final t0 = DateTime(2026, 12, 13, 10);
      RemoteTokenCarry.pending = RemoteTokenCarry(
        token: 'T',
        expiresAt: t0.add(const Duration(hours: 1)),
        releasedAt: t0,
      );
      expect(RemoteTokenCarry.take(t0)?.token, 'T');
      expect(RemoteTokenCarry.take(t0), isNull);
      RemoteTokenCarry.pending = RemoteTokenCarry(
        token: 'T',
        expiresAt: t0.add(const Duration(hours: 1)),
        releasedAt: t0,
      );
      expect(RemoteTokenCarry.take(t0.add(const Duration(minutes: 4))), isNull);
      expect(RemoteTokenCarry.pending, isNull, reason: '古い控えは捨てる');
    });
  });
}
