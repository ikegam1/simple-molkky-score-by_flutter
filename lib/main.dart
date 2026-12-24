import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random, max;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';
import 'package:crypto/crypto.dart';
import 'package:in_app_review/in_app_review.dart';
import 'package:url_launcher/url_launcher.dart';

import 'firebase_options.dart';
import 'logic/match_record_status.dart';
import 'logic/resume_progress.dart';
import 'models/game_models.dart';
import 'logic/game_logic.dart';
import 'logic/turn_order.dart';
import 'logic/two_digit_key_input.dart';
import 'logic/player_name_history.dart';
import 'logic/regular_players.dart';
import 'logic/score_label.dart';
import 'logic/team_setup.dart';
import 'logic/pin_button_layout.dart';
import 'logic/throw_edit.dart';
import 'logic/running_total.dart';
import 'widgets/adaptive_dialog.dart';
import 'widgets/foldable_page.dart';
import 'widgets/match_result_card.dart';
import 'ui/app_colors.dart';
import 'ui/app_theme.dart';
import 'ui/app_tokens.dart';
import 'logic/theme_mode_pref.dart';
import 'services/live_match_service.dart';
import 'pages/live_display_page.dart';
import 'pages/remote_pad_page.dart';
import 'services/remote_input_service.dart';
import 'logic/remote_input.dart';

import 'package:qr_flutter/qr_flutter.dart';

import 'utils/landscape_detector.dart';

/// 中断した試合のスナップショットを置く SharedPreferences のキー。
const String kMatchSnapshotPrefsKey = 'match_snapshot_v1';

/// 中断からどれだけ経つまで再開を提案するか。
/// 古すぎるものを出しても混乱するだけなので切る。
const Duration kResumeMaxAge = Duration(minutes: 30);

/// 進行中の試合スナップショットを SharedPreferences に保存する。
/// 保存フォーマット:
///   {
///     'match': <MolkkyMatch.toJson()>,
///     'appUserId': <String>,
///     'savedAt': <ISO8601 String>,
///   }
/// スナップショットの書き込みを直列化するためのチェーン。
///
/// save も clear も SharedPreferences の初期化を待ってから書くので、
/// 別々に走らせると**消したあとに古い保存が書き戻る**。終わった試合や
/// 破棄した試合が再開候補に出てしまう (codex 指摘)。
Future<void> _snapshotChain = Future<void>.value();

/// [op] を直前のスナップショット操作の後ろに並べて実行する。
Future<void> _queueSnapshotOp(Future<void> Function() op) {
  final next = _snapshotChain.then((_) => op()).catchError((_) {});
  _snapshotChain = next;
  return next;
}

Future<void> saveMatchSnapshot({
  required MolkkyMatch match,
  required String appUserId,
  Map<String, dynamic>? progress,
}) {
  // シリアライズはここで済ませる (呼び出し時点の状態を写し取るため)。
  final payload = <String, dynamic>{
    'match': match.toJson(),
    'appUserId': appUserId,
    'savedAt': DateTime.now().toIso8601String(),
    if (progress != null) 'progress': progress,
  };
  final encoded = jsonEncode(payload);
  return _queueSnapshotOp(() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kMatchSnapshotPrefsKey, encoded);
    } catch (e) {
      debugPrint('saveMatchSnapshot failed: $e');
    }
  });
}

/// スナップショットを削除する (試合終了時 / ユーザが「破棄」した時)。
Future<void> clearMatchSnapshot() {
  // 保存と同じ列に並べる。別々に走らせると、消したあとに古い保存が
  // 書き戻ってしまう。
  return _queueSnapshotOp(() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(kMatchSnapshotPrefsKey);
    } catch (_) {}
  });
}

/// 30 分以内のスナップショットがあれば MolkkyMatch を返す。
/// スナップショット自体は残す (次回上書きされるまで持つ)。
class ResumeSnapshot {
  final MolkkyMatch match;
  final String appUserId;
  final DateTime savedAt;
  // GameScreen の進行状態 (currentTurnInSet / currentPlayerIndex 等)。
  // 中断前に UI が持っていた値。null なら初期値で開始 (旧スナップショット互換)。
  final Map<String, dynamic>? progress;
  ResumeSnapshot({
    required this.match,
    required this.appUserId,
    required this.savedAt,
    this.progress,
  });
}

Future<ResumeSnapshot?> loadResumableMatch() async {
  try {
    // **書きかけの保存・削除を待ってから読む。** トップへ戻る操作は
    // 削除 (終わった試合) や保存 (最後の 1 投) と同時に起きるので、
    // 待たないと古い状態を読んで、消したはずの試合が再開候補に出る。
    await _snapshotChain;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(kMatchSnapshotPrefsKey);
    if (raw == null || raw.isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    final map = Map<String, dynamic>.from(decoded);
    final savedIso = map['savedAt'] as String?;
    if (savedIso == null) return null;
    final savedAt = DateTime.tryParse(savedIso);
    if (savedAt == null) return null;
    if (DateTime.now().difference(savedAt) > kResumeMaxAge) return null;
    final matchJson = map['match'];
    if (matchJson is! Map) return null;
    final match = MolkkyMatch.fromJson(Map<String, dynamic>.from(matchJson));
    final appUserId = (map['appUserId'] as String?) ?? '';
    final progressRaw = map['progress'];
    final progress =
        progressRaw is Map ? Map<String, dynamic>.from(progressRaw) : null;
    return ResumeSnapshot(
      match: match,
      appUserId: appUserId,
      savedAt: savedAt,
      progress: progress,
    );
  } catch (e) {
    debugPrint('loadResumableMatch failed: $e');
    return null;
  }
}

const String _kAppVersion = '2.0.16+200';
// フッター表示用（pubspec.yaml の version と手動で同期する）
const String _kDisplayVersion = 'v2.0.16';

/// Web 版で公開しているプライバシーポリシー URL。App Store / Play Store 審査で
/// 参照される公式ページ。フッターからも外部ブラウザで開けるようにする。
const String _kPrivacyPolicyUrl =
    'https://easy-molkky-score.ikegam1.com/privacy.html';

/// 累計試合完了数（勝者確定 or 引き分けを1件としてカウント）。
/// 3件以上で Google Play In-App Review を試合終了直後に発火させる。
const String _kCompletedMatchCountPrefsKey = 'completed_match_count_v1';

/// アプリ内評価ダイアログを最低 1 度以上表示済みかどうか。
/// 再表示の抑制は Play 側 quota に任せるためのフラグではなく、
/// isAvailable → requestReview の副作用ログ用の marker。
/// (現状は Play が同一ユーザーへの再表示を throttle するので
/// アプリ側からは 3 試合閾値のみを管理する)
const String _kInAppReviewLastRequestedAtKey = 'in_app_review_last_ms_v1';

/// 試合終了ダイアログの「完了」を押下したときに呼び出す。
/// 累計試合完了数をインクリメントし、3件以上に達したら Google Play
/// In-App Review を発火させる（Android のみ、iOS/Web/その他プラットフォーム
/// では no-op）。表示頻度の抑制は Play 側 quota に委ねているため、
/// アプリ側は 3 試合閾値のみを管理する。
Future<void> _handleMatchFinishedAndMaybeRequestReview() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final next = (prefs.getInt(_kCompletedMatchCountPrefsKey) ?? 0) + 1;
    await prefs.setInt(_kCompletedMatchCountPrefsKey, next);
    if (kIsWeb) return;
    if (!Platform.isAndroid) return;
    if (next < 3) return;
    final inAppReview = InAppReview.instance;
    if (!await inAppReview.isAvailable()) return;
    await inAppReview.requestReview();
    await prefs.setInt(
      _kInAppReviewLastRequestedAtKey,
      DateTime.now().millisecondsSinceEpoch,
    );
  } catch (_) {
    // 評価導線は best-effort。失敗しても試合終了フローに影響させない。
  }
}

/// 物理キーボード入力からスコアへのマッピング。
/// 0=ミス、1〜9=ピン番号、numpadMultiply=10、numpadSubtract=11、numpadAdd=12。
/// テスト容易性のためトップレベルに公開。
final Map<LogicalKeyboardKey, int> kKeyboardScoreMap = {
  LogicalKeyboardKey.numpad0: 0,
  LogicalKeyboardKey.digit0: 0,
  LogicalKeyboardKey.numpad1: 1,
  LogicalKeyboardKey.digit1: 1,
  LogicalKeyboardKey.numpad2: 2,
  LogicalKeyboardKey.digit2: 2,
  LogicalKeyboardKey.numpad3: 3,
  LogicalKeyboardKey.digit3: 3,
  LogicalKeyboardKey.numpad4: 4,
  LogicalKeyboardKey.digit4: 4,
  LogicalKeyboardKey.numpad5: 5,
  LogicalKeyboardKey.digit5: 5,
  LogicalKeyboardKey.numpad6: 6,
  LogicalKeyboardKey.digit6: 6,
  LogicalKeyboardKey.numpad7: 7,
  LogicalKeyboardKey.digit7: 7,
  LogicalKeyboardKey.numpad8: 8,
  LogicalKeyboardKey.digit8: 8,
  LogicalKeyboardKey.numpad9: 9,
  LogicalKeyboardKey.digit9: 9,
  LogicalKeyboardKey.numpadMultiply: 10,
  LogicalKeyboardKey.numpadSubtract: 11,
  LogicalKeyboardKey.numpadAdd: 12,
};

String _getPlatform() {
  if (kIsWeb) return 'web';
  return defaultTargetPlatform.toString().split('.').last;
}

// --- Localization Support ---
class L10n {
  final Locale locale;
  L10n(this.locale);

  static L10n of(BuildContext context) {
    try {
      return Localizations.of<L10n>(context, L10n) ?? L10n(const Locale('ja'));
    } catch (_) {
      return L10n(const Locale('ja'));
    }
  }

  static const Map<String, Map<String, String>> _values = {
    'en': {
      'app_title': 'Easy Molkky Score',
      'player_name': 'Player Name',
      'start_game': 'Start Game',
      'match_history': 'History',
      'throw_order_roulette': 'Throw Order Roulette',
      'throw_order_roulette_title': 'Throw Order Roulette',
      'throw_order_roulette_spinning': 'Spinning…',
      'cancel': 'Cancel',
      'game_mode': 'Game Mode',
      'sets_count': 'Sets: {n}',
      'race_to': 'First to {n} sets',
      'set_n': 'Set {n}',
      'set_n_short': 'SET {n}',
      'decisive_confirm_title': 'Finish the match?',
      'throw_edit_title': 'Fix turn {turn}: {name}',
      'throw_edit_done': 'Fixed turn {turn} for {name}: {from} → {to}',
      'throw_edit_cancel': 'Cancel',
      'decisive_confirm_body':
          'This throw ends the match with {name} winning. Is that correct?',
      'decisive_confirm_draw':
          'This throw ends the match in a draw. Is that correct?',
      'decisive_confirm_ok': 'Finish',
      'decisive_confirm_cancel': 'Go back',
      'fmt_race_to_short': 'First to {n}',
      'fmt_sets_short': '{n} Sets',
      'fmt_hyakin_short': 'Hyakin',
      'fmt_self5_short': 'Self 5',
      'fmt_self6_short': 'Self 6',
      'fmt_three_game_short': '3 Sets',
      'extend_sets': 'Add a set',
      'extend_sets_to': 'Change to {label}',
      'turn_n': 'Turn {n}',
      'turn_label': 'T',
      'points': 'Pts',
      'total': 'Total',
      'confirm': 'Confirm',
      'undo': 'Undo',
      'miss': 'Miss',
      'history_title': 'Match History',
      'winner_is': '{name} Wins!',
      'win_5turns': '{name} wins in 5 turns!',
      'win_last': '{name} breaks from last position!',
      'win_2miss': '{name} wins with 2 misses on the line!',
      'win_burst': '{name} wins after a burst!',
      'next_set': 'Next Set',
      'resume_paused_match': 'Resume the interrupted match',
      'final_result': 'Final Result',
      'match_over': 'Match Over',
      'winner_crown': 'Winner: {name}',
      'finish': 'Finish',
      'anonymous_id': 'Firebase ID: {id}',
      'loading_history': 'Loading history...',
      'no_history': 'No match history yet.',
      'error': 'Error: {msg}',
      'max_players_reached': 'Max 8 players allowed',
      'team_mode': 'Team match',
      'team_count': 'Teams',
      'team_n': 'Team {n}',
      'team_name_title': 'Team names',
      'team_name_hint': 'Start as is, or rename them',
      'team_shuffle': 'Shuffle teams',
      'regular_players': 'Regulars',
      'regular_register': 'Register',
      'regular_manage': 'Add / Edit',
      'regular_empty': 'No one registered yet',
      'regular_add_hint': 'Add by name',
      'regular_rename': 'Rename',
      'regular_delete': 'Delete',
      'regular_delete_confirm': 'Remove "{name}" from the regulars?',
      'team_tips': 'Setting up a team match',
      'team_tips_1':
          'The number next to each name is the team that player belongs to. Tap it to change.',
      'team_tips_2': 'Change how many teams there are with "Teams" (2-4).',
      'team_tips_3':
          'After you press Start, you can name the teams (or just start).',
      'team_needs_member': 'Every team needs at least one player',
      'team_order_edit': 'Throw order in team',
      'player_entry_open': 'Add / edit players ({n})',
      'player_entry_open_empty': 'Add players',
      'player_entry_title': 'Add players',
      'player_entry_added': 'Added ({n})',
      'player_entry_close': 'Close',
      'duplicate_name': 'Name already exists',
      'name_too_long': 'Max 20 characters',
      'reorder_hint': 'Adjust throw order for next set',
      'switch_lang': 'Language: English',
      'reach_msg': '{name}, {n} to win! 🎯',
      'self5turn_solo_only': 'Self 5-Turn is solo only (1 player)',
      'self5turn_mode': 'Self 5-Turn (solo)',
      'self5turn_challenge_n': 'Challenge {n}',
      'self5turn_success': 'Success! 🎉',
      'self5turn_failure': 'Failed...',
      'consecutive_success': 'Streak: {n}',
      'next_challenge': 'Next Challenge',
      'back_to_top': 'Back to Top',
      'help_title': 'How to Play',
      'theme_light': 'Display: Light',
      'theme_dark': 'Display: Dark',
      'theme_system': 'Display: Match device',
      'pts': 'pts',
      'annotation_tip_title': 'Tips',
      'annotation_tip_circle': 'Re-tap within 0.3s → ◯ (single-pin shot)',
      'annotation_tip_square':
          'Long-press + flick up → □ (multi-pin exact count)',
      'annotation_tip_yose': 'Long-press + flick left → Nearness (← overlaid)',
      'annotation_tip_tobashi':
          'Long-press + flick right → Flying (↑ overlaid)',
      'annotation_tip_circle_flick':
          'Long-press + flick down → ◯ (same as re-tap)',
      'annotation_tip_note':
          'Annotations appear in the score table, history, and result card.',
      'hyakin_mode': 'Hyakin (表裏 2 sets)',
      'three_game_mode': '3-Game (3 sets)',
      'three_game_co_win': 'Co-winners: {names}',
      'self5turn_fail_1': 'So close! Keep it up! 😤',
      'self5turn_fail_2_3': 'Not bad at all! 👍',
      'self5turn_fail_4_5': 'Seriously!? That\'s amazing! 🤩',
      'self5turn_fail_6_8': 'Incredible! I can\'t believe it! 😱',
      'self5turn_fail_9plus': 'Are you a pro?! The legendary {name}!! 🏆',
      'self6turn_mode': 'Self 6-Turn (solo)',
      'self6turn_solo_only': 'Self 6-Turn is solo only (1 player)',
      'match_history_filter': 'Filter',
      'filter_all': 'All',
      'filter_normal': 'Match',
      'filter_incomplete': 'Unfinished',
      'incomplete_badge': 'Unfinished',
      'incomplete_note':
          'This match was interrupted before it was decided. '
          'Results are kept up to the last finished set.',
      'filter_self5turn': 'Self 5-Turn',
      'filter_self6turn': 'Self 6-Turn',
      'match_history_sort': 'Sort',
      'sort_date_desc': 'Date ↓',
      'sort_date_asc': 'Date ↑',
      'sort_streak_desc': 'Streak ↓',
      'early_end': 'Early End',
      'match_draw': '🤝 Draw!',
      'match_draw_detail': 'Same sets won and total score — it\'s a draw!',
      'no_limit': 'No limit',
      'turn_limit_setting': 'Turn limit per set',
      'time_limit_setting': 'Match time limit',
      'minutes_suffix': '{n} min',
      'match_timer_start': 'Start Match',
      'time_limit_reached': 'Time limit reached.',
      'end_now': 'End',
      'continue_game': 'Continue',
      'time_limit_finish_detail': 'Finish the match with the current score?',
      'set_draw': 'Set Draw',
      'set_draw_detail': 'Top score is tied, so this set is a draw.',
      'turn_limit_win': '{name} wins on score after the turn limit!',
      'time_up_match_over': 'Match ended due to time limit.',
      'last_turn': 'Last Turn',
    },
    'ja': {
      'app_title': 'Easy Molkky Score',
      'player_name': 'プレイヤー名',
      'start_game': 'ゲーム開始',
      'match_history': '戦績確認',
      'throw_order_roulette': '投げ順ルーレット',
      'throw_order_roulette_title': '投げ順ルーレット',
      'throw_order_roulette_spinning': '回転中…',
      'cancel': 'キャンセル',
      'game_mode': '試合形式',
      'sets_count': '{n}番 ({n}セット)',
      'race_to': '{n}先 ({n}本先取)',
      'set_n': '第 {n} セット',
      'set_n_short': 'SET {n}',
      'decisive_confirm_title': '試合を終わりにしますか？',
      'throw_edit_title': '{turn}ターン目 {name} の点数を訂正',
      'throw_edit_done': '{turn}ターン目 {name}: {from} → {to} に訂正しました',
      'throw_edit_cancel': 'キャンセル',
      'decisive_confirm_body': 'この入力で {name} さんの勝利で決着が着きますが、よろしいですか？',
      'decisive_confirm_draw': 'この入力で引き分けで決着が着きますが、よろしいですか？',
      'decisive_confirm_ok': '決着にする',
      'decisive_confirm_cancel': '入力をやり直す',
      'fmt_race_to_short': '{n}先',
      'fmt_sets_short': '{n}番',
      'fmt_hyakin_short': '百均',
      'fmt_self5_short': 'セルフ5',
      'fmt_self6_short': 'セルフ6',
      'fmt_three_game_short': '3番',
      'extend_sets': 'セット数を追加',
      'extend_sets_to': '{label} に変更',
      'turn_n': 'ターン {n}',
      'turn_label': 'ターン',
      'points': '得点',
      'total': '合計',
      'confirm': '決定',
      'undo': '戻る',
      'miss': 'ミス',
      'history_title': '全セット履歴',
      'winner_is': '{name} さんが勝利！',
      'win_5turns': '{name} さん、5ターンで完勝！',
      'win_last': '{name} さん、後攻からのブレイクです！',
      'win_2miss': '{name} さん、2ミスからの1投で勝利！',
      'win_burst': '{name} さん、逆転勝利！',
      'next_set': '次のセットへ',
      'resume_paused_match': '中断された試合を再開する',
      'final_result': '最終結果へ',
      'match_over': '🎊 マッチ終了 🎊',
      'winner_crown': '優勝: {name} さん',
      'finish': '終了',
      'anonymous_id': 'Firebase ID: {id}',
      'loading_history': '戦績データを準備中です...',
      'no_history': 'まだ戦績がありません',
      'error': 'エラー: {msg}',
      'max_players_reached': '最大8人まで登録可能です',
      'team_mode': 'チーム戦',
      'team_count': 'チーム数',
      'team_n': 'チーム{n}',
      'team_name_title': 'チーム名',
      'team_name_hint': 'そのままでも始められます',
      'team_shuffle': 'チーム分けをシャッフル',
      'regular_players': 'いつものプレイヤー',
      'regular_register': '登録する',
      'regular_manage': '追加・編集',
      'regular_empty': 'まだ登録がありません',
      'regular_add_hint': '名前を入れて追加',
      'regular_rename': '名前を変える',
      'regular_delete': '消す',
      'regular_delete_confirm': '「{name}」をいつものプレイヤーから消しますか？',
      'team_tips': 'チーム戦の設定のしかた',
      'team_tips_1': '名前の右にある数字が、その人のチームです。押すと変えられます',
      'team_tips_2': 'チームの数は「チーム数」で変えられます（2〜4）',
      'team_tips_3': 'ゲーム開始を押すとチーム名を決める画面が出ます（そのままでも始められます）',
      'team_needs_member': '全てのチームに 1 人以上入れてください',
      'team_order_edit': 'チーム内の投げ順',
      'player_entry_open': 'プレイヤーを追加・編集 ({n}人)',
      'player_entry_open_empty': 'プレイヤーを追加',
      'player_entry_title': 'プレイヤーを追加',
      'player_entry_added': '追加済み ({n}人)',
      'player_entry_close': '閉じる',
      'duplicate_name': 'その名前は既に登録されています',
      'name_too_long': '名前は20文字以内で入力してください',
      'reorder_hint': '次セットの投げ順を調整できます',
      'switch_lang': '言語: 日本語',
      'reach_msg': '{name} さん、{n}でアガリです🎯',
      'self5turn_solo_only': 'セルフ5ターンは1名専用です',
      'self5turn_mode': 'セルフ5ターン（1人用）',
      'self5turn_challenge_n': 'チャレンジ {n}',
      'self5turn_success': '成功！🎉',
      'self5turn_failure': '失敗...',
      'consecutive_success': '連続成功: {n}回',
      'next_challenge': '次のチャレンジへ',
      'back_to_top': 'トップへ',
      'help_title': '使い方',
      'theme_light': '画面: ライト',
      'theme_dark': '画面: ダーク',
      'theme_system': '画面: 端末に合わせる',
      'pts': '点',
      'annotation_tip_title': 'Tips',
      'annotation_tip_circle': '再タップ（0.3秒以内に同じボタン）→ ◯囲み（単品狙い成功）',
      'annotation_tip_square': '長押し中に上フリック → □囲み（本数ガシャ成功）',
      'annotation_tip_yose': '長押し中に左フリック → 寄せ成功（数字に ← を重ねて表示）',
      'annotation_tip_tobashi': '長押し中に右フリック → 飛ばし成功（数字に ↑ を重ねて表示）',
      'annotation_tip_circle_flick': '長押し中に下フリック → ◯囲み（同上）',
      'annotation_tip_note': 'アノテーションはスコア表・戦績・結果カードにも反映されます。',
      'hyakin_mode': '100均（表裏2セット）',
      'three_game_mode': '3番（3セット）',
      'three_game_co_win': '共同優勝: {names}',
      'self5turn_fail_1': '惜しい！まだまだこれから！😤',
      'self5turn_fail_2_3': 'なかなかやりますね！👍',
      'self5turn_fail_4_5': 'マジで！？凄いです！🤩',
      'self5turn_fail_6_8': '凄いです！信じられません！😱',
      'self5turn_fail_9plus': 'プロですか？世界の{name}！！🏆',
      'self6turn_mode': 'セルフ6ターン（1人用）',
      'self6turn_solo_only': 'セルフ6ターンは1名専用です',
      'match_history_filter': 'フィルター',
      'filter_all': 'すべて',
      'filter_normal': '通常試合',
      'filter_incomplete': '未完了の試合',
      'incomplete_badge': '未完了',
      'incomplete_note': '決着する前に中断された試合です。最後に終わったセットまでの結果が残っています。',
      'filter_self5turn': 'セルフ5ターン',
      'filter_self6turn': 'セルフ6ターン',
      'match_history_sort': '並び替え',
      'sort_date_desc': '日付 ↓',
      'sort_date_asc': '日付 ↑',
      'sort_streak_desc': '連続 ↓',
      'early_end': '早期終了',
      'match_draw': '🤝 引き分け！',
      'match_draw_detail': 'セット数・合計点数が同じため引き分けです！',
      'no_limit': '制限無し',
      'turn_limit_setting': 'ターン制限設定',
      'time_limit_setting': '試合時間制限',
      'minutes_suffix': '{n}分',
      'match_timer_start': '試合開始',
      'time_limit_reached': '制限時間になりました',
      'end_now': '終了',
      'continue_game': '継続',
      'time_limit_finish_detail': '現在の点数で試合を終了しますか？',
      'set_draw': 'このセットは引き分け',
      'set_draw_detail': 'トップの点数が同じため、このセットは引き分けです。',
      'turn_limit_win': '{name} さん、ターン制限終了時点の最高得点で勝利！',
      'time_up_match_over': '制限時間のため試合終了です。',
      'last_turn': 'ラストターン',
    },
  };

  String get(String key, {Map<String, String>? args}) {
    String lang = locale.languageCode.startsWith('ja') ? 'ja' : 'en';
    String value = _values[lang]?[key] ?? _values['en']![key] ?? key;
    if (args != null) {
      args.forEach((k, v) => value = value.replaceAll('{$k}', v));
    }
    return value;
  }
}

class L10nDelegate extends LocalizationsDelegate<L10n> {
  const L10nDelegate();
  @override
  bool isSupported(Locale locale) => true;
  @override
  Future<L10n> load(Locale locale) async => L10n(locale);
  @override
  bool shouldReload(L10nDelegate old) => false;
}

/// 背の低い画面 (横向き・キーボード表示中) では、ダイアログの余白と
/// 見出しを詰める (利用者の報告 2026-12-15: 横向きで入力欄が潰れて消えた)。
///
/// **常に Theme で包む。** 包む・包まないを切り替えると、下の Navigator が
/// 作り直されて画面が消える。
Widget _compactDialogsBuilder(BuildContext context, Widget? child) {
  return Theme(
    data: compactDialogTheme(Theme.of(context), MediaQuery.of(context)),
    child: child ?? const SizedBox.shrink(),
  );
}

/// ヘルプに Android 固有の説明 (Gboard・Android の設定) を出すか。
///
/// **iOS 版では出さない。** App Store 審査ガイドライン 2.3.10 は、アプリ内に
/// 他のモバイルプラットフォームの名前を出さないよう求めている (利用者の判断
/// 2026-12-15)。Web (ブラウザ) は審査の対象外なので出す。
bool get _showAndroidHelp =>
    kIsWeb || defaultTargetPlatform == TargetPlatform.android;

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  } catch (e) {
    debugPrint("Firebase init error: $e");
  }
  if (!kIsWeb && !Platform.isAndroid) {
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
      ),
    );
  }
  // **画面の明暗は runApp より前に読む。** 後から読むと、ダークを選んだ
  // 人の起動直後に一瞬ライトが出る。
  ThemeMode themeMode = ThemeMode.light;
  try {
    final prefs = await SharedPreferences.getInstance();
    themeMode = parseThemeMode(prefs.getString(kThemeModePrefsKey));
  } catch (_) {}
  runApp(EasyMolkkyApp(initialThemeMode: themeMode));
}

class EasyMolkkyApp extends StatefulWidget {
  const EasyMolkkyApp({super.key, this.initialThemeMode = ThemeMode.light});

  /// 起動時の画面の明暗 (保存済みの設定)。
  final ThemeMode initialThemeMode;

  static _EasyMolkkyAppState of(BuildContext context) =>
      context.findAncestorStateOfType<_EasyMolkkyAppState>()!;

  /// アプリの外 (テストで画面だけを組んだとき) では null。
  static _EasyMolkkyAppState? maybeOf(BuildContext context) =>
      context.findAncestorStateOfType<_EasyMolkkyAppState>();

  @override
  State<EasyMolkkyApp> createState() => _EasyMolkkyAppState();
}

class _EasyMolkkyAppState extends State<EasyMolkkyApp> {
  late ThemeMode _themeMode = widget.initialThemeMode;

  ThemeMode get themeMode => _themeMode;

  /// 画面の明暗を切り替えて保存する。
  Future<void> setThemeMode(ThemeMode mode) async {
    setState(() => _themeMode = mode);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kThemeModePrefsKey, themeModeToPref(mode));
    } catch (_) {}
  }

  Locale? _locale;
  String? _liveIdFromUrl;
  String? _remoteTokenFromUrl;

  @override
  void initState() {
    super.initState();
    _detectLiveUrl();
    _loadLocale();
  }

  void _detectLiveUrl() {
    if (!kIsWeb) return;
    // ハッシュベースルーティングを使用（HTTP 200を返すため）
    // 例: https://easy-molkky-score.ikegam1.com/#/live/abc123
    final fragment = Uri.base.fragment;
    // 別のスマホから点数を入れるページ (#/remote/<合言葉>)。
    // OBS 用の #/live/ とは別。
    _remoteTokenFromUrl = parseRemoteToken(fragment);
    final pattern = RegExp(r'^/?live/([A-Za-z0-9]+)/?$');
    final match = pattern.firstMatch(fragment);
    if (match != null) {
      _liveIdFromUrl = match.group(1);
    }
  }

  Future<void> _loadLocale() async {
    final prefs = await SharedPreferences.getInstance();
    final String? langCode = prefs.getString('user_lang');
    if (langCode != null) {
      setState(() {
        _locale = Locale(langCode);
      });
    }
  }

  Future<void> setLocale(Locale locale) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('user_lang', locale.languageCode);
    setState(() {
      _locale = locale;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_remoteTokenFromUrl != null) {
      return MaterialApp(
        title: 'Easy Molkky Score - 入力',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: _themeMode,
        locale: _locale,
        localizationsDelegates: const [
          L10nDelegate(),
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('ja'), Locale('en')],
        builder: _compactDialogsBuilder,
        home: RemotePadPage(
          token: _remoteTokenFromUrl!,
          version: _kDisplayVersion,
        ),
      );
    }
    if (_liveIdFromUrl != null) {
      return MaterialApp(
        title: 'Easy Molkky Score - Live',
        debugShowCheckedModeBanner: false,
        // ライブ表示 (配信に重ねて使う) はテーマを切り替えない。背景は透明。
        theme: AppTheme.light.copyWith(
          scaffoldBackgroundColor: Colors.transparent,
          canvasColor: Colors.transparent,
        ),
        locale: _locale,
        localizationsDelegates: const [
          L10nDelegate(),
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('ja'), Locale('en')],
        builder: _compactDialogsBuilder,
        home: LiveDisplayPage(liveId: _liveIdFromUrl!),
      );
    }
    return MaterialApp(
      title: 'Easy Molkky Score',
      // 見た目はデザインシステム (lib/ui/) で決める。画面側で色を直書きしない。
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: _themeMode,
      locale: _locale,
      localizationsDelegates: const [
        L10nDelegate(),
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('ja'), Locale('en')],
      builder: _compactDialogsBuilder,
      localeResolutionCallback: (locale, supportedLocales) {
        if (_locale != null) return _locale;
        if (locale != null && locale.languageCode.startsWith('en'))
          return const Locale('en');
        return const Locale('ja');
      },
      navigatorObservers: <NavigatorObserver>[appRouteObserver],
      home: const SetupScreen(),
    );
  }
}

/// Sign in with Apple (Web / Android の web-based flow で必要な Services ID)。
///
/// Firebase Console (Authentication → Sign-in method → Apple) で登録する
/// Services ID と、その OAuth 応答を受け取る redirect URI を指定する。
/// iOS / macOS ネイティブ経路では **使われない** (SignInWithApple が
/// bundle identifier を自動で使うため)。
///
/// **セットアップ手順** (別 docs 参照):
/// 1. Apple Developer Portal → Certificates, IDs & Profiles → Identifiers で
///    App ID `com.ikegam1.simple-molkky-score` を作り、Sign in with Apple
///    capability を有効化。
/// 2. 同ポータル → Identifiers → 「+」→ **Services IDs** を選び、
///    `com.ikegam1.simple-molkky-score.web` 等の識別子を作成。
///    Domains and Subdomains: `simple-molkky-score.firebaseapp.com`
///    Return URLs: `https://simple-molkky-score.firebaseapp.com/__/auth/handler`
///    (Firebase Hosting を使っている場合は追加でカスタムドメインも登録)
/// 3. Keys → 「+」で Sign in with Apple 用の Private Key を発行、
///    Key ID / .p8 をダウンロード。
/// 4. Firebase Console → Authentication → Sign-in method → Apple を enable。
///    Services ID / Team ID / Key ID / Private Key を貼り付け。
const String _kAppleServicesId = 'com.ikegam1.simple-molkky-score.web';
const String _kAppleWebRedirectUri =
    'https://simple-molkky-score.firebaseapp.com/__/auth/handler';

/// トップ画面に戻ってきたことを知るための見張り。
///
/// 中断された試合の再開導線は、トップに戻るたびに読み直す必要がある。
/// 試合画面を開いた側の `.then` だけで読み直すと、試合画面が
/// `pushReplacement` で入れ替わる経路 (セルフモードの「次のチャレンジ」)
/// で**入れ替わった瞬間**に読み直してしまい、実際にトップへ戻ったときの
/// 状態とずれる。トップ画面自身が「上の画面が閉じた」を受け取る。
final RouteObserver<ModalRoute<void>> appRouteObserver =
    RouteObserver<ModalRoute<void>>();

class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key});
  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> with RouteAware {
  final List<Player> _registeredPlayers = [];
  final TextEditingController _nameController = TextEditingController();
  final FocusNode _nameFocusNode = FocusNode();
  int _selectedModeKey = 3;

  /// チーム戦かどうか。
  ///
  /// **名簿 (_registeredPlayers) は個人のまま持つ。** チームは試合を
  /// 始めるときに組み立てる。こうすると履歴・並べ替え・保存の仕組みを
  /// そのまま使える。
  bool _teamMode = false;

  /// チームの数。
  int _teamCount = 2;

  /// 誰がどのチームか。`プレイヤー id → チームの番号 (0 始まり)`。
  final Map<String, int> _teamAssign = <String, int>{};
  int _selectedTurnLimit = 0;
  int _selectedTimeLimitMinutes = 0;
  String _firebaseUid = "";

  /// 中断された試合。30 分以内のものがあればトップに再開の導線を出す。
  ResumeSnapshot? _resumable;
  final _uuid = const Uuid();
  bool _isGoogleLinked = false;
  bool _isAppleLinked = false;
  // 投げ順ルーレット: ON にすると _startMatch 時に順番をランダム化する
  // ルーレット演出ダイアログを挟む (2 名以上の時のみ意味を持つ)。
  bool _useThrowOrderRoulette = false;
  // 横レイアウト判定をキーボード表示で揺らさないためのヘルパー
  final LandscapeDetector _landscapeDetector = LandscapeDetector();

  // --- プレイヤー名サジェスト用の状態 ---
  List<PlayerNameHistoryEntry> _nameHistory = <PlayerNameHistoryEntry>[];
  // IME 変換前の「かな入力」を alias 用に控えておく。
  String _pendingRawAlias = '';
  // 3 秒無入力タイマー。空欄フォーカス継続でよく使う順の全候補を表示する。
  Timer? _idleSuggestionTimer;
  bool _forceShowAllSuggestions = false;

  /// 候補を手で引っ込めたか。
  ///
  /// **出しっぱなしだと邪魔になる** (ユーザ報告 2026-12-03)。
  /// 候補の外をタップしたら引っ込める。
  ///
  /// **3 秒たっても戻さない。** 意図して消したのに勝手に出てくると
  /// 消した意味が無い (ユーザ指示 2026-12-03)。**また打ち始めたときだけ**
  /// 戻す。
  bool _suggestionsDismissed = false;
  // 空欄フォーカス継続 → 全候補表示までの待機時間。
  static const Duration _kIdleSuggestionDelay = Duration(seconds: 3);
  // ひらがな・カタカナ・英数字・長音のみで構成されているか判定する正規表現。
  static final RegExp _kanaOnlyPattern = RegExp(r'^[ぁ-ゟ゠-ヿa-zA-Z0-9ー]+$');

  @override
  void initState() {
    super.initState();
    _nameController.addListener(_onNameControllerChanged);
    _nameFocusNode.addListener(_onFocusChanged);
    _initApp();
    _loadNameHistory();
    _loadTeamNameHistory();
    _loadRegularPlayers();
    _loadTeamSettings();
    _loadResumable();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null) appRouteObserver.subscribe(this, route);
  }

  /// 上に重なっていた画面 (試合画面など) が閉じて、トップが見えた。
  ///
  /// **試合の途中でトップに戻ったら「中断された試合を再開する」を出す**
  /// (live と同じ動き。以前は起動時と再開から戻ったときしか読み直して
  /// おらず、ふつうに始めた試合では出なかった。ユーザ報告 2026-12-19)。
  @override
  void didPopNext() {
    // **読み直すまでは前のカードを隠す。** 保存・削除を待っている間に
    // 前の試合の「再開」「破棄」を押せると、新しい試合の中断データを
    // 消したり、古い試合を再開したりできてしまう (codex 指摘 2026-12-19)。
    if (_resumable != null) setState(() => _resumable = null);
    _loadResumable();
  }

  @override
  void dispose() {
    appRouteObserver.unsubscribe(this);
    _cancelIdleTimer();
    _nameController.removeListener(_onNameControllerChanged);
    _nameFocusNode.removeListener(_onFocusChanged);
    _nameController.dispose();
    _nameFocusNode.dispose();
    super.dispose();
  }

  /// 何回目の読み込みか。古い読み込みが後から終わっても上書きしない。
  int _resumableLoadGen = 0;

  /// トップ画面に「中断された試合を再開する」導線を出すために読み込む。
  Future<void> _loadResumable() async {
    final gen = ++_resumableLoadGen;
    final snap = await loadResumableMatch();
    if (!mounted || gen != _resumableLoadGen) return;
    setState(() => _resumable = snap);
  }

  void _resumeMatch() {
    final snap = _resumable;
    if (snap == null) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder:
            (c) => GameScreen(
              // 保存時の appUserId を使う。
              appUserId:
                  snap.appUserId.isNotEmpty ? snap.appUserId : _firebaseUid,
              match: snap.match,
              appLocale: Localizations.localeOf(context),
              // 中断時の UI 進行状態 (currentTurnInSet / 現在のプレイヤー等) を
              // 復元させる。null なら旧スナップショット形式扱いで初期値で開始。
              resumeProgress: snap.progress,
            ),
      ),
    );
    // 戻ってきたときの読み直しは [didPopNext] で行う。
  }

  /// スナップショットを明示的に破棄する (ユーザが「破棄」を選んだ時)。
  Future<void> _discardResumable() async {
    await clearMatchSnapshot();
    if (!mounted) return;
    setState(() => _resumable = null);
  }

  Widget _buildResumeCard() {
    final snap = _resumable;
    if (snap == null) return const SizedBox.shrink();
    final now = DateTime.now();
    final elapsed = now.difference(snap.savedAt);
    String elapsedLabel;
    if (elapsed.inMinutes < 1) {
      elapsedLabel = 'たった今';
    } else {
      elapsedLabel = '${elapsed.inMinutes} 分前';
    }
    final playerNames = snap.match.players.map((p) => p.name).join(', ');
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: context.colors.warningSoft,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: context.colors.warningBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.history, color: context.colors.warning, size: 20),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '中断された試合があります ($elapsedLabel)',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: context.colors.warningInk,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            'プレイヤー: $playerNames / セット ${snap.match.currentSetIndex}',
            style: TextStyle(fontSize: 11, color: context.colors.warningInk),
          ),
          const SizedBox(height: 6),
          Row(
            children: <Widget>[
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _resumeMatch,
                  icon: const Icon(Icons.play_arrow, size: 18),
                  label: Text(L10n.of(context).get('resume_paused_match')),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: context.colors.warning,
                    foregroundColor: context.colors.onWarning,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              TextButton(
                onPressed: _discardResumable,
                child: Text(
                  '破棄',
                  style: TextStyle(
                    fontSize: 12,
                    color: context.colors.warningInk,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _initApp() async {
    try {
      final currentUser = FirebaseAuth.instance.currentUser;
      if (currentUser != null) {
        final isGoogle = currentUser.providerData.any(
          (p) => p.providerId == 'google.com',
        );
        final isApple = currentUser.providerData.any(
          (p) => p.providerId == 'apple.com',
        );
        setState(() {
          _firebaseUid = currentUser.uid;
          _isGoogleLinked = isGoogle;
          _isAppleLinked = isApple;
        });
      } else {
        final userCredential = await FirebaseAuth.instance.signInAnonymously();
        setState(() {
          _firebaseUid = userCredential.user!.uid;
        });
      }
    } catch (e) {
      debugPrint("Auth Error: $e");
    }
    final prefs = await SharedPreferences.getInstance();
    final List<String>? savedJsonList = prefs.getStringList('saved_players_v2');
    if (savedJsonList != null) {
      final List<Player> loadedPlayers =
          savedJsonList.map((jsonStr) {
            final Map<String, dynamic> data = jsonDecode(jsonStr);
            return Player(id: data['id'], name: data['name'], initialOrder: 0);
          }).toList();
      setState(() {
        _registeredPlayers.addAll(loadedPlayers);
      });
    }
  }

  Future<void> _savePlayers() async {
    final prefs = await SharedPreferences.getInstance();
    final List<String> jsonList =
        _registeredPlayers
            .map((p) => jsonEncode({'id': p.id, 'name': p.name}))
            .toList();
    await prefs.setStringList('saved_players_v2', jsonList);
    // **チームの設定も一緒に残す。** 名簿だけ残って割り当てが消えると、
    // 開き直すたびに組み直すことになる。
    await prefs.setBool('team_mode', _teamMode);
    await prefs.setInt('team_count', _teamCount);
    await prefs.setString('team_assign', jsonEncode(_teamAssign));
  }

  Future<void> _loadTeamSettings() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final raw = prefs.getString('team_assign');
    setState(() {
      _teamMode = prefs.getBool('team_mode') ?? false;
      _teamCount = prefs.getInt('team_count') ?? 2;
      _teamAssign.clear();
      if (raw != null && raw.isNotEmpty) {
        try {
          final m = jsonDecode(raw);
          if (m is Map) {
            m.forEach((k, v) {
              if (v is num) _teamAssign['$k'] = v.toInt();
            });
          }
        } catch (_) {
          // 壊れていたら既定 (未設定) で始める。
        }
      }
      // 名簿が変わっていることがあるので、辻褄を合わせる。
      if (_teamMode) _ensureTeamAssign();
    });
  }

  Future<void> _loadNameHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(kPlayerNameHistoryPrefsKey);
    List<PlayerNameHistoryEntry> loaded;
    if (raw != null) {
      loaded = decodePlayerNameHistory(raw);
    } else {
      final legacy = prefs.getStringList(kLegacyRegisteredPlayersPrefsKey);
      loaded = seedHistoryFromLegacyPlayers(legacy);
      if (loaded.isNotEmpty) {
        await prefs.setStringList(
          kPlayerNameHistoryPrefsKey,
          encodePlayerNameHistory(loaded),
        );
      }
    }
    if (!mounted) return;
    setState(() {
      _nameHistory = loaded;
    });
  }

  Future<void> _saveNameHistory() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      kPlayerNameHistoryPrefsKey,
      encodePlayerNameHistory(_nameHistory),
    );
  }

  Future<void> _bumpNameHistory(String name, String alias) async {
    final updated = recordPlayerNameUsage(
      _nameHistory,
      name,
      alias: alias.isEmpty ? null : alias,
    );
    if (!mounted) return;
    _nameHistory = updated;
    // 開いているダイアログも描き直す (履歴はそちらに出ている)。
    _refreshNameEntry();
    await _saveNameHistory();
  }

  Future<void> _removeHistoryEntry(String name) async {
    final updated = removePlayerNameHistoryEntry(_nameHistory, name);
    if (!mounted) return;
    _nameHistory = updated;
    // 開いているダイアログも描き直す (履歴はそちらに出ている)。
    _refreshNameEntry();
    await _saveNameHistory();
  }

  List<PlayerNameHistoryEntry> _currentSuggestions() {
    final input = _nameController.text.trim();
    // 手で引っ込めている間は出さない。
    if (_suggestionsDismissed) return const <PlayerNameHistoryEntry>[];
    // 入力欄が空の場合は 3 秒無入力サジェストが有効な時だけ候補を出す。
    if (input.isEmpty && !_forceShowAllSuggestions) {
      return const <PlayerNameHistoryEntry>[];
    }
    return suggestPlayerNames(
      _nameHistory,
      input: input,
      excludeNames: _registeredPlayers.map((p) => p.name).toSet(),
    );
  }

  void _onNameControllerChanged() {
    final value = _nameController.value;
    final text = value.text;

    // 入力が空になった場合は IME 一時変数と 3 秒サジェスト状態をリセット。
    if (text.isEmpty) {
      _pendingRawAlias = '';
    } else if (value.composing.isValid && !value.composing.isCollapsed) {
      final start = value.composing.start;
      final end = value.composing.end;
      if (start >= 0 && end <= text.length && start < end) {
        final composing = text.substring(start, end);
        // 変換前と思しき「かな/英数字のみ」の間だけ保存。
        // 変換候補（漢字）が表示された後は上書きしない。
        if (_kanaOnlyPattern.hasMatch(composing)) {
          _pendingRawAlias = composing;
        }
      }
    }

    if (text.isEmpty) {
      _restartIdleTimer();
    } else {
      _cancelIdleTimer();
      if (_forceShowAllSuggestions) {
        _forceShowAllSuggestions = false;
      }
    }

    // 打ち始めたら、引っ込めていた候補をまた出してよい。
    _suggestionsDismissed = false;
    // **ダイアログも描き直す。** ここを親の setState だけにすると、
    // 打っている最中にサジェストが出ない (入力欄はダイアログの中にあり、
    // 別ルートなので親の再ビルドでは更新されない)。
    // ユーザ報告 2026-12-03:「D と打ってもサジェストがなかった」
    _refreshNameEntry();
  }

  void _onFocusChanged() {
    if (_nameFocusNode.hasFocus && _nameController.text.isEmpty) {
      _restartIdleTimer();
    } else {
      _cancelIdleTimer();
      if (_forceShowAllSuggestions) {
        _forceShowAllSuggestions = false;
      }
    }
    // フォーカス状態に応じて Dropdown 群の表示/非表示や
    // 3 秒サジェスト表示を反映するため、常に再ビルドをかける。
    if (mounted) {
      _refreshNameEntry();
    }
  }

  void _restartIdleTimer() {
    _cancelIdleTimer();
    _idleSuggestionTimer = Timer(_kIdleSuggestionDelay, () {
      if (!mounted) return;
      if (!_nameFocusNode.hasFocus) return;
      if (_nameController.text.isNotEmpty) return;
      // **手で引っ込めたものは戻さない** (ユーザ指示 2026-12-03)。
      // 「邪魔だから消した」のに 3 秒でまた出てきたら消した意味が無い。
      // また打ち始めたときだけ戻す。
      //
      // **いまは二重の歯止め。** 引っ込めた時点で `_cancelIdleTimer()` を
      // 呼んでいるので、ここには来ない。タイマーを回し直す経路が
      // あとから増えたときのために置いてある。
      if (_suggestionsDismissed) return;
      // **いつものプレイヤーを登録していたら、履歴は勝手に出さない**
      // (ユーザ要望 2026-12-07)。すぐ下に自分で選んだ顔ぶれが並ぶので、
      // そこに履歴が重なると邪魔になる。**打ち始めたときの候補は出す。**
      if (_regularPlayers.isNotEmpty) return;
      _forceShowAllSuggestions = true;
      _refreshNameEntry();
    });
  }

  void _cancelIdleTimer() {
    _idleSuggestionTimer?.cancel();
    _idleSuggestionTimer = null;
  }

  /// 入力欄外への「素のタップ」を拾って名前欄のフォーカスを外す。
  /// GestureDetector.onTap から呼ぶ想定。TextField 内や
  /// InkWell (サジェスト行, ボタン類) をタップした場合は
  /// 子側が gesture arena を勝ち取るのでこの callback は発火しない。
  void _dismissNameFocusIfActive() {
    if (_nameFocusNode.hasFocus) {
      _nameFocusNode.unfocus();
    }
  }

  /// 候補の外をタップしたときに引っ込める。
  void _dismissSuggestions() {
    if (_suggestionsDismissed) return;
    if (_currentSuggestions().isEmpty) return;
    _suggestionsDismissed = true;
    _cancelIdleTimer();
    _refreshNameEntry();
  }

  void _addFromSuggestion(String name) {
    // サジェストからの選択は IME 変換前入力に紐付かないので alias を空に戻す。
    _pendingRawAlias = '';
    // 直接名前で追加。_nameController.text 経由にすると
    // 直後の再ビルド／フォーカス変化と race して空文字を読むケースがある。
    _addNamed(name);
  }

  /// 開いている入力ダイアログを描き直すための口。
  ///
  /// **ダイアログは別ルートなので、親の setState では更新されない。**
  /// サジェストの絞り込み・3 秒後の全件表示・追加/削除はすべて親の state
  /// で動いているので、ここを経由して両方を描き直す。
  StateSetter? _entryDialogSetState;

  /// 名前入力まわりの再描画。開いているダイアログも一緒に描き直す。
  void _refreshNameEntry() {
    if (!mounted) return;
    setState(() {});
    _entryDialogSetState?.call(() {});
  }

  /// プレイヤー入力ダイアログを開くボタン。
  ///
  /// **入力欄をこの画面から追い出すのが目的。** 以前はここに TextField が
  /// あり、フォーカス中だけ試合形式の選択を隠していた。ところがゲーム開始
  /// ボタンは出たままだったので、**試合形式を見ないまま開始できてしまう**
  /// (ユーザ報告 2026-12-03)。
  /// チーム戦の切り替えとチーム数。
  ///
  /// **名簿は個人のまま**で、誰がどのチームかだけをここで決める。
  /// チームは試合を始めるときに組み立てる。
  /// 「いつものプレイヤー」の欄。**追加済みの下に出す**
  /// (ユーザ要望 2026-12-07)。
  ///
  /// - 登録が無ければ「登録する」だけ
  /// - あれば**名前を並べ、押すとその人が試合に入る** (ユーザ決定: 案A)
  /// - すでに入っている人は**押せない** (二重に入らないように)
  ///
  /// 見た目はボタンではなく**グレーのリンク調** (ユーザ指示)。
  /// チーム分けをランダムに振り直す (ユーザ要望 2026-12-07)。
  ///
  /// **人数はできるだけ均す** (5 人 2 チームなら 3 / 2)。手で振り分け
  /// 直すのは人数が増えるほど面倒なので。
  void _shuffleTeams() {
    if (_registeredPlayers.isEmpty) return;
    setState(() {
      _teamAssign
        ..clear()
        ..addAll(
          shuffleTeamAssign(roster: _registeredPlayers, teamCount: _teamCount),
        );
    });
    _savePlayers();
    _entryDialogSetState?.call(() {});
  }

  /// いつものプレイヤーを試合に入れる (ユーザ決定: 案A)。
  void _addRegularPlayerToMatch(String name) {
    // サジェストから選んだときと同じ。IME 変換前の控えは関係ない。
    _pendingRawAlias = '';
    _addNamed(name);
  }

  /// いつものプレイヤーの管理画面を出す。
  ///
  /// **追加ダイアログは一度閉じる** (ユーザ要望 2026-12-07)。2 枚重ねると
  /// 狭い画面で下が隠れる。**閉じたら追加ダイアログに戻す。**
  Future<void> _showRegularPlayersDialog() async {
    final wasEntryOpen = _entryDialogSetState != null;
    if (wasEntryOpen) Navigator.of(context).pop();
    await showDialog<void>(
      context: context,
      builder:
          (ctx) => _RegularPlayersDialog(
            initial: _regularPlayers,
            history: _nameHistory,
            onChanged: _saveRegularPlayers,
          ),
    );
    if (!mounted) return;
    if (wasEntryOpen) _showPlayerEntryDialog();
  }

  Widget _buildRegularPlayersSection(L10n t) {
    final entered = _registeredPlayers.map((p) => p.name);
    final linkStyle = TextStyle(
      fontSize: 13,
      color: context.colors.inkSecondary,
      decoration: TextDecoration.underline,
      decorationColor: context.colors.borderStrong,
    );
    final doneStyle = TextStyle(
      fontSize: 13,
      color: context.colors.inkMuted,
      decoration: TextDecoration.lineThrough,
      decorationColor: context.colors.border,
    );
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Divider(height: 14),
          Text(
            t.get('regular_players'),
            style: TextStyle(fontSize: 12, color: context.colors.inkMuted),
          ),
          const SizedBox(height: 6),
          if (_regularPlayers.isEmpty)
            InkWell(
              onTap: _showRegularPlayersDialog,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(t.get('regular_register'), style: linkStyle),
              ),
            )
          else
            Wrap(
              spacing: 14,
              runSpacing: 2,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                for (final name in _regularPlayers)
                  if (isAlreadyEntered(entered, name))
                    // もう入っている人。押せない。
                    Text(name, style: doneStyle)
                  else
                    InkWell(
                      onTap: () => _addRegularPlayerToMatch(name),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(name, style: linkStyle),
                      ),
                    ),
                InkWell(
                  onTap: _showRegularPlayersDialog,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text(
                      t.get('regular_manage'),
                      style: linkStyle.copyWith(color: context.colors.inkMuted),
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildTeamModeSection(L10n t, {bool dense = false}) {
    // **人数に関わらず出す** (ユーザ要望 2026-12-07)。
    // 2 人入れるまで出さない作りだったが、**見当たらないと探してしまう**。
    // 人がいないままでは始められない (開始時に弾く)。
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // **Row ではなく Wrap。** 狭い画面 (360px) で英語にすると、
        // チェックボックス + ラベル + 「?」 + チーム数 が 1 行に
        // 収まらずはみ出す (codex 指摘 2026-12-07)。
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Checkbox(
              value: _teamMode,
              visualDensity: VisualDensity.compact,
              onChanged: (v) {
                setState(() {
                  _teamMode = v ?? false;
                  if (_teamMode) _ensureTeamAssign();
                });
                // **切り替えたら残す。** 残さないと開き直すたびに組み直し。
                _savePlayers();
                _entryDialogSetState?.call(() {});
              },
            ),
            Text(
              t.get('team_mode'),
              style: TextStyle(fontSize: dense ? 12 : 14),
            ),
            // **使い方をここで出す** (ユーザ要望 2026-12-07)。
            // チーム戦は「誰が投げるか」と「点がチーム単位」の 2 つが
            // 分かっていないと戸惑う。
            IconButton(
              icon: Icon(Icons.help_outline, size: dense ? 16 : 18),
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              constraints: const BoxConstraints(),
              tooltip: t.get('team_tips'),
              onPressed: () => _showTeamTips(t),
            ),
            if (_teamMode) ...[
              const SizedBox(width: 12),
              Text(
                t.get('team_count'),
                style: TextStyle(fontSize: dense ? 11 : 12),
              ),
              const SizedBox(width: 4),
              DropdownButton<int>(
                value: _teamCount,
                isDense: true,
                items: [
                  for (int n = 2; n <= _maxTeamCount; n++)
                    DropdownMenuItem<int>(value: n, child: Text('$n')),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  setState(() {
                    _teamCount = v;
                    _ensureTeamAssign();
                  });
                  _savePlayers();
                  _entryDialogSetState?.call(() {});
                },
              ),
            ],
          ],
        ),
      ],
    );
  }

  /// チーム戦の進み方を 3 行で出す (ユーザ要望 2026-12-07)。
  void _showTeamTips(L10n t) {
    showDialog<void>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Row(
              children: <Widget>[
                const Icon(Icons.help_outline, size: 20),
                const SizedBox(width: 8),
                Expanded(child: Text(t.get('team_tips'))),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                for (final key in const <String>[
                  'team_tips_1',
                  'team_tips_2',
                  'team_tips_3',
                ])
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        const Text('・'),
                        Expanded(
                          child: Text(
                            t.get(key),
                            style: const TextStyle(fontSize: 13, height: 1.5),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(t.get('player_entry_close')),
              ),
            ],
          ),
    );
  }

  /// チーム数を超える割り当てを畳む。
  int get _maxTeamCount => maxTeamCount(_registeredPlayers.length);

  void _ensureTeamAssign() {
    if (_teamCount > _maxTeamCount) _teamCount = _maxTeamCount;
    final next = normalizeAssign(
      roster: _registeredPlayers,
      teamCount: _teamCount,
      assign: _teamAssign,
    );
    _teamAssign
      ..clear()
      ..addAll(next);
  }

  /// チーム名。**開始前のダイアログで決める** (ユーザ要望 2026-12-03)。
  ///
  /// 空なら「チーム1」。保存はしない (次に開いたときは既定に戻る)。
  final List<String> _teamNames = <String>[];

  /// 使ったチーム名の履歴。**入力のサジェストに使う** (ユーザ要望
  /// 2026-12-07)。プレイヤー名とは別に持つ (混ぜるとプレイヤーの候補に
  /// チーム名が出る)。
  List<PlayerNameHistoryEntry> _teamNameHistory = <PlayerNameHistoryEntry>[];

  /// いつものプレイヤー。**自分で登録した顔ぶれ** (ユーザ要望 2026-12-07)。
  ///
  /// 履歴 ([_nameHistory]) とは別物。履歴は打った名前を自動で覚えたもので
  /// 増え続ける。こちらは手で足したものだけなので、**1 人でも登録して
  /// あれば、そちらを優先して履歴の自動表示はやめる**。
  List<String> _regularPlayers = <String>[];

  Future<void> _loadRegularPlayers() async {
    final prefs = await SharedPreferences.getInstance();
    final loaded = decodeRegularPlayers(
      prefs.getStringList(kRegularPlayersPrefsKey),
    );
    if (!mounted) return;
    setState(() => _regularPlayers = loaded);
  }

  Future<void> _saveRegularPlayers(List<String> next) async {
    if (!mounted) return;
    setState(() => _regularPlayers = next);
    _entryDialogSetState?.call(() {});
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(kRegularPlayersPrefsKey, next);
  }

  Future<void> _loadTeamNameHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final loaded = decodePlayerNameHistory(
      prefs.getStringList(kTeamNameHistoryPrefsKey),
    );
    if (!mounted) return;
    setState(() => _teamNameHistory = loaded);
  }

  /// 使ったチーム名を覚える。**既定の「チーム1」は覚えない** (候補に
  /// 出しても意味がないので)。
  Future<void> _bumpTeamNameHistory(List<String> names, L10n t) async {
    var updated = _teamNameHistory;
    for (int i = 0; i < names.length; i++) {
      final name = names[i].trim();
      if (name.isEmpty) continue;
      if (name == t.get('team_n', args: {'n': '${i + 1}'})) continue;
      updated = recordPlayerNameUsage(updated, name);
    }
    if (identical(updated, _teamNameHistory)) return;
    if (!mounted) return;
    _teamNameHistory = updated;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      kTeamNameHistoryPrefsKey,
      encodePlayerNameHistory(updated),
    );
  }

  /// このチーム番号 (0 始まり) の名前。付けていなければ既定の「チーム1」。
  String _teamNameFor(int ti, L10n t) {
    final fallback = t.get('team_n', args: {'n': '${ti + 1}'});
    if (ti >= _teamNames.length) return fallback;
    final name = _teamNames[ti].trim();
    if (name.isEmpty) return fallback;
    // **`DRAW` という名前は使わせない。** 戦績は勝者の欄が `DRAW` か
    // どうかで引き分けを見分けているので、この名前のチームが勝つと
    // 引き分けとして記録される (codex 指摘 2026-12-03)。
    if (name.toUpperCase() == 'DRAW') return fallback;
    return name;
  }

  /// チーム名を決めるダイアログ。**ゲーム開始を押した直後**に挟む
  /// (ユーザ要望 2026-12-03)。チーム戦のときだけ。
  ///
  /// 既定は「チーム1」「チーム2」で、**そのまま開始できる**。
  /// 誰が入っているかも並べる (割り当てを変えるのはここではしない)。
  ///
  /// 戻り値は決まった名前。`null` なら「キャンセル」= 開始しない。
  Future<List<String>?> _showTeamNameDialog(L10n t) {
    final teams = buildTeams(
      roster: _registeredPlayers,
      teamCount: _teamCount,
      assign: _teamAssign,
      nameFor: (n) => _teamNameFor(n - 1, t),
    );
    return showDialog<List<String>>(
      context: context,
      builder:
          (ctx) => _TeamNameDialog(teams: teams, history: _teamNameHistory),
    );
  }

  /// プレイヤー 1 行に出すチームの選択。チーム戦のときだけ。
  Widget _buildTeamPicker(Player p, {bool dense = false}) {
    return DropdownButton<int>(
      value: (_teamAssign[p.id] ?? 0).clamp(0, _teamCount - 1),
      isDense: true,
      underline: const SizedBox.shrink(),
      items: [
        for (int n = 0; n < _teamCount; n++)
          DropdownMenuItem<int>(
            value: n,
            child: Text(
              '${n + 1}',
              style: TextStyle(fontSize: dense ? 12 : 14),
            ),
          ),
      ],
      onChanged: (v) {
        if (v == null) return;
        setState(() => _teamAssign[p.id] = v);
        _savePlayers();
        _entryDialogSetState?.call(() {});
      },
    );
  }

  Widget _buildPlayerEntryButton(L10n t, {bool dense = false}) {
    final n = _registeredPlayers.length;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: dense ? 2 : 4),
      child: SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: _showPlayerEntryDialog,
          icon: Icon(Icons.person_add_alt, size: dense ? 18 : 20),
          label: Text(
            n == 0
                ? t.get('player_entry_open_empty')
                : t.get('player_entry_open', args: {'n': '$n'}),
            style: TextStyle(fontSize: dense ? 13 : 14),
          ),
          style: OutlinedButton.styleFrom(
            minimumSize: Size(0, dense ? 38 : 48),
          ),
        ),
      ),
    );
  }

  /// プレイヤーを入れるダイアログ。
  ///
  /// **1 人入れても閉じない** (ユーザ決定 2026-12-03)。普通は 2〜4 人
  /// まとめて入れるので、開き直す手間を無くす。入力欄が空に戻って
  /// 続けて打て、下に「追加済み」が溜まる。
  void _showPlayerEntryDialog() {
    final t = L10n.of(context);
    _nameController.clear();
    showDialog<void>(
      context: context,
      builder:
          (ctx) => StatefulBuilder(
            builder: (ctx, setDialog) {
              _entryDialogSetState = setDialog;
              // **ダイアログの中ならどこを押しても引っ込める**
              // (ユーザ報告 2026-12-03)。タイトルのあたりや
              // 「閉じる」の横の余白も「外」。content の中だけ見ていると
              // そこが拾えない。
              //
              // behavior は既定 (deferToChild) のまま。AlertDialog の
              // まわりは透明なので、バリアのタップ (= ダイアログを閉じる)
              // を奪わない。候補の行と「閉じる」はそれぞれ自前でタップを
              // 取るので、ここには来ない。
              return GestureDetector(
                onTap: _dismissSuggestions,
                child: AdaptiveAlertDialog(
                  title: Text(t.get('player_entry_title')),
                  content: SizedBox(
                    width: 340,
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextField(
                            controller: _nameController,
                            focusNode: _nameFocusNode,
                            autofocus: true,
                            decoration: InputDecoration(
                              labelText: t.get('player_name'),
                              border: const OutlineInputBorder(),
                              isDense: true,
                              suffixIcon: IconButton(
                                onPressed: _add,
                                icon: const Icon(Icons.add_circle),
                                color: context.colors.accent,
                              ),
                            ),
                            onSubmitted: (_) => _add(),
                            maxLength: 20,
                            buildCounter:
                                (
                                  context, {
                                  required currentLength,
                                  required isFocused,
                                  maxLength,
                                }) => null,
                          ),
                          _buildNameSuggestionCard(dense: true),
                          const Divider(height: 20),
                          // **チームの組み方もここでやる**
                          // (ユーザ要望 2026-12-03)。名前を入れた流れで
                          // そのまま振り分けられる。
                          //
                          // **人が 1 人もいなくても出す**
                          // (ユーザ要望 2026-12-07)。見当たらないと
                          // 探してしまうので。
                          _buildTeamModeSection(t),
                          if (_registeredPlayers.isNotEmpty) ...[
                            Text(
                              t.get(
                                'player_entry_added',
                                args: {'n': '${_registeredPlayers.length}'},
                              ),
                              style: TextStyle(
                                fontSize: 12,
                                color: context.colors.inkMuted,
                              ),
                            ),
                            const SizedBox(height: 4),
                            // チーム戦のときは 1 行ずつ (振り分けが要るので)。
                            // そうでなければチップで詰めて出す。
                            if (_teamMode) ...[
                              for (final p in List<Player>.from(
                                _registeredPlayers,
                              ))
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        p.name,
                                        style: const TextStyle(fontSize: 13),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    _buildTeamPicker(p, dense: true),
                                    IconButton(
                                      icon: const Icon(Icons.close, size: 16),
                                      visualDensity: VisualDensity.compact,
                                      onPressed: () {
                                        _registeredPlayers.removeWhere(
                                          (e) => e.id == p.id,
                                        );
                                        _ensureTeamAssign();
                                        _savePlayers();
                                        _refreshNameEntry();
                                      },
                                    ),
                                  ],
                                ),
                              // **チーム分けをやり直せるように**
                              // (ユーザ要望 2026-12-07)。手で振り分け直すのは
                              // 人数が増えるほど面倒。
                              if (_registeredPlayers.length >= 2)
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: TextButton.icon(
                                    onPressed: _shuffleTeams,
                                    icon: const Icon(Icons.shuffle, size: 18),
                                    label: Text(
                                      t.get('team_shuffle'),
                                      style: const TextStyle(fontSize: 13),
                                    ),
                                    style: TextButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                      ),
                                    ),
                                  ),
                                ),
                            ] else
                              Wrap(
                                spacing: 6,
                                runSpacing: 2,
                                children: [
                                  for (final p in List<Player>.from(
                                    _registeredPlayers,
                                  ))
                                    Chip(
                                      label: Text(p.name),
                                      visualDensity: VisualDensity.compact,
                                      deleteIcon: const Icon(
                                        Icons.close,
                                        size: 16,
                                      ),
                                      onDeleted: () {
                                        _registeredPlayers.removeWhere(
                                          (e) => e.id == p.id,
                                        );
                                        _savePlayers();
                                        _refreshNameEntry();
                                      },
                                    ),
                                ],
                              ),
                          ],
                          // **いつものプレイヤーはここ**
                          // (ユーザ要望 2026-12-07: 追加済みの下)。
                          _buildRegularPlayersSection(t),
                        ],
                      ),
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: Text(t.get('player_entry_close')),
                    ),
                  ],
                ),
              );
            },
          ),
    ).then((_) {
      _entryDialogSetState = null;
      _cancelIdleTimer();
      _nameController.clear();
      if (mounted) setState(() {});
    });
  }

  Widget _buildNameSuggestionCard({bool dense = false}) {
    final suggestions = _currentSuggestions();
    if (suggestions.isEmpty) return const SizedBox.shrink();
    final maxHeight = dense ? 140.0 : 200.0;
    // TextFieldTapRegion で包むことで、この Card 上のタップが
    // TextField の onTapOutside を発火させず、フォーカスが外れて
    // 直後の再ビルドでサジェスト行が消える現象を防ぐ。
    return TextFieldTapRegion(
      child: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Material(
          elevation: 2,
          borderRadius: BorderRadius.circular(6),
          color: Theme.of(context).cardColor,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: ListView.builder(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              itemCount: suggestions.length,
              itemBuilder: (context, i) {
                final entry = suggestions[i];
                return InkWell(
                  onTap: () => _addFromSuggestion(entry.name),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: dense ? 6 : 10,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.history,
                          size: dense ? 14 : 16,
                          color: context.colors.inkMuted,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            entry.name,
                            style: TextStyle(fontSize: dense ? 13 : 14),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        // **× にしない。**
                        //
                        // 同じダイアログに「追加済み」のチップが並び、
                        // そちらの × は「名簿から外す」。こちらは
                        // 「履歴そのものを消す」で意味が違うので、
                        // 同じ記号だと誤操作を生む。
                        InkWell(
                          onTap: () => _removeHistoryEntry(entry.name),
                          borderRadius: BorderRadius.circular(12),
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Icon(
                              Icons.delete_outline,
                              size: dense ? 14 : 16,
                              color: context.colors.borderStrong,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  /// サインイン導線。iOS / macOS では Google と Apple の 2 択を提示する。
  ///
  /// App Store Review Guidelines 4.8: 第三者ソーシャルログイン (Google 等) を
  /// 提供する場合、Sign in with Apple を並列で提供する必要がある。
  ///
  /// Apple ログインの表示対象:
  /// - iOS 13+ / macOS 10.15+ / iPadOS 13+
  /// Android / Web の認証導線からは Apple ログインを提供しない。
  /// **iOS + macOS に限定**で Apple ボタンを出す (Android / Web は Google のみ)。
  Future<void> _showGoogleSignInDialog() async {
    if (_isGoogleLinked || _isAppleLinked) {
      final label = _isGoogleLinked ? 'Google' : 'Apple';
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$label アカウントと連携済みです')));
      return;
    }
    // Apple ボタンを出すか。ネイティブ iOS / macOS のみ。
    // Android と Web は Google 一択とし、Apple の認証フローへ進ませない。
    final showApple = !kIsWeb && (Platform.isIOS || Platform.isMacOS);
    final result = await showDialog<String>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: const Row(
              children: <Widget>[
                Icon(Icons.person_outline, size: 22),
                SizedBox(width: 8),
                Expanded(child: Text('アカウント連携')),
              ],
            ),
            content: const Text(
              'ログインすると、これまでの戦歴がアカウントに紐づき、'
              '別端末や環境でログインした場合も保持されるようになります。\n\n'
              'ログイン方法を選択してください:',
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(ctx, null),
                child: const Text('キャンセル'),
              ),
              if (showApple)
                ElevatedButton.icon(
                  onPressed: () => Navigator.pop(ctx, 'apple'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: FixedColors.appleBrand,
                    foregroundColor: FixedColors.onBrand,
                  ),
                  icon: const Icon(Icons.apple, size: 18),
                  label: const Text('Appleでログイン'),
                ),
              ElevatedButton.icon(
                onPressed: () => Navigator.pop(ctx, 'google'),
                // Google の白いボタン (明暗どちらの画面でも読める)。
                style: ElevatedButton.styleFrom(
                  backgroundColor: FixedColors.googleButton,
                  foregroundColor: FixedColors.googleButtonInk,
                  side: const BorderSide(color: FixedColors.googleButtonBorder),
                ),
                icon: const Text(
                  'G',
                  style: TextStyle(
                    color: FixedColors.googleBrand,
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
                label: const Text('Googleでログイン'),
              ),
            ],
          ),
    );
    if (result == 'google') {
      await _signInWithGoogle();
    } else if (result == 'apple') {
      await _signInWithApple();
    }
  }

  Future<void> _signInWithGoogle() async {
    try {
      // 匿名ログインが未完了の場合は先に完了させる
      var currentUser = FirebaseAuth.instance.currentUser;
      if (currentUser == null) {
        final cred = await FirebaseAuth.instance.signInAnonymously();
        currentUser = cred.user!;
        setState(() => _firebaseUid = cred.user!.uid);
      }
      final oldUid = currentUser.uid;

      if (kIsWeb) {
        await _signInWithGoogleWeb(currentUser, oldUid);
      } else {
        await _signInWithGoogleMobile(currentUser, oldUid);
      }
    } on FirebaseAuthException catch (e) {
      debugPrint(
        'Google Sign-In Firebase Error: code=${e.code} message=${e.message}',
      );
      if (mounted) {
        _showError(
          'Googleログインに失敗しました (${e.code}: ${e.message ?? "no message"})',
        );
      }
    } catch (e) {
      debugPrint('Google Sign-In Error: $e');
      if (mounted) _showError('Googleログインに失敗しました: $e');
    }
  }

  Future<void> _signInWithGoogleWeb(User currentUser, String oldUid) async {
    final provider = GoogleAuthProvider();
    try {
      await currentUser.linkWithPopup(provider);
      setState(() => _isGoogleLinked = true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Googleアカウントと連携しました！'),
            backgroundColor: context.colors.success,
          ),
        );
      }
    } on FirebaseAuthException catch (e) {
      if (e.code == 'credential-already-in-use') {
        final credential = e.credential;
        if (credential == null) rethrow;

        // 1. まだ oldUid(匿名)として認証中のうちにデータを読み取る
        //    (サインイン後は appUserId != request.auth.uid となり permission-denied になるため)
        final oldData = await _fetchAllScoreData(oldUid);

        // 2. 既存のcredentialでGoogle認証に切り替え（2回目のポップアップ不要）
        final result = await FirebaseAuth.instance.signInWithCredential(
          credential,
        );
        final newUid = result.user!.uid;

        // 3. newUidとして認証された状態で新規ドキュメントを作成
        if (oldUid != newUid && oldData.isNotEmpty) {
          await _writeScoreDataAsNewUid(oldData, newUid);
        }
        setState(() {
          _firebaseUid = newUid;
          _isGoogleLinked = true;
        });
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Googleアカウントでログインし、戦歴をマージしました！'),
              backgroundColor: context.colors.success,
            ),
          );
        }
      } else {
        rethrow;
      }
    }
  }

  Future<void> _signInWithGoogleMobile(User currentUser, String oldUid) async {
    // Webでは使用しないためmobile専用としてここでインスタンス化
    final googleSignIn = GoogleSignIn(
      serverClientId:
          '52196197674-342o533f0npiujhr6u61nlkplko95laa.apps.googleusercontent.com',
    );
    final googleUser = await googleSignIn.signIn();
    if (googleUser == null) return;
    final googleAuth = await googleUser.authentication;
    final credential = GoogleAuthProvider.credential(
      accessToken: googleAuth.accessToken,
      idToken: googleAuth.idToken,
    );
    // linkWithCredential を試みる。Apple 側と同じ fallback code 群で
    // 「既存 Google ユーザとしてサインイン」に切り替える (サインアウト後の
    // 再サインインで crash / 失敗する不具合対策)。
    const fallbackCodes = <String>{
      'credential-already-in-use',
      'provider-already-linked',
      'email-already-in-use',
    };
    try {
      final userCredential = await currentUser.linkWithCredential(credential);
      final newUid = userCredential.user!.uid;
      setState(() {
        _firebaseUid = newUid;
        _isGoogleLinked = true;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Googleアカウントと連携しました！'),
            backgroundColor: context.colors.success,
          ),
        );
      }
    } on FirebaseAuthException catch (e) {
      if (fallbackCodes.contains(e.code)) {
        // 1. まだ oldUid(匿名)として認証中のうちにデータを読み取る
        List<Map<String, dynamic>> oldData = <Map<String, dynamic>>[];
        try {
          oldData = await _fetchAllScoreData(oldUid);
        } catch (fetchErr) {
          debugPrint(
            'Google fallback: fetchAllScoreData failed (継続): $fetchErr',
          );
        }

        // 2. Google認証に切り替え
        final result = await FirebaseAuth.instance.signInWithCredential(
          credential,
        );
        final newUid = result.user!.uid;

        // 3. newUidとして認証された状態で新規ドキュメントを作成
        if (oldUid != newUid && oldData.isNotEmpty) {
          try {
            await _writeScoreDataAsNewUid(oldData, newUid);
          } catch (writeErr) {
            debugPrint(
              'Google fallback: writeScoreDataAsNewUid failed (継続): $writeErr',
            );
          }
        }
        setState(() {
          _firebaseUid = newUid;
          _isGoogleLinked = true;
        });
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Googleアカウントでログインしました！'),
              backgroundColor: context.colors.success,
            ),
          );
        }
      } else {
        rethrow;
      }
    }
  }

  /// Sign in with Apple の共通エントリ。
  /// - iOS / macOS: OS ネイティブの Apple ID ダイアログ
  /// - Web / Android: 認証導線では提供しない
  ///
  /// Firebase Auth 側で client を validate するために **nonce の hash**
  /// (SHA-256) を Apple に渡し、返ってきた identityToken に含まれる nonce と
  /// **raw nonce** を Firebase の OAuthProvider("apple.com") に渡す。
  Future<void> _signInWithApple() async {
    try {
      var currentUser = FirebaseAuth.instance.currentUser;
      if (currentUser == null) {
        final cred = await FirebaseAuth.instance.signInAnonymously();
        currentUser = cred.user!;
        setState(() => _firebaseUid = cred.user!.uid);
      }
      final oldUid = currentUser.uid;

      // nonce 生成: SecureRandom → SHA-256。Firebase の要件を満たす。
      final rawNonce = _generateNonce();
      final hashedNonce = sha256.convert(utf8.encode(rawNonce)).toString();

      final apple = await SignInWithApple.getAppleIDCredential(
        scopes: <AppleIDAuthorizationScopes>[
          AppleIDAuthorizationScopes.email,
          AppleIDAuthorizationScopes.fullName,
        ],
        nonce: hashedNonce,
        // Web / Android 経路が必要な場合はここに webAuthenticationOptions を
        // 追加する。iOS / macOS ではネイティブ dialog を使うので不要。
        webAuthenticationOptions:
            kIsWeb
                ? WebAuthenticationOptions(
                  clientId: _kAppleServicesId,
                  redirectUri: Uri.parse(_kAppleWebRedirectUri),
                )
                : null,
      );
      final identityToken = apple.identityToken;
      if (identityToken == null || identityToken.isEmpty) {
        throw Exception('Apple identityToken が空です');
      }
      // Firebase Auth Apple 用 credential 作成。
      // OAuthProvider('apple.com').credential(...) は FlutterFire iOS ブリッジで
      // accessToken=nil が空文字列に化けて Firebase backend が Apple の
      // access-token 交換パスを踏み `Invalid OAuth response from apple.com`
      // になる既知バグがあるため、Apple 専用の AppleAuthProvider を使う。
      // 参考: FlutterFire issue #18445 / PR #18450
      final credential = AppleAuthProvider.credentialWithIDToken(
        identityToken,
        rawNonce,
        AppleFullPersonName(
          givenName: apple.givenName,
          familyName: apple.familyName,
        ),
      );

      // Apple Sign-In は nonce ベース認証のため、linkWithCredential が
      // credential-already-in-use で失敗すると nonce が消費され、
      // 同じ credential で signInWithCredential しても
      // "Duplicate credential received" になる。
      // そのため linkWithCredential → fallback パターンは使わず、
      // 常に signInWithCredential を使い、データマージは手動で行う。

      // 1. まだ匿名 UID として認証中のうちにデータを読み取る
      List<Map<String, dynamic>> oldData = <Map<String, dynamic>>[];
      try {
        oldData = await _fetchAllScoreData(oldUid);
      } catch (fetchErr) {
        debugPrint('Apple: fetchAllScoreData failed (継続): $fetchErr');
      }

      // 2. Apple credential でサインイン (既存ユーザなら復帰、新規なら作成)
      final result = await FirebaseAuth.instance.signInWithCredential(
        credential,
      );
      final newUid = result.user!.uid;

      // 3. UID が変わった場合、匿名 UID のデータを新 UID にマージ
      if (oldUid != newUid && oldData.isNotEmpty) {
        try {
          await _writeScoreDataAsNewUid(oldData, newUid);
        } catch (writeErr) {
          debugPrint('Apple: writeScoreDataAsNewUid failed (継続): $writeErr');
        }
      }
      setState(() {
        _firebaseUid = newUid;
        _isAppleLinked = true;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Appleアカウントでログインしました！'),
            backgroundColor: context.colors.success,
          ),
        );
      }
    } on SignInWithAppleAuthorizationException catch (e) {
      // ユーザキャンセルはエラー表示しない
      if (e.code == AuthorizationErrorCode.canceled) return;
      debugPrint('Apple Sign-In cancelled/failed: ${e.code} ${e.message}');
      if (mounted) _showError('Appleログインに失敗しました (${e.code})');
    } on FirebaseAuthException catch (e) {
      // Firebase 連携失敗時は code / message を SnackBar に含めて
      // 原因追跡できるようにする (サインアウト→再サインインで再現する
      // 想定バグの調査用)
      debugPrint(
        'Apple Sign-In Firebase Error: code=${e.code} message=${e.message}',
      );
      if (mounted)
        _showError(
          'Appleログインに失敗しました (${e.code}: ${e.message ?? "no message"})',
        );
    } catch (e) {
      debugPrint('Apple Sign-In Error: $e');
      if (mounted) _showError('Appleログインに失敗しました: $e');
    }
  }

  /// サインアウト。Firebase Auth から現在の user を signOut し、
  /// UI 状態 (_isGoogleLinked / _isAppleLinked) をリセット。
  /// 匿名ユーザで再ログインは _initApp が次回起動時に自動処理する
  /// (ここでは手動でも signInAnonymously を呼ばない — シンプルに保つ)。
  /// サインアウト直後は Google / Apple どちらの provider にも紐付いていない
  /// 状態になり、再度サインインダイアログが出せる。
  Future<void> _signOut() async {
    final ok = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: const Text('サインアウト'),
            content: const Text('現在のアカウントからサインアウトします。ローカルの試合履歴は残ります。'),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('キャンセル'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('サインアウト'),
              ),
            ],
          ),
    );
    if (ok != true || !mounted) return;
    try {
      // Google Sign-In (mobile) のキャッシュも消す。これをしないと
      // 再サインイン時に signIn() が最後の user を silent 返して
      // 別ユーザで再ログインしたい場合や、権限リセットしたい場合に
      // 意図しない挙動 (or crash) が起きる (Discord 実機報告)。
      if (!kIsWeb) {
        try {
          final googleSignIn = GoogleSignIn(
            serverClientId:
                '52196197674-342o533f0npiujhr6u61nlkplko95laa.apps.googleusercontent.com',
          );
          await googleSignIn.signOut();
        } catch (e) {
          // Google Sign-In 未初期化状態でもエラーにはしない
          debugPrint('googleSignIn.signOut error (ignored): $e');
        }
      }
      await FirebaseAuth.instance.signOut();
      // 次回サインインで anonymous に戻るよう currentUser を作り直す
      final cred = await FirebaseAuth.instance.signInAnonymously();
      if (!mounted) return;
      setState(() {
        _firebaseUid = cred.user!.uid;
        _isGoogleLinked = false;
        _isAppleLinked = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('サインアウトしました'),
          duration: Duration(seconds: 2),
        ),
      );
    } catch (e) {
      debugPrint('Sign out error: $e');
      if (mounted) _showError('サインアウトに失敗しました');
    }
  }

  /// アカウント削除。Firebase Auth の user と、その uid に紐付く
  /// Firestore 上の全 scores ドキュメントを削除する。
  /// 匿名 UID にも適用可能 (削除後は _initApp で新規 anonymous 発行)。
  ///
  /// Apple / Google Sign-In 済みユーザは、Firebase Auth の user.delete()
  /// が requires-recent-login を返す場合がある。その場合は sign out → 再
  /// サインインを促すメッセージを出す。
  Future<void> _deleteAccount() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      _showError('サインイン情報がありません');
      return;
    }
    // 2 段階確認: 削除される内容を明示
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: const Text('アカウントを削除しますか？'),
            content: const Text(
              'アカウントと関連する以下データを完全削除します。この操作は取り消せません。\n\n'
              '・試合履歴 (Firestore の全スコア記録)\n'
              '・ログイン情報 (Firebase Auth のアカウント自体)\n\n'
              'ローカルデバイス上のデータ (プレイヤー名候補など) は残ります。',
              style: TextStyle(fontSize: 13),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('キャンセル'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: context.colors.danger,
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('削除する'),
              ),
            ],
          ),
    );
    if (confirmed != true || !mounted) return;

    try {
      final uid = user.uid;
      // 1) Firestore の scores コレクションから該当 uid の docs を batch 削除
      const batchSize = 400;
      while (true) {
        final snap =
            await FirebaseFirestore.instance
                .collection('scores')
                .where('appUserId', isEqualTo: uid)
                .limit(batchSize)
                .get();
        if (snap.docs.isEmpty) break;
        final batch = FirebaseFirestore.instance.batch();
        for (final d in snap.docs) {
          batch.delete(d.reference);
        }
        await batch.commit();
        if (snap.docs.length < batchSize) break;
      }
      // 2) Firebase Auth の user を削除
      await user.delete();
      // 3) anonymous に戻す (次のサインインまで匿名利用可)
      final cred = await FirebaseAuth.instance.signInAnonymously();
      if (!mounted) return;
      setState(() {
        _firebaseUid = cred.user!.uid;
        _isGoogleLinked = false;
        _isAppleLinked = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('アカウントと関連データを削除しました'),
          backgroundColor: context.colors.success,
          duration: Duration(seconds: 4),
        ),
      );
    } on FirebaseAuthException catch (e) {
      if (e.code == 'requires-recent-login') {
        if (mounted) {
          _showError('セキュリティ上、最近のサインインが必要です。一旦サインアウトして再サインインしてから削除してください');
        }
      } else {
        debugPrint('Delete account error: ${e.code} ${e.message}');
        if (mounted) _showError('削除に失敗しました (${e.code})');
      }
    } catch (e) {
      debugPrint('Delete account error: $e');
      if (mounted) _showError('削除に失敗しました');
    }
  }

  /// Apple / Firebase 用の暗号学的 nonce を生成する。
  /// 32 byte 分の SecureRandom を [A-Za-z0-9] にエンコード。
  static String _generateNonce([int length = 32]) {
    const chars =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
    final rnd = Random.secure();
    return List.generate(
      length,
      (_) => chars[rnd.nextInt(chars.length)],
    ).join();
  }

  /// oldUidに紐づく全スコアデータをFirestoreから読み取る。
  /// ※oldUidとして認証されている状態で呼ぶこと（サインイン前）。
  Future<List<Map<String, dynamic>>> _fetchAllScoreData(String uid) async {
    final List<Map<String, dynamic>> all = [];
    const batchSize = 500;
    while (true) {
      final snapshot =
          await FirebaseFirestore.instance
              .collection('scores')
              .where('appUserId', isEqualTo: uid)
              .limit(batchSize)
              .get();
      all.addAll(snapshot.docs.map((d) => d.data()));
      if (snapshot.docs.length < batchSize) break;
    }
    return all;
  }

  /// 読み取ったスコアデータをnewUidで新規ドキュメントとして書き込む。
  /// ※newUidとして認証された状態で呼ぶこと（サインイン後）。
  /// 旧ドキュメント(appUserId == oldUid)はFirestoreに残るが参照されなくなる。
  Future<void> _writeScoreDataAsNewUid(
    List<Map<String, dynamic>> data,
    String newUid,
  ) async {
    const batchSize = 500;
    for (int i = 0; i < data.length; i += batchSize) {
      final batch = FirebaseFirestore.instance.batch();
      for (final record in data.skip(i).take(batchSize)) {
        final ref = FirebaseFirestore.instance.collection('scores').doc();
        batch.set(ref, {...record, 'appUserId': newUid});
      }
      await batch.commit();
    }
  }

  void _add() {
    _addNamed(_nameController.text);
  }

  void _addNamed(String rawName) {
    final t = L10n.of(context);
    final name = rawName.trim();
    if (name.isEmpty) return;
    if (_registeredPlayers.length >= 8) {
      _showError(t.get('max_players_reached'));
      return;
    }
    if (name.length > 20) {
      _showError(t.get('name_too_long'));
      return;
    }
    if (_registeredPlayers.any(
      (p) => p.name.toLowerCase() == name.toLowerCase(),
    )) {
      _showError(t.get('duplicate_name'));
      return;
    }

    // IME 変換前の入力（あれば）を alias として履歴に残す。
    final alias = _pendingRawAlias;
    setState(() {
      _registeredPlayers.add(
        Player(
          id: _uuid.v4(),
          name: name,
          initialOrder: _registeredPlayers.length,
        ),
      );
      _nameController.clear();
      _forceShowAllSuggestions = false;
      // **足した人にもチームを割り当てる** (codex 指摘 2026-12-07)。
      // チェックボックスを先に入れられるようにしたので、
      // 「チーム戦を入れてから人を足す」順が通るようになった。
      // ここで振らないと**全員がチーム 1** のままになり、
      // 空のチームができて開始できない。
      if (_teamMode) _ensureTeamAssign();
    });
    _pendingRawAlias = '';
    // **止めずに回し直す。**
    //
    // ここで止めていたので、履歴から選んだあと待っても候補が出なかった
    // (ユーザ報告 2026-12-03)。入力欄は空に戻っているので、最初と同じく
    // 3 秒たったら「よく使う順」を出してよい。
    // (フォーカスが外れていれば _restartIdleTimer の中で何もしない)
    _restartIdleTimer();
    _savePlayers();
    // 履歴更新は永続化含めて await せず fire-and-forget。
    _bumpNameHistory(name, alias);
  }

  void _showError(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: context.colors.danger),
    );
  }

  Future<void> _startMatch() async {
    final t = L10n.of(context);
    if (_selectedModeKey == -1 && _registeredPlayers.length > 1) {
      _showError(t.get('self5turn_solo_only'));
      return;
    }
    if (_selectedModeKey == -3 && _registeredPlayers.length > 1) {
      _showError(t.get('self6turn_solo_only'));
      return;
    }
    if (_teamMode) {
      // **空のチームで始めさせない。** メンバーが居ないチームは
      // `members.isEmpty` になり、個人戦のチームと見分けが付かなくなる
      // (codex 指摘 2026-12-03)。
      if (!teamsAreValid(
        roster: _registeredPlayers,
        teamCount: _teamCount,
        assign: _teamAssign,
      )) {
        _showError(t.get('team_needs_member'));
        return;
      }
    }

    // チーム名を決める画面を挟む (ユーザ要望 2026-12-03)。
    // **そのままでも始められる** (既定は「チーム1」「チーム2」)。
    // 投げ順ルーレットより前に出す。ルーレットには付けた名前が並ぶ。
    if (_teamMode) {
      final named = await _showTeamNameDialog(t);
      if (!mounted) return;
      if (named == null) return; // 「キャンセル」= 開始しない
      _teamNames
        ..clear()
        ..addAll(named);
      // 次に出すときの候補にする。
      unawaited(_bumpTeamNameHistory(named, t));
    }

    // **ここで Player を作り直している。** チーム戦ではここがチームの
    // 組み立て場所になる (codex 指摘 2026-12-03: members の引き継ぎ漏れに注意)。
    //
    // メンバーの id には**名簿のプレイヤー id をそのまま使う**。
    // 試合をまたいで同じ人を指せるので、個人別の成績を積める。
    List<Player> playersForMatch =
        _teamMode
            ? buildTeams(
              roster: _registeredPlayers,
              teamCount: _teamCount,
              assign: _teamAssign,
              nameFor: (n) => _teamNameFor(n - 1, t),
            )
            : _registeredPlayers
                .asMap()
                .entries
                .map(
                  (e) => Player(
                    id: e.value.id,
                    name: e.value.name,
                    initialOrder: e.key,
                  ),
                )
                .toList();

    // 投げ順ルーレット: **投げる単位で回す。**
    //
    // **チームを組んでから回す。** 以前は名簿 (個人) を混ぜていたが、
    // そのあとの buildTeams がチーム 1, 2, … の順で組み直すので、
    // **混ぜてもチームの先攻後攻は変わらなかった** (常にチーム 1 が先攻)。
    // 変わるのはチーム内の並びだけで、人数の違うチーム同士だと
    // なおさら不公平になる (ユーザ報告 2026-12-03)。
    //
    // チーム内の並びは混ぜない。**直前にダイアログで決めてもらった順**
    // なので、ルーレットが決めるのは「どのチームが先攻か」だけにする
    // (ユーザ決定 2026-12-03)。
    if (_useThrowOrderRoulette && playersForMatch.length >= 2) {
      final ordered = await showDialog<List<Player>>(
        context: context,
        barrierDismissible: false,
        builder:
            (ctx) => _ThrowOrderRouletteDialog(
              players: List<Player>.from(playersForMatch),
            ),
      );
      if (!mounted) return;
      if (ordered == null) return; // ユーザキャンセル (システム back 等)
      // 同点時の順位付けに使う initialOrder も投げ順に合わせる。
      playersForMatch = reindexThrowOrder(ordered);
      if (!_teamMode) {
        // 個人戦は名簿の並びにも映す (次に開いたときもこの順)。
        setState(() {
          _registeredPlayers
            ..clear()
            ..addAll(playersForMatch);
        });
      }
    }
    MolkkyMatch match;
    final isSelfTurnMode = _selectedModeKey == -1 || _selectedModeKey == -3;
    final turnLimit =
        isSelfTurnMode || _selectedTurnLimit == 0 ? null : _selectedTurnLimit;
    final matchTimeLimitSeconds =
        isSelfTurnMode || _selectedTimeLimitMinutes == 0
            ? null
            : _selectedTimeLimitMinutes * 60;

    // プレイヤー人数ごとに追加できる sets 系モード (n 人でプレイ、キリの良い
    // セット数)。key は sentinel の負値で衝突回避 (既存 raceTo の 3/5/7/9/11
    // と natural な 6/8/9/12 が衝突するため)。
    //   -5 → sets 6 (3 players)
    //   -6 → sets 9 (3 players)
    //   -7 → sets 8 (4 players)
    //   -8 → sets 12 (4 players)
    const Map<int, int> _extendedSetsLimits = {-5: 6, -6: 9, -7: 8, -8: 12};

    if (_selectedModeKey == -1) {
      match = MolkkyMatch(
        players: playersForMatch,
        limit: 99,
        type: MatchType.self5Turn,
      );
    } else if (_selectedModeKey == -3) {
      match = MolkkyMatch(
        players: playersForMatch,
        limit: 99,
        type: MatchType.self6Turn,
      );
    } else if (_selectedModeKey == -2) {
      match = MolkkyMatch(
        players: playersForMatch,
        limit: 2,
        type: MatchType.hyakin,
        turnLimitPerSet: turnLimit,
        matchTimeLimitSeconds: matchTimeLimitSeconds,
      );
    } else if (_selectedModeKey == -4) {
      match = MolkkyMatch(
        players: playersForMatch,
        limit: 3,
        type: MatchType.threeGame,
        turnLimitPerSet: turnLimit,
        matchTimeLimitSeconds: matchTimeLimitSeconds,
      );
    } else if (_extendedSetsLimits.containsKey(_selectedModeKey)) {
      match = MolkkyMatch(
        players: playersForMatch,
        limit: _extendedSetsLimits[_selectedModeKey]!,
        type: MatchType.fixedSets,
        turnLimitPerSet: turnLimit,
        matchTimeLimitSeconds: matchTimeLimitSeconds,
      );
    } else {
      MatchType type =
          [1, 2, 10].contains(_selectedModeKey)
              ? MatchType.fixedSets
              : MatchType.raceTo;
      int limit = _selectedModeKey;
      if (type == MatchType.raceTo && _selectedModeKey != 11)
        limit = (_selectedModeKey / 2).ceil();
      match = MolkkyMatch(
        players: playersForMatch,
        limit: limit,
        type: type,
        turnLimitPerSet: turnLimit,
        matchTimeLimitSeconds: matchTimeLimitSeconds,
      );
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder:
            (c) => GameScreen(
              appUserId: _firebaseUid,
              match: match,
              appLocale: Localizations.localeOf(context),
            ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    // key=-1: self5Turn, key=-2: hyakin, key=-3: self6Turn, key=-4: threeGame
    // key=1/2/10: fixedSets, others: raceTo (limit=ceil(key/2))
    // key=-5..-8: 追加の sets 系 (プレイヤー人数により表示切替)
    //   -5 = sets 6 (3 players)  / -6 = sets 9 (3 players)
    //   -7 = sets 8 (4 players)  / -8 = sets 12 (4 players)
    final Map<int, String> options = {
      1: t.get('sets_count', args: {'n': '1'}),
      2: t.get('sets_count', args: {'n': '2'}),
      -2: t.get('hyakin_mode'),
      -4: t.get('three_game_mode'),
      3: t.get('race_to', args: {'n': '2'}),
      5: t.get('race_to', args: {'n': '3'}),
      // 3 名プレイ時のみ 6 セット / 9 セット を追加提示 (各人 2 巡 / 3 巡)。
      if (_registeredPlayers.length == 3) ...{
        -5: t.get('sets_count', args: {'n': '6'}),
        -6: t.get('sets_count', args: {'n': '9'}),
      },
      // 4 名プレイ時のみ 8 セット / 12 セット を追加提示 (各人 2 巡 / 3 巡)。
      if (_registeredPlayers.length == 4) ...{
        -7: t.get('sets_count', args: {'n': '8'}),
        -8: t.get('sets_count', args: {'n': '12'}),
      },
      7: t.get('race_to', args: {'n': '4'}),
      9: t.get('race_to', args: {'n': '5'}),
      10: t.get('sets_count', args: {'n': '10'}),
      11: t.get('race_to', args: {'n': '11'}),
      -1: t.get('self5turn_mode'),
      -3: t.get('self6turn_mode'),
    };
    // プレイヤー人数変更で現在選択中のモードが options から消えた場合、
    // 既定の raceTo 2 (key=3) にフォールバック。
    if (!options.containsKey(_selectedModeKey)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !options.containsKey(_selectedModeKey)) {
          setState(() => _selectedModeKey = 3);
        }
      });
    }
    // **チーム戦とは併用しない** (ユーザ決定 2026-12-03)。
    // 自己ターンは「1 人が連続で投げる」モードなので、チームの概念と
    // 噛み合わない。
    final bool selfTurnEnabled = !_teamMode && _registeredPlayers.length <= 1;
    final turnLimitOptions = [0, ...List<int>.generate(8, (i) => i + 5)];
    final timeLimitOptions = [0, ...List<int>.generate(56, (i) => i + 5)];

    return FoldablePage(
      dual: true,
      builder: (context, pane) {
        final settings = pane == FoldPane.second;
        return Scaffold(
          // 名前入力は別ルートのダイアログ。背後の設定欄まで縮めない。
          resizeToAvoidBottomInset: false,
          appBar:
              settings
                  ? null
                  : AppBar(
                    elevation: 0,
                    backgroundColor: Colors.transparent,
                    leading: TextButton(
                      onPressed: () {
                        final current =
                            Localizations.localeOf(context).languageCode;
                        EasyMolkkyApp.of(context).setLocale(
                          current == 'ja'
                              ? const Locale('en')
                              : const Locale('ja'),
                        );
                      },
                      child: Text(
                        Localizations.localeOf(context).languageCode == 'ja'
                            ? 'EN'
                            : 'JA',
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                    ),
                    actions: [
                      // 画面の明暗。押すたびに ライト → ダーク → 端末に合わせる と回る。
                      _ThemeModeButton(),
                      IconButton(
                        // 連携済 (Google or Apple) は緑、未連携は青。
                        icon: Icon(
                          _isAppleLinked ? Icons.apple : Icons.account_circle,
                          size: 22,
                          color:
                              (_isGoogleLinked || _isAppleLinked)
                                  ? context.colors.success
                                  : context.colors.google,
                        ),
                        onPressed: _showGoogleSignInDialog,
                        tooltip:
                            _isGoogleLinked
                                ? 'Google連携済み'
                                : _isAppleLinked
                                ? 'Apple連携済み'
                                : 'アカウント連携',
                      ),
                      IconButton(
                        icon: const Icon(Icons.help_outline),
                        onPressed:
                            () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (c) => const HelpPage(),
                              ),
                            ),
                        tooltip: t.get('help_title'),
                      ),
                      IconButton(
                        icon: const Icon(Icons.history),
                        onPressed:
                            _firebaseUid.isEmpty
                                ? null
                                : () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder:
                                        (c) => GlobalHistoryPage(
                                          uid: _firebaseUid,
                                        ),
                                  ),
                                ),
                        tooltip: t.get('match_history'),
                      ),
                    ],
                  ),

          // アプリ版で TextField 既定の onTapOutside だけでは
          // 入力欄外の空きスペースをタップしてもフォーカスが外れにくいため、
          // Body 全体をタップ検出でラップし、フォームが受けなかった
          // タップをフォールバックで拾って unfocus する。
          body: GestureDetector(
            onTap: _dismissNameFocusIfActive,
            behavior: HitTestBehavior.translucent,
            child: LayoutBuilder(
              builder: (_, constraints) {
                // 横レイアウト判定。キーボード表示で縦幅だけ縮んだ場合は前回判定を維持。
                final isLandscape =
                    pane == FoldPane.single &&
                    ((constraints.maxWidth >= 720 &&
                            MediaQuery.orientationOf(context) ==
                                Orientation.landscape) ||
                        _landscapeDetector.resolve(
                          constraints.maxWidth,
                          constraints.maxHeight,
                        ));
                if (pane != FoldPane.single || isLandscape) {
                  return _buildLandscapeBody(
                    context,
                    t,
                    options,
                    selfTurnEnabled,
                    pane,
                  );
                }
                // --- 縦向き（変更なし）---
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16.0, 0, 16.0, 16.0),
                  child: Column(
                    children: [
                      const SizedBox(height: 20),
                      Text(
                        t.get('app_title'),
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.bold,
                          color: context.colors.accent,
                        ),
                      ),
                      const SizedBox(height: 20),
                      _buildPlayerEntryButton(t),
                      _buildResumeCard(),
                      Expanded(
                        child: ReorderableListView(
                          onReorder: (o, n) {
                            setState(() {
                              if (o < n) n -= 1;
                              _registeredPlayers.insert(
                                n,
                                _registeredPlayers.removeAt(o),
                              );
                            });
                            _savePlayers();
                          },
                          children: [
                            for (int i = 0; i < _registeredPlayers.length; i++)
                              ListTile(
                                key: Key(_registeredPlayers[i].id),
                                leading: const Icon(Icons.drag_handle),
                                title: Text(
                                  '${i + 1}. ${_registeredPlayers[i].name}',
                                ),
                                // **チームの番号はここにも出す**
                                // (ユーザ要望 2026-12-03)。プレイヤー設定の
                                // ダイアログを開かなくても振り分けを直せる。
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (_teamMode)
                                      _buildTeamPicker(_registeredPlayers[i]),
                                    IconButton(
                                      icon: const Icon(Icons.delete),
                                      onPressed: () {
                                        setState(() {
                                          _registeredPlayers.removeAt(i);
                                        });
                                        _savePlayers();
                                      },
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                      // **ここは常に出す。**
                      //
                      // 以前は名前入力にフォーカスがある間だけ隠していた
                      // (履歴サジェストと一覧にスペースを譲るため)。だが
                      // **ゲーム開始ボタンは出したままだった**ので、
                      // 試合形式を見ないまま開始できてしまい誤操作が増えていた
                      // (ユーザ報告 2026-12-03)。
                      //
                      // 名前の入力をダイアログに移したので、この画面で
                      // キーボードが出ることが無くなり、隠す理由も無くなった。
                      ...[
                        DropdownButtonFormField<int>(
                          value: _selectedModeKey,
                          items:
                              options.entries.map((e) {
                                final isSelfTurnMode =
                                    e.key == -1 || e.key == -3;
                                final enabled =
                                    !isSelfTurnMode || selfTurnEnabled;
                                return DropdownMenuItem<int>(
                                  value: e.key,
                                  enabled: enabled,
                                  child: Text(
                                    e.value,
                                    style: TextStyle(
                                      color:
                                          enabled
                                              ? null
                                              : context.colors.inkMuted,
                                    ),
                                  ),
                                );
                              }).toList(),
                          onChanged: (v) {
                            if (v != null) setState(() => _selectedModeKey = v);
                          },
                          decoration: InputDecoration(
                            labelText: t.get('game_mode'),
                          ),
                        ),
                        const SizedBox(height: 10),
                        // ターン制限と試合時間制限は同じ行に置き、設定を一目で
                        // 確認・変更できるようにする。
                        Row(
                          children: [
                            Expanded(
                              child: DropdownButtonFormField<int>(
                                value: _selectedTurnLimit,
                                isExpanded: true,
                                items:
                                    turnLimitOptions
                                        .map(
                                          (v) => DropdownMenuItem<int>(
                                            value: v,
                                            child: Text(
                                              v == 0 ? t.get('no_limit') : '$v',
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        )
                                        .toList(),
                                onChanged: (v) {
                                  if (v != null) {
                                    setState(() => _selectedTurnLimit = v);
                                  }
                                },
                                decoration: InputDecoration(
                                  labelText: t.get('turn_limit_setting'),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: DropdownButtonFormField<int>(
                                value: _selectedTimeLimitMinutes,
                                isExpanded: true,
                                items:
                                    timeLimitOptions
                                        .map(
                                          (v) => DropdownMenuItem<int>(
                                            value: v,
                                            child: Text(
                                              v == 0
                                                  ? t.get('no_limit')
                                                  : t.get(
                                                    'minutes_suffix',
                                                    args: {'n': '$v'},
                                                  ),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        )
                                        .toList(),
                                onChanged: (v) {
                                  if (v != null) {
                                    setState(
                                      () => _selectedTimeLimitMinutes = v,
                                    );
                                  }
                                },
                                decoration: InputDecoration(
                                  labelText: t.get('time_limit_setting'),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 10),
                      // 投げ順ルーレット (2 人以上のときのみ表示)
                      // タイトルのみコンパクトに、説明文は載せない (ユーザ要望)
                      if (_registeredPlayers.length >= 2)
                        InkWell(
                          onTap:
                              () => setState(
                                () =>
                                    _useThrowOrderRoulette =
                                        !_useThrowOrderRoulette,
                              ),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 24,
                                height: 24,
                                child: Checkbox(
                                  value: _useThrowOrderRoulette,
                                  onChanged:
                                      (v) => setState(
                                        () =>
                                            _useThrowOrderRoulette = v ?? false,
                                      ),
                                  visualDensity: VisualDensity.compact,
                                  materialTapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                t.get('throw_order_roulette'),
                                style: const TextStyle(fontSize: 13),
                              ),
                            ],
                          ),
                        ),
                      ElevatedButton(
                        onPressed:
                            _registeredPlayers.isEmpty ? null : _startMatch,
                        // 色はテーマ (塗りの主ボタン) に任せる。押せないときの
                        // 色もテーマ側で読める組み合わせにしてある。
                        style: ElevatedButton.styleFrom(
                          minimumSize: const Size(double.infinity, 50),
                        ),
                        child: Text(
                          t.get('start_game'),
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: AppWeight.bold,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      // リンクを先に置く。Android のシステムナビゲーションに近い
                      // 位置へ情報を置かず、1 行にまとめて十分なタップ領域を確保する。
                      _SetupFooter(
                        firebaseUid: _firebaseUid,
                        showAccountActions: _isGoogleLinked || _isAppleLinked,
                        onSignOut: _signOut,
                        onDeleteAccount: _deleteAccount,
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _buildLandscapeBody(
    BuildContext context,
    L10n t,
    Map<int, String> options,
    bool selfTurnEnabled,
    FoldPane pane,
  ) {
    final turnLimitOptions = [0, ...List<int>.generate(8, (i) => i + 5)];
    final timeLimitOptions = [0, ...List<int>.generate(56, (i) => i + 5)];
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 左：タイトル + 入力 + プレイヤーリスト
            if (pane != FoldPane.second)
              Expanded(
                flex: 3,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      t.get('app_title'),
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: context.colors.accent,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 4),
                    _buildPlayerEntryButton(t, dense: true),
                    _buildResumeCard(),
                    Expanded(
                      child: ReorderableListView(
                        onReorder: (o, n) {
                          setState(() {
                            if (o < n) n -= 1;
                            _registeredPlayers.insert(
                              n,
                              _registeredPlayers.removeAt(o),
                            );
                          });
                          _savePlayers();
                        },
                        children: [
                          for (int i = 0; i < _registeredPlayers.length; i++)
                            ListTile(
                              key: Key(_registeredPlayers[i].id),
                              leading: const Icon(Icons.drag_handle, size: 18),
                              title: Text(
                                '${i + 1}. ${_registeredPlayers[i].name}',
                                style: const TextStyle(fontSize: 13),
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (_teamMode)
                                    _buildTeamPicker(
                                      _registeredPlayers[i],
                                      dense: true,
                                    ),
                                  IconButton(
                                    icon: const Icon(Icons.delete, size: 18),
                                    onPressed: () {
                                      setState(() {
                                        _registeredPlayers.removeAt(i);
                                      });
                                      _savePlayers();
                                    },
                                  ),
                                ],
                              ),
                              dense: true,
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            if (pane == FoldPane.single) const SizedBox(width: 12),
            // 右：モード選択 + ボタン類
            if (pane != FoldPane.first)
              Expanded(
                flex: 2,
                child: _settingsPanel(
                  pane,
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // **常に見える。** 縦向きと同じ理由で隠すのをやめた
                      // (名前の入力をダイアログに移したので、この画面で
                      // キーボードが出ない)。
                      Builder(
                        builder:
                            (_) => Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                DropdownButtonFormField<int>(
                                  value: _selectedModeKey,
                                  items:
                                      options.entries.map((e) {
                                        final isSelfTurnMode =
                                            e.key == -1 || e.key == -3;
                                        final enabled =
                                            !isSelfTurnMode || selfTurnEnabled;
                                        return DropdownMenuItem<int>(
                                          value: e.key,
                                          enabled: enabled,
                                          child: Text(
                                            e.value,
                                            style: TextStyle(
                                              color:
                                                  enabled
                                                      ? null
                                                      : context.colors.inkMuted,
                                              fontSize: 13,
                                            ),
                                          ),
                                        );
                                      }).toList(),
                                  onChanged: (v) {
                                    if (v != null) {
                                      setState(() => _selectedModeKey = v);
                                    }
                                  },
                                  decoration: InputDecoration(
                                    labelText: t.get('game_mode'),
                                    isDense: true,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                DropdownButtonFormField<int>(
                                  value: _selectedTurnLimit,
                                  items:
                                      turnLimitOptions
                                          .map(
                                            (v) => DropdownMenuItem<int>(
                                              value: v,
                                              child: Text(
                                                v == 0
                                                    ? t.get('no_limit')
                                                    : '$v',
                                                style: const TextStyle(
                                                  fontSize: 13,
                                                ),
                                              ),
                                            ),
                                          )
                                          .toList(),
                                  onChanged: (v) {
                                    if (v != null) {
                                      setState(() => _selectedTurnLimit = v);
                                    }
                                  },
                                  decoration: InputDecoration(
                                    labelText: t.get('turn_limit_setting'),
                                    isDense: true,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                DropdownButtonFormField<int>(
                                  value: _selectedTimeLimitMinutes,
                                  items:
                                      timeLimitOptions
                                          .map(
                                            (v) => DropdownMenuItem<int>(
                                              value: v,
                                              child: Text(
                                                v == 0
                                                    ? t.get('no_limit')
                                                    : t.get(
                                                      'minutes_suffix',
                                                      args: {'n': '$v'},
                                                    ),
                                                style: const TextStyle(
                                                  fontSize: 13,
                                                ),
                                              ),
                                            ),
                                          )
                                          .toList(),
                                  onChanged: (v) {
                                    if (v != null) {
                                      setState(
                                        () => _selectedTimeLimitMinutes = v,
                                      );
                                    }
                                  },
                                  decoration: InputDecoration(
                                    labelText: t.get('time_limit_setting'),
                                    isDense: true,
                                  ),
                                ),
                              ],
                            ),
                      ),
                      const SizedBox(height: 8),
                      // 投げ順ルーレット (2 人以上のときのみ表示)
                      if (_registeredPlayers.length >= 2)
                        InkWell(
                          onTap:
                              () => setState(
                                () =>
                                    _useThrowOrderRoulette =
                                        !_useThrowOrderRoulette,
                              ),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 20,
                                height: 20,
                                child: Checkbox(
                                  value: _useThrowOrderRoulette,
                                  onChanged:
                                      (v) => setState(
                                        () =>
                                            _useThrowOrderRoulette = v ?? false,
                                      ),
                                  visualDensity: VisualDensity.compact,
                                  materialTapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                t.get('throw_order_roulette'),
                                style: const TextStyle(fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                      ElevatedButton(
                        onPressed:
                            _registeredPlayers.isEmpty ? null : _startMatch,
                        // 色はテーマ (塗りの主ボタン) に任せる。押せないときの
                        // 色もテーマ側で読める組み合わせにしてある。
                        style: ElevatedButton.styleFrom(
                          minimumSize: const Size(double.infinity, 44),
                        ),
                        child: Text(
                          t.get('start_game'),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: AppWeight.bold,
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      _SetupFooter(
                        compact: true,
                        firebaseUid: _firebaseUid,
                        showAccountActions: _isGoogleLinked || _isAppleLinked,
                        onSignOut: _signOut,
                        onDeleteAccount: _deleteAccount,
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _settingsPanel(FoldPane pane, Widget child) {
    final panel = SingleChildScrollView(child: child);
    return pane == FoldPane.second
        ? PaneMenuScope(child: panel)
        : Center(child: panel);
  }
}

class GameScreen extends StatefulWidget {
  final MolkkyMatch match;
  final String appUserId;
  final Locale? appLocale;

  /// 中断された試合を「再開」した時、_GameScreenState の初期値
  /// (currentTurnInSet / currentPlayerIndex 等) を復元するための情報。
  /// 新規試合では null。
  final Map<String, dynamic>? resumeProgress;
  const GameScreen({
    super.key,
    required this.match,
    required this.appUserId,
    this.appLocale,
    this.resumeProgress,
  });
  @override
  State<GameScreen> createState() => _GameScreenState();
}

/// 決着の確認を取り消したときに戻すための、投擲直前の状態。
///
/// `_undo()` は決着時に使えない (isSetFinished が立っていると即 return する)
/// ため、専用に控える。
class _ThrowRollback {
  final int currentTurnInSet;
  final int currentPlayerIndex;
  final bool isSetFinished;
  final Map<String, int> turnInProgressScores;
  final Set<String> systemCalculatedIds;
  final Map<String, int> turnAnnotations;

  /// 入力途中の投擲に付いていた記号。投げ直すときに消えないよう控える。
  final int throwAnnotation;
  final Set<String> burstedThisSet;
  final int turnRecordCount;
  final int completedSetCount;

  /// finalize で書き込まれる最終累計。取り消したら消す必要がある。
  final Map<String, int> finalCumulativeScores;

  /// 投擲時点の経過秒。取り消したらここから計り直す。
  final int elapsedSeconds;
  final List<Map<String, dynamic>> players;

  const _ThrowRollback({
    required this.currentTurnInSet,
    required this.currentPlayerIndex,
    required this.isSetFinished,
    required this.turnInProgressScores,
    required this.systemCalculatedIds,
    required this.turnAnnotations,
    required this.throwAnnotation,
    required this.burstedThisSet,
    required this.turnRecordCount,
    required this.completedSetCount,
    required this.finalCumulativeScores,
    required this.elapsedSeconds,
    required this.players,
  });
}

class _GameScreenState extends State<GameScreen>
    with SingleTickerProviderStateMixin {
  int currentPlayerIndex = 0;
  List<int> selectedSkitels = [];
  int currentTurnInSet = 1;
  bool isSetFinished = false;
  Map<String, int> turnInProgressScores = {};

  /// このターンに**実際に投げた人**を集める。`チーム id → メンバー id`。
  ///
  /// **画面側に「投げた人」の入れ物を持たない。** turnInProgressScores は
  /// 30 か所近くで足したり消したり clear したりしているので、同じものを
  /// もう 1 本並べると必ずどこかで同期が漏れる (取り消しの処理が
  /// 切り出し側と本体でズレていた前例がある)。
  ///
  /// 投げた人は Player 自身が `throwerSnapshot` で覚えていて、
  /// **取り消しの作法もそちらに揃っている**。だからここでは毎回そこから作る。
  /// 1 ターンに同じチームが 2 回投げることは無いので、
  /// 「直近の投擲の投げ手」がそのままこのターンの投げ手になる。
  ///
  /// **システムが埋めた得点は入れない** (実際に投げていないので、
  /// 個人別の成績に混ぜてはいけない)。
  Map<String, String> _throwersFor(Map<String, int> scores) {
    final out = <String, String>{};
    for (final p in widget.match.players) {
      if (!scores.containsKey(p.id)) continue;
      if (systemCalculatedIds.contains(p.id)) continue;
      if (!p.isTeam || p.throwerSnapshot.isEmpty) continue;
      final idx = p.throwerSnapshot.last;
      if (idx >= 0 && idx < p.members.length) {
        out[p.id] = p.members[idx].id;
      }
    }
    return out;
  }

  Set<String> systemCalculatedIds = {};

  // 勝利メッセージ用フラグ
  final Set<String> _playersBurstedThisSet = {}; // このセットでバーストしたプレイヤーのID

  /// スコア表から過去の投擲を訂正するダイアログを開いている。
  bool _editingThrow = false;

  // 経過秒タイマー
  int _elapsedSeconds = 0;
  Timer? _elapsedTimer;
  Timer? _elapsedStartDelayTimer; // 2秒遅延キャンセル用
  int? _remainingMatchSeconds;
  Timer? _matchTimer;
  bool _matchTimerStarted = false;
  bool _matchTimeExpired = false;
  // 点滅アニメーション (2ミス + 49点)
  late AnimationController _blinkController;
  late Animation<double> _blinkOpacity;
  // 投擲アノテーション: 0=通常, 1=◯囲み, 2=□囲み
  int _throwAnnotation = 0;
  Map<String, int> _turnAnnotations = {};
  // 再タップ検出用
  int? _lastTapNum;
  DateTime? _lastTapTime;
  String? _lastTapPlayerId;
  Offset? _lastTapPosition;
  // アノテーションピッカーOverlay
  OverlayEntry? _annotationPickerEntry;
  final ValueNotifier<int> _pickerAnnotation = ValueNotifier(0);
  // セット間Undo用スナップショット
  _PrevSetSnapshot? _prevSetSnapshot;

  // ライブ配信用
  final LiveMatchService _liveService = LiveMatchService();
  String? _liveId;
  bool _liveIssuing = false;

  // ── 別のスマホ (子機) からの入力 ───────────────────────────
  final RemoteInputService _remoteService = RemoteInputService();
  String? _remoteToken;
  bool _remoteEnabled = false;
  bool _remoteIssuing = false;
  StreamSubscription<List<QueryDocumentSnapshot<Map<String, dynamic>>>>?
  _remoteSub;

  /// 処理した入力の文書 ID。消し終わる前にもう一度届いても二重に入れない。
  final Set<String> _remoteHandled = <String>{};

  /// 入力の通し番号。投擲を入れるたび・取り消すたびに増やす。子機は
  /// これを添えて送り、親機は合わないものを捨てる ([RemoteHostState.seq])。
  int _inputSeq = 0;

  /// 入力用 URL の期限。
  DateTime? _remoteExpiresAt;

  /// 入力用 URL を前の試合から付け替えて使っている ([RemoteHostState.tokenReused])。
  bool _remoteTokenReused = false;

  /// いまの受け付けの回 ([RemoteHostState.session])。
  String? _remoteSession;

  /// 前の試合の URL を付け替えている途中なら、その控えと処理。
  RemoteTokenCarry? _reattachCarry;
  Future<void>? _reattachFuture;

  /// ライブ表示に最後に送った状態。変わったら送り直す (セットの確定待ち
  /// など、個別に同期を呼んでいない変化も子機に届けるため)。
  String? _lastLiveKey;

  // 横レイアウト判定をキーボード表示で揺らさないためのヘルパー
  final LandscapeDetector _landscapeDetector = LandscapeDetector();

  // Firestore に保存済みの試合データを上書き更新するためのドキュメントID
  String? _uploadedDocId;

  String get _liveMatchId =>
      'm-${widget.match.startTime.millisecondsSinceEpoch}-${widget.appUserId}';

  @override
  void initState() {
    super.initState();
    _blinkController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    );
    _blinkOpacity = Tween<double>(
      begin: 0.2,
      end: 1.0,
    ).animate(_blinkController);
    _remainingMatchSeconds = widget.match.matchTimeLimitSeconds;
    // 中断から再開した場合、fromJson で試合データは戻っているが、画面側の
    // 進行状態 (何ターン目か / 誰の番か) は別に持っているので読み戻す。
    // _resetElapsedTimer より先に呼ぶ (経過秒を上書きされないように)。
    _restoreProgressFromResume();
    _resetElapsedTimer();
    // _resetElapsedTimer は経過秒を 0 にするので、復元値はそのあとで入れる。
    if (_restoredElapsedSeconds != null) {
      _elapsedSeconds = _restoredElapsedSeconds!;
      _restoredElapsedSeconds = null;
    }
    // 中断前にカウントダウンが始まっていたなら回し直す。
    // _startMatchCountdown は _matchTimerStarted で弾くので呼んでも始まらず、
    // 画面から開始ボタンも消えているため、放っておくと残り時間が止まった
    // まま試合が終わらなくなる (codex 指摘)。
    if (_hasMatchTimeLimit && _matchTimerStarted) {
      if ((_remainingMatchSeconds ?? 0) > 0) {
        _matchTimerStarted = false;
        _startMatchCountdown();
      } else {
        // 時間切れの直後に中断した場合。タイマーは回さず、知らせを出し直す。
        // 出さないと、開始ボタンも消えたまま時間制限が効かなくなる
        // (codex 指摘)。
        _matchTimeExpired = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _showMatchTimeExpiredDialog();
        });
      }
    }
    HardwareKeyboard.instance.addHandler(_onKeyEvent);
    // 前の試合の入力用 URL が使えるなら、この試合に付け替える。
    final carry = RemoteTokenCarry.take(DateTime.now());
    if (carry != null) {
      // 付け替えの途中は 📱 から新しく発行させない (競合するので)。
      _reattachCarry = carry;
      _remoteIssuing = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _reattachFuture = _reattachRemote(carry);
        unawaited(_reattachFuture);
      });
    }
    // 試合画面に入った時点で控えておく。以降は投擲・取り消し・セット切替の
    // たびに更新し、試合が終わったら消す。
    _persistMatchSnapshot();
  }

  @override
  void dispose() {
    _remoteSub?.cancel();
    // 画面を離れたら子機からの入力は受けない (受け手がいなくなるので)。
    // **URL は控えておく。** [kRemoteReuseWindow] 内に次の試合を始めたら、
    // 子機は同じ画面のまま新しい試合に入力できる (利用者の要望 2026-12-13)。
    //
    // **付け替えの途中で閉じたら、付け替えが終わってから止める。** 先に
    // 止めると、遅れて届いた付け替えで受け付けが再開したままになる
    // (codex 指摘 2026-12-13)。受け付けのオン/オフも控えのものを使う。
    final carrying = _reattachCarry;
    final token = carrying?.token ?? _remoteToken;
    final expires = carrying?.expiresAt ?? _remoteExpiresAt;
    final enabled = carrying?.enabled ?? _remoteEnabled;
    if (token != null) {
      final before = _reattachFuture ?? Future<void>.value();
      final release = before
          .catchError((_) {})
          .then((_) => _remoteService.release(token))
          .catchError((_) {});
      unawaited(release);
      if (expires != null) {
        RemoteTokenCarry.pending = RemoteTokenCarry(
          token: token,
          expiresAt: expires,
          releasedAt: DateTime.now(),
          release: release,
          enabled: enabled,
        );
      }
    }
    HardwareKeyboard.instance.removeHandler(_onKeyEvent);
    _blinkController.dispose();
    _elapsedTimer?.cancel();
    _elapsedStartDelayTimer?.cancel();
    _matchTimer?.cancel();
    // 2 桁入力の待ちが残ったまま破棄されると、画面を離れた後に
    // setState が呼ばれてしまう。
    _pendingOneTimer?.cancel();
    _pickerAnnotation.dispose();
    _annotationPickerEntry?.remove();
    super.dispose();
  }

  bool get _isSelfTurnMode =>
      widget.match.type == MatchType.self5Turn ||
      widget.match.type == MatchType.self6Turn;
  int get _selfTurnLimit =>
      widget.match.type == MatchType.self5Turn
          ? 5
          : widget.match.type == MatchType.self6Turn
          ? 6
          : 0;
  bool get _hasTurnLimit => widget.match.turnLimitPerSet != null;
  bool get _hasMatchTimeLimit => widget.match.matchTimeLimitSeconds != null;
  bool get _isLastLimitedTurn =>
      _hasTurnLimit && currentTurnInSet == widget.match.turnLimitPerSet;

  void _startMatchCountdown() {
    if (!_hasMatchTimeLimit || _matchTimerStarted) return;
    setState(() => _matchTimerStarted = true);
    _matchTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) {
        _matchTimer?.cancel();
        return;
      }
      final remaining = _remainingMatchSeconds;
      if (remaining == null || remaining <= 0) {
        _matchTimer?.cancel();
        return;
      }
      setState(() => _remainingMatchSeconds = remaining - 1);
      // 残り時間も中断データに反映する。これが無いと、タイマーを動かした
      // まま数分放置して閉じた場合に、最後の入力時点の残り時間で再開でき、
      // 経過ぶんを取り戻せてしまう (codex 指摘)。毎秒書くのは重いので
      // 10 秒ごとに留める。
      if (_remainingMatchSeconds! % 10 == 0) _persistMatchSnapshot();
      if (_remainingMatchSeconds == 0 && !_matchTimeExpired) {
        _matchTimer?.cancel();
        _matchTimeExpired = true;
        // **決着の確認中はダイアログを重ねない** (codex 指摘)。重ねると、
        // 時間切れ側で試合を終わらせて保存したあとに確認が取り消され、
        // 保存だけが残った食い違う状態になる。確認が片付いてから出す。
        if (_awaitingDecisiveConfirm) {
          _matchTimeExpiredPending = true;
          return;
        }
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _showMatchTimeExpiredDialog();
        });
      }
    });
  }

  void _rollbackCurrentPartialTurn() {
    if (turnInProgressScores.isEmpty) return;
    for (final p in widget.match.players) {
      if (p.scoreHistory.length >= currentTurnInSet) {
        p.scoreHistory.removeLast();
        if (p.matchScoreHistory.isNotEmpty) p.matchScoreHistory.removeLast();
        if (p.scoreSnapshot.isNotEmpty) {
          p.currentScore = p.scoreSnapshot.removeLast();
        }
        // missSnapshot から投擲前 miss 回数を復元 (非ミス投擲 rollback でも正しく戻る)
        if (p.missSnapshot.isNotEmpty) {
          p.consecutiveMisses = p.missSnapshot.removeLast();
          // 投げる人も同じだけ戻す。**ミス回数を戻す所と必ず対にする**
          // (ここがズレると、取り消すたびに投擲者が入れ替わる)。
          p.undoThrowerStep();
          p.isDisqualified = p.consecutiveMisses >= widget.match.maxMisses;
        }
      }
    }
    turnInProgressScores.clear();
    systemCalculatedIds.clear();
    selectedSkitels.clear();
    currentPlayerIndex = 0;
  }

  void _finishMatchByTimeLimit() {
    final t = L10n.of(context);
    setState(() {
      if (turnInProgressScores.isNotEmpty) {
        _rollbackCurrentPartialTurn();
      }
      isSetFinished = true;
      widget.match.finalizeCurrentSetIfNeeded();
    });
    _elapsedTimer?.cancel();
    _elapsedStartDelayTimer?.cancel();
    _matchTimer?.cancel();

    final decision = GameLogic.decideMatchByStandings(widget.match.players);
    if (decision.isDraw || decision.winner == null) {
      _uploadMatchData(null);
      unawaited(clearMatchSnapshot());
      _showMatchDrawDialog(detailOverride: t.get('time_up_match_over'));
      return;
    }
    _uploadMatchData(decision.winner);
    // **中断データを消す。** 時間切れで終わらせた試合は、試合形式によっては
    // isMatchOver を満たさない (例: 規定セット数に届いていない固定セット戦)。
    // _persistMatchSnapshot 任せだと消えず、終わった試合を 30 分間再開できて
    // しまい、同じ結果をもう一度保存できてしまう (codex 指摘)。
    unawaited(clearMatchSnapshot());
    _showMatchWinnerDialog(
      decision.winner!,
      winMsg: t.get('time_up_match_over'),
    );
  }

  void _showMatchTimeExpiredDialog() {
    final t = L10n.of(context);
    showDialog(
      context: context,
      barrierDismissible: false,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.get('time_limit_reached')),
            content: Text(t.get('time_limit_finish_detail')),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  _finishMatchByTimeLimit();
                },
                child: Text(t.get('end_now')),
              ),
              ElevatedButton(
                autofocus: true,
                onPressed: () {
                  Navigator.pop(ctx);
                  setState(() => _matchTimeExpired = true);
                },
                child: Text(t.get('continue_game')),
              ),
            ],
          ),
    );
  }

  bool _shouldShowEarlyEnd() {
    if (isSetFinished) return false;
    if (!_isSelfTurnMode) return false;
    final int limit = _selfTurnLimit;
    if (currentTurnInSet > limit) return true; // ターン制限を超えた
    final score = widget.match.players[currentPlayerIndex].currentScore;
    // 残り3ターン: 最大36点しか取れないので50点未満14点は不可能
    if (currentTurnInSet == limit - 2 && score < 14) return true;
    // 残り2ターン: 最大24点しか取れないので50点未満25点は不可能
    if (currentTurnInSet == limit - 1 && score < 25) return true;
    return false;
  }

  void _resetElapsedTimer() {
    _elapsedTimer?.cancel();
    _elapsedStartDelayTimer?.cancel();
    setState(() => _elapsedSeconds = 0);
    if (isSetFinished) return;
    // [0]表示から2秒後にカウントアップ開始（再呼び出し時は遅延もキャンセルされる）
    _elapsedStartDelayTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted || isSetFinished) return;
      _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) {
          _elapsedTimer?.cancel();
          return;
        }
        setState(() => _elapsedSeconds++);
        if (_elapsedSeconds == 60) {
          SystemSound.play(SystemSoundType.alert);
        }
      });
    });
  }

  /// 「37 点ルール」ボタン (0 fault 上フリック) から呼ばれる。
  /// 現在プレイヤーの得点が 37 以上なら、宣言型フォルト扱いで 25 点に戻す。
  /// 37 未満なら SnackBar で理由を告知し、何もしない。
  void _handle37RuleFault() {
    if (isSetFinished) return;
    final player = widget.match.players[currentPlayerIndex];
    if (player.currentScore < 37) {
      ScaffoldMessenger.of(context).clearSnackBars();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('37 点ルールは 37 点以上で使用できます (現在 ${player.currentScore} 点)'),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
      return;
    }
    setState(() {
      // processThrow が hillu37=true のとき knockedDownSkitels を無視するので
      // 空 list を渡しておく。
      selectedSkitels = <int>[];
    });
    _submitThrow(hillu37: true);
  }

  /// 決着の確認ダイアログを出している最中か。
  bool _awaitingDecisiveConfirm = false;

  /// 決着の確認中に試合時間が切れた場合、確認が片付いてから知らせるための印。
  bool _matchTimeExpiredPending = false;

  /// 決着の確認を取り消したときに巻き戻せるよう、投擲直前の状態を控える。
  ///
  /// `_undo()` は使えない。決着時は `isSetFinished` が true になっており、
  /// `_undo()` は先頭でそれを見て**何もせずに return する** (codex 指摘)。
  /// セット勝利で増えた `setsWon` も戻す必要がある。
  _ThrowRollback _captureThrowRollback() {
    return _ThrowRollback(
      currentTurnInSet: currentTurnInSet,
      currentPlayerIndex: currentPlayerIndex,
      isSetFinished: isSetFinished,
      turnInProgressScores: Map<String, int>.from(turnInProgressScores),
      systemCalculatedIds: Set<String>.from(systemCalculatedIds),
      turnAnnotations: Map<String, int>.from(_turnAnnotations),
      throwAnnotation: _throwAnnotation,
      burstedThisSet: Set<String>.from(_playersBurstedThisSet),
      turnRecordCount: widget.match.currentSetRecord.turns.length,
      completedSetCount: widget.match.completedSets.length,
      finalCumulativeScores: Map<String, int>.from(
        widget.match.currentSetRecord.finalCumulativeScores,
      ),
      elapsedSeconds: _elapsedSeconds,
      players:
          widget.match.players
              .map(
                (p) => <String, dynamic>{
                  'id': p.id,
                  'currentScore': p.currentScore,
                  'consecutiveMisses': p.consecutiveMisses,
                  'isDisqualified': p.isDisqualified,
                  'setsWon': p.setsWon,
                  'scoreHistory': List<int>.from(p.scoreHistory),
                  'scoreSnapshot': List<int>.from(p.scoreSnapshot),
                  'missSnapshot': List<int>.from(p.missSnapshot),
                  // チーム戦の投げ順も丸ごと控える。**ミスの控えと必ず対にする。**
                  'throwerIndex': p.throwerIndex,
                  'throwerSnapshot': List<int>.from(p.throwerSnapshot),
                  'matchScoreHistory': List<int>.from(p.matchScoreHistory),
                  'setFinalScores': List<int>.from(p.setFinalScores),
                },
              )
              .toList(),
    );
  }

  /// [_captureThrowRollback] で控えた状態に戻す。
  void _restoreThrowRollback(_ThrowRollback r) {
    // 決着の投擲を取り消すので、このセットはまだ誰も取っていない。
    _currentSetWinnerId = null;
    setState(() {
      currentTurnInSet = r.currentTurnInSet;
      currentPlayerIndex = r.currentPlayerIndex;
      isSetFinished = r.isSetFinished;
      turnInProgressScores = Map<String, int>.from(r.turnInProgressScores);
      systemCalculatedIds = Set<String>.from(r.systemCalculatedIds);
      _turnAnnotations = Map<String, int>.from(r.turnAnnotations);
      _throwAnnotation = r.throwAnnotation;
      _playersBurstedThisSet
        ..clear()
        ..addAll(r.burstedThisSet);
      // finalize が書き込んだ最終累計を戻す。剥がさないと、進行中のセットが
      // 「最終スコアあり」のまま保存され、履歴に古い値が出る。
      widget.match.currentSetRecord.finalCumulativeScores
        ..clear()
        ..addAll(r.finalCumulativeScores);
      _elapsedSeconds = r.elapsedSeconds;
      // finalizeCurrentSetIfNeeded が completedSets に積んでいたら剥がす。
      while (widget.match.completedSets.length > r.completedSetCount) {
        widget.match.completedSets.removeLast();
      }
      while (widget.match.currentSetRecord.turns.length > r.turnRecordCount) {
        widget.match.currentSetRecord.turns.removeLast();
      }
      for (final saved in r.players) {
        final p = widget.match.players.firstWhere(
          (e) => e.id == saved['id'],
          orElse: () => widget.match.players.first,
        );
        p.currentScore = saved['currentScore'] as int;
        p.consecutiveMisses = saved['consecutiveMisses'] as int;
        p.isDisqualified = saved['isDisqualified'] as bool;
        p.setsWon = saved['setsWon'] as int;
        p.scoreHistory = List<int>.from(saved['scoreHistory'] as List);
        p.scoreSnapshot = List<int>.from(saved['scoreSnapshot'] as List);
        p.missSnapshot = List<int>.from(saved['missSnapshot'] as List);
        // 投げ順も戻す (無ければ 0 = 先頭。古い控えとの互換)。
        p.throwerIndex = (saved['throwerIndex'] as num?)?.toInt() ?? 0;
        p.throwerSnapshot = List<int>.from(
          (saved['throwerSnapshot'] as List?) ?? const <int>[],
        );
        p.matchScoreHistory = List<int>.from(
          saved['matchScoreHistory'] as List,
        );
        p.setFinalScores = List<int>.from(saved['setFinalScores'] as List);
      }
    });
    // **タイマーを回し直す。** _submitThrow はセット終了とみなして
    // _elapsedTimer を止めている。戻したあと再開しないと、経過時間が
    // 止まったままになる。_resetElapsedTimer は経過秒を 0 にしてしまうので、
    // 控えた値から続ける形で組み直す。
    _elapsedStartDelayTimer?.cancel();
    _elapsedTimer?.cancel();
    if (!isSetFinished) {
      _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) {
          _elapsedTimer?.cancel();
          return;
        }
        setState(() => _elapsedSeconds++);
        if (_elapsedSeconds == 60) {
          SystemSound.play(SystemSoundType.alert);
        }
      });
    }
    // **ライブスコアも戻す。** _submitThrow は確認を開いたあとも先へ進んで
    // _syncLiveMatch を呼ぶので、取り消した得点が視聴者に出たままになる
    // (codex 指摘)。次の投擲まで直らないのは間が悪い。
    _syncLiveMatch();
  }

  /// 試合が決着する入力のとき、確定してよいか確認する。
  ///
  /// OK なら決着処理へ、取り消しなら [_undo] で入力ごと巻き戻す。
  /// 誤入力で試合が終わると戻すのが大変なので、その場で止められるように
  /// する (ユーザ要望 2026-09-19)。
  Future<void> _confirmDecisiveThrow({
    required Player winner,
    required String winMsg,
    required _ThrowRollback rollback,
    bool? isDraw,
  }) async {
    final t = L10n.of(context);
    final drawing = isDraw ?? widget.match.isMatchDraw;
    _awaitingDecisiveConfirm = true;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.get('decisive_confirm_title')),
            content: Text(
              drawing
                  ? t.get('decisive_confirm_draw')
                  : t.get('decisive_confirm_body', args: {'name': winner.name}),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(t.get('decisive_confirm_cancel')),
              ),
              FilledButton(
                autofocus: true,
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(t.get('decisive_confirm_ok')),
              ),
            ],
          ),
    );
    _awaitingDecisiveConfirm = false;
    if (!mounted) return;
    if (_matchTimeExpiredPending) {
      // 確認中に試合時間が切れていた。確認の結果を反映したうえで知らせる。
      _matchTimeExpiredPending = false;
      if (ok != true) {
        _restoreThrowRollback(rollback);
      } else {
        _finishDecisiveMatch(winner: winner, winMsg: winMsg, isDraw: drawing);
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showMatchTimeExpiredDialog();
      });
      return;
    }
    if (ok != true) {
      // 投擲前の状態に戻す。_undo() は isSetFinished が立っていると
      // 何もしないので使えない。
      _restoreThrowRollback(rollback);
      return;
    }
    _finishDecisiveMatch(winner: winner, winMsg: winMsg, isDraw: drawing);
  }

  /// 試合決着の確定処理。[_confirmDecisiveThrow] で了承を得てから呼ぶ。
  void _finishDecisiveMatch({
    required Player winner,
    required String winMsg,
    bool? isDraw,
  }) {
    widget.match.finalizeCurrentSetIfNeeded();
    // ターン上限で決まった場合は decideMatchByStandings の判定を使う。
    // match.isMatchDraw とは基準が違うので、呼び元の結論を優先する。
    if (isDraw ?? widget.match.isMatchDraw) {
      _uploadMatchData(null);
      // 3番共同優勝は専用メッセージで表示
      if (widget.match.type == MatchType.threeGame) {
        final t = L10n.of(context);
        final names = widget.match.threeGameTopScorers
            .map((p) => p.name)
            .join('・');
        _showMatchDrawDialog(
          detailOverride: t.get('three_game_co_win', args: {'names': names}),
        );
      } else {
        _showMatchDrawDialog();
      }
    } else {
      final finalWinner = widget.match.matchWinner ?? winner;
      _uploadMatchData(finalWinner);
      _showMatchWinnerDialog(finalWinner, winMsg: winMsg);
    }
    // 試合が終わったので中断データを片付ける
    // (_persistMatchSnapshot は isMatchOver なら削除する)。
    _persistMatchSnapshot();
  }

  void _submitThrow({bool hillu37 = false}) {
    // 決着する入力だった場合に取り消せるよう、投げる前の状態を控えておく。
    final throwRollback = _captureThrowRollback();
    if (isSetFinished) return;
    _inputSeq++;
    // 2 桁入力の待ちが残ったままだと、この投擲でターンが進んだ後に 1 が
    // 確定し、**次のプレイヤーの得点になってしまう**。キー以外の入力
    // (ミス・アノテーション・ピンのタップ) から来た場合もここを通るので、
    // 入口でまとめて捨てる。
    _cancelPendingOne();
    if (_hasMatchTimeLimit && !_matchTimerStarted) {
      _startMatchCountdown();
    }
    final t = L10n.of(context);
    bool self5TurnSucceeded = false;
    bool self5TurnFailed = false;
    final player = widget.match.players[currentPlayerIndex];
    setState(() {
      // === Hyakin Set 2 mode: custom throw processing (must run before normal processThrow) ===
      if (widget.match.type == MatchType.hyakin &&
          widget.match.currentSetIndex == 2) {
        final int hyakinPreMisses = player.consecutiveMisses;
        final set1Score =
            player.setFinalScores.isNotEmpty ? player.setFinalScores[0] : 0;
        GameLogic.processHyakinSet2Throw(
          player,
          selectedSkitels,
          widget.match,
          set1Score,
        );
        int hyakinPoints = player.scoreHistory.last;
        player.matchScoreHistory.add(hyakinPoints);
        turnInProgressScores[player.id] = hyakinPoints;
        // アノテーション記録 (通常の分岐と同じ。スコアが 0 なら記録しない)。
        // **以前は 100 均の 2 セット目だけ記録していなかった** (親機で
        // 付けても子機から付けても、印が消えていた)。
        if (_throwAnnotation != 0 && hyakinPoints != 0) {
          _turnAnnotations[player.id] = _throwAnnotation;
        }
        _throwAnnotation = 0;

        // Survivor logic for hyakin Set 2
        final survivors2 =
            widget.match.players.where((p) => !p.isDisqualified).toList();
        if (widget.match.players.length >= 2 && survivors2.length == 1) {
          final s = survivors2.first;
          final sSet1 = s.setFinalScores.isNotEmpty ? s.setFinalScores[0] : 0;
          final sTarget = 100 - sSet1;
          int needed = sTarget - s.currentScore;
          s.currentScore = sTarget;
          s.scoreHistory.add(needed);
          s.matchScoreHistory.add(needed);
          turnInProgressScores[s.id] = needed;
          systemCalculatedIds.add(s.id);
          for (var p in widget.match.players)
            if (p.isDisqualified) p.currentScore = 0;
        }

        // Winner check: anyone who reached their personal target (100 - set1Score)
        Player? hyakinWinner;
        for (var p in widget.match.players) {
          final pSet1 = p.setFinalScores.isNotEmpty ? p.setFinalScores[0] : 0;
          if (p.currentScore == 100 - pSet1) {
            hyakinWinner = p;
            break;
          }
        }

        if (hyakinWinner != null) {
          isSetFinished = true;
          hyakinWinner.setsWon++;
          _currentSetWinnerId = hyakinWinner.id;
          widget.match.currentSetRecord.turns.add(
            TurnRecord(
              currentTurnInSet,
              Map.from(turnInProgressScores),
              throwerIds: _throwersFor(turnInProgressScores),
              systemCalculated: Set.from(systemCalculatedIds),
            ),
          );
          widget.match.finalizeCurrentSetIfNeeded();
          // 100均モードの決着にも確認を通す。
          final finalWinner = widget.match.matchWinner ?? hyakinWinner;
          unawaited(
            _confirmDecisiveThrow(
              winner: finalWinner,
              winMsg: _buildWinMessage(finalWinner, preMisses: hyakinPreMisses),
              rollback: throwRollback,
              isDraw: widget.match.isMatchDraw,
            ),
          );
          return;
        } else {
          if (_thisThrowEndsTurn) {
            widget.match.currentSetRecord.turns.add(
              TurnRecord(
                currentTurnInSet,
                Map.from(turnInProgressScores),
                throwerIds: _throwersFor(turnInProgressScores),
                systemCalculated: Set.from(systemCalculatedIds),
                scoreAnnotations: Map.from(_turnAnnotations),
              ),
            );
            turnInProgressScores.clear();
            systemCalculatedIds.clear();
            _turnAnnotations.clear();

            if (_hasTurnLimit &&
                currentTurnInSet >= widget.match.turnLimitPerSet!) {
              isSetFinished = true;
              final decision = GameLogic.decideHyakinSet2ByCombinedTotals(
                widget.match.players,
              );
              if (decision.winner != null) {
                decision.winner!.setsWon++;
                _currentSetWinnerId = decision.winner!.id;
              }
              widget.match.finalizeCurrentSetIfNeeded();

              // 100均モードのターン上限による決着にも確認を通す。
              // ここだけ素通しだと、この経路の誤入力が取り消せない。
              //
              // **勝者は確定と同じ決め方 (match.matchWinner) で出す。**
              // 100均は 2 セットの合計点 → 投擲数で決まる。以前はここだけ
              // セット勝数で決めていたので、確認ダイアログが案内した人と
              // 確定した勝者が食い違うことがあった (codex 指摘 2026-12-11)。
              final hyakinWinner =
                  widget.match.matchWinner ??
                  decision.winner ??
                  widget.match.players.first;
              unawaited(
                _confirmDecisiveThrow(
                  winner: hyakinWinner,
                  winMsg: t.get(
                    'turn_limit_win',
                    args: {'name': hyakinWinner.name},
                  ),
                  rollback: throwRollback,
                  isDraw: widget.match.isMatchDraw,
                ),
              );
              return;
            }
          }
          selectedSkitels.clear();
          _nextPlayer();
        }
        return; // skip normal logic
      }
      // === End Hyakin Set 2 mode ===

      final int preMisses = player.consecutiveMisses;
      GameLogic.processThrow(
        player,
        selectedSkitels,
        widget.match,
        hillu37: hillu37,
      );
      int lastPoints = player.scoreHistory.last;
      player.matchScoreHistory.add(lastPoints);
      turnInProgressScores[player.id] = lastPoints;
      // アノテーション記録（スコアが0の場合は記録しない）
      if (_throwAnnotation != 0 && lastPoints != 0)
        _turnAnnotations[player.id] = _throwAnnotation;
      _throwAnnotation = 0;
      // バースト検出: 投擲前スコア + 得点 > 目標点 ならバースト
      if (selectedSkitels.isNotEmpty && player.scoreSnapshot.isNotEmpty) {
        final preScore = player.scoreSnapshot.last;
        if (preScore + lastPoints > widget.match.targetScore) {
          _playersBurstedThisSet.add(player.id);
        }
      }
      // 3 ミス失格の告知。preMisses < maxMisses かつ処理後に isDisqualified が
      // 立ったら、この投擲で失格になったと分かる。次のプレイヤーへ進む前に
      // ユーザに何が起きたかを SnackBar で表示する (次回の投擲がスキップされる
      // 挙動の裏付けになる)。
      if (preMisses < widget.match.maxMisses && player.isDisqualified) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).clearSnackBars();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('${player.name} は 3 ミスで失格しました ☠☠☠'),
              backgroundColor: context.colors.dangerInk,
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 4),
            ),
          );
        });
      }

      // === Self Turn mode (5/6ターンチャレンジ) ===
      if (_isSelfTurnMode) {
        widget.match.currentSetRecord.turns.add(
          TurnRecord(
            currentTurnInSet,
            Map.from(turnInProgressScores),
            throwerIds: _throwersFor(turnInProgressScores),
            scoreAnnotations: Map.from(_turnAnnotations),
          ),
        );
        turnInProgressScores.clear();
        systemCalculatedIds.clear();
        _turnAnnotations.clear();
        bool succeeded =
            player.currentScore == widget.match.targetScore &&
            currentTurnInSet <= _selfTurnLimit;
        bool failed =
            player.isDisqualified ||
            (player.currentScore == widget.match.targetScore &&
                currentTurnInSet > _selfTurnLimit);
        if (succeeded) {
          self5TurnSucceeded = true;
          isSetFinished = true;
          widget.match.consecutiveSuccesses++;
          widget.match.finalizeCurrentSetIfNeeded();
        } else if (failed) {
          self5TurnFailed = true;
          isSetFinished = true;
          widget.match.finalizeCurrentSetIfNeeded();
        } else {
          selectedSkitels.clear();
          currentTurnInSet++;
        }
        return; // 通常ロジックをスキップ
      }
      // === End Self Turn mode ===

      final survivors =
          widget.match.players.where((p) => !p.isDisqualified).toList();

      if (widget.match.players.length >= 2 && survivors.length == 1) {
        final s = survivors.first;
        int needed = widget.match.targetScore - s.currentScore;
        s.currentScore = widget.match.targetScore;
        s.scoreHistory.add(needed); // セット内スコア表示用（matchScoreHistory と対で必要）
        s.matchScoreHistory.add(needed);
        turnInProgressScores[s.id] = needed;
        systemCalculatedIds.add(s.id);
        for (var p in widget.match.players)
          if (p.isDisqualified) p.currentScore = 0;
      }

      Player? winner;
      for (var p in widget.match.players)
        if (p.currentScore == widget.match.targetScore) {
          winner = p;
          break;
        }

      if (winner != null) {
        isSetFinished = true;
        winner.setsWon++;
        _currentSetWinnerId = winner.id;
        widget.match.currentSetRecord.turns.add(
          TurnRecord(
            currentTurnInSet,
            Map.from(turnInProgressScores),
            throwerIds: _throwersFor(turnInProgressScores),
            systemCalculated: Set.from(systemCalculatedIds),
            scoreAnnotations: Map.from(_turnAnnotations),
          ),
        );

        // 重要：マッチ終了判定を正確に行うために一時的にcompletedSetsに含めてチェック
        final tempCompleted = List<SetRecord>.from(widget.match.completedSets)
          ..add(widget.match.currentSetRecord);
        bool matchTrulyOver = false;
        if (widget.match.type == MatchType.fixedSets ||
            widget.match.type == MatchType.threeGame) {
          matchTrulyOver = tempCompleted.length >= widget.match.limit;
        } else {
          matchTrulyOver = widget.match.isMatchOver;
        }

        final winMsg = _buildWinMessage(winner, preMisses: preMisses);
        if (matchTrulyOver) {
          // **決着する入力は確認を取る。**
          //
          // 誤入力で試合が終わってしまうと戻すのが大変で、特に 3 ミス失格に
          // よる決着は「戻る」で直そうとすると表示が崩れることがあった
          // (ユーザ要望 2026-09-19)。取り消せるうちに止める。
          //
          // **引き分けかどうかは finalize したあとでないと分からない。**
          // 積む前は isMatchDraw が false のままで、「○○さんの勝利」と
          // 案内したのに確定すると引き分け画面が出る、という食い違いが
          // 起きる。取り消した場合は _restoreThrowRollback が
          // completedSets ごと巻き戻すので、先に積んでも害はない。
          widget.match.finalizeCurrentSetIfNeeded();
          unawaited(
            _confirmDecisiveThrow(
              winner: widget.match.matchWinner ?? winner,
              winMsg: winMsg,
              rollback: throwRollback,
              isDraw: widget.match.isMatchDraw,
            ),
          );
          return;
        }
        _showSetWinnerDialog(winner, winMsg: winMsg);
      } else {
        if (_thisThrowEndsTurn) {
          widget.match.currentSetRecord.turns.add(
            TurnRecord(
              currentTurnInSet,
              Map.from(turnInProgressScores),
              throwerIds: _throwersFor(turnInProgressScores),
              systemCalculated: Set.from(systemCalculatedIds),
              scoreAnnotations: Map.from(_turnAnnotations),
            ),
          );
          turnInProgressScores.clear();
          systemCalculatedIds.clear();
          _turnAnnotations.clear();

          if (_hasTurnLimit &&
              currentTurnInSet >= widget.match.turnLimitPerSet!) {
            isSetFinished = true;
            final decision = GameLogic.decideSetByCurrentScores(
              widget.match.players,
            );
            if (decision.winner != null) {
              decision.winner!.setsWon++;
              _currentSetWinnerId = decision.winner!.id;
            }

            final tempCompleted = List<SetRecord>.from(
              widget.match.completedSets,
            )..add(widget.match.currentSetRecord);
            final bool matchTrulyOver =
                (widget.match.type == MatchType.fixedSets ||
                        widget.match.type == MatchType.threeGame)
                    ? tempCompleted.length >= widget.match.limit
                    : widget.match.type == MatchType.raceTo &&
                        decision.winner != null &&
                        widget.match.isMatchOver;

            if (matchTrulyOver) {
              // ターン上限で決着する場合も確認を挟む。上限に達したこと自体は
              // 取り消せないが、**最後の一投の点数が間違っていた**なら、
              // ここで止めれば入れ直せる。
              //
              // **勝者の判定は finalize したあとに行う。**
              // decideMatchByStandings は totalMatchScore (setFinalScores の
              // 合計) を見るので、いま終わったセットを積む前だと別の人を
              // 勝者として案内してしまう。
              widget.match.finalizeCurrentSetIfNeeded();
              // **勝者と引き分けは、普通の決着と同じ決め方で出す**
              // (match.matchWinner / match.isMatchDraw)。以前はここだけ
              // セット勝数 (decideMatchByStandings) で決めていたので、
              // 3番やセット数固定では確認ダイアログが案内した人と確定した
              // 勝者が食い違い、投擲数で決まる場合も引き分けになっていた
              // (codex 指摘 2026-12-11)。
              final isDraw = widget.match.isMatchDraw;
              final provisionalWinner =
                  isDraw ? null : (widget.match.matchWinner ?? decision.winner);
              unawaited(
                _confirmDecisiveThrow(
                  winner: provisionalWinner ?? widget.match.players.first,
                  winMsg:
                      provisionalWinner == null
                          ? ''
                          : t.get(
                            'turn_limit_win',
                            args: {'name': provisionalWinner.name},
                          ),
                  rollback: throwRollback,
                  isDraw: isDraw || provisionalWinner == null,
                ),
              );
              return;
            }
            // **ここでは確定しない。** 確定はセットの結果ダイアログが
            // 「戻す前の状態」を控えたあとに行う。先に確定すると、控えた
            // 状態に今のセットの点が入ってしまい、「戻る」→ 確定し直しで
            // **同じセットの点が二重に積まれる** (codex 指摘 2026-12-11)。

            if (decision.winner != null) {
              _showSetWinnerDialog(
                decision.winner!,
                winMsg: t.get(
                  'turn_limit_win',
                  args: {'name': decision.winner!.name},
                ),
              );
            } else {
              _showSetDrawDialog();
            }
            return;
          }
        }
        selectedSkitels.clear();
        _nextPlayer();
      }
    });
    // タイマー管理
    if (_isSelfTurnMode) {
      if (isSetFinished) {
        _elapsedTimer?.cancel();
        if (self5TurnSucceeded)
          _showSelf5TurnSuccessDialog();
        else if (self5TurnFailed) {
          _uploadSelf5TurnData();
          _showSelf5TurnFailureDialog();
        }
      } else {
        _resetElapsedTimer();
      }
      // セルフモードはここで抜けるので、末尾の保存に届かない (codex 指摘)。
      _persistMatchSnapshot();
      return;
    }
    // セット終了時はタイマーを停止
    if (isSetFinished) {
      _elapsedTimer?.cancel();
    } else {
      _resetElapsedTimer();
    }
    _syncLiveMatch();
    _persistMatchSnapshot();
  }

  void _persistMatchSnapshot() {
    if (_awaitingDecisiveConfirm) return;
    if (widget.match.isMatchOver) {
      unawaited(clearMatchSnapshot());
      return;
    }
    // **セットが終わった状態では保存しない。**
    //
    // 復元してもセット結果のダイアログは出ないので、点数入力も取り消しも
    // できない画面で固まってしまう (isSetFinished が両方を止めるため)
    // (codex 指摘)。「次のセットへ」を押せば次セットに入った状態で保存され
    // るので、最悪でも最後の 1 投をやり直すだけで済む。
    if (isSetFinished) return;
    unawaited(
      saveMatchSnapshot(
        match: widget.match,
        appUserId: widget.appUserId,
        progress: _buildProgressSnapshot(),
      ),
    );
  }

  /// 現在の _GameScreenState の UI 進行状態を JSON 互換 Map にまとめる。
  /// 中断→再開時に [_restoreProgressFromResume] で読み戻す。
  Map<String, dynamic> _buildProgressSnapshot() {
    return <String, dynamic>{
      'currentPlayerIndex': currentPlayerIndex,
      'currentTurnInSet': currentTurnInSet,
      'isSetFinished': isSetFinished,
      'turnInProgressScores': turnInProgressScores,
      'systemCalculatedIds': systemCalculatedIds.toList(),
      'burstedThisSet': _playersBurstedThisSet.toList(),
      'turnAnnotations': _turnAnnotations,
      'throwAnnotation': _throwAnnotation,
      'elapsedSeconds': _elapsedSeconds,
      // 試合時間制限の残りも持つ。これが無いと、再開のたびに制限時間が
      // 満タンに戻ってしまう (codex 指摘)。
      'remainingMatchSeconds': _remainingMatchSeconds,
      'matchTimerStarted': _matchTimerStarted,
    };
  }

  /// 中断された試合の UI 進行状態を [widget.resumeProgress] から復元する。
  /// null の場合 (新規試合 / 旧形式スナップショット) は何もしない。
  void _restoreProgressFromResume() {
    final p = widget.resumeProgress;
    if (p == null) return;
    final ct = (p['currentTurnInSet'] as num?)?.toInt();
    final cp = (p['currentPlayerIndex'] as num?)?.toInt();
    final sf = p['isSetFinished'] as bool?;
    // progress は UI が持っていた値、match は保存時点のデータ。
    // **両者が食い違うことがある**ので、そのまま信じずに突き合わせる
    // (理由は lib/logic/resume_progress.dart を参照)。
    final recordedTurns = widget.match.players.fold<int>(
      0,
      (acc, pl) => pl.scoreHistory.length > acc ? pl.scoreHistory.length : acc,
    );
    final minRecordedTurns =
        widget.match.players.isEmpty
            ? 0
            : widget.match.players
                .map((pl) => pl.scoreHistory.length)
                .reduce((a, b) => a < b ? a : b);
    final sanitized = sanitizeResumedProgress(
      savedTurn: ct,
      savedSetFinished: sf,
      savedPlayerIndex: cp,
      recordedTurns: recordedTurns,
      minRecordedTurns: minRecordedTurns,
      playerCount: widget.match.players.length,
    );
    currentTurnInSet = sanitized.currentTurnInSet;
    currentPlayerIndex = sanitized.currentPlayerIndex;
    isSetFinished = sanitized.isSetFinished;
    if (sanitized.discardPartialTurn) {
      // セットがまだ始まっていないのに、前のセットの入力途中データが
      // 残っている。そのまま使うと他の人の古い得点が混ざる。
      turnInProgressScores.clear();
      systemCalculatedIds.clear();
      _turnAnnotations.clear();
      _throwAnnotation = 0;
      _playersBurstedThisSet.clear();
      return;
    }
    final tips = p['turnInProgressScores'];
    if (tips is Map) {
      turnInProgressScores = Map<String, int>.from(
        tips.map((k, v) => MapEntry('$k', (v as num).toInt())),
      );
    }
    final sci = p['systemCalculatedIds'];
    if (sci is List) {
      systemCalculatedIds = Set<String>.from(sci.map((e) => '$e'));
    }
    final bts = p['burstedThisSet'];
    if (bts is List) {
      _playersBurstedThisSet
        ..clear()
        ..addAll(bts.map((e) => '$e'));
    }
    final ta = p['turnAnnotations'];
    if (ta is Map) {
      _turnAnnotations = Map<String, int>.from(
        ta.map((k, v) => MapEntry('$k', (v as num).toInt())),
      );
    }
    final tha = (p['throwAnnotation'] as num?)?.toInt();
    if (tha != null) _throwAnnotation = tha;
    final es = (p['elapsedSeconds'] as num?)?.toInt();
    if (es != null && es >= 0) _restoredElapsedSeconds = es;
    final rms = (p['remainingMatchSeconds'] as num?)?.toInt();
    if (rms != null && rms >= 0) _remainingMatchSeconds = rms;
    final mts = p['matchTimerStarted'] as bool?;
    if (mts != null) _matchTimerStarted = mts;
  }

  /// 復元した経過秒。[_resetElapsedTimer] が 0 に戻してしまうので、
  /// いったん受けておいて後から入れ直す (codex 指摘)。
  int? _restoredElapsedSeconds;

  /// いま投げた人でターンが終わるか。
  ///
  /// **席の番号ではなく、後ろに失格していない人がいるかで見る。** 最後の
  /// 席の人が失格していると、席の番号で見た場合ターンの記録が保存されず、
  /// ターン上限の判定も通らない (codex 指摘 2026-12-11)。判定は
  /// [_nextPlayer] がターンを進める条件と同じ。
  bool get _thisThrowEndsTurn => endsTurn(<bool>[
    for (final p in widget.match.players) p.isDisqualified,
  ], currentPlayerIndex);

  void _nextPlayer() {
    int start = currentPlayerIndex;
    do {
      currentPlayerIndex =
          (currentPlayerIndex + 1) % widget.match.players.length;
    } while (widget.match.players[currentPlayerIndex].isDisqualified &&
        currentPlayerIndex != start);
    // currentPlayerIndex <= start はラップアラウンドを意味する（プレイヤー0が失格でも正しく判定）
    if (currentPlayerIndex <= start) currentTurnInSet++;
  }

  // セット開始前（一投も投げていない状態）に Undo を押した場合の投げ順変更ダイアログ
  void _showOrderChangeForCurrentSet() {
    final t = L10n.of(context);
    List<Player> reorderList = List.from(widget.match.players);

    showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: FixedColors.modalBarrier,
      builder:
          (ctx) => StatefulBuilder(
            builder: (context, setDialogState) {
              return AlertDialog(
                title: Text(t.get('reorder_hint')),
                content: SizedBox(
                  width: double.maxFinite,
                  height: 200,
                  child: ReorderableListView(
                    buildDefaultDragHandles: false,
                    shrinkWrap: true,
                    onReorder: (o, n) {
                      setDialogState(() {
                        if (o < n) n -= 1;
                        reorderList.insert(n, reorderList.removeAt(o));
                      });
                    },
                    children: [
                      for (int i = 0; i < reorderList.length; i++)
                        ReorderableDragStartListener(
                          key: Key(reorderList[i].id),
                          index: i,
                          child: ListTile(
                            dense: true,
                            leading: const Icon(Icons.drag_handle, size: 20),
                            title: Text(reorderList[i].displayName),
                            // 誰が入っているチームかは、チーム名だけでは分からない
                            // (ユーザ要望 2026-12-03 で名前を付けられるようにしたため)。
                            subtitle:
                                reorderList[i].isTeam
                                    ? Text(
                                      reorderList[i].membersLabel,
                                      style: const TextStyle(fontSize: 11),
                                    )
                                    : null,
                            trailing:
                                reorderList[i].isTeam
                                    ? IconButton(
                                      icon: const Icon(
                                        Icons.swap_vert,
                                        size: 20,
                                      ),
                                      tooltip: t.get('team_order_edit'),
                                      onPressed: () async {
                                        await _showTeamMemberOrderDialog(
                                          reorderList[i],
                                        );
                                        setDialogState(() {});
                                      },
                                    )
                                    : null,
                          ),
                        ),
                    ],
                  ),
                ),
                actions: [
                  if (_prevSetSnapshot != null)
                    TextButton(
                      style: TextButton.styleFrom(
                        foregroundColor: context.colors.warningInk,
                      ),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _undoToPreviousSet();
                        // **戦績も巻き戻す。** 更新しないと、取り消した
                        // セットや勝数が残ったまま中断されうる
                        // (codex 指摘 2026-10-28)。
                        _saveInterimResult();
                      },
                      child: const Text('前のセットに戻る'),
                    ),
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: Text(t.get('cancel')),
                  ),
                  TextButton(
                    autofocus: true,
                    onPressed: () {
                      Navigator.pop(ctx);
                      setState(() {
                        widget.match.applyManualOrder(reorderList);
                        currentPlayerIndex = 0;
                        currentTurnInSet = 1;
                        isSetFinished = false;
                        turnInProgressScores.clear();
                        systemCalculatedIds.clear();
                        selectedSkitels.clear();
                        _playersBurstedThisSet.clear();
                      });
                      _resetElapsedTimer();
                      // 変えた投げ順を控える (codex 指摘)。
                      _persistMatchSnapshot();
                    },
                    child: Text(t.get('ok')),
                  ),
                ],
              );
            },
          ),
    );
  }

  // ドラッグ方向からアノテーション値を決定
  // 1=◯(down) / 2=□(up) / 3=寄せ(left) / 4=飛ばし(right)
  int _annotationFromOffset(Offset offset) {
    const threshold = 22.0;
    if (offset.distance < threshold) return 0;
    if (offset.dy.abs() >= offset.dx.abs()) {
      return offset.dy < 0 ? 2 : 1;
    } else {
      return offset.dx < 0 ? 3 : 4;
    }
  }

  // アノテーションピッカーを表示（新規スコア入力用）
  void _showAnnotationPickerForNewScore(Offset globalPos, int num) {
    // 長押しのジェスチャーは 500ms を超えることが多く、その間に
    // 2 桁入力のタイマーが発火して 1 が別の投擲として入ってしまう。
    // ピッカーを開いた時点で待ちを捨てる。
    _cancelPendingOne();
    _pickerAnnotation.value = 0;
    _annotationPickerEntry?.remove();
    _annotationPickerEntry = OverlayEntry(
      builder:
          (_) => _AnnotationPicker(
            center: globalPos,
            pickerAnnotation: _pickerAnnotation,
            onDismiss: () {
              // 長押し途中でキャンセルされた場合: スコアなしで閉じる
              _annotationPickerEntry?.remove();
              _annotationPickerEntry = null;
              _pickerAnnotation.value = 0;
            },
          ),
    );
    Overlay.of(context).insert(_annotationPickerEntry!);
  }

  // アノテーションピッカーを表示（直前スコアの修正用）
  void _showAnnotationPickerForModify(Offset globalPos, String playerId) {
    // 長押しのジェスチャーは 500ms を超えることが多く、その間に
    // 2 桁入力のタイマーが発火して 1 が別の投擲として入ってしまう。
    // ピッカーを開いた時点で待ちを捨てる。
    _cancelPendingOne();
    _pickerAnnotation.value = 0;
    _annotationPickerEntry?.remove();
    _annotationPickerEntry = OverlayEntry(
      builder:
          (_) => _AnnotationPicker(
            center: globalPos,
            pickerAnnotation: _pickerAnnotation,
            onDismiss: () {
              final ann = _pickerAnnotation.value;
              _annotationPickerEntry?.remove();
              _annotationPickerEntry = null;
              _pickerAnnotation.value = 0;
              if (ann != 0)
                setState(() => _updateLastAnnotation(playerId, ann));
            },
          ),
    );
    Overlay.of(context).insert(_annotationPickerEntry!);
  }

  void _updateLastAnnotation(String playerId, int annotation) {
    if (turnInProgressScores.containsKey(playerId)) {
      if (annotation == 0) {
        _turnAnnotations.remove(playerId);
      } else {
        _turnAnnotations[playerId] = annotation;
      }
    } else if (widget.match.currentSetRecord.turns.isNotEmpty) {
      widget.match.currentSetRecord.turns.last.scoreAnnotations[playerId] =
          annotation;
    }
  }

  // ピンボタンタップ: 0.3秒以内の再タップで直接◯囲みに昇格
  Future<void> _onLiveButtonTap() async {
    if (_liveId != null) {
      _showLiveUrlDialog(_liveId!);
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: const Text('ライブ表示URLを発行'),
            content: const Text(
              'OBS等で利用できるライブ表示URLを発行します。\n'
              'URLを知っている人は誰でも閲覧できます。\n'
              '試合終了から24時間後に自動削除されます。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('キャンセル'),
              ),
              ElevatedButton(
                autofocus: true,
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('発行する'),
              ),
            ],
          ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _liveIssuing = true);
    try {
      final id = await _ensureLiveId();
      if (!mounted) return;
      setState(() => _liveId = id);
      _showLiveUrlDialog(id);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('ライブURLの発行に失敗しました: $e')));
    } finally {
      if (mounted) setState(() => _liveIssuing = false);
    }
  }

  void _showLiveUrlDialog(String liveId) {
    final url = 'https://easy-molkky-score.ikegam1.com/#/live/$liveId';
    showDialog(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: const Text('ライブ表示URL'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'このURLをOBS等のブラウザソースに設定すると、リアルタイムでスコアが表示されます。',
                  style: TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: context.colors.surfaceSunken,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: context.colors.border),
                  ),
                  child: SelectableText(
                    url,
                    style: const TextStyle(fontSize: 13, fontFamily: 'Courier'),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '※ URLを知っている人は誰でも閲覧できます。\n※ 試合終了から24時間後に自動削除されます。',
                  style: TextStyle(
                    fontSize: 11,
                    color: context.colors.inkMuted,
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: url));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('URLをコピーしました'),
                      duration: Duration(seconds: 2),
                    ),
                  );
                },
                child: const Text('コピー'),
              ),
              TextButton(
                autofocus: true,
                onPressed: () => Navigator.pop(ctx),
                child: const Text('閉じる'),
              ),
            ],
          ),
    );
  }

  void _syncLiveMatch({bool isEnded = false}) {
    final liveId = _liveId;
    if (liveId == null) return;
    // 非同期で実行（失敗してもUIをブロックしない）
    unawaited(
      _liveService
          .updateLiveMatch(
            liveId: liveId,
            matchId: _liveMatchId,
            match: widget.match,
            currentPlayerIndex: currentPlayerIndex,
            currentTurnInSet: currentTurnInSet,
            isEnded: isEnded,
            isSetFinished: isSetFinished,
            ownerUid: FirebaseAuth.instance.currentUser?.uid,
            inputSeq: _inputSeq,
          )
          .catchError((_) {}),
    );
  }

  /// 発行中のライブ表示用 ID。
  Future<String>? _liveIdIssuing;

  /// ライブ表示用の ID を返す。無ければ発行する。
  ///
  /// **同時に呼ばれても 1 つだけ発行する。** 入力用 URL の引き継ぎと
  /// 「ライブ表示 URL」ボタンが重なると、別々の ID ができて片方の表示が
  /// 止まっていた (codex 指摘 2026-12-13)。
  Future<String> _ensureLiveId() {
    final id = _liveId;
    if (id != null) return Future<String>.value(id);
    return _liveIdIssuing ??= _issueLiveId().whenComplete(() {
      _liveIdIssuing = null;
    });
  }

  /// ライブ表示用の ID を発行する (見る用・入力用の共通)。
  /// 直接呼ばずに [_ensureLiveId] を使う。
  Future<String> _issueLiveId() async {
    // **持ち主を書く。** ルールで「持ち主だけが書き換えられる」ようにする
    // ため。匿名ログインがまだなら先に済ませる。
    if (FirebaseAuth.instance.currentUser == null) {
      await FirebaseAuth.instance.signInAnonymously();
    }
    return _liveService.issueOrGetLiveId(
      matchId: _liveMatchId,
      match: widget.match,
      currentPlayerIndex: currentPlayerIndex,
      currentTurnInSet: currentTurnInSet,
      ownerUid: FirebaseAuth.instance.currentUser?.uid,
    );
  }

  /// ライブ表示に送る状態が変わっていたら送る (build から呼ぶ)。
  void _syncLiveIfChanged() {
    if (_liveId == null) return;
    final players = widget.match.players;
    final current =
        currentPlayerIndex >= 0 && currentPlayerIndex < players.length
            ? players[currentPlayerIndex]
            : null;
    // 投擲者 (チーム戦) と通し番号も入れる。点や席が変わらない並べ替え
    // でも子機に届くように (codex 指摘 2026-12-11)。
    final key =
        '${widget.match.currentSetIndex}/$currentTurnInSet/'
        '$currentPlayerIndex/$isSetFinished/$_inputSeq/'
        '${current?.currentThrower?.id}/${widget.match.isMatchOver}/'
        '${players.map((p) => '${p.currentScore}:${p.consecutiveMisses}').join(',')}';
    if (key == _lastLiveKey) return;
    _lastLiveKey = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncLiveMatch();
    });
  }

  // ── 別のスマホ (子機) からの入力 ───────────────────────────

  RemoteHostState _remoteHostState() {
    final players = widget.match.players;
    final current =
        currentPlayerIndex >= 0 && currentPlayerIndex < players.length
            ? players[currentPlayerIndex]
            : null;
    return RemoteHostState(
      setIndex: widget.match.currentSetIndex,
      turn: currentTurnInSet,
      playerIndex: currentPlayerIndex,
      throwerId: current?.currentThrower?.id,
      isSetFinished: isSetFinished,
      isEnded: widget.match.isMatchOver,
      waitingSecondDigit: _pendingOneTimer != null,
      seq: _inputSeq,
      // 親機の上にダイアログ (投げ順の変更・設定など) が開いている。
      hostDialogOpen: !(ModalRoute.of(context)?.isCurrent ?? true),
      session: _remoteSession,
      tokenReused: _remoteTokenReused,
    );
  }

  /// 前の試合の入力用 URL を、この試合に付け替える。
  ///
  /// 順番が大事: 前の画面の「止める」書き込みを待つ → 残っている入力を
  /// 入れずに消す → 新しい試合に付け替えて受け付けを再開 → 聞き始める。
  /// 失敗したら黙ってやめる (親機の 📱 から新しく発行できる)。
  Future<void> _reattachRemote(RemoteTokenCarry carry) async {
    // **閉じられたら、その時点でやめる。** 止める書き込みは dispose が
    // この処理の終わりを待ってから行う。
    try {
      await carry.release;
      if (!mounted) return;
      final liveId = await _ensureLiveId();
      if (!mounted) return;
      await _remoteService.clearCommands(carry.token);
      if (!mounted) return;
      // 新しい回。前の回に押された入力 (遅れて届いたもの) は弾く。
      final session = generateRemoteSession();
      // 受け付けを止めていたなら、止めたまま付け替える。
      await _remoteService.reattach(
        carry.token,
        liveId,
        session: session,
        enabled: carry.enabled,
      );
      if (!mounted) return;
      setState(() {
        _liveId = liveId;
        _remoteToken = carry.token;
        _remoteExpiresAt = carry.expiresAt;
        _remoteEnabled = carry.enabled;
        _remoteSession = session;
        _remoteTokenReused = true;
        _remoteHandled.clear();
      });
      _syncLiveMatch();
      await _remoteSub?.cancel();
      _remoteSub = _remoteService
          .watchCommands(carry.token)
          .listen(_onRemoteCommands, onError: (_) {});
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('前の試合の入力用URLを引き継ぎました'),
          duration: Duration(seconds: 2),
        ),
      );
    } catch (_) {
      // 引き継げなければ黙ってやめる (📱 から新しく発行できる)。
    } finally {
      if (mounted) {
        setState(() {
          _reattachCarry = null;
          _remoteIssuing = false;
        });
      }
    }
  }

  void _onRemoteCommands(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
  ) {
    final token = _remoteToken;
    if (!mounted || token == null) return;
    for (final doc in docs) {
      if (!_remoteHandled.add(doc.id)) continue;
      var applied = false;
      // 受け付けを止めている間に届いたものは入れない。
      final cmd = _remoteEnabled ? RemoteCommand.fromMap(doc.data()) : null;
      if (cmd != null) {
        // **状態はその都度読み直す。** 1 件入れるとターンが進むので、
        // 同時に届いた 2 件目は「古い」として捨てられる。
        var decision = decideRemoteCommand(cmd, _remoteHostState());
        switch (decision) {
          case RemoteDecision.applyScore:
            // **入れる前に数える。** 入れる処理の中で途中経過が保存され、
            // 決着ならアップロードも始まる (codex 指摘 2026-12-14)。
            widget.match.countRemoteInput();
            _submitScoreKey(cmd.value, annotation: cmd.annotation);
            _syncInputUse();
          case RemoteDecision.applyUndo:
            // 取り消せなかったら数えず、子機にも「入らなかった」と返す。
            //
            // **取り消せたときだけ、あとから数える。** 取り消しの中では
            // 戦績を書かない (中断データだけ) ので、数えたあと中断データを
            // 書き直す。先に数えて戻すと、取り消せなかったときの値が
            // 中断データに残る (codex 指摘 2026-12-14)。
            if (_undo()) {
              widget.match.countRemoteInput();
              _persistMatchSnapshot();
              _syncInputUse();
            } else {
              decision = RemoteDecision.nothingToUndo;
            }
          case RemoteDecision.stale:
          case RemoteDecision.busy:
          case RemoteDecision.nothingToUndo:
            break;
        }
        applied =
            decision == RemoteDecision.applyScore ||
            decision == RemoteDecision.applyUndo;
      }
      // 子機に結果を返す (入れた / 捨てた)。
      unawaited(
        _remoteService.ack(token, doc.id, applied: applied).catchError((_) {}),
      );
      unawaited(_remoteService.deleteCommand(token, doc.id).catchError((_) {}));
    }
  }

  Future<void> _onRemoteButtonTap() async {
    // 発行中・前の試合の URL を付け替えている途中は待ってもらう。
    if (_remoteIssuing) return;
    final expires = _remoteExpiresAt;
    if (_remoteToken != null &&
        expires != null &&
        expires.isAfter(DateTime.now())) {
      _showRemoteDialog();
      return;
    }
    // 期限が切れていたら作り直す (古い URL は使えない)。
    await _remoteSub?.cancel();
    _remoteSub = null;
    setState(() => _remoteIssuing = true);
    try {
      final liveId = await _ensureLiveId();
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null) throw StateError('ログインできませんでした');
      final expiresAt = DateTime.now().add(const Duration(hours: 24));
      final session = generateRemoteSession();
      final token = await _remoteService.issueToken(
        liveId: liveId,
        ownerUid: uid,
        expiresAt: expiresAt,
        session: session,
      );
      if (!mounted) return;
      setState(() {
        _liveId = liveId;
        _remoteToken = token;
        _remoteExpiresAt = expiresAt;
        _remoteEnabled = true;
        _remoteSession = session;
        _remoteTokenReused = false;
      });
      _syncLiveMatch();
      _remoteSub = _remoteService
          .watchCommands(token)
          .listen(_onRemoteCommands, onError: (_) {});
      _showRemoteDialog();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('入力用URLの発行に失敗しました: $e')));
    } finally {
      if (mounted) setState(() => _remoteIssuing = false);
    }
  }

  /// 子機入力ダイアログの中身。背が低い (横向き) ときは、QR を左・説明と
  /// スイッチを右に並べる。縦に積むと QR が画面の外に出て読めない
  /// (利用者の報告 2026-12-15)。QR は読める大きさまで縮める。
  Widget _remoteDialogContent(
    BuildContext ctx, {
    required Widget intro,
    required Widget qr,
    required List<Widget> rest,
  }) {
    final mq = MediaQuery.of(ctx);
    // 幅も狭い (小さい窓) なら横に並べても右側が入らないので、縦に積む。
    if (!isShortScreen(mq) || mq.size.width < 560) {
      return SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            intro,
            const SizedBox(height: AppSpace.md),
            qr,
            const SizedBox(height: AppSpace.md),
            ...rest,
          ],
        ),
      );
    }
    // 見出しとボタンのぶん (約 110) を除いた高さに QR を収める。
    final side = (dialogUsableHeight(mq) - 150).clamp(110.0, 216.0);
    return SizedBox(
      width: (mq.size.width - 96).clamp(280.0, 640.0),
      height: side,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: side,
            height: side,
            child: FittedBox(fit: BoxFit.contain, child: qr),
          ),
          const SizedBox(width: AppSpace.md),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  intro,
                  const SizedBox(height: AppSpace.sm),
                  ...rest,
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showRemoteDialog() {
    final token = _remoteToken;
    if (token == null) return;
    final url = remoteInputUrl(token);
    showDialog<void>(
      context: context,
      builder:
          (ctx) => StatefulBuilder(
            builder:
                (ctx, setLocal) => AlertDialog(
                  title: const Text('別のスマホから入力'),
                  content: _remoteDialogContent(
                    ctx,
                    intro: const Text(
                      'この QR を別のスマホで読むと、そのスマホから点数を'
                      '入れられます。',
                      style: TextStyle(fontSize: 13),
                    ),
                    qr: Center(
                      // QR は明暗に関係なく白地に黒 (読み取りやすさのため)。
                      child: Container(
                        color: FixedColors.qrBackground,
                        padding: const EdgeInsets.all(AppSpace.sm),
                        child: QrImageView(
                          data: url,
                          size: 200,
                          backgroundColor: FixedColors.qrBackground,
                          eyeStyle: const QrEyeStyle(
                            eyeShape: QrEyeShape.square,
                            color: FixedColors.qrForeground,
                          ),
                          dataModuleStyle: const QrDataModuleStyle(
                            dataModuleShape: QrDataModuleShape.square,
                            color: FixedColors.qrForeground,
                          ),
                        ),
                      ),
                    ),
                    rest: <Widget>[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpace.sm,
                          vertical: AppSpace.xs + 2,
                        ),
                        decoration: BoxDecoration(
                          color: context.colors.surfaceSunken,
                          borderRadius: AppRadius.chipAll,
                          border: Border.all(color: context.colors.border),
                        ),
                        child: SelectableText(
                          url,
                          style: const TextStyle(
                            fontSize: 12,
                            fontFamily: 'Courier',
                          ),
                        ),
                      ),
                      const SizedBox(height: AppSpace.sm),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('入力を受け付ける'),
                        value: _remoteEnabled,
                        onChanged: (v) {
                          setState(() => _remoteEnabled = v);
                          setLocal(() {});
                          unawaited(
                            _remoteService
                                .setEnabled(token, v)
                                .catchError((_) {}),
                          );
                        },
                      ),
                      Text(
                        '※ この URL を知っている人は誰でも点数を入れられます。'
                        '見せる相手に気をつけてください。\n'
                        '※ OBS 用の「ライブ表示 URL」とは別の URL です。'
                        'OBS には入力用ではなくライブ表示の URL を使ってください。\n'
                        '※ この試合の画面を閉じると受け付けを止めます。'
                        '閉じてから3分以内に次の試合を始めると、同じ URL を'
                        'そのまま使えます。',
                        style: TextStyle(
                          fontSize: 11,
                          color: context.colors.inkMuted,
                        ),
                      ),
                    ],
                  ),
                  actions: <Widget>[
                    TextButton.icon(
                      icon: const Icon(Icons.copy, size: 18),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: url));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('入力用URLをコピーしました'),
                            duration: Duration(seconds: 2),
                          ),
                        );
                      },
                      label: const Text('URLをコピー'),
                    ),
                    TextButton(
                      autofocus: true,
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('閉じる'),
                    ),
                  ],
                ),
          ),
    );
  }

  bool _onKeyEvent(KeyEvent event) {
    final key = event.logicalKey;

    // 自分が扱うキー（数字・テンキー記号・Backspace）かを判定
    final isOurKey =
        key == LogicalKeyboardKey.backspace ||
        kKeyboardScoreMap.containsKey(key);
    if (!isOurKey) return false;

    // 対象キーは KeyDown/KeyUp/KeyRepeat 全てで true を返して消費する。
    // そうしないと KeyUp が Android のシステム処理や Navigator のフォーカス処理に
    // 伝播してしまい、複数回入力後に画面が戻ってしまう不具合が出る。
    if (event is! KeyDownEvent) return true;

    // 過去の投擲を訂正している最中は、キーを消費するだけで何もしない
    // (裏で投擲や Undo が進むと、訂正する対象がずれる)。
    if (_editingThrow) return true;

    // Backspace → Undo（セット終了中は無効。ただしキーは消費する）
    if (key == LogicalKeyboardKey.backspace) {
      if (!isSetFinished) _undo();
      return true;
    }

    // スコア入力（セット終了中は無効。ただしキーは消費する）
    if (isSetFinished) return true;

    final score = kKeyboardScoreMap[key];
    if (score != null) {
      _handleScoreKey(score);
      return true;
    }
    return true;
  }

  /// 「1」を押した直後、2 桁になるかを待っているタイマー。
  /// 走っている間は 1 をまだ確定していない。
  Timer? _pendingOneTimer;

  void _handleScoreKey(int score) {
    if (isSetFinished) return;

    // 1 の直後 (kTwoDigitKeyWindow 以内) に 0 / 1 / 2 が来たら、2 桁として
    // 1 投にまとめる。テンキーが無い環境でも 10 / 11 / 12 を打てるようにする。
    if (_pendingOneTimer != null) {
      _pendingOneTimer!.cancel();
      _pendingOneTimer = null;
      final combined = combineAfterOne(score);
      if (combined != null) {
        _submitScoreKey(combined);
        return;
      }
      // 合成できない数字だった場合は、待たせていた 1 を先に確定してから
      // 今回のキーを別の投擲として処理する。
      _submitScoreKey(1);
      _submitScoreKey(score);
      return;
    }

    if (score == 1) {
      // 続けて 0 / 1 / 2 が来るかもしれないので、少しだけ待ってから確定する。
      _pendingOneTimer = Timer(kTwoDigitKeyWindow, () {
        _pendingOneTimer = null;
        _submitScoreKey(1);
      });
      return;
    }

    _submitScoreKey(score);
  }

  /// 2 桁入力の待ちを捨てる。
  ///
  /// 待っている間に別の入力 (ピンのタップ・ミス・アノテーション・Undo) が
  /// 来たら、その操作を優先してこちらは無かったことにする。
  ///
  /// ここで「1 を確定させる」ことはしない。確定は _submitThrow を呼ぶこと
  /// になり、外側の投擲処理の途中でターンが進んでしまうため、タップした
  /// 内容が次のプレイヤーに記録される事故につながる。
  void _cancelPendingOne() {
    _pendingOneTimer?.cancel();
    _pendingOneTimer = null;
  }

  /// [annotation] は投擲の印 (子機から長押し+フリックで付けたとき)。
  /// キーボード・声では 0。
  void _submitScoreKey(int score, {int annotation = 0}) {
    if (!mounted || isSetFinished) return;
    setState(() {
      selectedSkitels = score == 0 ? [] : [score];
      _throwAnnotation = score == 0 ? 0 : annotation;
    });
    _submitThrow();
  }

  void _handlePinTap(int num, Offset globalPos) {
    if (isSetFinished) return;
    final now = DateTime.now();
    if (_lastTapNum == num &&
        _lastTapPlayerId != null &&
        _lastTapTime != null &&
        now.difference(_lastTapTime!) <= const Duration(milliseconds: 300)) {
      // 再タップ → ◯囲み（annotation=1）を直接設定
      setState(() => _updateLastAnnotation(_lastTapPlayerId!, 1));
      _lastTapNum = null;
      _lastTapTime = null;
      _lastTapPlayerId = null;
      _lastTapPosition = null;
      return;
    }
    final playerId = widget.match.players[currentPlayerIndex].id;
    _lastTapNum = num;
    _lastTapTime = now;
    _lastTapPlayerId = playerId;
    _lastTapPosition = globalPos;
    setState(() {
      selectedSkitels = [num];
      _throwAnnotation = 0;
    });
    _submitThrow();
  }

  // ─── 旧メソッド（後方互換のため残す）
  void _upgradeLastAnnotation(String playerId) =>
      _updateLastAnnotation(playerId, 1);

  /// いまのセットで `setsWon` を 1 足した人。足していなければ null。
  ///
  /// **戻すときに引く相手はこの人。** 以前は「試合の勝者が最後のセットを
  /// 取った」と決め打ちしていたので、試合の勝者と最後のセットの勝者が
  /// 違うと (100均・3番・セット数固定)、「点数を修正する」で勝った人の
  /// セット勝数が 1 減り、本当に取った人は 1 多いままだった (codex 指摘
  /// 2026-12-11)。引き分けで終わった試合でも同じことが起きる。
  String? _currentSetWinnerId;

  // セット勝者 ([_currentSetWinnerId]) は setsWon が +1 済みなので -1 して保存
  void _saveSetSnapshot() {
    _prevSetSnapshot = _PrevSetSnapshot(
      currentSetIndex: widget.match.currentSetIndex,
      currentTurnInSet: currentTurnInSet,
      currentSetRecord: widget.match.currentSetRecord,
      completedSetsLen: widget.match.completedSets.length,
      playerStates:
          widget.match.players
              .map(
                (p) => <String, dynamic>{
                  'id': p.id,
                  'currentScore': p.currentScore,
                  'consecutiveMisses': p.consecutiveMisses,
                  'isDisqualified': p.isDisqualified,
                  'setsWon':
                      p.id == _currentSetWinnerId ? p.setsWon - 1 : p.setsWon,
                  'scoreHistory': List<int>.from(p.scoreHistory),
                  'scoreSnapshot': List<int>.from(p.scoreSnapshot),
                  'missSnapshot': List<int>.from(p.missSnapshot),
                  // チーム戦の投げ順も丸ごと控える。**ミスの控えと必ず対にする。**
                  'throwerIndex': p.throwerIndex,
                  'throwerSnapshot': List<int>.from(p.throwerSnapshot),
                  'matchScoreHistoryLen': p.matchScoreHistory.length,
                  'setFinalScoresLen': p.setFinalScores.length,
                },
              )
              .toList(),
    );
  }

  /// 試合終了時用のスナップショット。
  /// `_saveSetSnapshot` との違いは、`finalizeCurrentSetIfNeeded()` で全員の
  /// `setFinalScores` に最終セット分が追加されているため、`setFinalScoresLen`
  /// を -1 補正して「試合終了処理前」の長さで保存する点。
  void _saveMatchEndSnapshot() {
    _prevSetSnapshot = _PrevSetSnapshot(
      currentSetIndex: widget.match.currentSetIndex,
      currentTurnInSet: currentTurnInSet,
      currentSetRecord: widget.match.currentSetRecord,
      completedSetsLen: widget.match.completedSets.length,
      playerStates:
          widget.match.players
              .map(
                (p) => <String, dynamic>{
                  'id': p.id,
                  'currentScore': p.currentScore,
                  'consecutiveMisses': p.consecutiveMisses,
                  'isDisqualified': p.isDisqualified,
                  'setsWon':
                      p.id == _currentSetWinnerId ? p.setsWon - 1 : p.setsWon,
                  'scoreHistory': List<int>.from(p.scoreHistory),
                  'scoreSnapshot': List<int>.from(p.scoreSnapshot),
                  'missSnapshot': List<int>.from(p.missSnapshot),
                  // チーム戦の投げ順も丸ごと控える。**ミスの控えと必ず対にする。**
                  'throwerIndex': p.throwerIndex,
                  'throwerSnapshot': List<int>.from(p.throwerSnapshot),
                  'matchScoreHistoryLen': p.matchScoreHistory.length,
                  // 試合終了処理の finalize で +1 されているため、-1 補正
                  'setFinalScoresLen':
                      p.setFinalScores.isEmpty
                          ? 0
                          : p.setFinalScores.length - 1,
                },
              )
              .toList(),
    );
  }

  void _undoToPreviousSet() {
    final snap = _prevSetSnapshot;
    if (snap == null) return;

    // prepareNextSet で追加された completedSet を除去
    while (widget.match.completedSets.length > snap.completedSetsLen) {
      widget.match.completedSets.removeLast();
    }
    widget.match.completedSets.removeWhere(
      (s) => s.setNumber == snap.currentSetRecord.setNumber,
    );

    // currentSetRecord と currentSetIndex を復元
    widget.match.currentSetRecord = snap.currentSetRecord;
    widget.match.currentSetIndex = snap.currentSetIndex;

    // 前セットの投げ順（playerOrder）に widget.match.players を並び替える
    final orderIds = snap.currentSetRecord.playerOrder;
    widget.match.players.sort(
      (a, b) => orderIds.indexOf(a.id).compareTo(orderIds.indexOf(b.id)),
    );

    // プレイヤー状態をスナップショットから復元
    for (final p in widget.match.players) {
      final ps = snap.playerStates.firstWhere((s) => s['id'] == p.id);
      p.currentScore = ps['currentScore'] as int;
      p.consecutiveMisses = ps['consecutiveMisses'] as int;
      p.isDisqualified = ps['isDisqualified'] as bool;
      p.setsWon = ps['setsWon'] as int;
      p.scoreHistory = List<int>.from(ps['scoreHistory'] as List);
      p.scoreSnapshot = List<int>.from(ps['scoreSnapshot'] as List);
      // missSnapshot は 0.6.x 以前のスナップショットに含まれないので absent なら空。
      final missSnapRaw = ps['missSnapshot'];
      p.missSnapshot =
          missSnapRaw is List ? List<int>.from(missSnapRaw) : <int>[];
      // 投げ順も戻す (無ければ先頭。チーム戦より前の控えとの互換)。
      p.throwerIndex = (ps['throwerIndex'] as num?)?.toInt() ?? 0;
      final thrSnapRaw = ps['throwerSnapshot'];
      p.throwerSnapshot =
          thrSnapRaw is List ? List<int>.from(thrSnapRaw) : <int>[];
      while (p.matchScoreHistory.length > (ps['matchScoreHistoryLen'] as int))
        p.matchScoreHistory.removeLast();
      while (p.setFinalScores.length > (ps['setFinalScoresLen'] as int))
        p.setFinalScores.removeLast();
    }

    // 勝利ターンの TurnRecord を削除し、そのターンの投擲も全て取り消す
    // → スコア表が正しく「そのターンの開始時」を示すようにする
    int? winTurnNumber;
    if (snap.currentSetRecord.turns.isNotEmpty) {
      final winTurn = snap.currentSetRecord.turns.removeLast();
      winTurnNumber = winTurn.turnNumber;
      for (final p in widget.match.players) {
        if (!winTurn.scores.containsKey(p.id)) continue;
        if (winTurn.systemCalculatedPlayerIds.contains(p.id)) {
          // システム自動計算（サバイバー自動完了）: scoreSnapshot エントリなし
          final gained = winTurn.scores[p.id] ?? 0;
          p.currentScore -= gained;
          if (p.scoreHistory.isNotEmpty) p.scoreHistory.removeLast();
          if (p.matchScoreHistory.isNotEmpty) p.matchScoreHistory.removeLast();
          p.isDisqualified = false;
        } else {
          // 通常の手動投擲
          if (p.scoreHistory.isNotEmpty) p.scoreHistory.removeLast();
          if (p.scoreSnapshot.isNotEmpty)
            p.currentScore = p.scoreSnapshot.removeLast();
          if (p.matchScoreHistory.isNotEmpty) p.matchScoreHistory.removeLast();
          // **ミス回数と失格も戻す。**
          //
          // ここが抜けていた (ユーザ報告 2026-12-03)。3 ミスで決着した試合を
          // 「間違いだった」と戻すと、得点と履歴は戻るのに
          // **その選手が失格のままで入力できなくなる**。
          //
          // 上の snap.playerStates から戻す値は**決着した時点のもの**
          // (= 失格済み) なので、投擲を取り消すこの場で戻さないと
          // 失格が残る。すぐ上の自動計算の枝では戻していたのに、
          // 手で投げた枝だけ抜けていた。
          //
          // 戻し方は通常の Undo (_undo) と同じにする。
          if (p.missSnapshot.isNotEmpty) {
            p.consecutiveMisses = p.missSnapshot.removeLast();
            // 投げる人も同じだけ戻す。**ミス回数を戻す所と必ず対にする**
            // (ここがズレると、取り消すたびに投擲者が入れ替わる)。
            p.undoThrowerStep();
            p.isDisqualified = p.consecutiveMisses >= widget.match.maxMisses;
          }
        }
      }
    }

    // **戻す先のターン番号は、取り除いたターンの番号。** 時間切れで終わった
    // 試合は、途中のターンを捨てたあと番号だけ次の周に進んでいる。
    // スナップショットの番号を使うと、完了したターンを消したのに番号は
    // 次の周のままになる (codex 指摘 2026-12-11)。
    final resumeTurn = winTurnNumber ?? snap.currentTurnInSet;

    // 勝利ターンの開始位置に配置。**先頭の席の人が失格していたら、その次の
    // 失格していない人から** (codex 指摘 2026-12-11)。以前は先頭に固定して
    // いたので、失格した人の番になって投擲が記録されなかった。
    final firstSeat = firstActiveSeat(<bool>[
      for (final p in widget.match.players) p.isDisqualified,
    ]);
    // このセットはまだ誰も取っていない。
    _currentSetWinnerId = null;
    setState(() {
      currentTurnInSet = resumeTurn;
      currentPlayerIndex = firstSeat;
      isSetFinished = false;
      turnInProgressScores = {};
      systemCalculatedIds = {};
      _turnAnnotations = {};
      _playersBurstedThisSet.clear();
      _prevSetSnapshot = null;
      _lastTapNum = null;
      _lastTapTime = null;
      _lastTapPlayerId = null;
    });
    // **止まった時計を回し直す。** セットが終わったところで止めている
    // ので、戻しただけだと経過時間が固まったままになる (codex 指摘
    // 2026-12-03)。
    _resetElapsedTimer();
    // **戻した状態で保存し直す。** `_saveInterimResult` は戦績
    // (Firestore) しか見ない。ここで控えておかないと、戻した直後に
    // アプリを閉じたとき、**取り消したはずの投擲が復活する**。
    _persistMatchSnapshot();
    // **ライブ表示にも戻したことを送る。** 最初のセットを戻すと完了した
    // セットが空になり、`_saveInterimResult` は何もせずに終わる。そのままだと
    // 見ている側に取り消した点数や終了表示が残る (codex 指摘 2026-12-11)。
    _syncLiveMatch();
  }

  void _showPinTipsDialog(BuildContext context) {
    final t = L10n.of(context);
    showDialog(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Row(
              children: [
                const Icon(Icons.info_outline, size: 20),
                const SizedBox(width: 8),
                Text(
                  t.get('annotation_tip_title'),
                  style: const TextStyle(fontSize: 16),
                ),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _tipRow('👆 ', 'タップ', '通常スコア入力'),
                _tipRow('👆👆', 'ダブルタップ(0.3秒)', '◯囲み（単品狙い成功）'),
                const Divider(height: 16),
                _tipRow('⬆️', '長押し＋上フリック', '□囲み（本数ガシャ成功）'),
                _tipRow('⬇️', '長押し＋下フリック', '◯囲み（同上）'),
                _tipRow('⬅️', '長押し＋左フリック', '寄せ成功'),
                _tipRow('➡️', '長押し＋右フリック', '飛ばし成功'),
                const Divider(height: 16),
                _tipRow('✏️', 'スコア表の点数を長押し', 'その投擲を訂正'),
              ],
            ),
            actions: [
              TextButton(
                autofocus: true,
                onPressed: () => Navigator.pop(ctx),
                child: const Text('OK'),
              ),
            ],
          ),
    );
  }

  Widget _tipRow(String icon, String gesture, String meaning) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(
            width: 24,
            child: Text(icon, style: const TextStyle(fontSize: 14)),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: RichText(
              text: TextSpan(
                style: TextStyle(fontSize: 12, color: context.colors.ink),
                children: [
                  TextSpan(
                    text: gesture,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const TextSpan(text: ' → '),
                  TextSpan(text: meaning),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 1 投取り消す。**実際に投擲を取り消したときだけ true** (2 桁入力の
  /// 待ちを捨てた・投げ順の変更を開いた・何も消せなかったときは false)。
  /// 子機への返事と入力元の数に使う (codex 指摘 2026-12-14)。
  /// スコア表のセルを長押し → その投擲を訂正する (ユーザ要望 2026-12-15)。
  ///
  /// Undo は直前しか直せないので、セット内の好きな 1 投を直せるようにする。
  /// 計算は lib/logic/throw_edit.dart (そのプレイヤーの投擲を先頭から投げ
  /// 直す)。**セットの結果や失格が変わる訂正は断る** (Undo で入れ直す)。
  Future<void> _editThrowAt(Player p, int turn) async {
    if (isSetFinished || _editingThrow) return;
    final index = turn - 1;
    if (index < 0 || index >= p.scoreHistory.length) return;
    final t = L10n.of(context);
    _cancelPendingOne();
    final setIndex = widget.match.currentSetIndex;
    final seq = _inputSeq;
    final oldPoints = p.scoreHistory[index];
    _editingThrow = true;
    final ThrowEditChoice? choice;
    try {
      choice = await showDialog<ThrowEditChoice>(
        context: context,
        builder:
            (ctx) => _ThrowEditDialog(
              title: t.get(
                'throw_edit_title',
                args: {'turn': '$turn', 'name': p.displayName},
              ),
              currentPoints: oldPoints,
            ),
      );
    } finally {
      _editingThrow = false;
    }
    if (!mounted || choice == null) return;
    // ダイアログの裏で状況が変わっていたら (子機の入力・時間切れ) 触らない。
    if (isSetFinished ||
        seq != _inputSeq ||
        setIndex != widget.match.currentSetIndex ||
        index >= p.scoreHistory.length ||
        p.scoreHistory[index] != oldPoints) {
      return;
    }
    final isHyakin2 =
        widget.match.type == MatchType.hyakin &&
        widget.match.currentSetIndex == 2;
    final outcome = editThrow(
      player: p,
      index: index,
      newPoints: choice.hillu37 ? 0 : choice.points,
      newHillu37: choice.hillu37,
      match: widget.match,
      hyakinSet1Score:
          isHyakin2
              ? (p.setFinalScores.isNotEmpty ? p.setFinalScores.first : 0)
              : null,
    );
    // スコア表の記録 (ターンの記録か、進行中のターン) と、試合を通した
    // 記録の該当箇所を先に確かめる。**合わなければ何も変えない。**
    final inProgress =
        turn == currentTurnInSet && turnInProgressScores.containsKey(p.id);
    TurnRecord? record;
    if (!inProgress) {
      for (final r in widget.match.currentSetRecord.turns) {
        if (r.turnNumber == turn && r.scores.containsKey(p.id)) record = r;
      }
    }
    final recordedPoints =
        inProgress ? turnInProgressScores[p.id] : record?.scores[p.id];
    final systemCalc =
        inProgress
            ? systemCalculatedIds.contains(p.id)
            : (record?.systemCalculatedPlayerIds.contains(p.id) ?? true);
    final matchIdx = p.matchScoreHistory.length - p.scoreHistory.length + index;
    final rejection =
        outcome.rejection ??
        ((recordedPoints != oldPoints ||
                systemCalc ||
                matchIdx < 0 ||
                p.matchScoreHistory[matchIdx] != oldPoints)
            ? ThrowEditRejection.noRecord
            : null);
    if (rejection != null) {
      ScaffoldMessenger.of(context).clearSnackBars();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(throwEditRejectionMessage(rejection)),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 4),
        ),
      );
      return;
    }
    final r = outcome.result!;
    final newPoints = r.scoreHistory[index];
    final ann = newPoints == 0 ? 0 : choice.annotation;
    setState(() {
      // 子機から、訂正前の状態を見て送られた入力を弾く。
      _inputSeq++;
      p.scoreHistory = r.scoreHistory;
      p.scoreSnapshot = r.scoreSnapshot;
      p.missSnapshot = r.missSnapshot;
      p.currentScore = r.currentScore;
      p.consecutiveMisses = r.consecutiveMisses;
      p.isDisqualified = r.isDisqualified;
      p.matchScoreHistory[matchIdx] = newPoints;
      if (inProgress) {
        turnInProgressScores[p.id] = newPoints;
        if (ann == 0) {
          _turnAnnotations.remove(p.id);
        } else {
          _turnAnnotations[p.id] = ann;
        }
      } else {
        record!.scores[p.id] = newPoints;
        if (ann == 0) {
          record.scoreAnnotations.remove(p.id);
        } else {
          record.scoreAnnotations[p.id] = ann;
        }
      }
      if (r.bursted) {
        _playersBurstedThisSet.add(p.id);
      } else {
        _playersBurstedThisSet.remove(p.id);
      }
    });
    _syncLiveMatch();
    _persistMatchSnapshot();
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          t.get(
            'throw_edit_done',
            args: {
              'turn': '$turn',
              'name': p.displayName,
              'from': '$oldPoints',
              'to': choice.hillu37 ? '37↓25' : '$newPoints',
            },
          ),
        ),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 3),
      ),
    );
  }

  bool _undo() {
    if (isSetFinished) return false;
    // 2 桁入力を待っている最中の Undo は「いま押した 1 を取り消したい」という
    // 意味に取る。ここで本物の Undo を走らせると、**ひとつ前の投擲**が消えた
    // 上に、後から 1 が入ってしまう。物理 Backspace と画面のボタンで挙動を
    // 揃えるため、判定はここに置く。
    if (_pendingOneTimer != null) {
      _cancelPendingOne();
      return false;
    }
    if (currentTurnInSet == 1 && currentPlayerIndex == 0) {
      // 一投目の前 → 投げ順変更ダイアログを表示
      _showOrderChangeForCurrentSet();
      return false;
    }
    _inputSeq++;
    var undone = false;
    setState(() {
      // **直前に投げた人を探す。** 失格して投げていない人は飛ばし、
      // 先頭より前に戻ったら前のターンへ (lib/logic/turn_order.dart)。
      //
      // 以前は先頭の席で探すのをやめていたので、**先頭の人が失格していると
      // その人の昔の投擲を消していた** (codex 指摘 2026-12-11)。
      final players = widget.match.players;
      final turns = widget.match.currentSetRecord.turns;
      // **前のターンの記録が本当に 1 つ前のターンのものか。**
      //
      // 以前の版は、最後の席の人が失格するとターンの記録を保存しなかった。
      // その版で途中まで進めた試合を再開すると、`turns.last` が 2 つ以上
      // 前のターンのことがある。それを前のターンとして戻すと、**別の人の
      // 投擲とターンの記録を消す** (codex 指摘 2026-12-11)。
      final hasPrevTurn =
          turns.isNotEmpty && turns.last.turnNumber == currentTurnInSet - 1;
      Set<int> seatsOf(Iterable<String> ids) {
        final set = ids.toSet();
        return <int>{
          for (var i = 0; i < players.length; i++)
            if (set.contains(players[i].id)) i,
        };
      }

      final target = findUndoTarget(
        disqualified: <bool>[for (final p in players) p.isDisqualified],
        current: currentPlayerIndex,
        currentTurnThrowers: seatsOf(turnInProgressScores.keys),
        previousTurnThrowers:
            hasPrevTurn ? seatsOf(turns.last.scores.keys) : null,
      );
      // 前のターンへ戻るのに、その記録が無い (または合わない) ときは
      // **何も消さない。** 誰の投擲か確かめられないものを消すより、
      // 手で直してもらう方が安全。
      if (target == null || (target.crossesTurn && !hasPrevTurn)) {
        selectedSkitels.clear();
        return;
      }
      undone = true;
      if (target.crossesTurn) {
        currentTurnInSet--;
        // ターンの境界を戻る際、保存済みのターン記録を復元する
        final lastTurn = turns.removeLast();
        turnInProgressScores = Map<String, int>.from(lastTurn.scores);
        systemCalculatedIds = Set<String>.from(
          lastTurn.systemCalculatedPlayerIds,
        );
        _turnAnnotations = Map<String, int>.from(lastTurn.scoreAnnotations);
      }
      currentPlayerIndex = target.index;

      final p = widget.match.players[currentPlayerIndex];
      if (p.scoreHistory.isNotEmpty) {
        p.scoreHistory.removeLast();
        p.matchScoreHistory.removeLast();
        // scoreSnapshot を使って投擲前スコアを正確に復元（バースト時も正しく戻る）
        if (p.scoreSnapshot.isNotEmpty) {
          p.currentScore = p.scoreSnapshot.removeLast();
        }
        turnInProgressScores.remove(p.id);
        systemCalculatedIds.remove(p.id);
        _turnAnnotations.remove(p.id);
        // 投擲前 miss 回数を missSnapshot から復元する。これによって:
        //   - ミス投擲 (points=0) を undo → 投擲前の値に減る (元通り)
        //   - 非ミス投擲 (points>0) を undo → 投擲前の miss 数を再現
        //     (旧実装は miss=0 のままだったので、続けてミスを入れても 3-miss
        //      失格が発火しないバグがあった)
        if (p.missSnapshot.isNotEmpty) {
          p.consecutiveMisses = p.missSnapshot.removeLast();
          // 投げる人も同じだけ戻す。**ミス回数を戻す所と必ず対にする**
          // (ここがズレると、取り消すたびに投擲者が入れ替わる)。
          p.undoThrowerStep();
          p.isDisqualified = p.consecutiveMisses >= widget.match.maxMisses;
        }
      }

      // **セルフ N ターンでも、ターンの記録を消すのは上の 1 回だけ。**
      //
      // 1 人なので毎投がターンの境目になり、上の「前のターンへ戻る」で
      // その投擲の記録を取り出している。以前はここでもう 1 つ消していて、
      // **1 回の取り消しで 2 投ぶんの記録が消えていた** (codex 指摘
      // 2026-12-11)。
      selectedSkitels.clear();
    });
    _resetElapsedTimer();
    _syncLiveMatch();
    _persistMatchSnapshot();
    return undone;
  }

  void _showSelf5TurnSuccessDialog() {
    final t = L10n.of(context);
    showDialog(
      context: context,
      barrierDismissible: false,
      builder:
          (ctx) => AlertDialog(
            title: Text(
              '${t.get('self5turn_challenge_n', args: {'n': '${widget.match.currentSetIndex}'})} ${t.get('self5turn_success')}',
            ),
            content: Text(
              t.get(
                'consecutive_success',
                args: {'n': '${widget.match.consecutiveSuccesses}'},
              ),
              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            ),
            actions: [
              ElevatedButton(
                autofocus: true,
                onPressed: () {
                  Navigator.pop(ctx);
                  _startNextChallenge();
                },
                child: Text(t.get('next_challenge')),
              ),
            ],
          ),
    );
  }

  void _showSelf5TurnFailureDialog() {
    // **チャレンジが終わった時点で中断データを消す。** 「トップへ」を
    // 押したときだけ消していると、戻るキーでダイアログを閉じてから
    // トップへ戻った場合に、終わったチャレンジが再開候補に出る
    // (codex 指摘 2026-12-19)。「次のチャレンジ」の保存はこの後ろに並ぶ。
    unawaited(clearMatchSnapshot());
    final t = L10n.of(context);
    final n = widget.match.consecutiveSuccesses;
    final playerName =
        widget.match.players.isNotEmpty ? widget.match.players.first.name : '';
    String resultMsg;
    if (n == 0) {
      resultMsg = t.get('self5turn_failure');
    } else if (n == 1) {
      resultMsg = t.get('self5turn_fail_1');
    } else if (n <= 3) {
      resultMsg = t.get('self5turn_fail_2_3');
    } else if (n <= 5) {
      resultMsg = t.get('self5turn_fail_4_5');
    } else if (n <= 8) {
      resultMsg = t.get('self5turn_fail_6_8');
    } else {
      resultMsg = t.get('self5turn_fail_9plus', args: {'name': playerName});
    }
    showDialog(
      context: context,
      barrierDismissible: false,
      builder:
          (ctx) => AlertDialog(
            title: Text(resultMsg, style: const TextStyle(fontSize: 20)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  t.get('consecutive_success', args: {'n': '$n'}),
                  style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.bold,
                    color: context.colors.accent,
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () {
                  // セルフモードは isMatchOver が常に false なので、
                  // _persistMatchSnapshot 任せでは中断データが残る。
                  // 終わったチャレンジが再開候補に出てしまうため明示的に
                  // 消す (codex 指摘)。
                  unawaited(clearMatchSnapshot());
                  Navigator.pop(ctx);
                  Navigator.popUntil(context, (r) => r.isFirst);
                },
                child: Text(t.get('back_to_top')),
              ),
              ElevatedButton(
                autofocus: true,
                onPressed: () {
                  Navigator.pop(ctx);
                  final newPlayers =
                      widget.match.players
                          .map(
                            (p) => Player(
                                id: p.id,
                                name: p.name,
                                initialOrder: p.initialOrder,
                              )
                              // **Player を作り直すところでは members を
                              // 引き継ぐ** (codex 指摘 2026-12-03)。
                              // いまは自己ターン = 個人戦なので空だが、
                              // 落とす作りにしておくと後で必ず踏む。
                              ..members = List<TeamMember>.from(p.members),
                          )
                          .toList();
                  Navigator.pushReplacement(
                    context,
                    MaterialPageRoute(
                      builder:
                          (c) => GameScreen(
                            appUserId: widget.appUserId,
                            match: MolkkyMatch(
                              players: newPlayers,
                              limit: 99,
                              type: widget.match.type,
                            ),
                          ),
                    ),
                  );
                },
                child: Text(t.get('next_challenge')),
              ),
            ],
          ),
    );
  }

  void _startNextChallenge() {
    widget.match.prepareNextSet();
    _currentSetWinnerId = null;
    setState(() {
      currentPlayerIndex = 0;
      currentTurnInSet = 1;
      isSetFinished = false;
      turnInProgressScores.clear();
      systemCalculatedIds.clear();
      selectedSkitels.clear();
    });
    _resetElapsedTimer();
    // 新しいチャレンジに入った状態で保存し直す (codex 指摘)。
    _persistMatchSnapshot();
  }

  void _earlyEnd() {
    if (isSetFinished) return;
    setState(() {
      isSetFinished = true;
      widget.match.finalizeCurrentSetIfNeeded();
    });
    _elapsedTimer?.cancel();
    _uploadSelf5TurnData();
    _showSelf5TurnFailureDialog();
  }

  Future<void> _uploadSelf5TurnData() async {
    try {
      final match = widget.match;
      List<SetRecord> setsToUpload = List.from(match.completedSets);
      if (!setsToUpload.any(
        (s) => s.setNumber == match.currentSetRecord.setNumber,
      )) {
        for (var p in match.players)
          match.currentSetRecord.finalCumulativeScores[p.id] = p.currentScore;
        setsToUpload.add(match.currentSetRecord);
      }
      final data = {
        'appUserId': widget.appUserId,
        'startTime': match.startTime,
        'endTime': FieldValue.serverTimestamp(),
        'matchType': widget.match.type.toString(),
        'consecutiveSuccesses': match.consecutiveSuccesses,
        'appVersion': _kAppVersion,
        // 入力元の数 (利用状況の統計で使う。ユーザ要望 2026-12-14)。
        // 数えていない試合 (古い版で始めて再開) では書かない。
        if (widget.match.remoteInputs != null)
          'remoteInputs': widget.match.remoteInputs,
        'platform': _getPlatform(),
        if (match.turnLimitPerSet != null)
          'turnLimitPerSet': match.turnLimitPerSet,
        if (match.matchTimeLimitSeconds != null)
          'matchTimeLimitSeconds': match.matchTimeLimitSeconds,
        'players':
            match.players.map((p) => {'id': p.id, 'name': p.name}).toList(),
        'history':
            setsToUpload
                .map(
                  (s) => {
                    'setNumber': s.setNumber,
                    'turns':
                        s.turns
                            .map(
                              (t) => {
                                'turnNumber': t.turnNumber,
                                'scores': t.scores,
                                if (t.scoreAnnotations.isNotEmpty)
                                  'annotations': t.scoreAnnotations,
                              },
                            )
                            .toList(),
                    'finalScores': s.finalCumulativeScores,
                  },
                )
                .toList(),
      };
      // 修正後の再保存は既存ドキュメントを上書き、新規保存ならaddで自動ID生成
      final col = FirebaseFirestore.instance.collection('scores');
      if (_uploadedDocId != null) {
        await col.doc(_uploadedDocId).set(data);
      } else {
        final ref = await col.add(data);
        _uploadedDocId = ref.id;
      }
    } catch (e) {
      debugPrint("Self5Turn Upload Error: $e");
    }
  }

  /// 最後に戦績へ書いたとき、入力元を使ったことが入っていたか。
  bool _remoteUseSaved = false;
  bool _voiceUseSaved = false;

  /// 入力元 (子機・声) を使ったのに、残してある途中経過にまだ入って
  /// いなければ書き直す。
  ///
  /// 途中経過はセットが終わるたびにしか書かないので、2 セット目で初めて
  /// 使って中断すると「使っていない」のまま残る (codex 指摘 2026-12-14)。
  /// 「初めて使ったとき」ではなく「書いた中身に入っているか」で見る。
  /// 決着の一投を取り消してやり直しても、次の入力で書き直せるように。
  /// 決着した試合は決着の保存が書くので触らない (未完了で上書きしない)。
  void _syncInputUse() {
    if (widget.match.isMatchOver) return;
    final remote = (widget.match.remoteInputs ?? 0) > 0 && !_remoteUseSaved;
    const voice = false;
    if (!remote && !voice) return;
    _saveInterimResult();
  }

  /// 途中経過を戦績に残す。**セットが終わるたびに呼ぶ。**
  ///
  /// 決着前に中断すると、これまでどこにも結果が残らなかった
  /// (利用者からの要望 2026-10-28)。同じ試合は 1 件に上書きされるので、
  /// セットごとに呼んでも件数は増えない。
  ///
  /// **セルフ系は対象外。** 別の保存処理を使っていて、状態の持ち方も違う。
  void _saveInterimResult() {
    final type = widget.match.type;
    if (type == MatchType.self5Turn || type == MatchType.self6Turn) return;
    // 1 セットも終わっていなければ残すものが無い。
    //
    // **ただし既に残してあるなら更新する。** 1 セットで決着した試合を点数
    // 修正に戻したときは、巻き戻しで完了セットが空になる。ここで抜けると
    // 「古い勝者のまま完了済み」が戦績に残り続ける (codex 指摘 2026-10-28)。
    if (widget.match.completedSets.isEmpty && !_hasUploadedMatch) return;
    unawaited(_uploadMatchData(null, completed: false));
  }

  /// この試合の戦績ドキュメントの ID。
  ///
  /// **試合ごとに決まった値にする。** 自動採番だと、
  /// - 最初の保存が終わる前に次の保存が走ると別のドキュメントになる
  /// - 中断から再開すると ID を覚えていないので、決着時にもう 1 件できる
  /// という形で**同じ試合が 2 件残る** (codex 指摘 2026-10-28)。
  /// 開始時刻は中断データにも入っているので、再開しても同じ値になる。
  String get _matchDocId =>
      '${widget.appUserId}_${widget.match.startTime.millisecondsSinceEpoch}';

  /// 一度でも戦績に書いたか。
  bool _hasUploadedMatch = false;

  /// [completed] が false のときは「まだ決着していない試合」として残す。
  Future<void> _uploadMatchData(
    Player? finalWinner, {
    bool completed = true,
  }) async {
    _syncLiveMatch(isEnded: completed);
    try {
      final match = widget.match;
      List<SetRecord> setsToUpload = List.from(match.completedSets);
      // **未完了のときは進行中のセットを混ぜない。**
      //
      // 画面には「最後に終わったセットまでの結果」と出しているので、
      // 入力途中のセットまで入ると食い違う (codex 指摘 2026-10-28)。
      if (completed &&
          !setsToUpload.any(
            (s) => s.setNumber == match.currentSetRecord.setNumber,
          )) {
        for (var p in match.players)
          match.currentSetRecord.finalCumulativeScores[p.id] = p.currentScore;
        setsToUpload.add(match.currentSetRecord);
      }

      final data = {
        'appUserId': widget.appUserId,
        'startTime': match.startTime,
        // **終了時刻は決着したときだけ。** 途中経過に入れると、
        // 中断した試合が終わったように見える。
        if (completed) 'endTime': FieldValue.serverTimestamp(),
        // 最後に書いた時刻。途中経過がいつの時点のものかが分かる。
        'updatedAt': FieldValue.serverTimestamp(),
        'matchType': match.type.toString(),
        'limit': match.limit,
        // **決着したかどうか。** 戦績では既定で完了した試合だけを出し、
        // フィルタで「未完了」を選んだときに出す。
        // 既存のデータにはこの項目が無いので、**無ければ完了扱い**にする
        // (読む側で `!= false` と見る)。
        'completed': completed,
        if (completed) 'winner': finalWinner?.name ?? 'DRAW',
        // **引き分けはこちらで持つ。** 勝者の欄が `DRAW` かどうかで
        // 見ていたので、「DRAW」という名前が勝つと引き分けに化けていた
        // (ユーザ報告 2026-12-03)。`winner` は古いアプリのために残す。
        if (completed) 'isDraw': finalWinner == null,
        'appVersion': _kAppVersion,
        // 入力元の数 (利用状況の統計で使う。ユーザ要望 2026-12-14)。
        // 数えていない試合 (古い版で始めて再開) では書かない。
        if (widget.match.remoteInputs != null)
          'remoteInputs': widget.match.remoteInputs,
        'platform': _getPlatform(),
        if (match.turnLimitPerSet != null)
          'turnLimitPerSet': match.turnLimitPerSet,
        if (match.matchTimeLimitSeconds != null)
          'matchTimeLimitSeconds': match.matchTimeLimitSeconds,
        'players':
            match.players
                .map(
                  (p) => {
                    'id': p.id,
                    'name': p.name,
                    // **チーム戦ではメンバーも残す。**
                    // 無いと、戦績を開いたときに「チーム1」としか出せない。
                    // 個人別の集計にも要る (誰が居たチームか分からないため)。
                    if (p.isTeam)
                      'members': p.members.map((e) => e.toJson()).toList(),
                    'setsWon': p.setsWon,
                    'totalScore': p.totalMatchScore,
                  },
                )
                .toList(),
        'history':
            setsToUpload
                .map(
                  (s) => {
                    'setNumber': s.setNumber,
                    'starterId': s.starterPlayerId,
                    'playerOrder': s.playerOrder,
                    'finalScores': s.finalCumulativeScores,
                    'turns':
                        s.turns
                            .map(
                              (t) => {
                                'turnNumber': t.turnNumber,
                                'scores': t.scores,
                                'systemCalculated':
                                    t.systemCalculatedPlayerIds.toList(),
                                if (t.scoreAnnotations.isNotEmpty)
                                  'annotations': t.scoreAnnotations,
                                // **誰が投げたか。個人別の成績はここからしか
                                // 作れない** (得点履歴はセットごとに消えるため)。
                                // 個人戦では空なので書かない。
                                if (t.throwerIds.isNotEmpty)
                                  'throwerIds': t.throwerIds,
                              },
                            )
                            .toList(),
                  },
                )
                .toList(),
      };
      // **同じ試合は必ず同じドキュメントに書く。** 自動採番だと、保存が
      // 重なったときや中断から再開したときに 2 件になる (codex 指摘)。
      final col = FirebaseFirestore.instance.collection('scores');
      _uploadedDocId = _matchDocId;
      await col.doc(_matchDocId).set(data);
      _hasUploadedMatch = true;
      _remoteUseSaved = (data['remoteInputs'] as int? ?? 0) > 0;
      _voiceUseSaved = (data['voiceInputs'] as int? ?? 0) > 0;
    } catch (e) {
      debugPrint("Upload Error: $e");
    }
  }

  void _goToHistory() {
    List<SetRecord> allSets = List.from(
      widget.match.completedSets.where((s) => s.hasContent),
    );
    if (!isSetFinished) {
      SetRecord ongoing = SetRecord(
        widget.match.currentSetRecord.setNumber,
        widget.match.currentSetRecord.starterPlayerId,
        widget.match.players.map((p) => p.id).toList(),
      );
      ongoing.turns.addAll(widget.match.currentSetRecord.turns);
      if (turnInProgressScores.isNotEmpty)
        ongoing.turns.add(
          TurnRecord(
            currentTurnInSet,
            Map.from(turnInProgressScores),
            throwerIds: _throwersFor(turnInProgressScores),
            systemCalculated: Set.from(systemCalculatedIds),
          ),
        );
      if (ongoing.hasContent) allSets.add(ongoing);
    } else {
      if (widget.match.currentSetRecord.hasContent &&
          !allSets.any(
            (s) => s.setNumber == widget.match.currentSetRecord.setNumber,
          )) {
        allSets.add(widget.match.currentSetRecord);
      }
    }
    String? resolvedWinnerName;
    bool resolvedIsDraw = false;
    if (widget.match.isMatchOver) {
      // 引き分けは名前ではなくフラグで渡す (名前が `DRAW` の人と
      // 見分けが付かなくなるため)。
      resolvedIsDraw = widget.match.isMatchDraw;
      resolvedWinnerName =
          resolvedIsDraw ? null : widget.match.matchWinner?.name;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder:
            (c) => HistoryPage(
              match: widget.match,
              sets: allSets,
              isSelf5Turn: _isSelfTurnMode,
              isHyakin: widget.match.type == MatchType.hyakin,
              consecutiveSuccesses: widget.match.consecutiveSuccesses,
              winnerName: resolvedWinnerName,
              isDraw: resolvedIsDraw,
            ),
      ),
    );
  }

  String _buildWinMessage(Player winner, {required int preMisses}) {
    final t = L10n.of(context);
    final name = winner.name;
    final isLast =
        widget.match.players.indexOf(winner) == widget.match.players.length - 1;
    final hadBurst = _playersBurstedThisSet.contains(winner.id);
    if (currentTurnInSet == 5) return t.get('win_5turns', args: {'name': name});
    if (isLast) return t.get('win_last', args: {'name': name});
    if (preMisses == 2) return t.get('win_2miss', args: {'name': name});
    if (hadBurst) return t.get('win_burst', args: {'name': name});
    return t.get('winner_is', args: {'name': name});
  }

  void _showSetWinnerDialog(Player winner, {required String winMsg}) {
    final t = L10n.of(context);
    final int finishedSetNum = widget.match.currentSetIndex; // 現在のセット番号を保持
    _saveSetSnapshot();
    // **prepareNextSet はここでは呼ばない。** ダイアログでセット数を延ばせる
    // ようにしたため (2026-09-19)、limit を確定してから次セットを作らないと
    // 変更前の形式で決まった投げ順が残る (raceTo は最終セットが近いと合計点順に
    // なる)。順序は nextSetOrder でプレビューだけ出し、確定時にまとめて適用する。
    //
    // ただし**終わったセットの確定だけは先に済ませる**。合計得点順の投げ順を
    // 出すのに、いま終わったセットの得点が要るため (codex 指摘)。
    // finalizeCurrentSetIfNeeded は重複追加を防ぐので、確定時に
    // prepareNextSet から呼ばれても二重には入らない。
    widget.match.finalizeCurrentSetIfNeeded();
    // ここまでの結果を戦績に残す。この後に中断されても消えない。
    _saveInterimResult();
    final int baseLimit = widget.match.limit;
    int pendingLimit = baseLimit;
    List<Player> reorderList = widget.match.nextSetOrder(
      forLimit: pendingLimit,
    );

    showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: FixedColors.modalBarrier,
      builder:
          (ctx) => StatefulBuilder(
            builder: (context, setDialogState) {
              return AlertDialog(
                title: Text(
                  t.get('set_n', args: {'n': '$finishedSetNum'}),
                ), // 修正：終わったセットの番号を表示
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(winMsg),
                    const SizedBox(height: 16),
                    const Divider(),
                    if (_canExtendSets) ...<Widget>[
                      _buildExtendSetsRow(
                        context: context,
                        baseLimit: baseLimit,
                        pendingLimit: pendingLimit,
                        onChanged: (v) {
                          setDialogState(() {
                            pendingLimit = v;
                            // 投げ順は limit で変わる (raceTo は最終セットが
                            // 近いと合計点順になる) ので、変えるたびに
                            // 出し直す。手動で並べ替えていた分は破棄される。
                            reorderList = widget.match.nextSetOrder(
                              forLimit: v,
                            );
                          });
                        },
                      ),
                      const Divider(),
                    ],
                    Text(
                      t.get('reorder_hint'),
                      style: TextStyle(
                        fontSize: 12,
                        color: context.colors.inkMuted,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      width: double.maxFinite,
                      height: 200,
                      child: ReorderableListView(
                        buildDefaultDragHandles: false,
                        shrinkWrap: true,
                        onReorder: (o, n) {
                          setDialogState(() {
                            if (o < n) n -= 1;
                            reorderList.insert(n, reorderList.removeAt(o));
                          });
                        },
                        children: [
                          for (int i = 0; i < reorderList.length; i++)
                            ReorderableDragStartListener(
                              key: Key(reorderList[i].id),
                              index: i,
                              child: ListTile(
                                dense: true,
                                leading: const Icon(
                                  Icons.drag_handle,
                                  size: 20,
                                ),
                                title: Text(reorderList[i].displayName),
                                // 誰が入っているチームかは、チーム名だけでは分からない
                                // (ユーザ要望 2026-12-03 で名前を付けられるようにしたため)。
                                subtitle:
                                    reorderList[i].isTeam
                                        ? Text(
                                          reorderList[i].membersLabel,
                                          style: const TextStyle(fontSize: 11),
                                        )
                                        : null,
                                // **チーム内の投げ順もここで変えられる**
                                // (ユーザ要望 2026-12-03)。別のダイアログに
                                // するのは、ここが既に並べ替えリストで、
                                // 中に入れ子にすると掴み分けができないため。
                                trailing:
                                    reorderList[i].isTeam
                                        ? IconButton(
                                          icon: const Icon(
                                            Icons.swap_vert,
                                            size: 20,
                                          ),
                                          tooltip: t.get('team_order_edit'),
                                          onPressed: () async {
                                            await _showTeamMemberOrderDialog(
                                              reorderList[i],
                                            );
                                            setDialogState(() {});
                                          },
                                        )
                                        : null,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                actions: [
                  // **押し間違えても戻れるように** (ユーザ要望 2026-12-03)。
                  // ここを逃すと、次のセットに入るまで取り消せなかった。
                  // 戻し方は「前のセットに戻る」と同じ
                  // (`_saveSetSnapshot` をこのダイアログの直前で
                  // 取っているので、そのまま巻き戻せる)。
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: context.colors.danger,
                    ),
                    onPressed: () {
                      Navigator.pop(ctx);
                      _undoToPreviousSet();
                      // **戦績も巻き戻す。** 更新しないと、取り消した
                      // セットや勝数が残ったまま中断されうる。
                      _saveInterimResult();
                    },
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        const Icon(Icons.undo, size: 16),
                        Text(' ${t.get('undo')}'),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: _goToHistory,
                    child: Text(t.get('match_history')),
                  ),
                  TextButton(
                    autofocus: true,
                    onPressed: () {
                      Navigator.pop(ctx);
                      setState(() {
                        // 順序は limit に依存するので、延長 → 次セット作成 →
                        // 手動順の適用、の順で行う。
                        if (pendingLimit != baseLimit) {
                          widget.match.extendLimit(pendingLimit);
                        }
                        widget.match.prepareNextSet(manualOrder: true);
                        _currentSetWinnerId = null;
                        widget.match.applyManualOrder(reorderList);
                        currentPlayerIndex = 0;
                        currentTurnInSet = 1;
                        isSetFinished = false;
                        turnInProgressScores.clear();
                        systemCalculatedIds.clear();
                        selectedSkitels.clear();
                        _playersBurstedThisSet.clear();
                      });
                      _resetElapsedTimer();
                      // **次セットに入った状態で保存し直す。**
                      // ここで保存しないと、スナップショットは
                      // 「試合データは次セット / 画面の状態は前セットの
                      // 最終ターン」という食い違った組み合わせのまま残る。
                      _persistMatchSnapshot();
                      // セット数を延ばしたなら戦績の方も直す。古い limit の
                      // まま中断されると、何先取の試合か分からなくなる
                      // (codex 指摘 2026-10-28)。
                      _saveInterimResult();
                    },
                    child: Text(t.get('next_set')),
                  ),
                ],
              );
            },
          ),
    );
  }

  /// セット間ダイアログに置く「セット数を追加」の行。
  ///
  /// **増やすだけ。** ただし確定するまでは [baseLimit] まで戻せる
  /// (「その場で追加した分をその場で減らす」ことはできる、という要望)。
  Widget _buildExtendSetsRow({
    required BuildContext context,
    required int baseLimit,
    required int pendingLimit,
    required ValueChanged<int> onChanged,
  }) {
    final t = L10n.of(context);
    final changed = pendingLimit != baseLimit;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        Text(
          t.get('extend_sets'),
          style: TextStyle(fontSize: 12, color: context.colors.inkMuted),
        ),
        const SizedBox(width: 8),
        IconButton(
          tooltip: '-1',
          iconSize: 20,
          visualDensity: VisualDensity.compact,
          // 元の形式より短くはできない。
          onPressed:
              pendingLimit > baseLimit
                  ? () => onChanged(pendingLimit - 1)
                  : null,
          icon: const Icon(Icons.remove_circle_outline),
        ),
        Text(
          _matchTypeLabelShort(overrideLimit: pendingLimit),
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.bold,
            color: changed ? context.colors.warningInk : null,
          ),
        ),
        IconButton(
          tooltip: '+1',
          iconSize: 20,
          visualDensity: VisualDensity.compact,
          onPressed: () => onChanged(pendingLimit + 1),
          icon: const Icon(Icons.add_circle_outline),
        ),
      ],
    );
  }

  /// 試合形式の短縮表記。試合中の画面に常時出すため、極力短くする。
  /// 日本語は「2先」「10番」と、ユーザが普段呼んでいる言い方に合わせる。
  ///
  /// **l10n を通す。** 併記する「2 SET」の方はロケールで切り替わるので、
  /// ここだけ日本語のままだと英語環境でちぐはぐになる (codex 指摘)。
  String _matchTypeLabelShort({int? overrideLimit}) {
    final t = L10n.of(context);
    final limit = overrideLimit ?? widget.match.limit;
    switch (widget.match.type) {
      case MatchType.raceTo:
        return t.get('fmt_race_to_short', args: {'n': '$limit'});
      case MatchType.fixedSets:
        return t.get('fmt_sets_short', args: {'n': '$limit'});
      case MatchType.hyakin:
        return t.get('fmt_hyakin_short');
      case MatchType.self5Turn:
        return t.get('fmt_self5_short');
      case MatchType.self6Turn:
        return t.get('fmt_self6_short');
      case MatchType.threeGame:
        return t.get('fmt_three_game_short');
    }
  }

  /// セット数を増やせる形式か。百均やセルフ練習は対象外。
  bool get _canExtendSets =>
      widget.match.type == MatchType.raceTo ||
      widget.match.type == MatchType.fixedSets;

  String _matchTypeLabel() {
    switch (widget.match.type) {
      case MatchType.raceTo:
        return '${widget.match.limit}先取';
      case MatchType.fixedSets:
        return '${widget.match.limit}セット';
      case MatchType.hyakin:
        return '百均モード';
      case MatchType.self5Turn:
        return 'セルフ5ターン';
      case MatchType.self6Turn:
        return 'セルフ6ターン';
      case MatchType.threeGame:
        return '3番';
    }
  }

  List<SetRecord> _buildAllSets() {
    final allSets = List<SetRecord>.from(
      widget.match.completedSets.where((s) => s.hasContent),
    );
    if (!isSetFinished &&
        widget.match.currentSetRecord.hasContent &&
        !allSets.any(
          (s) => s.setNumber == widget.match.currentSetRecord.setNumber,
        )) {
      allSets.add(widget.match.currentSetRecord);
    }
    return allSets;
  }

  void _showMatchWinnerDialog(Player winner, {required String winMsg}) {
    final t = L10n.of(context);
    final int finishedSetNum = widget.match.currentSetIndex;
    final allSets = _buildAllSets();
    // 「点数を修正する」用に試合終了直前の状態をスナップショット保存。
    // 試合終了時は finalizeCurrentSetIfNeeded() で setFinalScores が
    // 全員に追加されているため、setFinalScoresLen も -1 補正する必要がある。
    _saveMatchEndSnapshot();
    showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: FixedColors.modalBarrier,
      builder:
          (ctx) => AlertDialog(
            title: Text(
              '${t.get('set_n', args: {'n': '$finishedSetNum'})} - ${t.get('match_over')}',
            ),
            content: SingleChildScrollView(
              child: DownloadableMatchResult(
                players: widget.match.players,
                sets: allSets,
                isMatchDraw: false,
                winnerName: winner.name,
                matchTypeName: _matchTypeLabel(),
                // 百均は 2 セット目の上がり点が人ごとに違う。
                isHyakin: widget.match.type == MatchType.hyakin,
                // **戦績から出したものと日付を揃える。** 渡さないと
                // 「いま」が入り、後から見たときに食い違う (codex 指摘)。
                playedAt: widget.match.startTime,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  _enterPostMatchEditMode();
                },
                child: const Text('点数を修正する'),
              ),
              TextButton(
                autofocus: true,
                onPressed: () {
                  Navigator.popUntil(context, (r) => r.isFirst);
                  // ホーム画面に戻った直後に In-App Review を試行する。
                  // 累計 3 試合以上プレイしたユーザーのみ、Play が許可した
                  // ときだけダイアログが表示される。
                  Future<void>.delayed(
                    const Duration(milliseconds: 400),
                    _handleMatchFinishedAndMaybeRequestReview,
                  );
                },
                child: Text(t.get('finish')),
              ),
            ],
          ),
    );
  }

  /// 試合終了後ダイアログから「点数を修正する」を押したときの遷移。
  /// `_undoToPreviousSet` を使って、勝者の setsWon +1 や勝利ターンの
  /// TurnRecord など、試合終了処理で変化した状態を完全に巻き戻す。
  ///
  /// 巻き戻し対象:
  /// - 勝者の `setsWon` を -1（試合終了前の値に戻す）
  /// - `completedSets` から最終セットを除去
  /// - 勝利ターンの `TurnRecord` を削除し、そのターンの全投擲を取り消し
  /// - `currentSetIndex` / `currentTurnInSet` / `currentPlayerIndex` 復元
  ///
  /// これにより、勝利ターンの開始位置に戻って正しいスコアを再入力できる。
  void _enterPostMatchEditMode() {
    _undoToPreviousSet();
    // 試合終了で中断データは消えている。修正に入った時点で控え直さないと、
    // 直している途中で閉じた場合に再開できず、やり直しになる (codex 指摘)。
    _persistMatchSnapshot();
    // **戦績の側も「未完了」に戻す。**
    //
    // 戻さないと、直している途中で閉じた試合が**古い勝者のまま完了済み**と
    // して戦績に残る (codex 指摘 2026-10-28)。直し終えて決着させれば、
    // そのときまた完了として上書きされる。
    _saveInterimResult();
  }

  void _showSetDrawDialog() {
    final t = L10n.of(context);
    final int finishedSetNum = widget.match.currentSetIndex;
    _saveSetSnapshot();
    // prepareNextSet を確定時に回す理由、先に確定させる理由は
    // _showSetWinnerDialog と同じ。
    widget.match.finalizeCurrentSetIfNeeded();
    // ここまでの結果を戦績に残す。この後に中断されても消えない。
    _saveInterimResult();
    final int baseLimit = widget.match.limit;
    int pendingLimit = baseLimit;
    List<Player> reorderList = widget.match.nextSetOrder(
      forLimit: pendingLimit,
    );

    showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: FixedColors.modalBarrier,
      builder:
          (ctx) => StatefulBuilder(
            builder: (context, setDialogState) {
              return AlertDialog(
                title: Text(
                  '${t.get('set_n', args: {'n': '$finishedSetNum'})} - ${t.get('set_draw')}',
                ),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(t.get('set_draw_detail')),
                    const SizedBox(height: 16),
                    const Divider(),
                    if (_canExtendSets) ...<Widget>[
                      _buildExtendSetsRow(
                        context: context,
                        baseLimit: baseLimit,
                        pendingLimit: pendingLimit,
                        onChanged: (v) {
                          setDialogState(() {
                            pendingLimit = v;
                            // 投げ順は limit で変わる (raceTo は最終セットが
                            // 近いと合計点順になる) ので、変えるたびに
                            // 出し直す。手動で並べ替えていた分は破棄される。
                            reorderList = widget.match.nextSetOrder(
                              forLimit: v,
                            );
                          });
                        },
                      ),
                      const Divider(),
                    ],
                    Text(
                      t.get('reorder_hint'),
                      style: TextStyle(
                        fontSize: 12,
                        color: context.colors.inkMuted,
                      ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.maxFinite,
                      height: 200,
                      child: ReorderableListView(
                        buildDefaultDragHandles: false,
                        shrinkWrap: true,
                        onReorder: (o, n) {
                          setDialogState(() {
                            if (o < n) n -= 1;
                            reorderList.insert(n, reorderList.removeAt(o));
                          });
                        },
                        children: [
                          for (int i = 0; i < reorderList.length; i++)
                            ReorderableDragStartListener(
                              key: Key(reorderList[i].id),
                              index: i,
                              child: ListTile(
                                dense: true,
                                leading: const Icon(
                                  Icons.drag_handle,
                                  size: 20,
                                ),
                                title: Text(reorderList[i].displayName),
                                // 誰が入っているチームかは、チーム名だけでは分からない
                                // (ユーザ要望 2026-12-03 で名前を付けられるようにしたため)。
                                subtitle:
                                    reorderList[i].isTeam
                                        ? Text(
                                          reorderList[i].membersLabel,
                                          style: const TextStyle(fontSize: 11),
                                        )
                                        : null,
                                // **チーム内の投げ順もここで変えられる**
                                // (ユーザ要望 2026-12-03)。別のダイアログに
                                // するのは、ここが既に並べ替えリストで、
                                // 中に入れ子にすると掴み分けができないため。
                                trailing:
                                    reorderList[i].isTeam
                                        ? IconButton(
                                          icon: const Icon(
                                            Icons.swap_vert,
                                            size: 20,
                                          ),
                                          tooltip: t.get('team_order_edit'),
                                          onPressed: () async {
                                            await _showTeamMemberOrderDialog(
                                              reorderList[i],
                                            );
                                            setDialogState(() {});
                                          },
                                        )
                                        : null,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                actions: [
                  // **押し間違えても戻れるように** (ユーザ要望 2026-12-03)。
                  // ここを逃すと、次のセットに入るまで取り消せなかった。
                  // 戻し方は「前のセットに戻る」と同じ
                  // (`_saveSetSnapshot` をこのダイアログの直前で
                  // 取っているので、そのまま巻き戻せる)。
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: context.colors.danger,
                    ),
                    onPressed: () {
                      Navigator.pop(ctx);
                      _undoToPreviousSet();
                      // **戦績も巻き戻す。** 更新しないと、取り消した
                      // セットや勝数が残ったまま中断されうる。
                      _saveInterimResult();
                    },
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        const Icon(Icons.undo, size: 16),
                        Text(' ${t.get('undo')}'),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: _goToHistory,
                    child: Text(t.get('match_history')),
                  ),
                  TextButton(
                    autofocus: true,
                    onPressed: () {
                      Navigator.pop(ctx);
                      setState(() {
                        // 順序は limit に依存するので、延長 → 次セット作成 →
                        // 手動順の適用、の順で行う。
                        if (pendingLimit != baseLimit) {
                          widget.match.extendLimit(pendingLimit);
                        }
                        widget.match.prepareNextSet(manualOrder: true);
                        _currentSetWinnerId = null;
                        widget.match.applyManualOrder(reorderList);
                        currentPlayerIndex = 0;
                        currentTurnInSet = 1;
                        isSetFinished = false;
                        turnInProgressScores.clear();
                        systemCalculatedIds.clear();
                        selectedSkitels.clear();
                        _playersBurstedThisSet.clear();
                      });
                      _resetElapsedTimer();
                      // **次セットに入った状態で保存し直す。**
                      // ここで保存しないと、スナップショットは
                      // 「試合データは次セット / 画面の状態は前セットの
                      // 最終ターン」という食い違った組み合わせのまま残る。
                      _persistMatchSnapshot();
                      // セット数を延ばしたなら戦績の方も直す。古い limit の
                      // まま中断されると、何先取の試合か分からなくなる
                      // (codex 指摘 2026-10-28)。
                      _saveInterimResult();
                    },
                    child: Text(t.get('next_set')),
                  ),
                ],
              );
            },
          ),
    );
  }

  void _showMatchDrawDialog({String? detailOverride}) {
    final t = L10n.of(context);
    final int finishedSetNum = widget.match.currentSetIndex;
    final allSets = _buildAllSets();
    // 「点数を修正する」用に試合終了直前の状態をスナップショット保存。
    // 引き分けでも、最後のセットを誰かが取っていれば [_currentSetWinnerId]
    // に入っている (セット数固定で 1-1 になった場合など)。
    // ただし finalize で setFinalScores は全員追加されているので補正必要。
    _saveMatchEndSnapshot();
    showDialog(
      context: context,
      barrierDismissible: false,
      builder:
          (ctx) => AlertDialog(
            title: Text(
              '${t.get('set_n', args: {'n': '$finishedSetNum'})} - ${t.get('match_over')}',
            ),
            content: SingleChildScrollView(
              child: DownloadableMatchResult(
                players: widget.match.players,
                sets: allSets,
                isMatchDraw: true,
                winnerName: 'Draw',
                matchTypeName: _matchTypeLabel(),
                // 百均は 2 セット目の上がり点が人ごとに違う。
                isHyakin: widget.match.type == MatchType.hyakin,
                // **戦績から出したものと日付を揃える。** 渡さないと
                // 「いま」が入り、後から見たときに食い違う (codex 指摘)。
                playedAt: widget.match.startTime,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  _enterPostMatchEditMode();
                },
                child: const Text('点数を修正する'),
              ),
              TextButton(
                autofocus: true,
                onPressed: () {
                  Navigator.popUntil(context, (r) => r.isFirst);
                  Future<void>.delayed(
                    const Duration(milliseconds: 400),
                    _handleMatchFinishedAndMaybeRequestReview,
                  );
                },
                child: Text(t.get('finish')),
              ),
            ],
          ),
    );
  }

  TextStyle _setCountStyle(Player player) {
    final maxSets = widget.match.players.fold<int>(
      0,
      (m, p) => p.setsWon > m ? p.setsWon : m,
    );
    final isLeader = player.setsWon == maxSets && maxSets > 0;
    return TextStyle(
      fontSize: 16,
      fontWeight: isLeader ? FontWeight.w800 : FontWeight.w500,
      color: isLeader ? context.colors.info : context.colors.ink,
    );
  }

  int _runningTotal(Player p) {
    final finalizedIncludesCurrent = widget.match.completedSets.any(
      (s) => s.setNumber == widget.match.currentSetRecord.setNumber,
    );
    final finalizedTotal = p.setFinalScores.fold(0, (a, b) => a + b);
    return finalizedIncludesCurrent
        ? finalizedTotal
        : finalizedTotal + p.currentScore;
  }

  Widget _buildMatchTimerWidget(L10n t, {double fontSize = 26}) {
    if (!_hasMatchTimeLimit) return const SizedBox.shrink();
    if (!_matchTimerStarted) {
      return SizedBox(
        width: double.infinity,
        child: ElevatedButton(
          onPressed: _startMatchCountdown,
          style: ElevatedButton.styleFrom(
            minimumSize: const Size(0, 40),
            backgroundColor: context.colors.inkSecondary,
          ),
          child: Text(
            t.get('match_timer_start'),
            style: TextStyle(
              color: context.colors.surface,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      );
    }

    final remaining = _remainingMatchSeconds ?? 0;
    final color = remaining <= 180 ? context.colors.danger : context.colors.ink;
    final minutes = (remaining ~/ 60).toString().padLeft(2, '0');
    final seconds = (remaining % 60).toString().padLeft(2, '0');
    return Center(
      child: RichText(
        text: TextSpan(
          style: TextStyle(
            fontFamily: 'Courier',
            fontWeight: FontWeight.w900,
            color: color,
          ),
          children: [
            TextSpan(text: minutes, style: TextStyle(fontSize: fontSize)),
            TextSpan(text: ':', style: TextStyle(fontSize: fontSize)),
            TextSpan(text: seconds, style: TextStyle(fontSize: fontSize)),
          ],
        ),
      ),
    );
  }

  Widget _buildScoreSummaryRow() {
    final players = widget.match.players;
    final isHyakinSet2 =
        widget.match.type == MatchType.hyakin &&
        widget.match.currentSetIndex == 2;
    final showTotal = !isHyakinSet2 && widget.match.currentSetIndex > 1;

    const neonGreen = FixedColors.scoreboardLed;
    const bigStyle = TextStyle(
      fontSize: 48,
      fontWeight: FontWeight.w900,
      fontFamily: 'Courier',
      color: neonGreen,
      letterSpacing: 1.5,
    );
    const smallStyle = TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w700,
      fontFamily: 'Courier',
      color: neonGreen,
      letterSpacing: 1.0,
    );
    const totalStyle = TextStyle(
      fontSize: 21, // smallStyle の 1.5 倍
      fontWeight: FontWeight.w700,
      fontFamily: 'Courier',
      color: neonGreen,
      letterSpacing: 1.0,
    );
    // 2〜3 文字目。**1 文字目より小さく**して、どこまでが名前か分かるように。
    const tinyStyle = TextStyle(
      fontSize: 9,
      fontWeight: FontWeight.w700,
      fontFamily: 'Courier',
      color: neonGreen,
      letterSpacing: 0.5,
    );
    const sepStyle = TextStyle(
      fontSize: 20,
      fontWeight: FontWeight.w800,
      fontFamily: 'Courier',
      color: neonGreen,
    );

    final List<Widget> cells = [];
    for (int i = 0; i < players.length; i++) {
      final p = players[i];
      final isCurrent = i == currentPlayerIndex;
      final is2Miss = isCurrent && p.consecutiveMisses >= 2;

      // 得点表示（通常のまま）
      String scoreText;
      if (isHyakinSet2) {
        final s1 = p.setFinalScores.isNotEmpty ? p.setFinalScores[0] : 0;
        scoreText = '${s1 + p.currentScore}';
      } else {
        scoreText = '${p.currentScore}';
      }

      // **名前は 3 文字ぶん出す。**
      //
      // 1 文字だと「ホシノ」と「ホリ」の区別が付かない
      // (ユーザ要望 2026-12-03)。1 文字目はそのまま、2〜3 文字目を
      // 小さく添えて「マスラ9 - ホシノ6」のように見せる。
      //
      // **チーム戦ではメンバーの名前から取る。**
      // チーム名は既定だと「チーム1」なので、全チームが「チ」になる。
      final label = shortNameLabel(p.membersLabel);
      final List<InlineSpan> spans = [
        if (label.head.isNotEmpty)
          TextSpan(text: label.head, style: smallStyle),
        if (label.tail.isNotEmpty) TextSpan(text: label.tail, style: tinyStyle),
        if (label.head.isNotEmpty) TextSpan(text: ' ', style: smallStyle),
        TextSpan(text: scoreText, style: bigStyle),
        if (showTotal)
          TextSpan(text: '(${_runningTotal(p)})', style: totalStyle),
      ];

      // 現在の投擲者はアンダーライン強調（2ミス時は赤）
      cells.add(
        Container(
          decoration:
              isCurrent
                  ? BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color:
                            is2Miss
                                ? FixedColors.scoreboardAlert
                                : FixedColors.scoreboardInk,
                        width: 3.0,
                      ),
                    ),
                  )
                  : null,
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              RichText(text: TextSpan(children: spans)),
              if (p.setsWon > 0) SetStarsDisplay(setsWon: p.setsWon),
            ],
          ),
        ),
      );

      if (i < players.length - 1) {
        cells.add(Text(' - ', style: sepStyle));
      }
    }

    return Container(
      width: double.infinity,
      color: FixedColors.scoreboard,
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.center,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: cells,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 子機 (入力用ページ) とライブ表示に、いまの状態を届ける。
    _syncLiveIfChanged();
    final t = L10n.of(context);
    if (widget.match.players.isEmpty)
      return Scaffold(
        body: Center(child: Text(t.get('error', args: {'msg': 'No players'}))),
      );
    final currentPlayer = widget.match.players[currentPlayerIndex];

    // ミスを☠で表現する文字列作成
    String missIcons = '';
    if (currentPlayer.consecutiveMisses == 1) missIcons = ' ☠';
    if (currentPlayer.consecutiveMisses == 2) missIcons = ' ☠☠';
    Color nameColor =
        currentPlayer.consecutiveMisses >= 2
            ? context.colors.danger
            : context.colors.accent;

    // アガリガイドメッセージ
    String? reachMsg;
    if (!isSetFinished) {
      if (widget.match.type == MatchType.hyakin &&
          widget.match.currentSetIndex == 2) {
        final set1 =
            currentPlayer.setFinalScores.isNotEmpty
                ? currentPlayer.setFinalScores[0]
                : 0;
        final remaining = (100 - set1) - currentPlayer.currentScore;
        if (remaining <= 12 && remaining > 0) {
          reachMsg = t.get(
            'reach_msg',
            args: {'name': currentPlayer.name, 'n': '$remaining'},
          );
        }
      } else if (currentPlayer.currentScore >= 38) {
        reachMsg = t.get(
          'reach_msg',
          args: {
            'name': currentPlayer.name,
            'n': '${50 - currentPlayer.currentScore}',
          },
        );
      }
    }

    final isSelfTurn = _isSelfTurnMode;

    // 2ミス + 49点: プレイヤー名点滅
    final bool shouldBlink =
        !isSetFinished &&
        currentPlayer.consecutiveMisses >= 2 &&
        currentPlayer.currentScore == 49;
    if (shouldBlink && !_blinkController.isAnimating) {
      _blinkController.repeat(reverse: true);
    } else if (!shouldBlink && _blinkController.isAnimating) {
      _blinkController.stop();
      _blinkController.value = 1.0;
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final confirmed = await showDialog<bool>(
          context: context,
          builder:
              (ctx) => AlertDialog(
                content: const Text('試合が無効になってしまいますが、最初の画面に戻って良いですか？'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('キャンセル'),
                  ),
                  ElevatedButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: context.colors.danger,
                      foregroundColor: context.colors.onDanger,
                    ),
                    child: const Text('最初の画面に戻る'),
                  ),
                ],
              ),
        );
        if (confirmed == true && context.mounted) {
          // **時計を止めて、いまの残り時間で保存してから戻る。** 戻る
          // あいだもタイマーは動くので、トップが読み直した後に保存が
          // 走ると、再開したとき残り時間が巻き戻る (codex 指摘 2026-12-19)。
          _matchTimer?.cancel();
          _persistMatchSnapshot();
          Navigator.popUntil(context, (r) => r.isFirst);
        }
      },
      child: FoldablePage(
        dual: true,
        builder: (context, pane) {
          final controls = pane == FoldPane.second;
          return Scaffold(
            appBar:
                controls
                    ? null
                    : AppBar(
                      // 試合中は「SET 2」と試合形式「3先」を並べて出す。
                      // 途中でセット数を延ばせるので、いまどの形式で戦っているかが
                      // 分からなくなりやすい (ユーザ要望 2026-09-19)。
                      title:
                          isSelfTurn
                              ? Text(
                                t.get(
                                  'self5turn_challenge_n',
                                  args: {
                                    'n': '${widget.match.currentSetIndex}',
                                  },
                                ),
                              )
                              : Row(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.baseline,
                                textBaseline: TextBaseline.alphabetic,
                                children: <Widget>[
                                  Flexible(
                                    child: Text(
                                      t.get(
                                        'set_n_short',
                                        args: {
                                          'n':
                                              '${widget.match.currentSetIndex}',
                                        },
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      _matchTypeLabelShort(),
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w500,
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                      actions: [
                        IconButton(
                          tooltip: 'ライブ表示',
                          icon: Icon(
                            _liveId != null
                                ? Icons.videocam
                                : Icons.videocam_outlined,
                            color:
                                _liveId != null ? context.colors.danger : null,
                          ),
                          onPressed: _liveIssuing ? null : _onLiveButtonTap,
                        ),
                        // 別のスマホから点数を入れる (入力用 QR / URL)。
                        IconButton(
                          tooltip: '別のスマホから入力',
                          icon: Icon(
                            Icons.phonelink_ring_outlined,
                            color:
                                (_remoteToken != null && _remoteEnabled)
                                    ? context.colors.accent
                                    : null,
                          ),
                          onPressed: _remoteIssuing ? null : _onRemoteButtonTap,
                        ),
                        // **文字を出さない。** 「戦績確認」の 4 文字が AppBar の幅を
                        // 食っていた (ユーザ要望 2026-11-30)。意味は tooltip に残す。
                        IconButton(
                          tooltip: t.get('match_history'),
                          icon: const Icon(Icons.list_alt),
                          onPressed: _goToHistory,
                        ),
                        // ボタン操作ガイド。**縦横どちらのレイアウトからもここへ移した。**
                        // 点数ボタンの上に 1 行取っていて、その行ぶんスコア表が狭く
                        // なっていた (ユーザ要望 2026-11-30)。
                        IconButton(
                          tooltip: 'ボタン操作ガイド',
                          icon: const Icon(Icons.info_outline),
                          onPressed: () => _showPinTipsDialog(context),
                        ),
                      ],
                    ),
            body: LayoutBuilder(
              builder: (_, constraints) {
                // 横レイアウト判定。キーボード表示で縦幅だけ縮んだ場合は前回判定を維持。
                final isLandscape =
                    pane == FoldPane.single &&
                    ((constraints.maxWidth >= 720 &&
                            MediaQuery.orientationOf(context) ==
                                Orientation.landscape) ||
                        _landscapeDetector.resolve(
                          constraints.maxWidth,
                          constraints.maxHeight,
                        ));
                if (pane != FoldPane.single || isLandscape) {
                  // ─── 横向きレイアウト ───────────────────────────────────
                  final rightW =
                      controls
                          ? constraints.maxWidth
                          : (constraints.maxWidth * 0.42).clamp(200.0, 360.0);
                  final bottomPad = MediaQuery.of(context).padding.bottom;
                  return SafeArea(
                    top: false,
                    bottom: false,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // 左パネル: スコア表示 + プレイヤー情報 + スコアテーブル
                        if (!controls)
                          Expanded(
                            child: SafeArea(
                              top: false,
                              child: Column(
                                children: [
                                  if (!isSelfTurn) _buildScoreSummaryRow(),
                                  _buildPlayerInfoCard(
                                    t,
                                    currentPlayer,
                                    missIcons,
                                    nameColor,
                                    reachMsg,
                                    isSelfTurn,
                                    shouldBlink,
                                    margin: const EdgeInsets.fromLTRB(
                                      8,
                                      4,
                                      4,
                                      4,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                  ),
                                  Expanded(
                                    child: _buildScoreTable(t, currentPlayer),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        // 右パネル: ピンボタン + コントロール
                        if (pane != FoldPane.first)
                          SizedBox(
                            width: rightW,
                            child: SafeArea(
                              top: controls,
                              bottom: false,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: context.colors.surface,
                                  boxShadow: [
                                    BoxShadow(
                                      color: context.colors.shadow,
                                      blurRadius: 4,
                                      offset: Offset(-2, 0),
                                    ),
                                  ],
                                ),
                                child: Column(
                                  children: [
                                    Expanded(
                                      child: Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          8,
                                          2,
                                          8,
                                          0,
                                        ),
                                        child: LayoutBuilder(
                                          builder: (_, gc) {
                                            final cellH =
                                                (gc.maxHeight - 6.0 * 2) / 3;
                                            final cellW =
                                                (gc.maxWidth - 6.0 * 3) / 4;
                                            final aspectRatio = (cellW / cellH)
                                                .clamp(0.8, double.infinity);
                                            return GridView.builder(
                                              shrinkWrap: true,
                                              physics:
                                                  const NeverScrollableScrollPhysics(),
                                              gridDelegate:
                                                  SliverGridDelegateWithFixedCrossAxisCount(
                                                    crossAxisCount: 4,
                                                    mainAxisSpacing: 6,
                                                    crossAxisSpacing: 6,
                                                    childAspectRatio:
                                                        aspectRatio,
                                                  ),
                                              itemCount: 12,
                                              itemBuilder: (c, i) {
                                                final num = i + 1;
                                                return _PinButton(
                                                  num: num,
                                                  onTap:
                                                      isSetFinished
                                                          ? null
                                                          : (pos) =>
                                                              _handlePinTap(
                                                                num,
                                                                pos,
                                                              ),
                                                  onLongPressStart:
                                                      isSetFinished
                                                          ? null
                                                          : (
                                                            details,
                                                          ) => _showAnnotationPickerForNewScore(
                                                            details
                                                                .globalPosition,
                                                            num,
                                                          ),
                                                  onLongPressMoveUpdate:
                                                      isSetFinished
                                                          ? null
                                                          : (details) {
                                                            _pickerAnnotation
                                                                    .value =
                                                                _annotationFromOffset(
                                                                  details
                                                                      .offsetFromOrigin,
                                                                );
                                                          },
                                                  onLongPressEnd:
                                                      isSetFinished
                                                          ? null
                                                          : (details) {
                                                            final ann =
                                                                _pickerAnnotation
                                                                    .value;
                                                            _annotationPickerEntry
                                                                ?.remove();
                                                            _annotationPickerEntry =
                                                                null;
                                                            _pickerAnnotation
                                                                .value = 0;
                                                            _lastTapNum = null;
                                                            setState(() {
                                                              selectedSkitels =
                                                                  [num];
                                                              _throwAnnotation =
                                                                  ann;
                                                            });
                                                            _submitThrow();
                                                          },
                                                  fontSize: 20,
                                                );
                                              },
                                            );
                                          },
                                        ),
                                      ),
                                    ),
                                    Padding(
                                      padding: EdgeInsets.fromLTRB(
                                        8,
                                        4,
                                        8,
                                        bottomPad + 6,
                                      ),
                                      child: Column(
                                        children: [
                                          if (_hasMatchTimeLimit) ...[
                                            _buildMatchTimerWidget(
                                              t,
                                              fontSize: 24,
                                            ),
                                            const SizedBox(height: 4),
                                          ],
                                          if (_shouldShowEarlyEnd()) ...[
                                            SizedBox(
                                              width: double.infinity,
                                              child: ElevatedButton(
                                                onPressed: _earlyEnd,
                                                style: ElevatedButton.styleFrom(
                                                  minimumSize: const Size(
                                                    0,
                                                    36,
                                                  ),
                                                  backgroundColor:
                                                      context.colors.warning,
                                                  foregroundColor:
                                                      context.colors.onWarning,
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 4,
                                                      ),
                                                ),
                                                child: Text(
                                                  t.get('early_end'),
                                                  style: const TextStyle(
                                                    fontSize: 13,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                              ),
                                            ),
                                            const SizedBox(height: 4),
                                          ],
                                          Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.center,
                                            children: [
                                              Expanded(
                                                child: OutlinedButton(
                                                  onPressed: _undo,
                                                  style: OutlinedButton.styleFrom(
                                                    minimumSize: const Size(
                                                      0,
                                                      40,
                                                    ),
                                                    foregroundColor:
                                                        context.colors.danger,
                                                    padding:
                                                        const EdgeInsets.symmetric(
                                                          horizontal: 2,
                                                        ),
                                                  ),
                                                  child: Row(
                                                    mainAxisAlignment:
                                                        MainAxisAlignment
                                                            .center,
                                                    children: [
                                                      const Icon(
                                                        Icons.undo,
                                                        size: 16,
                                                      ),
                                                      Text(
                                                        ' ${t.get('undo')}',
                                                        style: const TextStyle(
                                                          fontSize: 13,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              Expanded(
                                                child: _FaultButtonWithHillu37(
                                                  onFault: () {
                                                    if (isSetFinished) return;
                                                    setState(
                                                      () =>
                                                          selectedSkitels = [],
                                                    );
                                                    _submitThrow();
                                                  },
                                                  onHillu37: _handle37RuleFault,
                                                  minHeight: 40,
                                                  fontSize: 13,
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              GestureDetector(
                                                onTap: _resetElapsedTimer,
                                                child: SizedBox(
                                                  width: 72,
                                                  child: Column(
                                                    mainAxisAlignment:
                                                        MainAxisAlignment
                                                            .center,
                                                    children: [
                                                      Text(
                                                        '$_elapsedSeconds',
                                                        style: TextStyle(
                                                          fontSize: 26,
                                                          fontFamily: 'Courier',
                                                          fontWeight:
                                                              FontWeight.w900,
                                                          color:
                                                              _elapsedSeconds >=
                                                                      60
                                                                  ? context
                                                                      .colors
                                                                      .danger
                                                                  : context
                                                                      .colors
                                                                      .ink,
                                                          letterSpacing: 1,
                                                        ),
                                                      ),
                                                      Text(
                                                        'sec',
                                                        style: TextStyle(
                                                          fontSize: 9,
                                                          color:
                                                              context
                                                                  .colors
                                                                  .inkMuted,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  );
                }

                // ─── 縦向きレイアウト（変更なし）────────────────────────────
                return Column(
                  children: [
                    if (!isSelfTurn) _buildScoreSummaryRow(),
                    _buildPlayerInfoCard(
                      t,
                      currentPlayer,
                      missIcons,
                      nameColor,
                      reachMsg,
                      isSelfTurn,
                      shouldBlink,
                    ),
                    Expanded(child: _buildScoreTable(t, currentPlayer)),
                    Container(
                      // **下の余白は端末に聞く。固定値にしない。**
                      //
                      // この Scaffold には SafeArea が無く、Android 側は
                      // MainActivity で enableEdgeToEdge() を呼んでいるので、
                      // システム領域はこちらで避けないと重なる。3 ボタン
                      // ナビゲーションだと 48dp あり、固定の 16 では「戻る」
                      // や fault がナビゲーションバーに潜り込む
                      // (codex 指摘 2026-11-30)。
                      //
                      // 元は 32 の決め打ちだった。iPhone のホームインジケータ
                      // (34pt) にはたまたま足りていたが、根拠が無い。
                      padding: EdgeInsets.fromLTRB(
                        12,
                        12,
                        12,
                        max(12.0, MediaQuery.of(context).viewPadding.bottom),
                      ),
                      decoration: BoxDecoration(
                        color: context.colors.surface,
                        boxShadow: [
                          BoxShadow(
                            color: context.colors.shadow,
                            blurRadius: 4,
                            offset: Offset(0, -2),
                          ),
                        ],
                      ),
                      child: Column(
                        children: [
                          if (_hasMatchTimeLimit) ...[
                            _buildMatchTimerWidget(t, fontSize: 30),
                            const SizedBox(height: 8),
                          ],
                          LayoutBuilder(
                            builder: (_, gc) {
                              // 点数ボタングリッド: 4列×3行（1-12）
                              //
                              // **ボタンの高さを決めているのは maxGridH では
                              // ない。** GridView は幅から 1 マスの幅を出し、
                              // 高さを `幅 / childAspectRatio` で決める。
                              // maxGridH は比を求めるのに使うだけで、スマホでは
                              // 自然な比が必ず下限 (1.5) を下回るので、実際の
                              // 高さは `幅 / 1.5` になる。元の式は要するに
                              // **min(自然な高さ, 幅 / 1.5)** だった。
                              //
                              // そこから 2 割詰める (ユーザ要望 2026-11-30:
                              // スコア表示の領域が狭すぎる)。表は Expanded な
                              // ので、空けたぶんがそのまま表の高さになる。
                              //
                              // **押せる大きさは割らない。** 幅の狭い端末
                              // (360pt など) では 2 割引くと 44pt を下回る。
                              // 下限を切ると押しにくくなるので床を張る。
                              final maxGridH =
                                  MediaQuery.of(context).size.height * 0.392;
                              final naturalH = (maxGridH - 8.0 * 2) / 3;
                              final cellW = (gc.maxWidth - 8.0 * 3) / 4;
                              final cellH = pinButtonHeight(
                                naturalH: naturalH,
                                cellW: cellW,
                              );
                              final aspectRatio = cellW / cellH;
                              return GridView.builder(
                                shrinkWrap: true,
                                physics: const NeverScrollableScrollPhysics(),
                                gridDelegate:
                                    SliverGridDelegateWithFixedCrossAxisCount(
                                      crossAxisCount: 4,
                                      mainAxisSpacing: 8,
                                      crossAxisSpacing: 8,
                                      childAspectRatio: aspectRatio,
                                    ),
                                itemCount: 12,
                                itemBuilder: (c, i) {
                                  final num = i + 1;
                                  return _PinButton(
                                    num: num,
                                    onTap:
                                        isSetFinished
                                            ? null
                                            : (pos) => _handlePinTap(num, pos),
                                    onLongPressStart:
                                        isSetFinished
                                            ? null
                                            : (details) =>
                                                _showAnnotationPickerForNewScore(
                                                  details.globalPosition,
                                                  num,
                                                ),
                                    onLongPressMoveUpdate:
                                        isSetFinished
                                            ? null
                                            : (details) {
                                              _pickerAnnotation.value =
                                                  _annotationFromOffset(
                                                    details.offsetFromOrigin,
                                                  );
                                            },
                                    onLongPressEnd:
                                        isSetFinished
                                            ? null
                                            : (details) {
                                              final ann =
                                                  _pickerAnnotation.value;
                                              _annotationPickerEntry?.remove();
                                              _annotationPickerEntry = null;
                                              _pickerAnnotation.value = 0;
                                              _lastTapNum = null;
                                              setState(() {
                                                selectedSkitels = [num];
                                                _throwAnnotation = ann;
                                              });
                                              _submitThrow();
                                            },
                                    fontSize: 26,
                                  );
                                },
                              );
                            },
                          ),
                          const SizedBox(height: 12),
                          if (_shouldShowEarlyEnd()) ...[
                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton(
                                onPressed: _earlyEnd,
                                style: ElevatedButton.styleFrom(
                                  minimumSize: const Size(0, 48),
                                  backgroundColor: context.colors.warning,
                                  foregroundColor: context.colors.onWarning,
                                ),
                                child: Text(
                                  t.get('early_end'),
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                          ],
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Expanded(
                                child: OutlinedButton(
                                  onPressed: _undo,
                                  style: OutlinedButton.styleFrom(
                                    minimumSize: const Size(0, 50),
                                    foregroundColor: context.colors.danger,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 4,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      const Icon(Icons.undo, size: 20),
                                      Text(
                                        ' ${t.get('undo')}',
                                        style: const TextStyle(fontSize: 15),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: _FaultButtonWithHillu37(
                                  onFault: () {
                                    if (isSetFinished) return;
                                    setState(() => selectedSkitels = []);
                                    _submitThrow();
                                  },
                                  onHillu37: _handle37RuleFault,
                                  minHeight: 50,
                                  fontSize: 15,
                                ),
                              ),
                              const SizedBox(width: 8),
                              GestureDetector(
                                onTap: _resetElapsedTimer,
                                child: SizedBox(
                                  width: 100,
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Text(
                                        '$_elapsedSeconds',
                                        style: TextStyle(
                                          fontSize: 32,
                                          fontFamily: 'Courier',
                                          fontWeight: FontWeight.w900,
                                          color:
                                              _elapsedSeconds >= 60
                                                  ? context.colors.danger
                                                  : context.colors.ink,
                                          letterSpacing: 1,
                                        ),
                                      ),
                                      Text(
                                        'sec',
                                        style: TextStyle(
                                          fontSize: 10,
                                          color: context.colors.inkMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            t.get('app_title'),
                            style: TextStyle(
                              fontSize: 10,
                              color: context.colors.inkMuted,
                              fontWeight: FontWeight.w300,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          );
        },
      ),
    ); // PopScope
  }

  /// チーム内の投げ順を変えるダイアログ。
  ///
  /// 投げ順変更のダイアログから開く (ユーザ要望 2026-12-03)。
  /// **セットが変わると投げ順は先頭に戻る**ので、ここで並べた順が
  /// そのまま次のセットで投げる順になる。
  Future<void> _showTeamMemberOrderDialog(Player team) async {
    final t = L10n.of(context);
    final work = List<TeamMember>.from(team.members);
    await showDialog<void>(
      context: context,
      builder:
          (ctx) => StatefulBuilder(
            builder:
                (ctx, setInner) => AlertDialog(
                  title: Text(t.get('team_order_edit')),
                  content: SizedBox(
                    width: 300,
                    height: 240,
                    child: ReorderableListView(
                      buildDefaultDragHandles: false,
                      onReorder: (o, n) {
                        setInner(() {
                          if (o < n) n -= 1;
                          work.insert(n, work.removeAt(o));
                        });
                      },
                      children: [
                        for (int i = 0; i < work.length; i++)
                          ReorderableDragStartListener(
                            key: Key(work[i].id),
                            index: i,
                            child: ListTile(
                              dense: true,
                              leading: const Icon(Icons.drag_handle, size: 20),
                              title: Text('${i + 1}. ${work[i].name}'),
                            ),
                          ),
                      ],
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(t.get('cancel')),
                    ),
                    TextButton(
                      onPressed: () {
                        setState(() {
                          team.members = work;
                          // 並べ替えたので先頭から投げ直す。
                          team.throwerIndex = 0;
                        });
                        Navigator.pop(ctx);
                      },
                      child: const Text('OK'),
                    ),
                  ],
                ),
          ),
    );
  }

  Widget _buildPlayerInfoCard(
    L10n t,
    Player currentPlayer,
    String missIcons,
    Color nameColor,
    String? reachMsg,
    bool isSelfTurn,
    bool shouldBlink, {
    EdgeInsets margin = const EdgeInsets.all(8),
    EdgeInsets padding = const EdgeInsets.all(8),
  }) {
    final turnLabel =
        _isLastLimitedTurn
            ? t.get('last_turn')
            : t.get('turn_n', args: {'n': '$currentTurnInSet'});
    final turnColor = _isLastLimitedTurn ? context.colors.warning : nameColor;
    // **チーム戦では「いま投げる人」だけを出す。**
    // 「たけうち (ターン1)」。
    //
    // **顔ぶれはここに並べない** (ユーザ要望 2026-12-03: 画面の領域が減る)。
    // 誰が投げるかは**スコア表のヘッダ**で色を付けて示す。
    final thrower = currentPlayer.currentThrower;
    final headName = thrower?.name ?? currentPlayer.name;
    final nameWidget = RichText(
      text: TextSpan(
        style: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.bold,
          color: nameColor,
        ),
        children: [
          TextSpan(text: '$headName '),
          TextSpan(text: '($turnLabel)', style: TextStyle(color: turnColor)),
          TextSpan(
            text: missIcons,
            style: TextStyle(color: context.colors.danger),
          ),
        ],
      ),
    );

    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: context.colors.surface,
        border: Border.all(color: context.colors.border),
        borderRadius: AppRadius.cardAll,
      ),
      margin: margin,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isSelfTurn)
            Text(
              t.get(
                'consecutive_success',
                args: {'n': '${widget.match.consecutiveSuccesses}'},
              ),
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: context.colors.success,
              ),
            ),
          const SizedBox(height: 6),
          if (shouldBlink)
            AnimatedBuilder(
              animation: _blinkOpacity,
              builder:
                  (_, child) =>
                      Opacity(opacity: _blinkOpacity.value, child: child),
              child: nameWidget,
            )
          else
            nameWidget,
          if (reachMsg != null)
            Padding(
              padding: const EdgeInsets.only(top: 4.0),
              child: Text(
                reachMsg,
                style: TextStyle(
                  color: context.colors.accent,
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
        ],
      ),
    );
  }

  // アノテーション付きスコアウィジェット
  // 0=通常 / 1=◯囲み / 2=□囲み / 3=寄せ成功(←) / 4=飛ばし成功(↑)
  static Widget _annotatedScoreWidget(
    BuildContext context,
    int score,
    int annotation, {
    required TextStyle style,
  }) {
    if (annotation == 0 || score == 0) return Text('$score', style: style);
    final c = style.color ?? context.colors.ink;
    final fs = style.fontSize ?? 14;
    final smallStyle = style.copyWith(fontSize: fs * 0.62, color: c);

    switch (annotation) {
      case 1: // ◯囲み
      case 2: // □囲み
        final sz = fs * 1.35;
        return Container(
          width: sz,
          height: sz,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: annotation == 1 ? BoxShape.circle : BoxShape.rectangle,
            border: Border.all(color: c, width: 1.3),
            borderRadius: annotation == 2 ? BorderRadius.circular(2) : null,
          ),
          child: Text('$score', style: style.copyWith(fontSize: fs * 0.82)),
        );
      case 3: // 寄せ成功: ← を数字の下（重ならない）に青色で表示
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$score', style: style),
            Text(
              '←',
              style: TextStyle(
                fontSize: fs * 0.5,
                color: context.colors.accentInk,
                height: 0.85,
              ),
            ),
          ],
        );
      case 4: // 飛ばし成功: ↑ を数字の右（重ならない）に青色で表示
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text('$score', style: style),
            Padding(
              padding: const EdgeInsets.only(bottom: 1),
              child: Text(
                '↑',
                style: TextStyle(
                  fontSize: fs * 0.5,
                  color: context.colors.accentInk,
                ),
              ),
            ),
          ],
        );
      default:
        return Text('$score', style: style);
    }
  }

  Widget _buildScoreTable(L10n t, Player currentPlayer) {
    return LayoutBuilder(
      builder: (ctx, constraints) {
        const turnColW = 44.0;
        const dtHMargin = 24.0;
        const containerMargin = 16.0;
        const colSpacing = 10.0;
        final numPlayers = widget.match.players.length;
        final available = constraints.maxWidth - containerMargin;
        final playerColW = ((available -
                    2 * dtHMargin -
                    turnColW -
                    colSpacing * numPlayers) /
                numPlayers)
            .clamp(60.0, 200.0);
        final cellW = (playerColW / 2).floorToDouble();
        final headerNameSize = (cellW * 0.14).clamp(9.0, 13.0);
        final headerSubSize = (cellW * 0.11).clamp(8.0, 10.0);
        // 選手名の見出しは**スクロールしても残す** (ユーザ要望 2026-11-30)。
        //
        // 見出しと中身を **別の DataTable** にして、縦スクロールを中身側
        // だけに掛ける。DataTable には見出しを貼り付ける仕組みが無いので、
        // これが一番素直になる。
        //
        // **横スクロールは外側に 1 つだけ。** 見出しと中身それぞれに
        // 横スクロールを付けると、2 つの位置を合わせ続ける必要があり
        // (ScrollController は 1 つの ScrollView にしか付けられない)、
        // ずれたときに列と名前が食い違う。外に 1 つ置けば物理的にずれない。
        //
        // **列幅は両方の表で揃える。** DataTable は列幅を
        // 「見出しと中身のうち広い方」で決めるので、放っておくと
        // 見出しだけの表と中身だけの表で幅が変わる。下で中身のセルを
        // 見出しと同じ幅に固定している。
        final columns = <DataColumn>[
          DataColumn(
            label: SizedBox(width: turnColW, child: Text(t.get('turn_label'))),
          ),
          ...widget.match.players.expand((p) {
            final isCurrentCol = p == currentPlayer;
            final Color colNameColor;
            if (p.isDisqualified) {
              colNameColor = context.colors.inkMuted;
            } else if (isCurrentCol) {
              colNameColor =
                  p.consecutiveMisses >= 2
                      ? context.colors.danger
                      : context.colors.accent;
            } else {
              colNameColor = context.colors.ink;
            }
            return [
              DataColumn(
                label: Container(
                  width: playerColW,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      // **チーム戦では、次に投げる人だけ色を変える。**
                      // 投擲者の表示はここに寄せた (ユーザ要望 2026-12-03:
                      // プレイヤー名の下に顔ぶれを並べると画面が狭くなる)。
                      if (p.isTeam)
                        RichText(
                          textAlign: TextAlign.center,
                          text: TextSpan(
                            style: TextStyle(
                              fontSize: headerNameSize,
                              fontWeight: AppWeight.regular,
                              color: context.colors.inkMuted,
                            ),
                            children: [
                              for (int mi = 0; mi < p.members.length; mi++) ...[
                                if (mi > 0) const TextSpan(text: '/'),
                                TextSpan(
                                  text: p.members[mi].name,
                                  style:
                                      // **色だけに頼らない。** ダークでは青と
                                      // 灰の明るさが近く、色だけだと次の
                                      // 投擲者が見分けにくい (codex 指摘)。
                                      // 太字と下線も付ける。
                                      p.members[mi].id == p.currentThrower?.id
                                          ? TextStyle(
                                            color: colNameColor,
                                            fontWeight: AppWeight.bold,
                                            decoration:
                                                TextDecoration.underline,
                                            decorationColor: colNameColor,
                                            decorationThickness: 2,
                                          )
                                          : null,
                                ),
                              ],
                            ],
                          ),
                        )
                      else
                        Text(
                          p.displayName,
                          style: TextStyle(
                            fontSize: headerNameSize,
                            color: colNameColor,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceAround,
                        children: [
                          Text(
                            t.get('points'),
                            style: TextStyle(
                              fontSize: headerSubSize,
                              color:
                                  p.isDisqualified
                                      ? context.colors.inkMuted
                                      : null,
                            ),
                          ),
                          Text(
                            t.get('total'),
                            style: TextStyle(
                              fontSize: headerSubSize,
                              color:
                                  p.isDisqualified
                                      ? context.colors.inkMuted
                                      : null,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ];
          }),
        ];

        final rows = List<DataRow>.generate(currentTurnInSet, (i) {
          int turn = currentTurnInSet - i;
          final isCurrent = i == 0;
          return DataRow(
            color:
                isCurrent
                    ? WidgetStateProperty.all(context.colors.turnHighlight)
                    : null,
            cells: [
              // **見出しと同じ幅に固定する。** そうしないと
              // 中身だけの表の列が細くなり、見出しとずれる。
              DataCell(
                SizedBox(width: turnColW, child: Center(child: Text('$turn'))),
              ),
              ...widget.match.players.expand((p) {
                int score = 0, total = 0;
                bool hasScore = p.scoreHistory.length >= turn;
                final isHyakinSet2 =
                    widget.match.type == MatchType.hyakin &&
                    widget.match.currentSetIndex == 2;
                if (hasScore) {
                  score = p.scoreHistory[turn - 1];
                  final pSet1 =
                      isHyakinSet2 && p.setFinalScores.isNotEmpty
                          ? p.setFinalScores[0]
                          : 0;
                  total =
                      pSet1 +
                      runningTotalAfter(
                        p,
                        turn,
                        target:
                            isHyakinSet2
                                ? 100 - pSet1
                                : widget.match.targetScore,
                        burstReset:
                            isHyakinSet2
                                ? 75 - pSet1
                                : widget.match.burstResetScore,
                      );
                }
                final fontSize = (cellW * 0.35).clamp(
                  11.0,
                  isCurrent ? 17.0 : 15.0,
                );
                final isFault = hasScore && score == 0;
                final isNextThrow =
                    isCurrent && p == currentPlayer && !hasScore;
                final Color nextThrowBorderColor;
                if (p.consecutiveMisses >= 2) {
                  nextThrowBorderColor = context.colors.danger;
                } else if (p.consecutiveMisses == 1) {
                  nextThrowBorderColor = context.colors.warning;
                } else {
                  nextThrowBorderColor = context.colors.gold;
                }
                final Color? textColor =
                    p.isDisqualified
                        ? context.colors.inkMuted
                        : (isFault ? context.colors.danger : null);
                final Color totalTextColor =
                    p.isDisqualified
                        ? context.colors.inkMuted
                        : context.colors.ink;
                return [
                  DataCell(
                    // 見出し側は playerColW。ここも同じにする。
                    SizedBox(
                      width: playerColW,
                      child: Row(
                        children: [
                          // 長押しでこの投擲を訂正する (ユーザ要望 2026-12-15)。
                          GestureDetector(
                            key: ValueKey<String>('score-cell-${p.id}-$turn'),
                            behavior: HitTestBehavior.opaque,
                            onLongPress:
                                hasScore && !isSetFinished
                                    ? () => _editThrowAt(p, turn)
                                    : null,
                            child: Container(
                              width: cellW,
                              alignment: Alignment.center,
                              decoration:
                                  isNextThrow
                                      ? BoxDecoration(
                                        border: Border.all(
                                          color: nextThrowBorderColor,
                                          width: 2,
                                        ),
                                      )
                                      : null,
                              child: Builder(
                                builder: (_) {
                                  if (!hasScore || isFault) {
                                    return Text(
                                      isFault ? '―' : '',
                                      style: TextStyle(
                                        fontSize: fontSize,
                                        color: textColor,
                                        fontWeight:
                                            isFault ? FontWeight.bold : null,
                                      ),
                                    );
                                  }
                                  final turns =
                                      widget.match.currentSetRecord.turns;
                                  // **ターン番号で探す。** 古い版で始めた試合は
                                  // 記録に欠番があり、添字とずれることがある。
                                  var pastAnn = 0;
                                  for (final r in turns) {
                                    if (r.turnNumber == turn) {
                                      pastAnn = r.scoreAnnotations[p.id] ?? 0;
                                    }
                                  }
                                  final ann =
                                      isCurrent
                                          ? (_turnAnnotations[p.id] ?? 0)
                                          : pastAnn;
                                  return _annotatedScoreWidget(
                                    context,
                                    score,
                                    ann,
                                    style: TextStyle(
                                      fontSize: fontSize,
                                      color: textColor,
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                          Container(
                            width: cellW,
                            alignment: Alignment.center,
                            color: context.colors.totalColumn,
                            child: Text(
                              hasScore ? '$total' : '',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: fontSize,
                                color: totalTextColor,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ];
              }),
            ],
          );
        });

        // 2 枚の表で共通の見た目。**どちらかだけ変えると段差になる。**
        const columnSpacing = 10.0;
        // 外枠はカード側で引くので、表は内側の罫線だけにする。
        final tableBorder = TableBorder(
          horizontalInside: BorderSide(color: context.colors.border),
          verticalInside: BorderSide(color: context.colors.border),
        );

        return Container(
          margin: const EdgeInsets.symmetric(horizontal: AppSpace.sm),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: context.colors.surface,
            borderRadius: AppRadius.cardAll,
            border: Border.all(color: context.colors.border),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 見出しだけの表。行を渡さないと見出し行だけが出る。
                DataTable(
                  columnSpacing: columnSpacing,
                  headingRowHeight: 40,
                  border: tableBorder,
                  headingRowColor: WidgetStateProperty.all(
                    context.colors.totalColumn,
                  ),
                  columns: columns,
                  rows: const <DataRow>[],
                ),
                // 中身だけの表。見出しの高さを 0 にして隠す。
                // **列定義は同じものを渡す** (幅を揃えるため)。
                Flexible(
                  child: SingleChildScrollView(
                    child: DataTable(
                      columnSpacing: columnSpacing,
                      headingRowHeight: 0,
                      dataRowMinHeight: 30,
                      dataRowMaxHeight: 40,
                      border: tableBorder,
                      columns: columns,
                      rows: rows,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 「0 (fault)」ボタン。通常タップは onFault、長押ししながら上フリックで
/// 「[25↓]」バッジが出て 37 点ルール (onHillu37) を発火する。
///
/// 上フリック判定: 長押し開始位置からの Y オフセットが `-20` 以下 (=20px 以上
/// 上方向にドラッグ) で ready 状態になる。指を離した時 ready なら onHillu37、
/// そうでなければ何もしない (単純タップは onTap 側で処理される)。
class _FaultButtonWithHillu37 extends StatefulWidget {
  const _FaultButtonWithHillu37({
    required this.onFault,
    required this.onHillu37,
    required this.minHeight,
    required this.fontSize,
  });

  final VoidCallback onFault;
  final VoidCallback onHillu37;
  final double minHeight;
  final double fontSize;

  @override
  State<_FaultButtonWithHillu37> createState() =>
      _FaultButtonWithHillu37State();
}

class _FaultButtonWithHillu37State extends State<_FaultButtonWithHillu37> {
  bool _showHint = false;
  bool _hillu37Ready = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPressStart:
          (_) => setState(() {
            _showHint = true;
            _hillu37Ready = false;
          }),
      onLongPressMoveUpdate: (details) {
        final ready = details.localOffsetFromOrigin.dy < -20;
        if (ready != _hillu37Ready) {
          setState(() => _hillu37Ready = ready);
        }
      },
      onLongPressEnd: (_) {
        final wasReady = _hillu37Ready;
        setState(() {
          _showHint = false;
          _hillu37Ready = false;
        });
        if (wasReady) widget.onHillu37();
      },
      onLongPressCancel:
          () => setState(() {
            _showHint = false;
            _hillu37Ready = false;
          }),
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: <Widget>[
          ElevatedButton(
            onPressed: widget.onFault,
            style: ElevatedButton.styleFrom(
              minimumSize: Size(0, widget.minHeight),
              backgroundColor: context.colors.dangerSoft,
              foregroundColor: context.colors.danger,
              side: BorderSide(color: context.colors.danger),
            ),
            child: Text(
              '0(fault)',
              style: TextStyle(
                fontSize: widget.fontSize,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          if (_showHint)
            Positioned(
              top: -30,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color:
                      _hillu37Ready
                          ? context.colors.dangerInk
                          : context.colors.danger,
                  borderRadius: BorderRadius.circular(4),
                  boxShadow: [
                    BoxShadow(
                      color: context.colors.shadow,
                      blurRadius: 4,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
                child: Text(
                  '[25↓] 37 点ルール',
                  style: TextStyle(
                    color: context.colors.onDanger,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class SetStarsDisplay extends StatelessWidget {
  const SetStarsDisplay({super.key, required this.setsWon});
  final int setsWon;

  @override
  Widget build(BuildContext context) {
    if (setsWon <= 0) return const SizedBox.shrink();
    final groups = setsWon ~/ 5;
    final remaining = setsWon % 5;
    final List<Widget> children = [];
    for (int i = 0; i < groups; i++) {
      if (i > 0) children.add(const SizedBox(width: 2));
      children.add(
        Stack(
          alignment: Alignment.center,
          children: [
            Icon(Icons.star, size: 30, color: context.colors.gold),
            Text(
              '5',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: FixedColors.onStar,
                shadows: [Shadow(blurRadius: 1, color: FixedColors.starShadow)],
              ),
            ),
          ],
        ),
      );
    }
    for (int i = 0; i < remaining; i++) {
      if (groups > 0 || i > 0) children.add(const SizedBox(width: 1));
      children.add(Icon(Icons.star, size: 18, color: context.colors.gold));
    }
    return Row(mainAxisSize: MainAxisSize.min, children: children);
  }
}

class HistoryPage extends StatelessWidget {
  final MolkkyMatch? match;
  final List<SetRecord> sets;
  final DateTime? startTime;
  final List<Player>? players;
  final String? winnerName;

  /// 引き分けだったか。
  ///
  /// **ここでは `winnerName == 'DRAW'` を見ない。** 古い戦績の
  /// 書き方 (勝者の欄に `DRAW`) は、読み込む側の `isDrawRecord` が
  /// 吸収してここに渡してくる。ここでも見てしまうと、
  /// **「DRAW」という名前が勝った記録が引き分けに化ける**
  /// (codex 指摘 2026-12-03)。
  final bool isDraw;
  final bool isSelf5Turn;
  final bool isSelf6Turn;
  final int consecutiveSuccesses;
  final bool isHyakin;

  /// 結果を画像で出せるか。
  ///
  /// **決着した通常の試合だけ。** 未完了は勝者が決まっておらず、結果カードは
  /// 勝者か引き分けしか表せない (依頼者の判断 2026-10-28)。セルフ系も対象外。
  final bool canExportImage;

  /// 結果カードに出す試合形式の呼び名 ("3先取" など)。
  final String? matchTypeName;

  /// 決着前に中断された試合か。画面にその旨を出す。
  final bool isIncomplete;

  const HistoryPage({
    super.key,
    this.match,
    required this.sets,
    this.startTime,
    this.players,
    this.winnerName,
    this.isDraw = false,
    this.isSelf5Turn = false,
    this.isSelf6Turn = false,
    this.consecutiveSuccesses = 0,
    this.isHyakin = false,
    this.canExportImage = false,
    this.matchTypeName,
    this.isIncomplete = false,
  });

  Map<String, int> _finalSetWins(List<Player> allPlayers) {
    final wins = <String, int>{for (var p in allPlayers) p.id: 0};

    for (final set in sets) {
      String? winnerId;
      // 100均モードのSet2: 合計(set1+set2)==100 で勝利
      if (isHyakin && set.setNumber == 2 && sets.length >= 2) {
        final set1 = sets.firstWhere(
          (s) => s.setNumber == 1,
          orElse: () => set,
        );
        for (final p in allPlayers) {
          final s1 = set1.finalCumulativeScores[p.id] ?? 0;
          final s2 = set.finalCumulativeScores[p.id] ?? 0;
          if (s1 + s2 == 100) {
            winnerId = p.id;
            break;
          }
        }
      } else {
        // モルックの勝利条件は50点ちょうど。サバイバー自動完了も50点に設定されるため、
        // 最高スコアではなく50点のプレイヤーを勝者とする。
        for (final p in allPlayers) {
          if ((set.finalCumulativeScores[p.id] ?? 0) == 50) {
            winnerId = p.id;
            break;
          }
        }
      }
      // フォールバック：勝者が特定できない場合は最高スコアで判定
      if (winnerId == null) {
        int best = -1;
        bool tied = false;
        for (final p in allPlayers) {
          final score = set.finalCumulativeScores[p.id] ?? 0;
          if (score > best) {
            best = score;
            winnerId = p.id;
            tied = false;
          } else if (score == best) {
            tied = true;
          }
        }
        if (tied) winnerId = null;
      }
      if (winnerId != null) wins[winnerId] = (wins[winnerId] ?? 0) + 1;
    }
    return wins;
  }

  Map<String, int> _finalTotals(List<Player> allPlayers) {
    final totals = <String, int>{for (var p in allPlayers) p.id: 0};

    for (final set in sets) {
      for (final p in allPlayers) {
        totals[p.id] =
            (totals[p.id] ?? 0) + (set.finalCumulativeScores[p.id] ?? 0);
      }
    }
    return totals;
  }

  Widget _buildHistorySetCount(
    BuildContext context,
    List<Player> allPlayers,
    Map<String, int> wins,
  ) {
    int maxWins = 0;
    for (final p in allPlayers) {
      maxWins = (wins[p.id] ?? 0) > maxWins ? (wins[p.id] ?? 0) : maxWins;
    }

    if (allPlayers.length == 2) {
      final a = allPlayers[0];
      final b = allPlayers[1];
      return RichText(
        text: TextSpan(
          children: [
            TextSpan(
              text: '${wins[a.id] ?? 0}',
              style: TextStyle(
                fontSize: 16,
                fontWeight:
                    (wins[a.id] ?? 0) == maxWins && maxWins > 0
                        ? FontWeight.w800
                        : FontWeight.w500,
                color: context.colors.info,
              ),
            ),
            TextSpan(
              text: ' - ',
              style: TextStyle(fontSize: 16, color: context.colors.ink),
            ),
            TextSpan(
              text: '${wins[b.id] ?? 0}',
              style: TextStyle(
                fontSize: 16,
                fontWeight:
                    (wins[b.id] ?? 0) == maxWins && maxWins > 0
                        ? FontWeight.w800
                        : FontWeight.w500,
                color: context.colors.info,
              ),
            ),
          ],
        ),
      );
    }

    return Wrap(
      spacing: 10,
      children:
          allPlayers
              .map(
                (p) => Text(
                  '${p.name}:${wins[p.id] ?? 0}',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight:
                        (wins[p.id] ?? 0) == maxWins && maxWins > 0
                            ? FontWeight.w800
                            : FontWeight.w500,
                  ),
                ),
              )
              .toList(),
    );
  }

  String _resolveWinnerName(
    BuildContext context,
    List<Player> allPlayers,
    Map<String, int> totals,
    Map<String, int> wins,
  ) {
    if (isDraw) return L10n.of(context).get('match_draw');
    if (winnerName != null &&
        winnerName!.trim().isNotEmpty &&
        winnerName != 'None')
      return winnerName!;
    if (match?.matchWinner != null) return match!.matchWinner!.name;

    final sorted = List<Player>.from(allPlayers);
    sorted.sort((a, b) {
      final setCmp = (wins[b.id] ?? 0).compareTo(wins[a.id] ?? 0);
      if (setCmp != 0) return setCmp;
      final totalCmp = (totals[b.id] ?? 0).compareTo(totals[a.id] ?? 0);
      if (totalCmp != 0) return totalCmp;
      return a.initialOrder.compareTo(b.initialOrder);
    });
    return sorted.isNotEmpty ? sorted.first.name : '???';
  }

  Widget _buildHistoryTotalScore(
    List<Player> allPlayers,
    Map<String, int> totals,
    Map<String, int> wins,
  ) {
    const scoreStyle = TextStyle(fontSize: 17, fontWeight: FontWeight.w800);

    Widget playerEntry(Player p) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('${p.name} ${totals[p.id] ?? 0}', style: scoreStyle),
        if ((wins[p.id] ?? 0) > 0) ...[
          const SizedBox(width: 3),
          SetStarsDisplay(setsWon: wins[p.id] ?? 0),
        ],
      ],
    );

    if (allPlayers.length == 2) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('${totals[allPlayers[0].id] ?? 0}', style: scoreStyle),
          if ((wins[allPlayers[0].id] ?? 0) > 0) ...[
            const SizedBox(width: 3),
            SetStarsDisplay(setsWon: wins[allPlayers[0].id] ?? 0),
          ],
          const Text(' - ', style: scoreStyle),
          Text('${totals[allPlayers[1].id] ?? 0}', style: scoreStyle),
          if ((wins[allPlayers[1].id] ?? 0) > 0) ...[
            const SizedBox(width: 3),
            SetStarsDisplay(setsWon: wins[allPlayers[1].id] ?? 0),
          ],
        ],
      );
    }

    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: allPlayers.map(playerEntry).toList(),
    );
  }

  @override
  Widget build(BuildContext context) =>
      FoldablePage(builder: (context, _) => _page(context));
  Widget _page(BuildContext context) {
    final t = L10n.of(context);
    final dateFormat = DateFormat('yyyy/MM/dd HH:mm');
    final allPlayers = players ?? match?.players ?? [];
    final visibleSets = sets.where((s) => s.hasContent).toList();
    return Scaffold(
      appBar: AppBar(title: Text(t.get('history_title'))),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${t.get('app_title')} Result',
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.bold,
                color: context.colors.accent,
              ),
            ),
            Text(
              'Started: ${dateFormat.format(match?.startTime ?? startTime ?? DateTime.now())}',
              style: TextStyle(color: context.colors.inkMuted),
            ),
            // 決着前に中断された試合であることを伝える。
            if (isIncomplete) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  vertical: 8,
                  horizontal: 12,
                ),
                decoration: BoxDecoration(
                  color: context.colors.surfaceSunken,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.pause_circle_outline,
                      size: 18,
                      color: context.colors.inkMuted,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        t.get('incomplete_note'),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            // 決着した通常の試合は、ここから結果を画像にできる。
            // 試合終了直後に出るものと同じカード・同じボタンにしてある。
            if (canExportImage && allPlayers.isNotEmpty) ...[
              const SizedBox(height: 12),
              DownloadableMatchResult(
                players: allPlayers,
                sets: visibleSets,
                isMatchDraw: isDraw,
                winnerName: isDraw ? '' : (winnerName ?? ''),
                matchTypeName: matchTypeName ?? '',
                // **試合の日付を渡す。** 渡さないと「今日」が入る。
                playedAt: match?.startTime ?? startTime,
                // 百均は 2 セット目の上がり点が人ごとに違う。
                isHyakin: isHyakin,
              ),
            ],
            const Divider(height: 30),
            if (isSelf5Turn || isSelf6Turn)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  vertical: 8,
                  horizontal: 12,
                ),
                color: context.colors.totalColumn,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isSelf5Turn
                          ? t.get('self5turn_mode')
                          : t.get('self6turn_mode'),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      t.get(
                        'consecutive_success',
                        args: {'n': '$consecutiveSuccesses'},
                      ),
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: context.colors.success,
                      ),
                    ),
                  ],
                ),
              )
            else
              Builder(
                builder: (context) {
                  final wins = _finalSetWins(allPlayers);
                  final totals = _finalTotals(allPlayers);
                  final winner = _resolveWinnerName(
                    context,
                    allPlayers,
                    totals,
                    wins,
                  );
                  return Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      vertical: 8,
                      horizontal: 12,
                    ),
                    color: context.colors.totalColumn,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Winner : $winner',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
                        _buildHistoryTotalScore(allPlayers, totals, wins),
                      ],
                    ),
                  );
                },
              ),
            const SizedBox(height: 12),
            for (var set in visibleSets) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  vertical: 8,
                  horizontal: 12,
                ),
                color: context.colors.totalColumn,
                child: Text(
                  (isSelf5Turn || isSelf6Turn)
                      ? t.get(
                        'self5turn_challenge_n',
                        args: {'n': '${set.setNumber}'},
                      )
                      : t.get('set_n', args: {'n': '${set.setNumber}'}),
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
              ),
              _buildSetTable(context, set, allPlayers),
              const SizedBox(height: 20),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSetTable(
    BuildContext context,
    SetRecord set,
    List<Player> allPlayers,
  ) {
    final t = L10n.of(context);
    List<Player> displayOrder = [];
    for (var id in set.playerOrder) {
      final p = allPlayers.firstWhere(
        (player) => player.id == id,
        orElse: () => Player(id: id, name: "???", initialOrder: 0),
      );
      displayOrder.add(p);
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        columnSpacing: 20,
        headingRowHeight: 40,
        columns: [
          DataColumn(label: Text(t.get('turn_label'))),
          ...displayOrder.map(
            (p) => DataColumn(
              label: Text(
                p.displayName,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ),
        ],
        rows: [
          ...set.turns.map(
            (turn) => DataRow(
              cells: [
                DataCell(Text('${turn.turnNumber}')),
                ...displayOrder.map((p) {
                  bool isStarter = p.id == set.starterPlayerId;
                  bool isSys = turn.systemCalculatedPlayerIds.contains(p.id);
                  final hasScore = turn.scores.containsKey(p.id);
                  final score = turn.scores[p.id] ?? 0;
                  final ann = turn.scoreAnnotations[p.id] ?? 0;
                  final style = TextStyle(
                    fontWeight: isStarter ? FontWeight.bold : FontWeight.normal,
                    fontSize: 16,
                  );
                  if (!hasScore) return DataCell(Text('', style: style));
                  if (isSys) return DataCell(Text('-', style: style));
                  return DataCell(
                    _GameScreenState._annotatedScoreWidget(
                      context,
                      score,
                      ann,
                      style: style,
                    ),
                  );
                }),
              ],
            ),
          ),
          DataRow(
            color: WidgetStateProperty.all(context.colors.turnHighlight),
            cells: [
              DataCell(
                Text(
                  t.get('total'),
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              ...displayOrder.map(
                (p) => DataCell(
                  Text(
                    '${set.finalCumulativeScores[p.id] ?? 0}',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: context.colors.accent,
                      fontSize: 16,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class GlobalHistoryPage extends StatefulWidget {
  final String uid;
  const GlobalHistoryPage({super.key, required this.uid});
  @override
  State<GlobalHistoryPage> createState() => _GlobalHistoryPageState();
}

class _GlobalHistoryPageState extends State<GlobalHistoryPage> {
  String _filter = 'all'; // 'all', 'normal', 'self5Turn', 'self6Turn'
  String _selfTurnSort = 'date_desc'; // 'date_desc', 'date_asc', 'streak_desc'
  int _currentPage = 0;
  static const int _pageSize = 50;

  static bool _isSelfTurnRecord(Map<String, dynamic> data) =>
      isSelfTurnRecord(data);

  static bool _isCompleted(Map<String, dynamic> data) =>
      isCompletedRecord(data);

  void _setFilter(String v) => setState(() {
    _filter = v;
    _currentPage = 0;
  });
  void _setSort(String v) => setState(() {
    _selfTurnSort = v;
    _currentPage = 0;
  });

  @override
  Widget build(BuildContext context) =>
      FoldablePage(builder: (context, _) => _page(context));
  Widget _page(BuildContext context) {
    final t = L10n.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(t.get('match_history'))),
      body: StreamBuilder<QuerySnapshot>(
        stream:
            FirebaseFirestore.instance
                .collection('scores')
                .where('appUserId', isEqualTo: widget.uid)
                .orderBy('startTime', descending: true)
                .snapshots(),
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            final error = snapshot.error.toString();
            if (error.contains("FAILED_PRECONDITION") ||
                error.contains("index"))
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24.0),
                  child: Text(
                    t.get('loading_history'),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: context.colors.inkMuted),
                  ),
                ),
              );
            return Center(child: Text(t.get('error', args: {'msg': error})));
          }
          if (snapshot.connectionState == ConnectionState.waiting)
            return const Center(child: CircularProgressIndicator());
          final allDocs = snapshot.data!.docs;
          if (allDocs.isEmpty) return Center(child: Text(t.get('no_history')));

          final hasSelf5Turn = allDocs.any(
            (d) => (d.data() as Map)['matchType'] == 'MatchType.self5Turn',
          );
          final hasSelf6Turn = allDocs.any(
            (d) => (d.data() as Map)['matchType'] == 'MatchType.self6Turn',
          );
          final hasNormal = allDocs.any(
            (d) => !_isSelfTurnRecord(d.data() as Map<String, dynamic>),
          );

          // 未完了の試合があるか。**これだけでもフィルタを出す。**
          // 通常試合しかない利用者でも「未完了」を選べる必要がある
          // (codex 指摘 2026-10-28)。
          final hasIncomplete = allDocs.any(
            (d) => !_isCompleted(d.data() as Map<String, dynamic>),
          );

          final filterOptions = historyFilterOptions(
            hasNormal: hasNormal,
            hasSelf5Turn: hasSelf5Turn,
            hasSelf6Turn: hasSelf6Turn,
            hasIncomplete: hasIncomplete,
          );
          final hasTypeChoice =
              filterOptions.contains('normal') ||
              filterOptions.contains('self5Turn') ||
              filterOptions.contains('self6Turn');
          final showFilter = filterOptions.length > 1;
          // **選べなくなった値を持ち続けない。** 未完了が 1 件も無くなった
          // あとに 'incomplete' のままだと、選択肢に無い値になって落ちる。
          final effectiveFilter = effectiveHistoryFilter(
            filter: _filter,
            available: filterOptions,
          );
          final showingSelfTurn =
              effectiveFilter == 'self5Turn' ||
              effectiveFilter == 'self6Turn' ||
              (!hasTypeChoice &&
                  effectiveFilter != 'incomplete' &&
                  (hasSelf5Turn || hasSelf6Turn));

          // Filter
          //
          // **未完了は既定で出さない。** 戦績が中断した試合で埋まると、
          // 普段見たい記録が探しにくくなる。見たいときだけフィルタで出す。
          var filtered =
              allDocs
                  .where(
                    (d) => matchesHistoryFilter(
                      d.data() as Map<String, dynamic>,
                      effectiveFilter,
                    ),
                  )
                  .toList();

          // Sort for selfTurn view
          if (showingSelfTurn) {
            if (_selfTurnSort == 'date_asc') {
              filtered.sort((a, b) {
                final ta = (a.data() as Map)['startTime'] as Timestamp;
                final tb = (b.data() as Map)['startTime'] as Timestamp;
                return ta.compareTo(tb);
              });
            } else if (_selfTurnSort == 'streak_desc') {
              filtered.sort((a, b) {
                final sa =
                    ((a.data() as Map)['consecutiveSuccesses'] as int?) ?? 0;
                final sb =
                    ((b.data() as Map)['consecutiveSuccesses'] as int?) ?? 0;
                return sb.compareTo(sa);
              });
            }
            // date_desc: already ordered by Firestore (descending startTime)
          }

          // Pagination
          final totalDocs = filtered.length;
          final totalPages =
              (totalDocs / _pageSize).ceil().clamp(1, double.maxFinite).toInt();
          final safePage = _currentPage.clamp(0, totalPages - 1);
          final pageStart = safePage * _pageSize;
          final pageEnd = (pageStart + _pageSize).clamp(0, totalDocs);
          final pageDocs = filtered.sublist(pageStart, pageEnd);

          return Column(
            children: [
              if (showFilter || showingSelfTurn)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Row(
                    children: [
                      if (showFilter)
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            value: effectiveFilter,
                            decoration: InputDecoration(
                              labelText: t.get('match_history_filter'),
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                            ),
                            items: [
                              DropdownMenuItem(
                                value: 'all',
                                child: Text(t.get('filter_all')),
                              ),
                              // **選択肢は 1 か所で決める。**
                              // 表示と判定がずれると、選べない値を持って
                              // 画面が落ちる。
                              if (filterOptions.contains('normal'))
                                DropdownMenuItem(
                                  value: 'normal',
                                  child: Text(t.get('filter_normal')),
                                ),
                              if (filterOptions.contains('self5Turn'))
                                DropdownMenuItem(
                                  value: 'self5Turn',
                                  child: Text(t.get('filter_self5turn')),
                                ),
                              if (filterOptions.contains('self6Turn'))
                                DropdownMenuItem(
                                  value: 'self6Turn',
                                  child: Text(t.get('filter_self6turn')),
                                ),
                              if (filterOptions.contains('incomplete'))
                                DropdownMenuItem(
                                  value: 'incomplete',
                                  child: Text(t.get('filter_incomplete')),
                                ),
                            ],
                            onChanged: (v) => _setFilter(v!),
                          ),
                        ),
                      if (showFilter && showingSelfTurn)
                        const SizedBox(width: 8),
                      if (showingSelfTurn)
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            value: _selfTurnSort,
                            decoration: InputDecoration(
                              labelText: t.get('match_history_sort'),
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                            ),
                            items: [
                              DropdownMenuItem(
                                value: 'date_desc',
                                child: Text(t.get('sort_date_desc')),
                              ),
                              DropdownMenuItem(
                                value: 'date_asc',
                                child: Text(t.get('sort_date_asc')),
                              ),
                              DropdownMenuItem(
                                value: 'streak_desc',
                                child: Text(t.get('sort_streak_desc')),
                              ),
                            ],
                            onChanged: (v) => _setSort(v!),
                          ),
                        ),
                    ],
                  ),
                ),
              Expanded(
                child: ListView.builder(
                  itemCount: pageDocs.length,
                  itemBuilder: (context, index) {
                    final data = pageDocs[index].data() as Map<String, dynamic>;
                    final start = (data['startTime'] as Timestamp).toDate();
                    final playerNames = (data['players'] as List)
                        .map((p) => p['name'])
                        .join(", ");
                    if (_isSelfTurnRecord(data)) {
                      final isS6 = data['matchType'] == 'MatchType.self6Turn';
                      final streak = data['consecutiveSuccesses'] ?? 0;
                      return ListTile(
                        leading: Icon(
                          Icons.flag,
                          color:
                              isS6
                                  ? context.colors.warning
                                  : context.colors.success,
                        ),
                        title: Text(
                          "${DateFormat('MM/dd HH:mm').format(start)} ${isS6 ? t.get('self6turn_mode') : t.get('self5turn_mode')}",
                        ),
                        subtitle: Text(
                          "${t.get('consecutive_success', args: {'n': '$streak'})} / $playerNames",
                        ),
                        onTap: () => _viewDetail(context, data, start),
                      );
                    }
                    final completed = _isCompleted(data);
                    final winner = data['winner'] ?? "???";
                    final isDraw = completed && isDrawRecord(data);
                    return ListTile(
                      leading: Icon(
                        !completed
                            ? Icons.pause_circle_outline
                            : isDraw
                            ? Icons.handshake
                            : Icons.cloud_done,
                        color:
                            !completed
                                ? context.colors.inkMuted
                                : isDraw
                                ? context.colors.warning
                                : context.colors.accent,
                      ),
                      title: Row(
                        children: [
                          Flexible(
                            child: Text(
                              "${DateFormat('MM/dd HH:mm').format(start)} "
                              "${!completed
                                  ? ''
                                  : isDraw
                                  ? t.get('match_draw')
                                  : 'Win: $winner'}",
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          // **未完了であることを行に出す。** フィルタで
                          // 出したときに、完了した試合と見分けがつかないと困る。
                          if (!completed) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: context.colors.border,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                t.get('incomplete_badge'),
                                style: const TextStyle(fontSize: 11),
                              ),
                            ),
                          ],
                        ],
                      ),
                      subtitle: Text("Players: $playerNames"),
                      onTap: () => _viewDetail(context, data, start),
                    );
                  },
                ),
              ),
              if (totalPages > 1)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.chevron_left),
                        onPressed:
                            safePage > 0
                                ? () =>
                                    setState(() => _currentPage = safePage - 1)
                                : null,
                      ),
                      Text(
                        '${safePage + 1} / $totalPages',
                        style: const TextStyle(fontSize: 14),
                      ),
                      IconButton(
                        icon: const Icon(Icons.chevron_right),
                        onPressed:
                            safePage < totalPages - 1
                                ? () =>
                                    setState(() => _currentPage = safePage + 1)
                                : null,
                      ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  void _viewDetail(
    BuildContext context,
    Map<String, dynamic> data,
    DateTime start,
  ) {
    final t = L10n.of(context);
    try {
      final List<Player> players =
          (data['players'] as List).map((p) {
            final player = Player(
              id: p['id'],
              name: p['name'],
              initialOrder: 0,
            );
            // **結果カードを組み立てるのに要る。** セット勝数と各セットの
            // 最終点が無いと、サマリー表が全部 0 になる。
            player.setsWon = (p['setsWon'] as int?) ?? 0;
            // チーム戦の記録ならメンバーも戻す。**無ければ個人戦**
            // (チーム戦より前の戦績はそのまま開ける)。
            player.members =
                ((p['members'] as List?) ?? const [])
                    .map(
                      (e) => TeamMember.fromJson(
                        Map<String, dynamic>.from(e as Map),
                      ),
                    )
                    .toList();
            return player;
          }).toList();
      final mType = data['matchType'] ?? '';
      final isSelf5Turn = mType == 'MatchType.self5Turn';
      final isSelf6Turn = mType == 'MatchType.self6Turn';
      final isSelfTurnMode = isSelf5Turn || isSelf6Turn;
      final consecutiveSuccesses = data['consecutiveSuccesses'] as int? ?? 0;
      final List<SetRecord> sets =
          (data['history'] as List).map((s) {
            final playerOrder =
                isSelfTurnMode
                    ? players.map((p) => p.id).toList()
                    : List<String>.from(s['playerOrder'] ?? []);
            final starterId =
                isSelfTurnMode ? players.first.id : (s['starterId'] ?? '');
            final set = SetRecord(s['setNumber'], starterId, playerOrder);
            (s['turns'] as List).forEach(
              (t) => set.turns.add(
                TurnRecord(
                  t['turnNumber'],
                  Map<String, int>.from(t['scores']),
                  systemCalculated: Set<String>.from(
                    t['systemCalculated'] ?? [],
                  ),
                  scoreAnnotations:
                      t['annotations'] != null
                          ? Map<String, int>.from(t['annotations'])
                          : {},
                  // 古い記録には無い。**推測で埋めない** (誰が投げたか
                  // 分からない投擲は個人別の集計から外す)。
                  throwerIds:
                      t['throwerIds'] != null
                          ? Map<String, String>.from(
                            (t['throwerIds'] as Map).map(
                              (k, v) => MapEntry('$k', '$v'),
                            ),
                          )
                          : const <String, String>{},
                ),
              ),
            );
            (s['finalScores'] as Map).forEach(
              (k, v) => set.finalCumulativeScores[k] = v as int,
            );
            return set;
          }).toList();
      // 各セットの最終点を選手に積む (合計点はここから出る)。
      for (final player in players) {
        player.setFinalScores =
            sets
                .map((set) => set.finalCumulativeScores[player.id] ?? 0)
                .toList();
      }
      final isHyakin = data['matchType'] == 'MatchType.hyakin';
      final completed = _isCompleted(data);
      Navigator.push(
        context,
        MaterialPageRoute(
          builder:
              (c) => HistoryPage(
                sets: sets,
                startTime: start,
                players: players,
                winnerName: isSelfTurnMode ? null : data['winner'] as String?,
                isDraw: isDrawRecord(data),
                isSelf5Turn: isSelf5Turn,
                isSelf6Turn: isSelf6Turn,
                isHyakin: isHyakin,
                consecutiveSuccesses: consecutiveSuccesses,
                // **決着した通常の試合だけ画像にできる。**
                // 未完了は勝者が決まっておらず、結果カードは勝者か
                // 引き分けしか表せない (依頼者の判断 2026-10-28)。
                // セルフ系は結果カードの対象外。
                canExportImage: completed && !isSelfTurnMode,
                matchTypeName: matchTypeLabelOf(data),
                isIncomplete: !completed,
              ),
        ),
      );
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(t.get('error', args: {'msg': '$e'}))),
      );
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  HelpPage — 使い方ページ
// ─────────────────────────────────────────────────────────────────────────────

class HelpPage extends StatelessWidget {
  const HelpPage({super.key});

  @override
  Widget build(BuildContext context) =>
      FoldablePage(builder: (context, _) => _page(context));
  Widget _page(BuildContext context) {
    final t = L10n.of(context);
    final isJa = Localizations.localeOf(context).languageCode == 'ja';

    final sections = isJa ? _jaSections(t) : _enSections(t);

    return Scaffold(
      appBar: AppBar(title: Text(t.get('help_title'))),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (int i = 0; i < sections.length; i++) ...[
              if (i > 0) const SizedBox(height: 20),
              sections[i],
            ],
            const SizedBox(height: 32),
            // Android アプリの告知は Web 版のヘルプにのみ表示する。
            // iOS / Android ネイティブアプリを既にインストールして
            // 見ている場合は不要 (Play Store リンク訴求は Web 訪問者向け)。
            if (kIsWeb) ...[
              const Divider(),
              const SizedBox(height: 16),
              const _MobileAppPromoSection(),
              const SizedBox(height: 32),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _jaSections(L10n t) => [
    const _HelpSection(
      title: '1. はじめ方',
      items: [
        'プレイヤー名を追加して、試合形式を選びます',
        '必要ならターン制限や試合時間制限も設定できます',
        '準備ができたら「ゲーム開始」で始めます',
        'トップ画面右上の ☀ / ☾ で画面の明るさ (ライト / ダーク / 端末に合わせる) を切り替えられます',
      ],
    ),
    const _HelpSection(
      title: '2. 点数の入れ方',
      items: [
        '1本だけ倒れたらその番号、複数本なら倒れた本数を入力します',
        'ミスは 0 を入力します',
        '入力ミスは「戻る」でひとつ前に戻せます',
        // 37 点ルール (option) の紹介
        '「0 (fault)」を長押ししながら上にフリックすると「[25↓] 37 点ルール」バッジが出ます。'
            '離すと 37 点以上のプレイヤーの得点を 25 点に戻せます '
            '(1 ミスとしてもカウント)。37 点未満のプレイヤーには適用されません。',
      ],
    ),
    const _HelpSection(
      title: '3. 勝敗の決まり方',
      items: [
        '基本ルールは、50点ちょうどでそのセットの勝ちです',
        'ターン制限がある場合は、上限ターン終了時点で一番点数が高い人が勝ちです',
        '同点トップならそのセットは引き分けです',
        '試合形式で決めた条件を先に満たした人が試合の勝者です',
        '試合中の画面の左上に「SET 2　3先」のように、いま何セット目か・どの試合形式かが出ます',
        'セットが終わったときの画面で、セット数を増やせます（2先→3先、10番→12番など）。'
            '減らすことはできませんが、増やした分はその画面にいるあいだなら戻せます',
      ],
    ),
    const _HelpSection(
      title: '4. 試合時間制限',
      items: [
        '時間制限を設定した場合は、試合開始後にカウントダウンが始まります',
        '時間切れになったら、そのまま終了するか続けるかを選べます',
      ],
    ),
    const _HelpSection(
      title: '5. 1人用モード',
      items: [
        'プレイヤーが1人のときは「セルフ5ターン」「セルフ6ターン」で練習できます',
        '制限ターン以内に50点ちょうどで成功です',
        '連続成功回数を伸ばしていくモードです',
      ],
    ),
    const _HelpSection(
      title: '6. 100均モード',
      items: [
        '1セット目は通常ルールです',
        '2セット目は、1セット目との合計で100点ちょうどを目指します',
        '合計が100点を超えると75点に戻ります',
      ],
    ),
    const _HelpSection(title: '7. 戦績', items: ['戦績ではこれまでの試合結果や各セットの内容を確認できます']),
    _HelpSection(
      title: t.get('annotation_tip_title'),
      items: [
        t.get('annotation_tip_circle'),
        t.get('annotation_tip_square'),
        t.get('annotation_tip_circle_flick'),
        t.get('annotation_tip_yose'),
        t.get('annotation_tip_tobashi'),
        t.get('annotation_tip_note'),
        // 遡っての訂正 (2026-12-15)・子機からの入力 (2026-12-13)。
        'スコア表の点数を長押しすると、このセットの前の投擲を訂正できます。'
            '点数ボタンの操作 (2 回押しで◯、長押し＋フリックで印、0 の長押し＋上で '
            '37 点ルール) は試合画面と同じです。直すと、それより後の合計・ミスの数も'
            '自動で直ります',
        'セットが終わってしまう訂正や、失格が付く・消える (タイミングが変わる) 訂正はできません。'
            'そのときは「戻る」で戻して入れ直してください。37 点ルールに直せるのは、その投擲の前が '
            '37 点以上のときだけです (100均の 2 セット目では使えません)。終わったセットは長押しでは'
            '直せません (試合終了直後なら結果画面の「点数を修正する」から戻れます)',
        '試合画面右上の 📱 (別のスマホから入力) を押すと QR と URL が出ます。'
            '別のスマホで読んで、親機のダイアログを閉じると、そのスマホ (子機) から点数を入れられます。'
            '「入力を受け付ける」をオフにすると止まります',
        '子機を横にして十分な幅があると、左に全員の点数、右に点数ボタンを表示します。折りたたみ・2画面端末では、折り目やヒンジの両側に分けて表示します。',
        '子機でも、2 回押しで◯、長押し＋フリックで印を付けられます。'
            '子機の「取り消し」で直前の投擲を取り消せます',
        // 子機の音声入力 (2026-12-19)。
        '子機の「音声入力」にチェックを入れると、子機に向かって「ポイント 5」のように言うだけで'
            '点数が入ります (「ポイント ミス」「ポイント 取り消し」も使えます)。入ったら子機に 🎤 付きで'
            '知らせます。認識は子機の中で行い、音声はどこにも送りません。初回は音声の辞書 (約 50MB) を'
            '取得します。画面を消したり別のアプリに切り替えるとマイクが止まるので、戻ったら'
            '「タップで再開」を押してください',
        '入力用 URL を知っている人は誰でも点数を入れられます。見せる相手に気をつけてください。'
            'OBS 用のライブ表示 URL とは別のものです',
        // 横向きで文字を入れるとき (2026-12-15)。
        '横向きで文字を入れると、キーボードで画面の大半が隠れます。そのときダイアログは詰めて表示され、入力欄とボタンは残ります',
        if (_showAndroidHelp)
          'キーボードを小さくしたいときは、Android の Gboard ならキーボード上のメニューから「フローティング」や'
              '「片手モード」を選んでください (キーボードの大きさはアプリからは変えられません)',
      ],
    ),
    const _HelpSection(
      title: 'ライブ配信',
      items: [
        '試合画面右上のビデオアイコン（▶️）をタップでライブ表示URLを発行できます',
        '発行したURLをOBS等のブラウザソースに設定すると、リアルタイムでスコアが表示されます',
        '表示項目: プレイヤー名・現在の得点・直近3投・ターン数・獲得セット数',
        '背景は透明なので、配信画面に重ねて使えます',
        'URLを知っている人なら誰でも閲覧できます',
        '試合終了から24時間後に自動削除されます',
      ],
    ),
    const _HelpSection(
      title: '中断した試合の再開',
      items: [
        'アプリが閉じたり、うっかりトップ画面に戻ってしまっても、試合はそのまま残ります',
        'トップ画面に「中断された試合があります」と出るので、「中断された試合を再開する」を押すと続きから始められます',
        '何ターン目か・誰の番か・入力途中の点数まで戻ります',
        '中断から30分を過ぎると出なくなります。「破棄」を押すとその場で消えます',
        '試合が終わると自動的に消えます',
      ],
    ),
    _HelpSection(
      title: '小ネタ',
      items: [
        'Bluetoothテンキーをスマートフォンに接続すると、キーでスコアを入力できます（PCブラウザでも対応）',
        '1〜9キー → ピン番号、0キー → ミス',
        '* キー → 10点、− キー → 11点、+ キー → 12点',
        'バックスペースキー → 「戻る」と同じ',
        'ダイアログが出ているときはエンターキーで次へ進めます',
        'iPhone・iPad はテンキーなどの外付けキーボードを繋いでいる間、画面のキーボードが出ません（iOS の仕様）。iPhone なら、「設定」→「アクセシビリティ」→「タッチ」→「AssistiveTouch」で「オンスクリーンキーボード表示」をオンにし、さらに「タッチ」→「背面タップ」→「ダブルタップ」に「AssistiveTouch」を割り当てておくと、背面を 2 回叩くだけでキーボードを呼び出せます。背面タップは iPhone 専用です。iPad では画面下端に出るショートカットバーの右端にあるキーボードのアイコンを長押しすると呼び出せます',
        if (_showAndroidHelp)
          'Android で画面のキーボードが出ない場合は「設定」→「システム」→「言語と入力」→「物理キーボード」を確認してください',
        '試合終了直後の結果ダイアログで「点数を修正する」を押すと、直前の投擲に戻って修正できます',
      ],
    ),
  ];

  List<Widget> _enSections(L10n t) => [
    const _HelpSection(
      title: '1. Getting Started',
      items: [
        'Add player names and choose a game mode',
        'You can also set a turn limit or a match time limit if needed',
        'Tap "Start Game" when you are ready',
        'Use the ☀ / ☾ button at the top right of the home screen to switch the display (Light / Dark / Match device)',
      ],
    ),
    const _HelpSection(
      title: '2. Entering Scores',
      items: [
        'If one pin falls, enter its number',
        'If multiple pins fall, enter how many fell',
        'Use 0 for a miss',
        'Use "Undo" to go back one step if needed',
        // 37-point rule (optional)
        'Long-press the "0 (fault)" button and flick upward to see the '
            '"[25↓] 37-point rule" badge. Releasing applies the rule: '
            'a player at 37+ points drops back to 25 (also counted as one miss). '
            'Not applied to players below 37.',
      ],
    ),
    const _HelpSection(
      title: '3. How Winning Works',
      items: [
        'Normally, a set is won by reaching exactly 50 points',
        'If a turn limit is active, the highest score at the end of the limit wins the set',
        'If the top score is tied, the set is a draw',
        'The match winner is decided by the selected game mode',
        'The top left of the match screen shows the current set and the game mode, e.g. "SET 2  First to 3"',
        'You can add sets from the set result screen (first-to-2 becomes first-to-3, 10 sets becomes 12). '
            'Sets cannot be removed, but you can undo what you just added while that screen is open',
      ],
    ),
    const _HelpSection(
      title: '4. Match Time Limit',
      items: [
        'If a time limit is set, the countdown begins after the match starts',
        'When time runs out, you can choose to finish the match or continue playing',
      ],
    ),
    const _HelpSection(
      title: '5. Solo Practice Modes',
      items: [
        'Self 5-Turn and Self 6-Turn are available when only 1 player is registered',
        'Reach exactly 50 points within the limit to succeed',
        'Try to build the longest streak of successes',
      ],
    ),
    const _HelpSection(
      title: '6. Hyakin Mode',
      items: [
        'Set 1 uses normal rules',
        'In Set 2, aim for a combined total of exactly 100',
        'If you go over 100, the total resets to 75',
      ],
    ),
    const _HelpSection(
      title: '7. Match History',
      items: [
        'You can review past matches and each set from the history screen',
      ],
    ),
    _HelpSection(
      title: t.get('annotation_tip_title'),
      items: [
        t.get('annotation_tip_circle'),
        t.get('annotation_tip_square'),
        t.get('annotation_tip_circle_flick'),
        t.get('annotation_tip_yose'),
        t.get('annotation_tip_tobashi'),
        t.get('annotation_tip_note'),
      ],
    ),
    const _HelpSection(
      title: 'Live Broadcast',
      items: [
        'Tap the video icon (▶️) at the top-right of the game screen to issue a live display URL',
        'Set the URL as a browser source in OBS or similar streaming software for real-time score display',
        'Shown items: player name, current score, last 3 throws, turn number, sets won',
        'Background is transparent so it overlays cleanly on your stream layout',
        'Anyone with the URL can view it',
        'Auto-deleted 24 hours after the match ends',
      ],
    ),
    const _HelpSection(
      title: 'Resuming an interrupted match',
      items: [
        'If the app closes or you return to the top screen by accident, the match is kept',
        'The top screen shows "There is an interrupted match"; tap Resume to continue',
        'The turn, whose throw it is, and any scores entered mid-turn are all restored',
        'It disappears 30 minutes after the interruption, or immediately if you tap Discard',
        'It is cleared automatically once the match ends',
      ],
    ),
    _HelpSection(
      title: 'Tips',
      items: [
        'Connect a Bluetooth numpad to enter scores with physical keys (also works in PC browsers)',
        'Keys 1–9 → pin number, Key 0 → miss',
        '* key → 10, − key → 11, + key → 12',
        'Backspace → same as Undo',
        'Press Enter to confirm when a dialog is open',
        'On iPhone/iPad the on-screen keyboard stays hidden while an external keyboard (including a numpad) is connected. On iPhone, turn on Settings > Accessibility > Touch > AssistiveTouch > Show Onscreen Keyboard, then assign AssistiveTouch to Back Tap (Touch > Back Tap > Double Tap). You can then bring the keyboard up by tapping the back of the phone twice. Back Tap is iPhone-only. On iPad, press and hold the keyboard icon at the right end of the shortcut bar that appears at the bottom of the screen',
        'After the final result dialog, tap "点数を修正する" to undo the last throw and fix mistakes',
        'Long-press a score in the score table to fix an earlier throw in this set. '
            'The score buttons work the same as on the game screen (tap twice for ◯, '
            'long-press + flick for marks, long-press 0 + flick up for the 37-point rule). '
            'Later totals and miss counts are recalculated automatically',
        'A fix that would end the set, or add, remove or move a disqualification, is not allowed. '
            'Use Undo and re-enter instead. The 37-point rule can only be applied if the player had '
            '37 or more before that throw (not in set 2 of 100-kin). Finished sets cannot be fixed '
            'by long-press (right after the match, use "点数を修正する" on the result screen)',
        'Tap 📱 (Input from another phone) at the top right of the game screen to show a QR code and URL. '
            'Open it on another phone and close the dialog on this phone to enter scores from that phone. '
            'Turn off the "入力を受け付ける" switch to stop it',
        'On that phone you can also tap twice for ◯ or long-press + flick for marks. '
            'Its "取り消し" button undoes the last throw',
        'Anyone with the input URL can enter scores, so share it carefully. '
            'It is different from the live display URL for OBS',
        'When you type in landscape, the keyboard covers most of the screen. Dialogs are then shown compactly so '
            'the text field and buttons stay visible',
        if (_showAndroidHelp)
          'To make the keyboard smaller on Android, choose "Floating" or "One-handed mode" from the Gboard menu '
              'above the keys (the app cannot change the keyboard size)',
      ],
    ),
  ];
}

const _kPlayStoreUrl =
    'https://play.google.com/store/apps/details?id=jp.ikegam1.simple_molkky_score';

const _kAppStoreUrl =
    'https://apps.apple.com/us/app/easy-molkky-score/id6808499633';

/// セットアップ画面のフッター。
/// リンクを一番上に 1 行で置くことで、OS のナビゲーション領域に隠れず
/// タップできる位置を確保する。Firebase ID とバージョンは 1 行にまとめる。
class _SetupFooter extends StatelessWidget {
  const _SetupFooter({
    this.compact = false,
    required this.firebaseUid,
    required this.showAccountActions,
    required this.onSignOut,
    required this.onDeleteAccount,
  });

  final bool compact;
  final String firebaseUid;
  final bool showAccountActions;
  final Future<void> Function() onSignOut;
  final Future<void> Function() onDeleteAccount;

  TextButton _linkButton({
    required VoidCallback onPressed,
    required String label,
    required Color color,
    required double fontSize,
  }) {
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: color,
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
        minimumSize: const Size(0, 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: fontSize,
          decoration: TextDecoration.underline,
        ),
      ),
    );
  }

  Future<void> _openPrivacyPolicy(BuildContext context) async {
    final uri = Uri.parse(_kPrivacyPolicyUrl);
    // Android 11+ では canLaunchUrl が manifest の queries に左右される。
    // HTTPS URL は直接 launchUrl し、既定ブラウザで確実に開く。
    var launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched) {
      launched = await launchUrl(uri, mode: LaunchMode.platformDefault);
    }
    if (!launched && context.mounted) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(const SnackBar(content: Text('プライバシーポリシーを開けませんでした')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final fontSize = compact ? 10.0 : 11.0;
    final infoFontSize = compact ? 9.0 : 10.0;
    final idText =
        firebaseUid.isEmpty
            ? _kDisplayVersion
            : 'Firebase ID: ${firebaseUid.substring(0, 8)}  ·  $_kDisplayVersion';

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // FittedBox で画面が狭くても改行させず、リンクを常に 1 行に保つ。
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _linkButton(
                onPressed: () => _openPrivacyPolicy(context),
                label: 'プライバシーポリシー / Privacy Policy',
                color: context.colors.inkSecondary,
                fontSize: fontSize,
              ),
              if (showAccountActions) ...[
                Text(
                  ' / ',
                  style: TextStyle(
                    color: context.colors.inkSecondary,
                    fontSize: fontSize,
                  ),
                ),
                _linkButton(
                  onPressed: onSignOut,
                  label: 'サインアウト',
                  color: context.colors.inkSecondary,
                  fontSize: fontSize,
                ),
                Text(
                  ' / ',
                  style: TextStyle(
                    color: context.colors.inkSecondary,
                    fontSize: fontSize,
                  ),
                ),
                _linkButton(
                  onPressed: onDeleteAccount,
                  label: 'アカウント削除',
                  color: context.colors.danger,
                  fontSize: fontSize,
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 1),
        Text(
          idText,
          style: TextStyle(
            color: context.colors.inkMuted,
            fontSize: infoFontSize,
          ),
          textAlign: TextAlign.center,
        ),
        // システムナビゲーションの透明オーバーレイと重ならないよう、
        // ID・バージョンの下に文字1行分の余白を確保する。
        SizedBox(height: compact ? 12 : 16),
      ],
    );
  }
}

/// 使い方ページ末尾のアプリ紹介。Android (Play ストア) と
/// iOS (App Store) の QR コード + 入手ボタンを並べて表示する。
class _MobileAppPromoSection extends StatelessWidget {
  const _MobileAppPromoSection();

  @override
  Widget build(BuildContext context) {
    final isJa = Localizations.localeOf(context).languageCode == 'ja';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          isJa ? 'スマートフォンアプリ' : 'Mobile Apps',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.bold,
            color: context.colors.accent,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          isJa
              ? 'Android / iPhone どちらでも使えるアプリを公開しています。'
              : 'Available for both Android and iPhone.',
          style: const TextStyle(fontSize: 14),
        ),
        const SizedBox(height: 16),
        const _StorePromoTile(
          storeName: 'Android',
          url: _kPlayStoreUrl,
          icon: Icons.android,
          buttonColorValue: 0xFF01875F,
          buttonLabelJa: 'Google Playで入手',
          buttonLabelEn: 'Get it on Google Play',
        ),
        const SizedBox(height: 20),
        const _StorePromoTile(
          storeName: 'iPhone / iPad',
          url: _kAppStoreUrl,
          icon: Icons.apple,
          buttonColorValue: 0xFF0D6EFD,
          buttonLabelJa: 'App Storeで入手',
          buttonLabelEn: 'Download on the App Store',
        ),
      ],
    );
  }
}

/// ストア 1 件分の QR コード + 入手ボタン。
class _StorePromoTile extends StatelessWidget {
  const _StorePromoTile({
    required this.storeName,
    required this.url,
    required this.icon,
    required this.buttonColorValue,
    required this.buttonLabelJa,
    required this.buttonLabelEn,
  });

  final String storeName;
  final String url;
  final IconData icon;
  final int buttonColorValue;
  final String buttonLabelJa;
  final String buttonLabelEn;

  @override
  Widget build(BuildContext context) {
    final isJa = Localizations.localeOf(context).languageCode == 'ja';
    final theme = Theme.of(context);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // QR コード
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Image.network(
            'https://api.qrserver.com/v1/create-qr-code/'
            '?size=120x120&data=${Uri.encodeComponent(url)}',
            width: 120,
            height: 120,
            errorBuilder:
                (_, __, ___) => SizedBox(
                  width: 120,
                  height: 120,
                  child: Icon(
                    Icons.qr_code,
                    size: 80,
                    color: context.colors.inkMuted,
                  ),
                ),
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                storeName,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                isJa
                    ? 'QRコードを読み取るか、下のボタンからダウンロードできます。'
                    : 'Scan the QR code or tap the button below.',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              ElevatedButton.icon(
                onPressed:
                    () => launchUrl(
                      Uri.parse(url),
                      mode: LaunchMode.externalApplication,
                    ),
                icon: Icon(icon, size: 18),
                label: Text(
                  isJa ? buttonLabelJa : buttonLabelEn,
                  style: const TextStyle(fontSize: 13),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Color(buttonColorValue),
                  foregroundColor: FixedColors.onBrand,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _HelpSection extends StatelessWidget {
  final String title;
  final List<String> items;

  const _HelpSection({required this.title, this.items = const []});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.bold,
            color: context.colors.accent,
          ),
        ),
        const SizedBox(height: 8),
        for (final item in items) ...[
          Padding(
            padding: const EdgeInsets.only(left: 8, bottom: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('• ', style: TextStyle(fontSize: 14)),
                Expanded(
                  child: Text(item, style: const TextStyle(fontSize: 14)),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// 訂正ダイアログで選んだ点数。
class ThrowEditChoice {
  const ThrowEditChoice({
    required this.points,
    this.annotation = 0,
    this.hillu37 = false,
  });

  final int points;

  /// 印。0=なし 1=◯ 2=□ 3=寄せ 4=飛ばし。
  final int annotation;

  /// 37 点ルールの投擲にする。
  final bool hillu37;
}

/// 過去の投擲を訂正するダイアログ。
///
/// **点数ボタンの操作は試合画面と同じ** (ユーザ要望 2026-12-15):
/// タップで確定、0.3 秒以内にもう一度で◯、長押し+フリックで印、
/// 0 を長押し+上フリックで 37 点ルール。
class _ThrowEditDialog extends StatefulWidget {
  const _ThrowEditDialog({required this.title, required this.currentPoints});

  final String title;
  final int currentPoints;

  @override
  State<_ThrowEditDialog> createState() => _ThrowEditDialogState();
}

class _ThrowEditDialogState extends State<_ThrowEditDialog> {
  /// 1 回目のタップを、もう一度押されるか (◯) 見るまで待つ。
  Timer? _tapTimer;
  int? _tapNum;
  bool _done = false;
  OverlayEntry? _pickerEntry;
  final ValueNotifier<int> _pickerAnnotation = ValueNotifier(0);

  @override
  void dispose() {
    _tapTimer?.cancel();
    _pickerEntry?.remove();
    _pickerAnnotation.dispose();
    super.dispose();
  }

  /// 閉じる。**このダイアログが最前面のときだけ** (時間切れの知らせなど、
  /// 上に別のダイアログが重なっていたら、そちらを閉じてしまう)。
  void _close([ThrowEditChoice? c]) {
    if (_done) return;
    _tapTimer?.cancel();
    _tapTimer = null;
    _pickerEntry?.remove();
    _pickerEntry = null;
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? false)) return;
    _done = true;
    Navigator.of(context).pop(c);
  }

  void _finish(ThrowEditChoice c) => _close(c);

  void _onTap(int num) {
    if (_tapTimer != null && _tapNum == num) {
      _finish(ThrowEditChoice(points: num, annotation: 1));
      return;
    }
    _tapTimer?.cancel();
    _tapNum = num;
    _tapTimer = Timer(const Duration(milliseconds: 300), () {
      if (mounted) _finish(ThrowEditChoice(points: num));
    });
  }

  void _onLongPressStart(LongPressStartDetails d) {
    _tapTimer?.cancel();
    _tapTimer = null;
    _pickerAnnotation.value = 0;
    _pickerEntry?.remove();
    _pickerEntry = OverlayEntry(
      builder:
          (_) => _AnnotationPicker(
            center: d.globalPosition,
            pickerAnnotation: _pickerAnnotation,
            onDismiss: () {
              _pickerEntry?.remove();
              _pickerEntry = null;
              _pickerAnnotation.value = 0;
            },
          ),
    );
    Overlay.of(context).insert(_pickerEntry!);
  }

  static int _annotationFromOffset(Offset offset) {
    const threshold = 22.0;
    if (offset.distance < threshold) return 0;
    if (offset.dy.abs() >= offset.dx.abs()) return offset.dy < 0 ? 2 : 1;
    return offset.dx < 0 ? 3 : 4;
  }

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    return AlertDialog(
      title: Text(widget.title, style: const TextStyle(fontSize: 16)),
      // 横画面など背の低い端末でも 0 まで押せるよう、スクロールできるようにする。
      content: SingleChildScrollView(
        child: SizedBox(
          width: 280,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                '${widget.currentPoints} →',
                key: const ValueKey<String>('throw-edit-current'),
                style: TextStyle(fontSize: 14, color: context.colors.inkMuted),
              ),
              const SizedBox(height: AppSpace.sm),
              GridView.count(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisCount: 4,
                mainAxisSpacing: 6,
                crossAxisSpacing: 6,
                childAspectRatio: 1.2,
                children: <Widget>[
                  for (var num = 1; num <= 12; num++)
                    _PinButton(
                      key: ValueKey<String>('throw-edit-$num'),
                      num: num,
                      fontSize: 20,
                      onTap: (_) => _onTap(num),
                      onLongPressStart: _onLongPressStart,
                      onLongPressMoveUpdate: (d) {
                        _pickerAnnotation.value = _annotationFromOffset(
                          d.offsetFromOrigin,
                        );
                      },
                      onLongPressEnd: (_) {
                        _finish(
                          ThrowEditChoice(
                            points: num,
                            annotation: _pickerAnnotation.value,
                          ),
                        );
                      },
                    ),
                ],
              ),
              const SizedBox(height: 6),
              SizedBox(
                key: const ValueKey<String>('throw-edit-0'),
                child: _FaultButtonWithHillu37(
                  minHeight: 44,
                  fontSize: 16,
                  onFault: () => _finish(const ThrowEditChoice(points: 0)),
                  onHillu37:
                      () => _finish(
                        const ThrowEditChoice(points: 0, hillu37: true),
                      ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => _close(),
          child: Text(t.get('throw_edit_cancel')),
        ),
      ],
    );
  }
}

// ─── ピンボタン（押下ビジュアル / 長押しフリックでアノテーション選択）──────────
class _PinButton extends StatefulWidget {
  const _PinButton({
    super.key,
    required this.num,
    required this.fontSize,
    this.onTap,
    this.onLongPressStart,
    this.onLongPressMoveUpdate,
    this.onLongPressEnd,
  });

  final int num;
  final double fontSize;
  final void Function(Offset globalPos)? onTap;
  final GestureLongPressStartCallback? onLongPressStart;
  final GestureLongPressMoveUpdateCallback? onLongPressMoveUpdate;
  final GestureLongPressEndCallback? onLongPressEnd;

  @override
  State<_PinButton> createState() => _PinButtonState();
}

class _PinButtonState extends State<_PinButton> {
  bool _pressed = false;
  Timer? _releaseTimer;

  void _scheduleRelease() {
    _releaseTimer?.cancel();
    _releaseTimer = Timer(const Duration(milliseconds: 120), () {
      if (mounted) setState(() => _pressed = false);
    });
  }

  @override
  void dispose() {
    _releaseTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (d) {
        _scheduleRelease();
        widget.onTap?.call(d.globalPosition);
      },
      onTapCancel: () => setState(() => _pressed = false),
      onLongPressStart: (d) {
        setState(() => _pressed = true);
        widget.onLongPressStart?.call(d);
      },
      onLongPressMoveUpdate: widget.onLongPressMoveUpdate,
      onLongPressEnd: (d) {
        setState(() => _pressed = false);
        widget.onLongPressEnd?.call(d);
      },
      onLongPressCancel: () => setState(() => _pressed = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 70),
        transform:
            Matrix4.identity()
              ..scale(_pressed ? 0.86 : 1.0, _pressed ? 0.86 : 1.0),
        transformAlignment: Alignment.center,
        decoration: BoxDecoration(
          color: _pressed ? context.colors.keyPressed : context.colors.key,
          border: Border.all(
            color:
                _pressed
                    ? context.colors.keyPressedBorder
                    : context.colors.keyBorder,
            width: _pressed ? 1.8 : 1.0,
          ),
          borderRadius: AppRadius.keyAll,
          // 押せる物だと分かるよう、下にだけ薄い影を落とす (Juice 案)。
          boxShadow:
              _pressed
                  ? null
                  : <BoxShadow>[
                    BoxShadow(
                      color: context.colors.shadow,
                      offset: const Offset(0, 1.5),
                    ),
                  ],
        ),
        alignment: Alignment.center,
        child: Text(
          '${widget.num}',
          style: TextStyle(
            fontSize: widget.fontSize,
            fontWeight: AppWeight.numeral,
            fontFeatures: kTabularFigures,
            color:
                _pressed ? context.colors.keyPressedInk : context.colors.keyInk,
          ),
        ),
      ),
    );
  }
}

class _PrevSetSnapshot {
  final int currentSetIndex;
  final int currentTurnInSet;
  final SetRecord currentSetRecord;
  final int completedSetsLen;
  final List<Map<String, dynamic>> playerStates;

  _PrevSetSnapshot({
    required this.currentSetIndex,
    required this.currentTurnInSet,
    required this.currentSetRecord,
    required this.completedSetsLen,
    required this.playerStates,
  });
}

// ─── アノテーションフリックピッカー ──────────────────────────────────────────
// 長押し / 再タップ時にオーバーレイ表示。上下左右にスライドで選択。
class _AnnotationPicker extends StatelessWidget {
  const _AnnotationPicker({
    required this.center,
    required this.pickerAnnotation,
    required this.onDismiss,
  });

  final Offset center;
  final ValueNotifier<int> pickerAnnotation;
  final VoidCallback onDismiss;

  static const _itemSize = 52.0;
  static const _gap = 6.0;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onDismiss,
      child: Stack(
        children: [
          // Up = □囲み
          _positioned(
            context,
            left: center.dx - _itemSize / 2,
            top: center.dy - _itemSize * 2 - _gap,
            annotation: 2,
            label: '□囲み',
            icon: '↑',
          ),
          // Down = ◯囲み
          _positioned(
            context,
            left: center.dx - _itemSize / 2,
            top: center.dy + _itemSize / 2 + _gap,
            annotation: 1,
            label: '◯囲み',
            icon: '↓',
          ),
          // Left = 寄せ成功
          _positioned(
            context,
            left: center.dx - _itemSize * 2 - _gap,
            top: center.dy - _itemSize / 2,
            annotation: 3,
            label: '寄せ',
            icon: '←',
          ),
          // Right = 飛ばし成功
          _positioned(
            context,
            left: center.dx + _itemSize / 2 + _gap,
            top: center.dy - _itemSize / 2,
            annotation: 4,
            label: '飛ばし',
            icon: '→',
          ),
        ],
      ),
    );
  }

  Widget _positioned(
    BuildContext context, {
    required double left,
    required double top,
    required int annotation,
    required String label,
    required String icon,
  }) {
    return Positioned(
      left: left,
      top: top,
      width: _itemSize,
      height: _itemSize,
      child: ValueListenableBuilder<int>(
        valueListenable: pickerAnnotation,
        builder: (_, selected, __) {
          final isSelected = selected == annotation;
          return GestureDetector(
            onTap: () {
              pickerAnnotation.value = annotation;
              onDismiss();
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 100),
              decoration: BoxDecoration(
                color:
                    isSelected ? context.colors.accent : context.colors.surface,
                borderRadius: BorderRadius.circular(8),
                boxShadow: [
                  BoxShadow(
                    color: context.colors.shadow,
                    blurRadius: 6,
                    offset: Offset(0, 2),
                  ),
                ],
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    icon,
                    style: TextStyle(
                      fontSize: 16,
                      color:
                          isSelected
                              ? context.colors.onAccent
                              : context.colors.ink,
                    ),
                  ),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 9,
                      color:
                          isSelected
                              ? context.colors.onAccent
                              : context.colors.inkSecondary,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 投げ順ルーレット用のダイアログ。
///
/// 開いた瞬間からプレイヤーリストを高速にシャッフルし続け、徐々に
/// 減速して停止する。停止後に「この順番で開始」ボタンを押すと
/// pop で最終順序 (List<Player>) を返す。キャンセルされた場合は null。
///
/// ロジック上はランダム順序を早期に確定し、それを最終フレームで見せる
/// 演出のみを行う (途中は完全にランダム表示)。
class _ThrowOrderRouletteDialog extends StatefulWidget {
  final List<Player> players;
  const _ThrowOrderRouletteDialog({required this.players});

  @override
  State<_ThrowOrderRouletteDialog> createState() =>
      _ThrowOrderRouletteDialogState();
}

class _ThrowOrderRouletteDialogState extends State<_ThrowOrderRouletteDialog> {
  static final Random _rand = Random();
  late List<Player> _display;
  late List<Player> _finalOrder;
  Timer? _timer;
  int _tick = 0;
  bool _done = false;

  // 減速テーブル (ms)。徐々に間隔を空けて減速感を出す。
  static const List<int> _intervals = <int>[
    60, 60, 60, 60, 60, 60, 60, 60, 60, 60, // 0.6s 高速
    80, 80, 80, 80, 100, 120, 140, 180, 240, 320, 420,
  ];

  @override
  void initState() {
    super.initState();
    _display = List<Player>.from(widget.players);
    _finalOrder = List<Player>.from(widget.players)..shuffle(_rand);
    _scheduleNext();
  }

  void _scheduleNext() {
    if (_tick >= _intervals.length) {
      // 最終フレームで確定順に切り替えて停止し、1 秒後に自動で pop。
      // 「この順番で開始」ボタンを廃止し、演出停止 → 遷移までを
      // 自動化する (ユーザ要望)。
      setState(() {
        _display = List<Player>.from(_finalOrder);
        _done = true;
      });
      _timer = Timer(const Duration(seconds: 1), () {
        if (!mounted) return;
        Navigator.pop(context, _display);
      });
      return;
    }
    final ms = _intervals[_tick];
    _timer = Timer(Duration(milliseconds: ms), () {
      if (!mounted) return;
      setState(() {
        _tick++;
        // ランダムな並びを見せる。最終順とは無関係でよい。
        final next = List<Player>.from(widget.players)..shuffle(_rand);
        _display = next;
      });
      _scheduleNext();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    return AlertDialog(
      title: Row(
        children: <Widget>[
          Icon(
            _done ? Icons.check_circle : Icons.casino_outlined,
            color: _done ? context.colors.success : context.colors.warning,
          ),
          const SizedBox(width: 8),
          Text(t.get('throw_order_roulette_title')),
        ],
      ),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (int i = 0; i < _display.length; i++)
              AnimatedContainer(
                duration: const Duration(milliseconds: 50),
                margin: const EdgeInsets.symmetric(vertical: 3),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color:
                      _done
                          ? (i == 0
                              ? context.colors.warningSoft
                              : context.colors.surfaceSunken)
                          : context.colors.accentSoft,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color:
                        _done && i == 0
                            ? context.colors.warning
                            : Colors.transparent,
                    width: _done && i == 0 ? 2 : 0,
                  ),
                ),
                child: Row(
                  children: <Widget>[
                    SizedBox(
                      width: 28,
                      child: Text(
                        '${i + 1}',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                          color:
                              _done && i == 0
                                  ? context.colors.warningInk
                                  : context.colors.inkSecondary,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        _display[i].name,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight:
                              _done ? FontWeight.bold : FontWeight.normal,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 4),
            if (!_done)
              Text(
                t.get('throw_order_roulette_spinning'),
                style: TextStyle(fontSize: 12, color: context.colors.inkMuted),
              ),
          ],
        ),
      ),
      // 停止後 1 秒で自動遷移する完全自動フローのため、
      // 「開始」も「キャンセル」ボタンも出さない (ユーザ要望)。
      actions: const <Widget>[],
    );
  }
}

/// チーム名を決めるダイアログ。
///
/// **チーム戦でゲーム開始を押した直後に挟む** (ユーザ要望 2026-12-03)。
/// 既定は「チーム1」「チーム2」で、**そのまま開始できる**。
/// 誰が入っているかも並べる (割り当てを変えるのはここではしない)。
///
/// **StatefulWidget にしてある。** 入力欄の controller を呼び元で持つと、
/// `showDialog` の Future はダイアログが閉じ**始めた**時点で返るので、
/// 閉じるアニメーションの途中で dispose 済みの controller が使われる。
class _TeamNameDialog extends StatefulWidget {
  final List<Player> teams;

  /// 使ったことのあるチーム名。入力中の候補に出す
  /// (ユーザ要望 2026-12-07)。
  final List<PlayerNameHistoryEntry> history;
  const _TeamNameDialog({required this.teams, required this.history});

  @override
  State<_TeamNameDialog> createState() => _TeamNameDialogState();
}

class _TeamNameDialogState extends State<_TeamNameDialog> {
  late final List<TextEditingController> _controllers;
  late final List<FocusNode> _focusNodes;

  /// いま候補を出している欄。**1 つだけ**出す (全部の欄の下に出ると
  /// ダイアログが伸びて読めなくなる)。
  int _activeIndex = -1;

  @override
  void initState() {
    super.initState();
    _controllers = <TextEditingController>[
      for (final team in widget.teams) TextEditingController(text: team.name),
    ];
    _focusNodes = <FocusNode>[for (final _ in widget.teams) FocusNode()];
    for (int i = 0; i < _focusNodes.length; i++) {
      final index = i;
      _focusNodes[i].addListener(() {
        if (!mounted) return;
        if (_focusNodes[index].hasFocus) {
          setState(() => _activeIndex = index);
        } else if (_activeIndex == index) {
          setState(() => _activeIndex = -1);
        }
      });
    }
  }

  @override
  void dispose() {
    for (final c in _controllers) {
      c.dispose();
    }
    for (final f in _focusNodes) {
      f.dispose();
    }
    super.dispose();
  }

  /// [index] の欄に出す候補。
  ///
  /// **既定の名前のままなら、入力が無いものとして全部出す。** 開いた直後は
  /// 「チーム1」が入っているので、そのまま絞ると何も出ない。
  List<PlayerNameHistoryEntry> _suggestionsFor(int index) {
    if (_activeIndex != index) return const <PlayerNameHistoryEntry>[];
    final text = _controllers[index].text.trim();
    final isDefault = text == widget.teams[index].name;
    return suggestPlayerNames(
      widget.history,
      input: isDefault ? '' : text,
      // 他の欄で使っている名前は出さない (同じ名前のチームを作らない)。
      excludeNames: <String>{
        for (int i = 0; i < _controllers.length; i++)
          if (i != index) _controllers[i].text.trim(),
      }..removeWhere((e) => e.isEmpty),
      limit: 5,
    );
  }

  Widget _buildSuggestions(int index) {
    final suggestions = _suggestionsFor(index);
    if (suggestions.isEmpty) return const SizedBox.shrink();
    return TextFieldTapRegion(
      child: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Material(
          elevation: 2,
          borderRadius: BorderRadius.circular(6),
          color: Theme.of(context).cardColor,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 132),
            child: ListView.builder(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              itemCount: suggestions.length,
              itemBuilder:
                  (context, i) => InkWell(
                    onTap: () {
                      _controllers[index].text = suggestions[i].name;
                      setState(() => _activeIndex = -1);
                      FocusScope.of(context).unfocus();
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      child: Row(
                        children: <Widget>[
                          Icon(
                            Icons.history,
                            size: 14,
                            color: context.colors.inkMuted,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              suggestions[i].name,
                              style: const TextStyle(fontSize: 13),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    return AdaptiveAlertDialog(
      title: Text(t.get('team_name_title')),
      content: SizedBox(
        width: 340,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  t.get('team_name_hint'),
                  style: TextStyle(
                    fontSize: 12,
                    color: context.colors.inkMuted,
                  ),
                ),
              ),
              for (int i = 0; i < widget.teams.length; i++) ...<Widget>[
                TextField(
                  controller: _controllers[i],
                  focusNode: _focusNodes[i],
                  // ラベルは置かない。**既定の名前がそのまま入っている**
                  // ので、何番のチームかは中身で分かる。
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  maxLength: 12,
                  onChanged: (_) => setState(() {}),
                  buildCounter:
                      (
                        context, {
                        required currentLength,
                        required isFocused,
                        maxLength,
                      }) => null,
                ),
                _buildSuggestions(i),
                // **誰がそのチームか**も出す (ユーザ要望)。
                Padding(
                  padding: const EdgeInsets.only(left: 4, top: 2, bottom: 12),
                  child: Text(
                    widget.teams[i].membersLabel,
                    style: TextStyle(
                      fontSize: 12,
                      color: context.colors.inkMuted,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t.get('cancel')),
        ),
        TextButton(
          onPressed:
              () => Navigator.pop(context, <String>[
                for (final c in _controllers) c.text.trim(),
              ]),
          child: Text(t.get('start_game')),
        ),
      ],
    );
  }
}

/// いつものプレイヤーの管理画面 (ユーザ要望 2026-12-07)。
///
/// 追加・名前の変更・削除ができる。**追加のときは、プレイヤーを足すときと
/// 同じ候補**を出す (打った名前の履歴から)。
///
/// **StatefulWidget にしてある。** 入力欄の controller を呼び元で持つと、
/// 閉じるアニメーションの途中で dispose 済みのものが使われる
/// (チーム名のダイアログで踏んだのと同じ)。
class _RegularPlayersDialog extends StatefulWidget {
  final List<String> initial;
  final List<PlayerNameHistoryEntry> history;

  /// 変えるたびに呼ぶ。**その場で保存する** (閉じ忘れても消えない)。
  final Future<void> Function(List<String>) onChanged;

  const _RegularPlayersDialog({
    required this.initial,
    required this.history,
    required this.onChanged,
  });

  @override
  State<_RegularPlayersDialog> createState() => _RegularPlayersDialogState();
}

class _RegularPlayersDialogState extends State<_RegularPlayersDialog> {
  late List<String> _names;
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    _names = List<String>.from(widget.initial);
    _focusNode.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _apply(List<String> next) {
    if (identical(next, _names)) return;
    setState(() => _names = next);
    widget.onChanged(next);
  }

  void _addTyped() {
    final name = _controller.text.trim();
    if (name.isEmpty) return;
    if (name.length > kRegularPlayerNameMaxLength) return;
    _apply(addRegularPlayer(_names, name));
    _controller.clear();
    setState(() {});
  }

  /// 入力中に出す候補。**もう登録してある人は出さない。**
  List<PlayerNameHistoryEntry> _suggestions() {
    if (!_focusNode.hasFocus) return const <PlayerNameHistoryEntry>[];
    return suggestPlayerNames(
      widget.history,
      input: _controller.text,
      excludeNames: _names.toSet(),
      limit: 5,
    );
  }

  Future<void> _rename(String from) async {
    final t = L10n.of(context);
    final next = await showDialog<String>(
      context: context,
      builder:
          (ctx) =>
              _SingleNameDialog(title: t.get('regular_rename'), initial: from),
    );
    if (next == null || !mounted) return;
    // **試合に入れられない名前を保存しない** (codex 指摘 2026-12-07)。
    // 入力欄の `maxLength` は書記素で数えるのに対し、試合に入れるときの
    // 判定は UTF-16 の長さなので、**絵文字だと食い違う**。長いまま
    // 保存すると「名簿にはあるのに試合に入れられない人」ができる。
    final trimmed = next.trim();
    if (trimmed.isEmpty || trimmed.length > kRegularPlayerNameMaxLength) {
      return;
    }
    _apply(renameRegularPlayer(_names, from, trimmed));
  }

  Future<void> _remove(String name) async {
    final t = L10n.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            content: Text(
              t.get('regular_delete_confirm', args: {'name': name}),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(t.get('cancel')),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(t.get('regular_delete')),
              ),
            ],
          ),
    );
    if (ok != true || !mounted) return;
    _apply(removeRegularPlayer(_names, name));
  }

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    final suggestions = _suggestions();
    return AdaptiveAlertDialog(
      title: Text(t.get('regular_players')),
      content: SizedBox(
        width: 340,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              TextField(
                controller: _controller,
                focusNode: _focusNode,
                decoration: InputDecoration(
                  labelText: t.get('regular_add_hint'),
                  border: const OutlineInputBorder(),
                  isDense: true,
                  suffixIcon: IconButton(
                    onPressed: _addTyped,
                    icon: const Icon(Icons.add_circle),
                    color: context.colors.accent,
                  ),
                ),
                maxLength: kRegularPlayerNameMaxLength,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _addTyped(),
                buildCounter:
                    (
                      context, {
                      required currentLength,
                      required isFocused,
                      maxLength,
                    }) => null,
              ),
              if (suggestions.isNotEmpty)
                TextFieldTapRegion(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Material(
                      elevation: 2,
                      borderRadius: BorderRadius.circular(6),
                      color: Theme.of(context).cardColor,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 132),
                        child: ListView.builder(
                          shrinkWrap: true,
                          padding: EdgeInsets.zero,
                          itemCount: suggestions.length,
                          itemBuilder:
                              (context, i) => InkWell(
                                onTap: () {
                                  _apply(
                                    addRegularPlayer(
                                      _names,
                                      suggestions[i].name,
                                    ),
                                  );
                                  _controller.clear();
                                },
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 6,
                                  ),
                                  child: Row(
                                    children: <Widget>[
                                      Icon(
                                        Icons.history,
                                        size: 14,
                                        color: context.colors.inkMuted,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          suggestions[i].name,
                                          style: const TextStyle(fontSize: 13),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                        ),
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 8),
              if (_names.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    t.get('regular_empty'),
                    style: TextStyle(
                      fontSize: 12,
                      color: context.colors.inkMuted,
                    ),
                  ),
                )
              else
                for (final name in _names)
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          name,
                          style: const TextStyle(fontSize: 14),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.edit, size: 18),
                        visualDensity: VisualDensity.compact,
                        tooltip: t.get('regular_rename'),
                        onPressed: () => _rename(name),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline, size: 18),
                        visualDensity: VisualDensity.compact,
                        tooltip: t.get('regular_delete'),
                        onPressed: () => _remove(name),
                      ),
                    ],
                  ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t.get('player_entry_close')),
        ),
      ],
    );
  }
}

/// 名前を 1 つ入れ直すだけのダイアログ。
class _SingleNameDialog extends StatefulWidget {
  final String title;
  final String initial;
  const _SingleNameDialog({required this.title, required this.initial});

  @override
  State<_SingleNameDialog> createState() => _SingleNameDialogState();
}

class _SingleNameDialogState extends State<_SingleNameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    return AdaptiveAlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(
          border: OutlineInputBorder(),
          isDense: true,
        ),
        maxLength: kRegularPlayerNameMaxLength,
        onSubmitted: (v) => Navigator.pop(context, v),
        buildCounter:
            (
              context, {
              required currentLength,
              required isFocused,
              maxLength,
            }) => null,
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t.get('cancel')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: Text(t.get('confirm')),
        ),
      ],
    );
  }
}

/// 画面の明暗を切り替えるボタン (トップ画面の右上)。
///
/// 押すたびに ライト → ダーク → 端末に合わせる → ライト と回り、
/// 選んだものを下に短く出す。設定は保存され、次回の起動でも効く。
class _ThemeModeButton extends StatefulWidget {
  @override
  State<_ThemeModeButton> createState() => _ThemeModeButtonState();
}

class _ThemeModeButtonState extends State<_ThemeModeButton> {
  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    final app = EasyMolkkyApp.maybeOf(context);
    if (app == null) return const SizedBox.shrink();
    final mode = app.themeMode;
    final (IconData icon, String label) = switch (mode) {
      ThemeMode.light => (Icons.light_mode_outlined, t.get('theme_light')),
      ThemeMode.dark => (Icons.dark_mode_outlined, t.get('theme_dark')),
      ThemeMode.system => (
        Icons.brightness_auto_outlined,
        t.get('theme_system'),
      ),
    };
    return IconButton(
      icon: Icon(icon),
      tooltip: label,
      onPressed: () {
        final next = nextThemeMode(mode);
        app.setThemeMode(next);
        // ライト ↔ 端末に合わせる (端末もライト) では見た目のテーマが
        // 変わらず、このボタンが作り直されない。アイコンを変えるため自分で
        // 作り直す。
        setState(() {});
        final key = switch (next) {
          ThemeMode.light => 'theme_light',
          ThemeMode.dark => 'theme_dark',
          ThemeMode.system => 'theme_system',
        };
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(t.get(key)),
              duration: const Duration(milliseconds: 1200),
            ),
          );
      },
    );
  }
}
