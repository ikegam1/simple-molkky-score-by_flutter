import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/live_match.dart';
import '../widgets/foldable_page.dart';
import '../services/live_match_service.dart';

/// OBS等の配信ソフトに埋め込むためのライブ表示ページ。
/// 背景は透明、文字は大きく、横長レイアウト想定。
class LiveDisplayPage extends StatefulWidget {
  const LiveDisplayPage({super.key, required this.liveId});

  final String liveId;

  @override
  State<LiveDisplayPage> createState() => _LiveDisplayPageState();
}

class _LiveDisplayPageState extends State<LiveDisplayPage> {
  late final LiveMatchService _service;
  late Stream<LiveMatch?> _updates;

  @override
  void didUpdateWidget(LiveDisplayPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.liveId != widget.liveId) {
      _updates = _service.watchLiveMatch(widget.liveId);
    }
  }

  @override
  void initState() {
    super.initState();
    _service = LiveMatchService();
    _updates = _service.watchLiveMatch(widget.liveId);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: StreamBuilder<LiveMatch?>(
        stream: _updates,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const _CenterMessage(text: '読み込み中...');
          }
          if (snapshot.hasError) {
            return _CenterMessage(text: 'エラー: ${snapshot.error}');
          }
          final live = snapshot.data;
          if (live == null) {
            return const _CenterMessage(text: 'ライブ表示は見つかりませんでした。');
          }
          return LiveScoreBoard(live: live);
        },
      ),
    );
  }
}

class _CenterMessage extends StatelessWidget {
  const _CenterMessage({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 24,
          fontWeight: FontWeight.bold,
          shadows: [Shadow(blurRadius: 4, color: Colors.black54)],
        ),
      ),
    );
  }
}

/// OBS の透明背景を維持しつつ、選手を並び順のまま各面に割り当てる。
class LiveScoreBoard extends StatelessWidget {
  const LiveScoreBoard({super.key, required this.live});
  final LiveMatch live;
  @override
  Widget build(BuildContext context) => FoldablePage(
    backgroundColor: Colors.transparent,
    dual: live.players.length > 1,
    builder: (context, pane) {
      final middle = (live.players.length + 1) ~/ 2;
      final start = pane == FoldPane.second ? middle : 0;
      final end = pane == FoldPane.first ? middle : live.players.length;
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Header(live: live),
              const SizedBox(height: 8),
              if (end > start)
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, box) {
                      final count = end - start;
                      // OBS の単一画面はスクロールできない。細いソースでも全員を一列に保つ。
                      if (pane == FoldPane.single) {
                        if (box.biggest.isEmpty) return const SizedBox.shrink();
                        // 名前・セット数・得点・直近の投擲が入る寸法で組んでから縮小する。
                        const minCardSize = 160.0;
                        const gap = 8.0;
                        final rowWidth =
                            minCardSize * count + gap * (count - 1);
                        final scale = math.max(
                          1.0,
                          math.max(
                            rowWidth / box.maxWidth,
                            minCardSize / box.maxHeight,
                          ),
                        );
                        return FittedBox(
                          child: SizedBox(
                            width: box.maxWidth * scale,
                            height: box.maxHeight * scale,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (var i = 0; i < count; i++) ...[
                                  if (i > 0) const SizedBox(width: gap),
                                  Expanded(
                                    child: _PlayerCard(
                                      player: live.players[i],
                                      isCurrent:
                                          i == live.currentPlayerIndex &&
                                          !live.isEnded,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        );
                      }
                      final maxColumns = (box.maxWidth / 188).floor().clamp(
                        1,
                        count,
                      );
                      final rows = (count / maxColumns).ceil();
                      final columns = (count / rows).ceil();
                      final height = math.max(
                        114.0,
                        (box.maxHeight - 8 * (rows - 1)) / rows,
                      );
                      return GridView.builder(
                        padding: EdgeInsets.zero,
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          mainAxisExtent: height,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 8,
                        ),
                        itemCount: count,
                        itemBuilder:
                            (context, i) => _PlayerCard(
                              player: live.players[start + i],
                              isCurrent:
                                  start + i == live.currentPlayerIndex &&
                                  !live.isEnded,
                            ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class _Header extends StatelessWidget {
  const _Header({required this.live});
  final LiveMatch live;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.sports_score, color: Colors.white, size: 22),
                const SizedBox(width: 8),
                Text(
                  live.isEnded
                      ? '試合終了'
                      : 'Set ${live.currentSetIndex} / Turn ${live.currentTurnInSet}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ],
            ),
          ),
          Text(
            live.matchTypeLabel,
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _PlayerCard extends StatelessWidget {
  const _PlayerCard({required this.player, required this.isCurrent});
  final LivePlayer player;
  final bool isCurrent;

  @override
  Widget build(BuildContext context) {
    final accent = isCurrent ? Colors.amber : Colors.white;
    final bgAlpha = isCurrent ? 0.85 : 0.7;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: bgAlpha),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isCurrent ? Colors.amber : Colors.white24,
          width: isCurrent ? 3 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  player.name,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: accent,
                    fontSize: 26,
                    fontWeight: FontWeight.w900,
                    decoration:
                        player.isDisqualified
                            ? TextDecoration.lineThrough
                            : null,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _SetBadge(setsWon: player.setsWon),
            ],
          ),
          const SizedBox(height: 4),
          Expanded(
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '${player.currentScore}',
                  style: TextStyle(
                    color: accent,
                    fontSize: 96,
                    fontWeight: FontWeight.w900,
                    height: 1.0,
                    fontFeatures: const [],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: _RecentThrows(throws: player.recentThrows),
          ),
        ],
      ),
    );
  }
}

class _SetBadge extends StatelessWidget {
  const _SetBadge({required this.setsWon});
  final int setsWon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.indigo.shade700,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.emoji_events, size: 14, color: Colors.amberAccent),
          const SizedBox(width: 4),
          Text(
            '$setsWon',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}

class _RecentThrows extends StatelessWidget {
  const _RecentThrows({required this.throws});
  final List<int> throws;

  @override
  Widget build(BuildContext context) {
    if (throws.isEmpty) {
      return const Text(
        '直近: -',
        style: TextStyle(color: Colors.white60, fontSize: 13),
      );
    }
    return Row(
      children: [
        const Text(
          '直近:',
          style: TextStyle(color: Colors.white60, fontSize: 13),
        ),
        const SizedBox(width: 6),
        for (int i = 0; i < throws.length; i++) ...[
          if (i > 0) const SizedBox(width: 4),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.white12,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              '${throws[i]}',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ],
    );
  }
}
