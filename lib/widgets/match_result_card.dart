import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:intl/intl.dart';

import '../logic/match_stats.dart';
import '../logic/result_image_scale.dart';
import '../logic/player_stats.dart';
import '../models/game_models.dart';
import '../ui/app_colors.dart';
import '../ui/app_theme.dart';
import '../utils/image_downloader.dart';
import '../utils/photo_permission.dart';

const _kAppUrl = 'easy-molkky-score.ikegam1.com';

// ── 結果サマリーカード ────────────────────────────────────────────
class MatchResultCard extends StatelessWidget {
  const MatchResultCard({
    super.key,
    required this.players,
    required this.sets,
    required this.isMatchDraw,
    required this.winnerName,
    required this.matchTypeName,
    this.playedAt,
    this.isHyakin = false,
  });

  /// **試合そのものではなく選手の一覧を受け取る。**
  /// 戦績から組み立て直すときに、試合の器まで作らずに済む。
  final List<Player> players;
  final List<SetRecord> sets;
  final bool isMatchDraw;
  final String winnerName;
  final String matchTypeName;

  /// カードに出す試合の日時。
  ///
  /// **戦績から出すときは必ず渡す。** 省略すると「いま」になる。試合終了
  /// 直後に出す前提の作りだったため、戦績から出すと当日の日付が入って
  /// しまっていた。
  final DateTime? playedAt;

  /// 百均モードかどうか。
  ///
  /// **2 セット目の上がり点が人によって違う** (`100 - 1 セット目の点`) ので、
  /// 成績の「上がり」を数えるのに要る。
  final bool isHyakin;

