import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_molkky_score/logic/remote_input.dart';
import 'package:simple_molkky_score/models/live_match.dart';
import 'package:simple_molkky_score/pages/remote_pad_page.dart';
import 'package:simple_molkky_score/services/remote_input_service.dart';
import 'package:simple_molkky_score/ui/app_theme.dart';

/// 別のスマホ (子機) の入力ページ。Firestore の代わりに流れを差し込む。
void main() {
  late StreamController<RemoteTokenInfo?> tokenCtl;
  late StreamController<LiveMatch?> matchCtl;
  late List<RemoteCommand> sent;
  late List<String> watched;

  LiveMatch match({
    int players = 4,
    int turn = 3,
    int current = 1,
    bool isSetFinished = false,
    bool isEnded = false,
    List<int>? scores,
    String liveId = 'live1234',
    List<int> setsWon = const <int>[],
    List<List<int>> recent = const <List<int>>[],
  }) {
    final names = [
      'Alice',
      'Bob',
      'Charlie',
      'Diana',
      'Eve',
      'Frank',
      'Grace',
      'Heidi',
    ];
    return LiveMatch(
      liveId: liveId,
      matchId: 'm1',
      players: <LivePlayer>[
        for (var i = 0; i < players; i++)
          LivePlayer(
            name: names[i],
            currentScore: scores?[i] ?? 10 + i,
            setsWon: i < setsWon.length ? setsWon[i] : 0,
            recentThrows: i < recent.length ? recent[i] : const <int>[],
            isDisqualified: false,
            consecutiveMisses: i == 2 ? 2 : 0,
          ),
      ],
      currentPlayerIndex: current,
      currentTurnInSet: turn,
      currentSetIndex: 1,
      matchTypeIndex: 0,
      isEnded: isEnded,
      createdAt: DateTime(2026, 12, 11),
      expiresAt: DateTime(2099),
      isSetFinished: isSetFinished,
      inputSeq: 12,
    );
  }

  Future<void> pump(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    String? version,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tokenCtl = StreamController<RemoteTokenInfo?>.broadcast();
    matchCtl = StreamController<LiveMatch?>.broadcast();
    sent = <RemoteCommand>[];
    watched = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: RemotePadPage(
          token: 'TOKENtoken234567890ABCDE',
          version: version,
          signIn: () async {},
          watchToken: (_) => tokenCtl.stream,
          watchMatch: (id) {
            watched.add(id);
            return matchCtl.stream;
          },
          newId: (_) => 'cmd${sent.length + 1}',
          send: (_, id, cmd) async {
            sent.add(cmd);
            // 書き込みの完了は返事より遅れることがある (Web の実際)。
            // ここでは完了しないまま (返事だけで判定できることを確かめる)。
            await Completer<void>().future;
          },
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> feed(
    WidgetTester tester, {
    bool enabled = true,
    LiveMatch? m,
  }) async {
    tokenCtl.add(
      RemoteTokenInfo(liveId: 'live1234', enabled: enabled, session: 'S1'),
    );
    await tester.pump();
    matchCtl.add(m ?? match());
    await tester.pump();
  }

  testWidgets('いまの番と全員の点が出る', (tester) async {
    await pump(tester);
    await feed(tester);
    expect(find.text('Bob の番'), findsOneWidget);
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Diana'), findsOneWidget);
    expect(find.text('☠☠'), findsOneWidget);
  });

  testWidgets('右上に版の番号を出す', (tester) async {
    await pump(tester, version: 'v9.9.9');
    await feed(tester);
    expect(find.text('Easy Molkky Score v9.9.9'), findsOneWidget);
  });

  testWidgets('**押すと、見ていた状態と一緒に送る**', (tester) async {
    await pump(tester);
    await feed(tester);
    await tester.tap(find.byKey(const ValueKey<String>('remote-key-7')));
    await tester.pump(
      kRemoteDoubleTapWindow + const Duration(milliseconds: 10),
    );
    expect(sent, hasLength(1));
    expect(sent.single.type, RemoteCommandType.score);
    expect(sent.single.value, 7);
    expect(sent.single.expectedSet, 1);
    expect(sent.single.expectedTurn, 3);
    expect(sent.single.expectedPlayerIndex, 1);
    expect(sent.single.expectedSeq, 12);
    expect(find.text('「7点」を送っています…'), findsOneWidget);
  });

  testWidgets('**送っている間は続けて押せない** (連打で二重に入れない)', (tester) async {
    await pump(tester);
    await feed(tester);
    await tester.tap(find.byKey(const ValueKey<String>('remote-key-7')));
    await tester.pump(
      kRemoteDoubleTapWindow + const Duration(milliseconds: 10),
    );
    await tester.tap(find.byKey(const ValueKey<String>('remote-key-8')));
    await tester.pump(
      kRemoteDoubleTapWindow + const Duration(milliseconds: 10),
    );
    expect(sent, hasLength(1));
  });

  testWidgets('**親機が自分の入力を入れたと返したら「入りました」**', (tester) async {
    await pump(tester);
    await feed(tester);
    await tester.tap(find.byKey(const ValueKey<String>('remote-miss')));
    await tester.pump();
    expect(sent.single.value, 0);
    // 親機の状態が変わっただけでは「入った」と言わない
    // (親機で手入力した分かもしれない)。
    matchCtl.add(match(current: 2));
    await tester.pump();
    expect(find.text('「ミス」が入りました'), findsNothing);
    tokenCtl.add(
      const RemoteTokenInfo(
        liveId: 'live1234',
        enabled: true,
        session: 'S1',
        lastCommandId: 'cmd1',
        lastCommandApplied: true,
      ),
    );
    await tester.pump();
    expect(find.text('「ミス」が入りました'), findsOneWidget);
    // また押せる。
    await tester.tap(find.byKey(const ValueKey<String>('remote-key-3')));
    await tester.pump(
      kRemoteDoubleTapWindow + const Duration(milliseconds: 10),
    );
    expect(sent, hasLength(2));
  });

  testWidgets('**書き込みの完了より先に親機の返事が届いても取りこぼさない**', (tester) async {
    await pump(tester);
    await feed(tester);
    await tester.tap(find.byKey(const ValueKey<String>('remote-key-4')));
    await tester.pump(
      kRemoteDoubleTapWindow + const Duration(milliseconds: 10),
    );
    // 書き込みの完了を待たずに返事が来る。
    tokenCtl.add(
      const RemoteTokenInfo(
        liveId: 'live1234',
        enabled: true,
        session: 'S1',
        lastCommandId: 'cmd1',
        lastCommandApplied: true,
      ),
    );
    await tester.pump();
    expect(find.text('「4点」が入りました'), findsOneWidget);
  });

  testWidgets('親機が捨てたと返したら「入りませんでした」', (tester) async {
    await pump(tester);
    await feed(tester);
    await tester.tap(find.byKey(const ValueKey<String>('remote-key-5')));
    await tester.pump(
      kRemoteDoubleTapWindow + const Duration(milliseconds: 10),
    );
    tokenCtl.add(
      const RemoteTokenInfo(
        liveId: 'live1234',
        enabled: true,
        session: 'S1',
        lastCommandId: 'cmd1',
        lastCommandApplied: false,
      ),
    );
    await tester.pump();
    expect(find.textContaining('「5点」は入りませんでした'), findsOneWidget);
  });

  testWidgets('**同じ番号を 0.3 秒以内に 2 回押すと「◯ 狙い通り」で 1 回だけ送る**', (tester) async {
    await pump(tester);
    await feed(tester);
    final key = find.byKey(const ValueKey<String>('remote-key-9'));
    await tester.tap(key);
    await tester.pump(const Duration(milliseconds: 100));
    expect(sent, isEmpty, reason: '1 回目はまだ送らない');
    await tester.tap(key);
    await tester.pump();
    expect(sent, hasLength(1));
    expect(sent.single.value, 9);
    expect(sent.single.annotation, 1);
    expect(find.text('「9点 ◯ 狙い通り」を送っています…'), findsOneWidget);
    await tester.pump(kRemoteDoubleTapWindow);
    expect(sent, hasLength(1), reason: '2 回目の分は送らない');
  });

  for (final (name, offset, ann) in <(String, Offset, int)>[
    ('上 = □ ガシャ狙い通り', const Offset(0, -60), 2),
    ('下 = ◯ 狙い通り', const Offset(0, 60), 1),
    ('左 = 寄せ', const Offset(-60, 0), 3),
    ('右 = 飛ばし', const Offset(60, 0), 4),
    ('動かさない = 印なし', Offset.zero, 0),
  ]) {
    testWidgets('**長押し+フリック: $name**', (tester) async {
      await pump(tester);
      await feed(tester);
      final key = find.byKey(const ValueKey<String>('remote-key-6'));
      final g = await tester.startGesture(tester.getCenter(key));
      await tester.pump(const Duration(milliseconds: 600));
      if (offset != Offset.zero) {
        await g.moveBy(offset);
        await tester.pump();
      }
      await g.up();
      await tester.pump();
      expect(sent, hasLength(1));
      expect(sent.single.value, 6);
      expect(sent.single.annotation, ann);
    });
  }

  testWidgets('**押したあとで親機の番が進んでも、押したときの人として送る**', (tester) async {
    await pump(tester);
    await feed(tester);
    await tester.tap(find.byKey(const ValueKey<String>('remote-key-8')));
    await tester.pump(const Duration(milliseconds: 100));
    // 待っているあいだに親機で次の人へ進んだ。
    matchCtl.add(match(current: 2));
    await tester.pump(kRemoteDoubleTapWindow);
    expect(sent.single.expectedPlayerIndex, 1, reason: '押したときは Bob の番');
  });

  testWidgets('1 回目を待っているあいだ、ミス・取り消し・別の番号は受けない', (tester) async {
    await pump(tester);
    await feed(tester);
    await tester.tap(find.byKey(const ValueKey<String>('remote-key-8')));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.byKey(const ValueKey<String>('remote-miss')));
    await tester.tap(find.byKey(const ValueKey<String>('remote-undo')));
    await tester.tap(find.byKey(const ValueKey<String>('remote-key-3')));
    await tester.pump(kRemoteDoubleTapWindow);
    expect(sent, hasLength(1));
    expect(sent.single.value, 8);
    expect(sent.single.annotation, 0);
  });

  testWidgets('長押しが途中で止まるとピッカーを消し、何も送らない', (tester) async {
    await pump(tester);
    await feed(tester);
    final key = find.byKey(const ValueKey<String>('remote-key-6'));
    final g = await tester.startGesture(tester.getCenter(key));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.textContaining('ガシャ狙い通り'), findsOneWidget);
    await g.cancel();
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('ガシャ狙い通り'), findsNothing);
    expect(sent, isEmpty);
  });

  testWidgets('長押し中に親機が受け付けを止めたら、ピッカーは残らない', (tester) async {
    await pump(tester);
    await feed(tester);
    final key = find.byKey(const ValueKey<String>('remote-key-6'));
    final g = await tester.startGesture(tester.getCenter(key));
    await tester.pump(const Duration(milliseconds: 600));
    tokenCtl.add(const RemoteTokenInfo(liveId: 'live1234', enabled: false));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('ガシャ狙い通り'), findsNothing);
    await g.up();
    await tester.pump();
    expect(sent, isEmpty);
  });

  testWidgets('ミスは待たずに送り、印は付かない', (tester) async {
    await pump(tester);
    await feed(tester);
    await tester.tap(find.byKey(const ValueKey<String>('remote-miss')));
    await tester.pump();
    expect(sent.single.value, 0);
    expect(sent.single.annotation, 0);
  });

  testWidgets('しばらく変わらなければ「入りませんでした」', (tester) async {
    await pump(tester);
    await feed(tester);
    await tester.tap(find.byKey(const ValueKey<String>('remote-undo')));
    await tester.pump();
    expect(sent.single.type, RemoteCommandType.undo);
    await tester.pump(kRemoteApplyTimeout + const Duration(milliseconds: 10));
    expect(find.textContaining('「取り消し」は入りませんでした'), findsOneWidget);
  });

  testWidgets('セットの確定待ち・受け付け停止・試合終了ではボタンを止める', (tester) async {
    await pump(tester);
    await feed(tester, m: match(isSetFinished: true));
    expect(find.text('親機でセットの結果を確認しています'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('remote-key-7')));
    await tester.pump(
      kRemoteDoubleTapWindow + const Duration(milliseconds: 10),
    );
    expect(sent, isEmpty);

    tokenCtl.add(const RemoteTokenInfo(liveId: 'live1234', enabled: false));
    await tester.pump();
    matchCtl.add(match());
    await tester.pump();
    expect(find.text('親機で入力の受け付けが止められています'), findsOneWidget);

    tokenCtl.add(const RemoteTokenInfo(liveId: 'live1234', enabled: true));
    await tester.pump();
    matchCtl.add(match(isEnded: true));
    await tester.pump();
    expect(find.text('試合が終わりました'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('remote-key-7')));
    await tester.pump(
      kRemoteDoubleTapWindow + const Duration(milliseconds: 10),
    );
    expect(sent, isEmpty);
  });

  testWidgets('合言葉が無ければ使えないと出す', (tester) async {
    await pump(tester);
    tokenCtl.add(null);
    await tester.pump();
    expect(find.textContaining('この入力用 URL は使えません'), findsOneWidget);
  });

  testWidgets('**8 人でも小さい画面に収まる**', (tester) async {
    await pump(tester, size: const Size(320, 568));
    await feed(tester, m: match(players: 8));
    expect(tester.takeException(), isNull);
    expect(find.text('Heidi'), findsOneWidget);
    // 12 と取り消し・ミスが押せる位置にある。
    for (final k in ['remote-key-12', 'remote-undo', 'remote-miss']) {
      final r = tester.getRect(find.byKey(ValueKey<String>(k)));
      expect(r.bottom, lessThanOrEqualTo(568), reason: k);
    }
  });

  testWidgets('**直近 3 投と獲得セット数が出る**', (tester) async {
    await pump(tester);
    await feed(
      tester,
      m: match(
        setsWon: const <int>[2, 0, 1],
        recent: const <List<int>>[
          <int>[5, 0, 12],
          <int>[],
          <int>[7],
        ],
      ),
    );
    expect(find.text('5 · 0 · 12'), findsOneWidget);
    expect(find.text('★2'), findsOneWidget);
    expect(find.text('★1'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('remote-sets-won')),
      findsNWidgets(2),
      reason: '0 セットの人には出さない',
    );
  });

  testWidgets('8 人・直近 3 投・セット数があっても小さい画面に収まる', (tester) async {
    await pump(tester, size: const Size(320, 568));
    await feed(
      tester,
      m: match(
        players: 8,
        setsWon: const <int>[3, 3, 3, 3, 3, 3, 3, 3],
        recent: List<List<int>>.filled(8, const <int>[12, 11, 10]),
      ),
    );
    expect(tester.takeException(), isNull);
    for (final k in ['remote-key-12', 'remote-undo', 'remote-miss']) {
      final r = tester.getRect(find.byKey(ValueKey<String>(k)));
      expect(r.bottom, lessThanOrEqualTo(568), reason: k);
    }
  });

  testWidgets('押した入力に、受け付けの回を添える', (tester) async {
    await pump(tester);
    await feed(tester);
    await tester.tap(find.byKey(const ValueKey<String>('remote-miss')));
    await tester.pump();
    expect(sent.single.expectedSession, 'S1');
  });

  testWidgets('**押して待っている間に回が変わったら送らない** (同じ試合の再開)', (tester) async {
    await pump(tester);
    await feed(tester);
    await tester.tap(find.byKey(const ValueKey<String>('remote-key-7')));
    await tester.pump(const Duration(milliseconds: 50));
    tokenCtl.add(
      const RemoteTokenInfo(liveId: 'live1234', enabled: true, session: 'S2'),
    );
    await tester.pump();
    await tester.pump(kRemoteDoubleTapWindow);
    expect(sent, isEmpty);
    await tester.tap(find.byKey(const ValueKey<String>('remote-miss')));
    await tester.pump();
    expect(sent.single.expectedSession, 'S2');
  });

  testWidgets('**親機が試合画面を離れたら「次の試合を待っています」で止める**', (tester) async {
    await pump(tester);
    await feed(tester);
    tokenCtl.add(
      RemoteTokenInfo(
        liveId: 'live1234',
        enabled: false,
        idle: true,
        idleSince: DateTime.now(),
      ),
    );
    await tester.pump();
    expect(find.textContaining('次の試合が始まるのを待っています'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('remote-miss')));
    await tester.pump();
    expect(sent, isEmpty);
  });

  testWidgets('待ち始めて 3 分を過ぎたら、新しい URL をもらうよう出す', (tester) async {
    await pump(tester);
    await feed(tester);
    tokenCtl.add(
      RemoteTokenInfo(
        liveId: 'live1234',
        enabled: false,
        idle: true,
        idleSince: DateTime.now().subtract(const Duration(minutes: 4)),
      ),
    );
    await tester.pump();
    expect(find.textContaining('新しい入力用 URL'), findsOneWidget);
  });

  testWidgets('**親機が次の試合に付け替えたら、新しい試合を見て入力できる**', (tester) async {
    await pump(tester);
    await feed(tester);
    // 1 回目を押して待っている間に付け替わる → 前の試合の操作は捨てる。
    await tester.tap(find.byKey(const ValueKey<String>('remote-key-7')));
    await tester.pump(const Duration(milliseconds: 50));
    tokenCtl.add(
      const RemoteTokenInfo(liveId: 'next5678', enabled: true, session: 'S2'),
    );
    await tester.pump();
    await tester.pump(kRemoteDoubleTapWindow);
    expect(sent, isEmpty, reason: '前の試合を見て押したものは送らない');
    expect(watched, <String>['live1234', 'next5678']);
    // 前の試合の知らせが遅れて届いても使わない。
    matchCtl.add(match());
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    matchCtl.add(match(liveId: 'next5678', turn: 1, current: 0));
    await tester.pump();
    expect(find.text('Alice の番'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('remote-miss')));
    await tester.pump();
    expect(sent.single.expectedSession, 'S2');
  });
}
