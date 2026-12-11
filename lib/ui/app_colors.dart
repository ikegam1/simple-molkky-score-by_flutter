import 'package:flutter/material.dart';

/// 色のトークン (意味で名前を付ける)。
///
/// **画面側で `Colors.xxx` や `Color(0x...)` を直書きしない。** 必ず
/// `context.colors.xxx` を使う。ライト/ダークの切り替えは、ここの値が
/// 差し替わるだけで全画面に効く。
///
/// 例外は「テーマに関係なく同じ色でなければならないもの」だけ:
/// - 配信・録画に焼き込むスコア表示 (live_score_overlay.dart / canvas 側)
/// - 保存する結果画像 (match_result_card.dart)
/// - カメラ映像の上に重ねる要素 (映像は常に暗い)
///
/// Easy Molkky Score のアクセントは**青** (姉妹アプリ Easy Molkky Live は緑)。
/// 値は Juice-1 の案 (2026-12-11) を基に、文字は背景に対して 4.5:1 以上に
/// なるよう調整した (test/app_theme_test.dart で検査)。
@immutable
class AppColors extends ThemeExtension<AppColors> {
  const AppColors({
    required this.page,
    required this.surface,
    required this.surfaceMuted,
    required this.surfaceSunken,
    required this.border,
    required this.borderStrong,
    required this.ink,
    required this.inkSecondary,
    required this.inkMuted,
    required this.inkInverse,
    required this.accent,
    required this.accentInk,
    required this.onAccent,
    required this.accentSoft,
    required this.accentSoftInk,
    required this.accentBorder,
    required this.success,
    required this.successInk,
    required this.successSoft,
    required this.successBorder,
    required this.danger,
    required this.dangerInk,
    required this.onDanger,
    required this.dangerSoft,
    required this.dangerBorder,
    required this.warning,
    required this.warningInk,
    required this.onWarning,
    required this.warningSoft,
    required this.warningBorder,
    required this.info,
    required this.infoInk,
    required this.infoSoft,
    required this.infoBorder,
    required this.special,
    required this.specialSoft,
    required this.gold,
    required this.key,
    required this.keyBorder,
    required this.keyInk,
    required this.keyPressed,
    required this.keyPressedBorder,
    required this.keyPressedInk,
    required this.turnHighlight,
    required this.turnHighlightBorder,
    required this.totalColumn,
    required this.scrim,
    required this.shadow,
    required this.video,
    required this.onVideo,
    required this.google,
  });

  // ── 面 ────────────────────────────────────────────────
  /// 画面の地。
  final Color page;

  /// カード・パネル・ダイアログ・AppBar。
  final Color surface;

  /// 一段沈んだ面 (入力欄・補助情報の帯)。
  final Color surfaceMuted;

  /// さらに沈んだ面 (無効・空欄)。
  final Color surfaceSunken;

  /// 区切り線・カードの枠。
  final Color border;

  /// 強めの枠 (入力欄・枠線ボタン)。
  final Color borderStrong;

  // ── 文字 ──────────────────────────────────────────────
  /// 本文。
  final Color ink;

  /// 補足 (ラベル・説明)。
  final Color inkSecondary;

  /// さらに控えめ (注記・プレースホルダ)。4.5:1 は確保。
  final Color inkMuted;

  /// 反転面 (ink を背景にしたとき) の文字。
  final Color inkInverse;

  // ── アクセント (芝の緑) ───────────────────────────────
  /// 塗りの主ボタン・選択中の印。
  final Color accent;

  /// 緑の文字・アイコン (背景に対して 4.5:1)。
  final Color accentInk;

  /// [accent] の上の文字。
  final Color onAccent;

  /// 淡い緑の面 (アガリ案内・選択中のチップ)。
  final Color accentSoft;

  /// [accentSoft] の上の文字。
  final Color accentSoftInk;

  /// 緑の枠 (いま投げている人)。
  final Color accentBorder;

  // ── 成功 (保存できた・連携済み) ───────────────────────
  final Color success;
  final Color successInk;
  final Color successSoft;
  final Color successBorder;