  @override
  Widget build(BuildContext context) {
    final sorted = List<Player>.from(players)..sort((a, b) {
      final sc = b.setsWon.compareTo(a.setsWon);
      if (sc != 0) return sc;
      return b.totalMatchScore.compareTo(a.totalMatchScore);
    });

    // **結果画像は常にライトで描く。** 画面がダークでも、保存する PNG と
    // その下見は白地に黒字のまま (ダークの文字色を継承すると白地に白字になる)。
    return Theme(
      data: AppTheme.light,
      child: DefaultTextStyle(
        style: TextStyle(
          fontFamily: 'NotoSansJP',
          color: AppColors.light.ink,
          fontSize: 14,
        ),
        child: Container(
          color: Colors.white,
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ── ヘッダー ──
              const Text(
                'Easy Molkky Score',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w900,
                  color: Colors.blueAccent,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 2),
              Text(
                '${DateFormat('yyyy/MM/dd HH:mm').format(playedAt ?? DateTime.now())}　$matchTypeName',
                style: const TextStyle(fontSize: 10, color: Colors.grey),
                textAlign: TextAlign.center,
              ),
              const Divider(height: 14),

              // ── 勝者 / 引き分け ──
              Text(
                isMatchDraw ? '🤝 引き分け' : '🏆 $winnerName',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 10),

              // ── サマリーテーブル ──
              _SummaryTable(players: sorted),
              const SizedBox(height: 10),

              // ── 成績サマリー ──
              _StatsTable(players: sorted, sets: sets, isHyakin: isHyakin),
              const SizedBox(height: 16),

              // ── 個人別 (チーム戦のときだけ) ──
              if (players.any((p) => p.isTeam)) ...[
                const Text(
                  '個人別',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                _PlayerStatsTable(
                  stats: buildPlayerStats(players: players, sets: sets),
                ),
                const SizedBox(height: 16),
              ],

              // ── セット詳細 ──
              for (final set in sets) ...[
                _SetDetailSection(set: set, players: players),
                const SizedBox(height: 12),
              ],

              // ── フッター ──
              const Divider(height: 14),
              Text(
                'Easy Molkky Score  $_kAppUrl',
                style: const TextStyle(fontSize: 9, color: Colors.grey),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── サマリーテーブル（順位・名前・セット・合計）────────────────────
class _SummaryTable extends StatelessWidget {
  const _SummaryTable({required this.players});
  final List<Player> players;

  @override
  Widget build(BuildContext context) {
    return Table(
      columnWidths: const {
        0: FixedColumnWidth(24),
        1: FlexColumnWidth(),
        2: FixedColumnWidth(60),
        3: FixedColumnWidth(52),
      },
      children: [
        TableRow(
          decoration: const BoxDecoration(color: Color(0xFFE3F2FD)),
          children: [_hdr(''), _hdr('名前'), _hdr('セット'), _hdr('合計')],
        ),
        for (int i = 0; i < players.length; i++)
          TableRow(
            decoration: BoxDecoration(
              color: i == 0 ? const Color(0xFFFFF9C4) : Colors.white,
            ),
            children: [
              _cell('${i + 1}'),
              _cell(players[i].displayName, align: TextAlign.left),
              _cell('${players[i].setsWon}'),
              _cell('${players[i].totalMatchScore}'),
            ],
          ),
      ],
    );
  }

  static Widget _hdr(String t) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
    child: Text(
      t,
      textAlign: TextAlign.center,
      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
    ),
  );

  static Widget _cell(String t, {TextAlign align = TextAlign.center}) =>
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Text(t, textAlign: align, style: const TextStyle(fontSize: 11)),
      );
}

// ── 成績サマリー（ミス率・FB・勝率・上がりターン・1 投あたり）────────
//
// ユーザ要望 2026-11-04。数え方は [playerMatchStats] 側に寄せてある。
//
// **表にはしない。** 名前 + 数字 5 列を 1 行に並べると、幅 320px の端末の
// ダイアログ (余白を引くと表に使えるのは 160px ほど) では数字だけで埋まり、
// 名前が読めなくなる (codex 指摘 2026-11-04)。人ごとに「名前の下に
// ラベル付きの数字を折り返して並べる」形にして、幅に依らず読めるようにする。
class _StatsTable extends StatelessWidget {
  const _StatsTable({
    required this.players,
    required this.sets,
    required this.isHyakin,
  });

  final List<Player> players;
  final List<SetRecord> sets;
  final bool isHyakin;

  @override
  Widget build(BuildContext context) {
    final stats = playerMatchStats(
      players: players,
      sets: sets,
      isHyakin: isHyakin,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          color: const Color(0xFFE3F2FD),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: const Text(
            '成績',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
          ),
        ),
        for (final p in players)
          Container(
            decoration: const BoxDecoration(
              border: Border(
                left: BorderSide(color: Color(0xFFE0E0E0), width: 0.5),
                right: BorderSide(color: Color(0xFFE0E0E0), width: 0.5),
                bottom: BorderSide(color: Color(0xFFE0E0E0), width: 0.5),
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  p.displayName,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 2),
                Wrap(
                  spacing: 10,
                  runSpacing: 2,
                  children: [
                    // **略しすぎると何の数字か分からない** と指摘された
                    // (2026-11-04)。ラベルは縮めず、母数も添える。
                    _stat('ミス率', stats[p.id]?.missRateText ?? '-'),
                    _stat('ブレイク本数', stats[p.id]?.firstBreakText ?? '-'),
                    _stat('勝率', stats[p.id]?.winRateText ?? '-'),
                    _stat('上がりT', stats[p.id]?.finishTurnText ?? '-'),
                    _stat('一投平均', stats[p.id]?.pointsPerThrowText ?? '-'),
                  ],
                ),
              ],
            ),
          ),
        const SizedBox(height: 3),
        // **ラベルだけでは何の数字か分からない。** 画像だけ見る人にも
        // 伝わるよう、短く注記を付ける。
        const Text(
          'ブレイク本数=先攻時の1投目の平均本数 / '
          '上がりT=上がったセットのターン数の平均 (相手の失格で繰り上がった分は5ターン扱い) / '
          '一投平均=1投あたりの平均得点。括弧内は 合計/回数。',
          style: TextStyle(fontSize: 8, color: Colors.grey),
        ),
      ],
    );
  }

  /// 「ミス率 20%」のように、ラベルと数字をくっつけて 1 かたまりにする。
  /// **離すと折り返しで対応がずれる**ので、必ず同じ Text に入れる。
  static Widget _stat(String label, String value) => Text.rich(
    TextSpan(
      children: [
        TextSpan(
          text: '$label ',
          style: const TextStyle(fontSize: 9, color: Colors.grey),
        ),
        TextSpan(
          text: value,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: Colors.black87,
          ),
        ),
      ],
    ),
  );
}

// ── セット詳細（ターン別スコア）────────────────────────────────────
class _SetDetailSection extends StatelessWidget {
  const _SetDetailSection({required this.set, required this.players});

  final SetRecord set;
  final List<Player> players;

