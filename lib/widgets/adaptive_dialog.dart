import 'package:flutter/material.dart';

/// 背の低い画面 (横向きのスマホ・キーボード表示中) でダイアログを詰める
/// (利用者の報告 2026-12-15)。
///
/// 横向きでキーボードが出ると、残る高さは 150 前後しかない。既定の余白の
/// ままだと見出しとボタンが優先されて、**肝心の入力欄が潰れて消える**。
///
/// - アプリ全体: [compactDialogTheme] で、背が低いときだけダイアログの
///   外側の余白・見出し・ボタンを小さくする (MaterialApp.builder で使う)
/// - 文字入力のあるダイアログ: [AdaptiveAlertDialog] で、見出しと中身を
///   まとめてスクロールできるようにし、入力欄とボタンが必ず残るようにする

/// ダイアログに使える高さ (キーボードと端末の余白を除く)。
double dialogUsableHeight(MediaQueryData mq) =>
    mq.size.height -
    mq.viewInsets.bottom -
    mq.viewPadding.top -
    mq.viewPadding.bottom;

/// これより低いと詰める。横向きのスマホ (390 前後) は常に詰める。
const double kShortScreenHeight = 440;

/// [AdaptiveAlertDialog] の中身の幅 (画面の幅から余白を除き、240〜480)。
double dialogContentWidth(MediaQueryData mq) =>
    (mq.size.width - 2 * 24 - 2 * 24).clamp(240.0, 480.0);

/// これより低いと、ボタンも中身と一緒にスクロールさせる。
const double kVeryShortScreenHeight = 140;

bool isShortScreen(MediaQueryData mq) =>
    dialogUsableHeight(mq) < kShortScreenHeight;

/// 背が低いときのテーマ。そうでなければ [theme] をそのまま返す。
///
/// **MaterialApp.builder では常に Theme で包むこと** (包む・包まないを
/// 切り替えると、その下の Navigator が作り直されて画面が消える)。
ThemeData compactDialogTheme(ThemeData theme, MediaQueryData mq) {
  if (!isShortScreen(mq)) return theme;
  final d = theme.dialogTheme;
  final title = d.titleTextStyle ?? theme.textTheme.titleLarge;
  return theme.copyWith(
    dialogTheme: d.copyWith(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
      titleTextStyle: title?.copyWith(fontSize: 16),
      actionsPadding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
    ),
  );
}

/// 文字入力のあるダイアログ。背が低いときは見出し・中身をまとめて
/// スクロールさせ、余白を詰め、ボタンを小さくする。普段は AlertDialog と同じ。
class AdaptiveAlertDialog extends StatelessWidget {
  const AdaptiveAlertDialog({
    super.key,
    this.title,
    this.content,
    this.actions,
  });

  final Widget? title;
  final Widget? content;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final short = isShortScreen(mq);
    // さらに低い (ボタンを下に固定すると中身が 0 になる) ときは、ボタンも
    // 中身と一緒にスクロールさせる。ボタンは中身の **後ろ** に足すので、
    // 入力欄は作り直されない。
    final veryShort = dialogUsableHeight(mq) < kVeryShortScreenHeight;
    final theme = Theme.of(context);
    final titleStyle =
        theme.dialogTheme.titleTextStyle ?? theme.textTheme.titleLarge;
    // **背の高さで木の形を変えない。** キーボードが出ると背が低くなるので、
    // 形を変えると入力欄が作り直されてフォーカスが外れ、キーボードが
    // 閉じてしまう (codex 指摘 2026-12-15)。余白とボタンの大きさだけを変える。
    //
    // 見出しは中身と一緒にスクロールさせる (見出しの欄に置くと、狭いとき
    // 見出しとボタンが場所を取り、入力欄が 0 まで潰れる)。AlertDialog の
    // scrollable: true は中身の ListView (候補の一覧) と組み合わせると
    // 落ちるので使わない。
    return Theme(
      data:
          short
              ? theme.copyWith(
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              )
              : theme,
      child: AlertDialog(
        contentPadding:
            short
                ? const EdgeInsets.fromLTRB(20, 10, 20, 4)
                : const EdgeInsets.fromLTRB(24, 20, 24, 0),
        // **幅は決めて渡す。** AlertDialog は中身の幅を測り (IntrinsicWidth)、
        // 見出しと中身を 1 つの Column にすると、その測定が中の候補の一覧
        // (ListView) まで届いて落ちる。
        content: SizedBox(
          width: dialogContentWidth(mq),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (title != null)
                  Padding(
                    padding: EdgeInsets.only(bottom: short ? 8 : 16),
                    child: DefaultTextStyle.merge(
                      style: titleStyle,
                      child: title!,
                    ),
                  ),
                if (content != null) content!,
                if (veryShort && actions != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: OverflowBar(
                      alignment: MainAxisAlignment.end,
                      spacing: 8,
                      children: actions!,
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: veryShort ? null : actions,
      ),
    );
  }
}