  // ── 危険 (ミス・取り消し・削除・停止) ───────────────────
  final Color danger;
  final Color dangerInk;
  final Color onDanger;
  final Color dangerSoft;
  final Color dangerBorder;

  // ── 注意 (早期終了・警告) ─────────────────────────────
  final Color warning;
  final Color warningInk;
  final Color onWarning;
  final Color warningSoft;
  final Color warningBorder;

  // ── 情報 (リンク・ヒント・中立の案内) ───────────────────
  final Color info;
  final Color infoInk;
  final Color infoSoft;
  final Color infoBorder;

  /// プレミアム・特別な機能の印。
  final Color special;
  final Color specialSoft;

  /// セット勝利の星・トロフィー。
  final Color gold;

  // ── 点数ボタン ────────────────────────────────────────
  final Color key;
  final Color keyBorder;
  final Color keyInk;
  final Color keyPressed;
  final Color keyPressedBorder;
  final Color keyPressedInk;

  // ── スコア表 ──────────────────────────────────────────
  /// 現在ターンの行。
  final Color turnHighlight;
  final Color turnHighlightBorder;

  /// 「合計」列の帯。
  final Color totalColumn;

  // ── その他 ────────────────────────────────────────────
  /// 読み込み中などで面を覆う半透明。
  final Color scrim;

  /// 影。
  final Color shadow;

  /// 映像エリアの地 (明暗に関係なく暗い)。
  final Color video;

  /// 映像の上の文字。
  final Color onVideo;

  /// Google のブランド色 (サインインボタンの「G」)。
  final Color google;

  static const AppColors light = AppColors(
    page: Color(0xFFF3F5F8),
    surface: Color(0xFFFFFFFF),
    surfaceMuted: Color(0xFFF1F4F8),
    surfaceSunken: Color(0xFFE3E8EF),
    border: Color(0xFFDCE2EA),
    borderStrong: Color(0xFFB6C0CC),
    ink: Color(0xFF121826),
    inkSecondary: Color(0xFF4A5565),
    inkMuted: Color(0xFF5B6676),
    inkInverse: Color(0xFFFFFFFF),
    accent: Color(0xFF1F67D6),
    accentInk: Color(0xFF1A56A8),
    onAccent: Color(0xFFFFFFFF),
    accentSoft: Color(0xFFE7F0FD),
    accentSoftInk: Color(0xFF0E3A75),
    accentBorder: Color(0xFF2F7DF6),
    success: Color(0xFF13804A),
    successInk: Color(0xFF0F6E3F),
    successSoft: Color(0xFFE5F5EC),
    successBorder: Color(0xFFA9DBBE),
    danger: Color(0xFFC6362F),
    dangerInk: Color(0xFFB3261E),
    onDanger: Color(0xFFFFFFFF),
    dangerSoft: Color(0xFFFDEEEE),
    dangerBorder: Color(0xFFEBC0BD),
    warning: Color(0xFFC2410C),
    warningInk: Color(0xFF9A3412),
    onWarning: Color(0xFFFFFFFF),
    warningSoft: Color(0xFFFFF3E6),
    warningBorder: Color(0xFFF3CFA6),
    info: Color(0xFF0F766E),
    infoInk: Color(0xFF115E59),
    infoSoft: Color(0xFFE3F5F2),
    infoBorder: Color(0xFFA8DCD4),
    special: Color(0xFF5B3FC4),
    specialSoft: Color(0xFFF0ECFC),
    gold: Color(0xFFD99A00),
    key: Color(0xFFF7F9FC),
    keyBorder: Color(0xFFD2D9E2),
    keyInk: Color(0xFF121826),
    keyPressed: Color(0xFFDCE9FB),
    keyPressedBorder: Color(0xFF2F7DF6),
    keyPressedInk: Color(0xFF0E3A75),
    turnHighlight: Color(0xFFD3E3FA),
    turnHighlightBorder: Color(0xFF2F7DF6),
    totalColumn: Color(0xFFF1F5FA),
    scrim: Color(0x8A000000),
    shadow: Color(0x1A0F1E33),
    video: Color(0xFF000000),
    onVideo: Color(0xFFFFFFFF),
    google: Color(0xFF4285F4),
  );