  @override
  Widget build(BuildContext context) {
    // 投擲順に並べたプレイヤーリスト
    final ordered = <Player>[];
    for (final id in set.playerOrder) {
      final p = players.firstWhere(
        (p) => p.id == id,
        orElse: () => Player(id: id, name: '???', initialOrder: 0),
      );
      ordered.add(p);
    }

    final colWidths = <int, TableColumnWidth>{
      0: const FixedColumnWidth(28), // ターン番号
    };
    for (int i = 0; i < ordered.length; i++) {
      colWidths[i + 1] = const FlexColumnWidth();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // セットヘッダー
        Container(
          color: const Color(0xFFE3F2FD),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Text(
            'Set ${set.setNumber}',
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
          ),
        ),
        Table(
          columnWidths: colWidths,
          border: TableBorder.all(color: const Color(0xFFE0E0E0), width: 0.5),
          children: [
            // 列ヘッダー
            TableRow(
              decoration: const BoxDecoration(color: Color(0xFFF5F5F5)),
              children: [
                _cell('T', bold: true),
                ...ordered.map(
                  (p) => _cell(
                    p.displayName.length > 6
                        ? '${p.displayName.substring(0, 6)}…'
                        : p.displayName,
                    bold: true,
                  ),
                ),
              ],
            ),
            // ターン行
            for (final turn in set.turns)
              TableRow(
                children: [
                  _cell('${turn.turnNumber}'),
                  ...ordered.map((p) {
                    final isSys = turn.systemCalculatedPlayerIds.contains(p.id);
                    final score = turn.scores[p.id];
                    if (isSys) return _cell('-');
                    if (score == null) return _cell('');
                    final ann = turn.scoreAnnotations[p.id] ?? 0;
                    return _annotatedCell(score, ann);
                  }),
                ],
              ),
            // 累計行
            TableRow(
              decoration: const BoxDecoration(color: Color(0xFFFFF8E1)),
              children: [
                _cell('計', bold: true),
                ...ordered.map(
                  (p) => _cell(
                    '${set.finalCumulativeScores[p.id] ?? 0}',
                    bold: true,
                    color: Colors.blue,
                  ),
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }

  static Widget _cell(String t, {bool bold = false, Color? color}) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 3),
    child: Text(
      t,
      textAlign: TextAlign.center,
      style: TextStyle(
        fontSize: 10,
        fontWeight: bold ? FontWeight.bold : FontWeight.normal,
        color: color,
      ),
    ),
  );

  static Widget _annotatedCell(int score, int annotation) {
    const style = TextStyle(fontSize: 10);
    if (annotation == 0 || score == 0) return _cell('$score');
    const pad = EdgeInsets.symmetric(horizontal: 3, vertical: 3);
    switch (annotation) {
      case 1: // ◯囲み
      case 2: // □囲み
        const sz = 14.0;
        return Padding(
          padding: pad,
          child: Center(
            child: Container(
              width: sz,
              height: sz,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: annotation == 1 ? BoxShape.circle : BoxShape.rectangle,
                border: Border.all(color: Colors.black, width: 1.0),
                borderRadius: annotation == 2 ? BorderRadius.circular(2) : null,
              ),
              child: Text(
                '$score',
                textAlign: TextAlign.center,
                style: style.copyWith(fontSize: 8),
              ),
            ),
          ),
        );
      case 3: // 寄せ成功: ← を数字の下（重ならない）に青色で表示（センター）
        return Padding(
          padding: pad,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('$score', style: style),
                const Text(
                  '←',
                  style: TextStyle(
                    fontSize: 5.5,
                    color: Color(0xFF1E88E5),
                    height: 0.85,
                  ),
                ),
              ],
            ),
          ),
        );
      case 4: // 飛ばし成功: ↑ を数字の右（重ならない）に青色で表示（センター）
        return Padding(
          padding: pad,
          child: Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('$score', style: style),
                const Padding(
                  padding: EdgeInsets.only(bottom: 1),
                  child: Text(
                    '↑',
                    style: TextStyle(fontSize: 5.5, color: Color(0xFF1E88E5)),
                  ),
                ),
              ],
            ),
          ),
        );
      default:
        return _cell('$score');
    }
  }
}

// ── ダウンロードボタン付きラッパー ────────────────────────────────
class DownloadableMatchResult extends StatefulWidget {
  const DownloadableMatchResult({
    super.key,
    required this.players,
    required this.sets,
    required this.isMatchDraw,
    required this.winnerName,
    required this.matchTypeName,
    this.playedAt,
    this.isHyakin = false,
  });

  /// **試合そのものではなく選手の一覧を受け取る。**
  /// 戦績から組み立て直すときに、試合の器まで作らずに済む。
  final List<Player> players;
  final List<SetRecord> sets;
  final bool isMatchDraw;
  final String winnerName;
  final String matchTypeName;

  /// カードに出す試合の日時。戦績から出すときに渡す。
  final DateTime? playedAt;

  /// 百均モードかどうか (成績の「上がり」の数え方が変わる)。
  final bool isHyakin;

  @override
  State<DownloadableMatchResult> createState() =>
      _DownloadableMatchResultState();
}

