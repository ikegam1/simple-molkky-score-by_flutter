import 'package:simple_molkky_score/models/game_models.dart';
import 'package:simple_molkky_score/ui/app_colors.dart';
import 'package:simple_molkky_score/ui/app_theme.dart';
import 'package:simple_molkky_score/widgets/match_result_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 保存する結果画像は、画面がダークでも白地に黒字のまま。
void main() {
  testWidgets('ダークの画面でも結果画像の文字は濃い色', (tester) async {
    tester.view.physicalSize = const Size(600, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final players = <Player>[
      Player(id: 'a', name: 'Alice', initialOrder: 0)..setsWon = 1,
      Player(id: 'b', name: 'Bob', initialOrder: 1),
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: ThemeMode.dark,
        home: Scaffold(
          body: SingleChildScrollView(
            child: MatchResultCard(
              players: players,
              sets: const <SetRecord>[],
              isMatchDraw: false,
              winnerName: 'Alice',
              matchTypeName: '1先',
            ),
          ),
        ),
      ),
    );

    // 名前の文字色 (継承されたものを含む) がライトの本文色であること。
    final element = tester.element(find.text('Alice').first);
    final style = DefaultTextStyle.of(
      element,
    ).style.merge(tester.widget<Text>(find.text('Alice').first).style);
    expect(style.color, AppColors.light.ink);
    expect(Theme.of(element).brightness, Brightness.light);
  });
}