  static const AppColors dark = AppColors(
    page: Color(0xFF0B1018),
    surface: Color(0xFF111824),
    surfaceMuted: Color(0xFF162030),
    surfaceSunken: Color(0xFF1C2738),
    border: Color(0xFF243246),
    borderStrong: Color(0xFF3A4A62),
    ink: Color(0xFFEEF3FA),
    inkSecondary: Color(0xFFA9B6C8),
    inkMuted: Color(0xFF8D9AAE),
    inkInverse: Color(0xFF0B1018),
    accent: Color(0xFF5B9BF5),
    accentInk: Color(0xFF8DBBFF),
    onAccent: Color(0xFF06121F),
    accentSoft: Color(0xFF13243D),
    accentSoftInk: Color(0xFFC7DDFF),
    accentBorder: Color(0xFF5B9BF5),
    success: Color(0xFF34C77B),
    successInk: Color(0xFF6EE7A8),
    successSoft: Color(0xFF0F2A1E),
    successBorder: Color(0xFF1F5A3C),
    danger: Color(0xFFE5675E),
    dangerInk: Color(0xFFF28B82),
    onDanger: Color(0xFF1C0907),
    dangerSoft: Color(0xFF2A1617),
    dangerBorder: Color(0xFF5A2A2C),
    warning: Color(0xFFF59E0B),
    warningInk: Color(0xFFFBBF6A),
    onWarning: Color(0xFF1C1003),
    warningSoft: Color(0xFF2B1E0C),
    warningBorder: Color(0xFF5C4115),
    info: Color(0xFF2DD4BF),
    infoInk: Color(0xFF7EE8D8),
    infoSoft: Color(0xFF0E2A28),
    infoBorder: Color(0xFF1F5550),
    special: Color(0xFFB4A2FF),
    specialSoft: Color(0xFF221B3D),
    gold: Color(0xFFF5C542),
    key: Color(0xFF162030),
    keyBorder: Color(0xFF2A3A52),
    keyInk: Color(0xFFEEF3FA),
    keyPressed: Color(0xFF1D3A63),
    keyPressedBorder: Color(0xFF5B9BF5),
    keyPressedInk: Color(0xFFD6E6FF),
    turnHighlight: Color(0xFF1C3558),
    turnHighlightBorder: Color(0xFF5B9BF5),
    totalColumn: Color(0xFF162030),
    scrim: Color(0xA6000000),
    shadow: Color(0x66000000),
    video: Color(0xFF000000),
    onVideo: Color(0xFFFFFFFF),
    google: Color(0xFF8AB4F8),
  );

  @override
  AppColors copyWith() => this;

  @override
  AppColors lerp(ThemeExtension<AppColors>? other, double t) {
    if (other is! AppColors) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return AppColors(
      page: l(page, other.page),
      surface: l(surface, other.surface),
      surfaceMuted: l(surfaceMuted, other.surfaceMuted),
      surfaceSunken: l(surfaceSunken, other.surfaceSunken),
      border: l(border, other.border),
      borderStrong: l(borderStrong, other.borderStrong),
      ink: l(ink, other.ink),
      inkSecondary: l(inkSecondary, other.inkSecondary),
      inkMuted: l(inkMuted, other.inkMuted),
      inkInverse: l(inkInverse, other.inkInverse),
      accent: l(accent, other.accent),
      accentInk: l(accentInk, other.accentInk),
      onAccent: l(onAccent, other.onAccent),
      accentSoft: l(accentSoft, other.accentSoft),
      accentSoftInk: l(accentSoftInk, other.accentSoftInk),
      accentBorder: l(accentBorder, other.accentBorder),
      success: l(success, other.success),
      successInk: l(successInk, other.successInk),
      successSoft: l(successSoft, other.successSoft),
      successBorder: l(successBorder, other.successBorder),
      danger: l(danger, other.danger),
      dangerInk: l(dangerInk, other.dangerInk),
      onDanger: l(onDanger, other.onDanger),
      dangerSoft: l(dangerSoft, other.dangerSoft),
      dangerBorder: l(dangerBorder, other.dangerBorder),
      warning: l(warning, other.warning),
      warningInk: l(warningInk, other.warningInk),
      onWarning: l(onWarning, other.onWarning),
      warningSoft: l(warningSoft, other.warningSoft),
      warningBorder: l(warningBorder, other.warningBorder),
      info: l(info, other.info),
      infoInk: l(infoInk, other.infoInk),
      infoSoft: l(infoSoft, other.infoSoft),
      infoBorder: l(infoBorder, other.infoBorder),
      special: l(special, other.special),
      specialSoft: l(specialSoft, other.specialSoft),
      gold: l(gold, other.gold),
      key: l(key, other.key),
      keyBorder: l(keyBorder, other.keyBorder),
      keyInk: l(keyInk, other.keyInk),
      keyPressed: l(keyPressed, other.keyPressed),
      keyPressedBorder: l(keyPressedBorder, other.keyPressedBorder),
      keyPressedInk: l(keyPressedInk, other.keyPressedInk),
      turnHighlight: l(turnHighlight, other.turnHighlight),
      turnHighlightBorder: l(turnHighlightBorder, other.turnHighlightBorder),
      totalColumn: l(totalColumn, other.totalColumn),
      scrim: l(scrim, other.scrim),
      shadow: l(shadow, other.shadow),
      video: l(video, other.video),
      onVideo: l(onVideo, other.onVideo),
      google: l(google, other.google),
    );
  }
}

