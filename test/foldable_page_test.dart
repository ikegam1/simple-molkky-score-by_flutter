import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:simple_molkky_score/main.dart';
import 'package:simple_molkky_score/models/game_models.dart';
import 'package:simple_molkky_score/widgets/foldable_page.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const book = DisplayFeature(
  bounds: Rect.fromLTWH(360, 0, 24, 720),
  type: DisplayFeatureType.hinge,
  state: DisplayFeatureState.postureFlat,
);
const desk = DisplayFeature(
  bounds: Rect.fromLTWH(0, 340, 720, 0),
  type: DisplayFeatureType.fold,
  state: DisplayFeatureState.postureHalfOpened,
);
const flat = DisplayFeature(
  bounds: Rect.fromLTWH(400, 0, 0, 720),
  type: DisplayFeatureType.fold,
  state: DisplayFeatureState.postureFlat,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupFirebaseCoreMocks();
  setUpAll(() async => Firebase.initializeApp());
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('非対称ヒンジ・折り目・片面表示・カットアウトを区別する', () {
    const size = Size(800, 720);
    List<Rect> split(DisplayFeature f, {bool dual = true}) =>
        foldPanes(MediaQueryData(size: size, displayFeatures: [f]), dual: dual);
    expect(split(book), [
      const Rect.fromLTRB(0, 0, 352, 720),
      const Rect.fromLTRB(392, 0, 800, 720),
    ]);
    expect(split(book, dual: false), [const Rect.fromLTRB(392, 0, 800, 720)]);
    expect(split(flat), hasLength(2));
    expect(split(flat, dual: false), [Offset.zero & size]);
    expect(split(desk), [Offset.zero & size]); // 回転前の短い線
    expect(
      split(
        const DisplayFeature(
          bounds: Rect.fromLTWH(300, 0, 50, 25),
          type: DisplayFeatureType.cutout,
          state: DisplayFeatureState.unknown,
        ),
      ),
      [Offset.zero & size],
    );
    expect(
      split(
        const DisplayFeature(
          bounds: Rect.fromLTWH(140, 0, 20, 720),
          type: DisplayFeatureType.hinge,
          state: DisplayFeatureState.unknown,
        ),
      ),
      [const Rect.fromLTRB(168, 0, 800, 720)],
    );
  });

  Future<void> change(WidgetTester t, Size size, [DisplayFeature? f]) async {
    t.view.physicalSize = size;
    t.view.displayFeatures = [if (f != null) f];
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
    expect(t.takeException(), isNull);
  }

  Future<void> start(WidgetTester t, Widget home) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 820);
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: home));
    await t.pump();
  }

  testWidgets('選手の入力中に外側から内側に切り替えても名前を保持', (t) async {
    await start(t, const SetupScreen());
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.person_add_alt));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Aoi');
    t.view.viewInsets = const FakeViewPadding(bottom: 340);
    await change(t, const Size(411, 797));
    expect(find.text('Aoi'), findsOneWidget);
    t.view.resetViewInsets();
    await change(t, const Size(951, 669));
    await change(t, const Size(800, 720), book);
    expect(find.text('Aoi'), findsOneWidget);
    await t.tap(find.byIcon(Icons.add_circle));
    await t.pumpAndSettle();
    await t.tap(find.text('閉じる'));
    await t.pumpAndSettle();
    await change(t, const Size(720, 800), desk);
    expect(t.getRect(find.byIcon(Icons.person_add_alt)).bottom, lessThan(340));
    expect(
      t.getRect(find.byType(DropdownButtonFormField<int>).first).top,
      greaterThan(340),
    );
    for (final size in const [
      Size(466, 678),
      Size(678, 466),
      Size(669, 951),
      Size(320, 568),
      Size(360, 640),
    ]) {
      await change(t, size);
      expect(find.textContaining('Aoi'), findsOneWidget);
    }
  });
  testWidgets('開閉・回転しても得点と手番を保持し、ピンをヒンジの外に置く', (t) async {
    final a = Player(id: 'a', name: 'Aoi', initialOrder: 0);
    final b = Player(id: 'b', name: 'Kei', initialOrder: 1);
    final match = MolkkyMatch(
      players: [a, b],
      limit: 2,
      type: MatchType.raceTo,
    );
    await start(t, GameScreen(match: match, appUserId: ''));
    final game = t.state(find.byType(GameScreen));
    await change(t, const Size(768, 1024));
    expect(t.getCenter(find.text('12').last).dy, greaterThan(512));
    await change(t, const Size(1024, 768));
    expect(t.getCenter(find.text('12').last).dx, greaterThan(512));
    await change(t, const Size(800, 720), book);
    expect(t.getRect(find.text('8').last).left, greaterThan(384));
    await t.tap(find.text('8').last);
    await t.pump();
    expect(a.currentScore, 8);
    await change(t, const Size(720, 800), desk);
    expect(t.getRect(find.text('12').last).top, greaterThan(340));
    await t.tap(find.text('12').last);
    await t.pump();
    expect(b.currentScore, 12);
    for (final size in const [
      Size(466, 678),
      Size(951, 669),
      Size(669, 951),
      Size(678, 466),
      Size(411, 797),
      Size(797, 411),
      Size(360, 640),
      Size(320, 568),
    ]) {
      await change(t, size);
      expect(t.state(find.byType(GameScreen)), same(game));
      expect(a.currentScore, 8);
      expect(b.currentScore, 12);
    }
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump();
  });
}
