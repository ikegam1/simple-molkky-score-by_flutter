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

  LiveMatch match({
    int players = 4,
    int turn = 3,
    int current = 1,
    bool isSetFinished = false,
    bool isEnded = false,
    List<int>? scores,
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
      liveId: 'live1234',
      matchId: 'm1',
      players: <LivePlayer>[
        for (var i = 0; i < players; i++)
          LivePlayer(
            name: names[i],
            currentScore: scores?[i] ?? 10 + i,
            setsWon: 0,
            recentThrows: const <int>[],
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
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tokenCtl = StreamController<RemoteTokenInfo?>.broadcast();
    matchCtl = StreamController<LiveMatch?>.broadcast();
    sent = <RemoteCommand>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: RemotePadPage(
          token: 'TOKENtoken234567890ABCDE',
          signIn: () async {},
          watchToken: (_) => tokenCtl.stream,
          watchMatch: (_) => matchCtl.stream,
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
    tokenCtl.add(RemoteTokenInfo(liveId: 'live1234', enabled: enabled));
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

  testWidgets('**押すと、見ていた状態と一緒に送る**', (tester) async {
    await pump(tester);
    await feed(tester);
    await tester.tap(find.byKey(const ValueKey<String>('remote-key-7')));
    await tester.pump();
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
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('remote-key-8')));
    await tester.pump();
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
        lastCommandId: 'cmd1',
        lastCommandApplied: true,
      ),
    );
    await tester.pump();
    expect(find.text('「ミス」が入りました'), findsOneWidget);
    // また押せる。
    await tester.tap(find.byKey(const ValueKey<String>('remote-key-3')));
    await tester.pump();
    expect(sent, hasLength(2));
  });

  testWidgets('**書き込みの完了より先に親機の返事が届いても取りこぼさない**', (tester) async {
    await pump(tester);
    await feed(tester);
    await tester.tap(find.byKey(const ValueKey<String>('remote-key-4')));
    await tester.pump();
    // 書き込みの完了を待たずに返事が来る。
    tokenCtl.add(
      const RemoteTokenInfo(
        liveId: 'live1234',
        enabled: true,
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
    await tester.pump();
    tokenCtl.add(
      const RemoteTokenInfo(
        liveId: 'live1234',
        enabled: true,
        lastCommandId: 'cmd1',
        lastCommandApplied: false,
      ),
    );
    await tester.pump();
    expect(find.textContaining('「5点」は入りませんでした'), findsOneWidget);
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
    await tester.pump();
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
    await tester.pump();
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
}