class _DownloadableMatchResultState extends State<DownloadableMatchResult> {
  final _key = GlobalKey();
  bool _downloading = false;

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _download() async {
    setState(() => _downloading = true);
    try {
      final boundary =
          _key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) {
        _showMessage('画像を生成できませんでした');
        return;
      }
      // **カードの大きさに合わせて倍率を下げる。**
      //
      // セット数が多いとカードは非常に縦長になる。倍率 3 のままだと
      // 数千万画素になり、端末によっては作る途中でメモリを使い切って
      // アプリごと落ちる (利用者報告 2026-10-28: 10 セットの試合で
      // 2 回とも保存中に落ちた)。普通の試合では今までどおり倍率 3。
      final ratio = resultImagePixelRatio(
        boundary.size.width,
        boundary.size.height,
      );
      final image = await boundary.toImage(pixelRatio: ratio);
      final ByteData? data;
      try {
        data = await image.toByteData(format: ui.ImageByteFormat.png);
      } finally {
        // toByteData 後は GPU 側のリソースを保持し続ける必要がない。
        image.dispose();
      }
      if (data == null) {
        _showMessage('画像を生成できませんでした');
        return;
      }
      final ts = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
      // buffer をそのまま view すると、ByteData が buffer の一部を指している
      // 場合に余計なバイトまで含んでしまう。offset と length を明示する。
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      await downloadPng(bytes, 'easy_molkky_result_$ts.png');
      _showMessage('画像を保存しました');
    } catch (e) {
      // 権限拒否などは例外で返る。従来は握り潰されて無反応だったため、
      // 何が起きたかを伝え、設定アプリへ誘導する。
      debugPrint('image download failed: $e');
      if (isPhotoAccessDenied(e)) {
        _showPermissionDeniedDialog();
      } else {
        _showMessage('画像を保存できませんでした: ${describePhotoSaveError(e)}');
      }
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  /// 写真へのアクセスが拒否されている場合の案内。設定アプリを開けるようにする。
  void _showPermissionDeniedDialog() {
    if (!mounted) return;
    showDialog<void>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: const Text('写真へのアクセスが必要です'),
            content: const Text('試合結果の画像を保存するには、設定で写真へのアクセスを許可してください。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('閉じる'),
              ),
              TextButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  openPhotoSettings();
                },
                child: const Text('設定を開く'),
              ),
            ],
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        RepaintBoundary(
          key: _key,
          child: MatchResultCard(
            players: widget.players,
            sets: widget.sets,
            isMatchDraw: widget.isMatchDraw,
            winnerName: widget.winnerName,
            matchTypeName: widget.matchTypeName,
            playedAt: widget.playedAt,
            isHyakin: widget.isHyakin,
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton.icon(
            onPressed: _downloading ? null : _download,
            icon:
                _downloading
                    ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                    : const Icon(Icons.download, size: 18),
            label: Text(_downloading ? '生成中...' : '結果を画像でダウンロード'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.blueAccent,
              foregroundColor: Colors.white,
            ),
          ),
        ),
      ],
    );
  }
}

// ── 個人別の成績 (チーム戦) ──────────────────────────────────────
//
// **チームの得点を割り振ったものではない。** モルックはバーストで 25 点に
// 戻るので、チームの持ち点は投擲の足し算になっていない。ここに出るのは
// **その人が倒したピンの素点の合計**。
//
// 投げていない人は行だけ出して値は「—」。0 投を「平均 0 点」と出すと、
// 本当に 0 点だった人と区別が付かない (ユーザ決定 2026-12-03)。
class _PlayerStatsTable extends StatelessWidget {
  const _PlayerStatsTable({required this.stats});
  final List<PlayerStats> stats;

  @override
  Widget build(BuildContext context) {
    return Table(
      columnWidths: const {
        0: FlexColumnWidth(),
        1: FixedColumnWidth(40),
        2: FixedColumnWidth(44),
        3: FixedColumnWidth(44),
        4: FixedColumnWidth(48),
      },
      children: [
        TableRow(
          decoration: const BoxDecoration(color: Color(0xFFE3F2FD)),
          children: [_h('名前'), _h('投'), _h('合計'), _h('平均'), _h('ミス率')],
        ),
        for (final s in stats)
          TableRow(
            children: [
              _c(s.name, align: TextAlign.left),
              _c('${s.throws}'),
              _c('${s.totalPoints}'),
              _c(formatPlayerAverage(s)),
              _c(formatPlayerMissRate(s)),
            ],
          ),
      ],
    );
  }

  static Widget _h(String t) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
    child: Text(
      t,
      textAlign: TextAlign.center,
      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
    ),
  );

  static Widget _c(String t, {TextAlign align = TextAlign.center}) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
    child: Text(t, textAlign: align, style: const TextStyle(fontSize: 11)),
  );
}