/// `context.colors.accent` のように引けるようにする。
extension AppColorsContext on BuildContext {
  AppColors get colors =>
      Theme.of(this).extension<AppColors>() ?? AppColors.light;
}

/// **テーマに関係なく同じ色でなければならないもの。**
///
/// ライト/ダークで変えてはいけない色だけをここに集める。画面側で
/// `Colors.xxx` を直書きせず、こちらを参照する。
abstract final class FixedColors {
  // ── ブランド (各社のガイドラインに従う) ───────────────────
  /// Google でサインインのボタン。
  static const Color googleBrand = Color(0xFF4285F4);

  /// Apple でサインインのボタン。
  static const Color appleBrand = Color(0xFF000000);

  /// ブランドボタンの上の文字。
  static const Color onBrand = Color(0xFFFFFFFF);

  /// Google の白いボタン (明暗どちらの画面でも読める)。
  static const Color googleButton = Color(0xFFFFFFFF);
  static const Color googleButtonInk = Color(0xFF1F1F1F);
  static const Color googleButtonBorder = Color(0xFF747775);

  // ── 映像まわり (映像は常に暗いので、明暗で変えない) ───────
  /// 映像エリアの地。
  static const Color video = Color(0xFF000000);

  /// 映像の上の読み込み中の覆い。
  static const Color videoScrim = Color(0x8A000000);

  /// 映像の上の文字・スピナー。
  static const Color onVideo = Color(0xFFFFFFFF);

  /// 映像の上の LIVE / REC バッジ。
  static const Color liveBadge = Color(0xFFFF5252);

  /// 映像の上の待機中バッジ。
  static const Color idleBadge = Color(0x8A000000);

  /// 映像を隠して出すダイアログの覆い (配信中の画面を透かさない)。
  static const Color modalBarrier = Color(0xDD000000);

  // ── 電光掲示板風のスコア帯 (意図して暗い帯に緑の文字) ───────
  static const Color scoreboard = Color(0xFF2E2E2E);
  static const Color scoreboardLed = Color(0xFF39FF14);
  static const Color scoreboardAlert = Color(0xFFF44336);
  static const Color scoreboardInk = Color(0xFFFFFFFF);

  // ── QR コード (読み取りやすさのため明暗に関係なく白地に黒) ─────────
  static const Color qrBackground = Color(0xFFFFFFFF);
  static const Color qrForeground = Color(0xFF000000);

  // ── 星の中の数字 (金色の星の上) ───────────────────────────
  // 白だと金色の星の上で読めない (ライト 2.4:1・ダーク 1.6:1, codex 指摘)。
  static const Color onStar = Color(0xFF2B1D00);
  static const Color starShadow = Color(0x00000000);
}
