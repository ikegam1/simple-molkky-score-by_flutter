import 'dart:ui' show DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/material.dart';

enum FoldPane { single, first, second }

/// ウィンドウ座標（論理ピクセル）。左→右、または上→下の順。
/// 画面の中央とは限らない。キーボードの開閉では分割位置を動かさない。
List<Rect> foldPanes(MediaQueryData mq, {required bool dual}) {
  // 各面に操作ボタンと見出しが収まる最小の有効領域。単位は論理ピクセル。
  const minPaneWidth = 320.0;
  const minPaneHeight = 280.0;
  // 半開きでも折り目のすぐ脇をタップせずに済むよう両側に余白を取る。
  const hingeClearance = 8.0;
  final window = Offset.zero & mq.size;
  final safe = mq.viewPadding.deflateRect(window);
  bool fits(Rect r) {
    final usable = r.intersect(safe);
    return usable.width >= minPaneWidth && usable.height >= minPaneHeight;
  }

  final barriers = <Rect>[];
  for (final feature in mq.displayFeatures) {
    final b = feature.bounds;
    final hinge = feature.type == DisplayFeatureType.hinge;
    if (!hinge && feature.type != DisplayFeatureType.fold) continue;
    final separating =
        hinge ||
        b.shortestSide > 0 ||
        feature.state == DisplayFeatureState.postureHalfOpened;
    // 平らな折り目は操作がまたがらないよう、余裕のある2ペイン画面でのみ使う。
    if (!separating && !dual) continue;
    final vertical =
        b.top <= 0 &&
        b.bottom >= window.bottom &&
        b.left > 0 &&
        b.right < window.right;
    final horizontal =
        b.left <= 0 &&
        b.right >= window.right &&
        b.top > 0 &&
        b.bottom < window.bottom;
    if (!vertical && !horizontal) continue;
    final gap = b.inflate(hingeClearance);
    if (!separating &&
        !DisplayFeatureSubScreen.subScreensInBounds(window, [
          gap,
        ]).every(fits)) {
      continue;
    }
    barriers.add(gap);
  }
  if (barriers.isEmpty) return [window];
  final panes =
      DisplayFeatureSubScreen.subScreensInBounds(
        window,
        barriers,
      ).where((r) => !r.isEmpty).toList();
  if (panes.isEmpty) return [window];
  if (dual && panes.length == 2 && panes.every(fits)) return panes;
  // 非対称・多画面や単一コンテンツは最も広い1面を使用する。
  double area(Rect r) => r.width * r.height;
  return [panes.reduce((a, b) => area(a) >= area(b) ? a : b)];
}

/// Navigator の内側で区切る。State とルートは共通のまま、各面には
/// その面だけのサイズとシステム余白を渡す。
class FoldablePage extends StatelessWidget {
  const FoldablePage({
    super.key,
    required this.builder,
    this.dual = false,
    this.splitWide = false,
    this.backgroundColor,
  });

  final bool dual;

  /// 子機は折り目がない横長の画面でも、得点と入力を同時に見せる。
  final bool splitWide;
  final Color? backgroundColor;
  final Widget Function(BuildContext, FoldPane) builder;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    var panes = foldPanes(mq, dual: dual);
    final window = Offset.zero & mq.size;
    final safe = mq.viewPadding.deflateRect(window);
    if (dual &&
        splitWide &&
        panes.length == 1 &&
        panes.single == window &&
        safe.width >= 640 &&
        safe.width > safe.height &&
        safe.height >= 280) {
      panes = [
        Rect.fromLTRB(0, 0, safe.center.dx, window.bottom),
        Rect.fromLTRB(safe.center.dx, 0, window.right, window.bottom),
      ];
    }
    Widget pane(Rect bounds, FoldPane role) {
      final data = mq.removeDisplayFeatures(bounds);
      final content = Builder(builder: (ctx) => builder(ctx, role));
      return Positioned.fromRect(
        rect: bounds,
        child: MediaQuery(
          data:
              bounds.size == mq.size
                  ? mq
                  : data.copyWith(size: bounds.size, displayFeatures: const []),
          // 2つの Scaffold で同じ SnackBar を二重表示しない。
          child:
              role == FoldPane.second
                  ? ScaffoldMessenger(child: content)
                  : content,
        ),
      );
    }

    return ColoredBox(
      color: backgroundColor ?? Theme.of(context).scaffoldBackgroundColor,
      child: Stack(
        children: [
          pane(
            panes.first,
            panes.length == 1 ? FoldPane.single : FoldPane.first,
          ),
          if (panes.length == 2) pane(panes.last, FoldPane.second),
        ],
      ),
    );
  }
}

/// DropdownButton は最寄りの Navigator にメニューを出す。上下に折った時も
/// ポップアップが上面に伸びないよう、設定欄の中でだけ座標系を限定する。
class PaneMenuScope extends StatefulWidget {
  const PaneMenuScope({super.key, required this.child});
  final Widget child;

  @override
  State<PaneMenuScope> createState() => _PaneMenuScopeState();
}

class _PaneMenuScopeState extends State<PaneMenuScope> {
  final _navigator = GlobalKey<NavigatorState>();

  @override
  Widget build(BuildContext context) {
    return NavigatorPopHandler<Object?>(
      onPopWithResult: (_) => _navigator.currentState?.pop(),
      child: _MenuContent(
        content: widget.child,
        child: Navigator(
          key: _navigator,
          onGenerateRoute:
              (_) => PageRouteBuilder<void>(
                pageBuilder:
                    (context, _, _) => Center(child: _MenuContent.of(context)),
              ),
        ),
      ),
    );
  }
}

class _MenuContent extends InheritedWidget {
  const _MenuContent({required this.content, required super.child});
  final Widget content;
  static Widget of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_MenuContent>()!.content;

  @override
  bool updateShouldNotify(_MenuContent oldWidget) =>
      content != oldWidget.content;
}
