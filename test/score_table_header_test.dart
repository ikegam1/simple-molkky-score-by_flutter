// 試合中のスコア表のテスト。
//
// **守りたいのは「選手名の見出しが残る」ことと「列がずれない」こと。**
// 見出しと中身を別の DataTable に分けたので (ユーザ要望 2026-11-30)、
// 列幅が食い違うと名前と数字が別の列を指す。これは目で見ないと
// 気付きにくいので、実際に描いて x 座標で確かめる。
import 'package:firebase_core/firebase_core.dart';
// テスト用の公開入口 (codex 指摘 2026-11-30: src/ を直接読まなくてよい)。
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_molkky_score/main.dart';
import 'package:simple_molkky_score/models/game_models.dart';

MolkkyMatch buildMatch({required int turns}) {
  final players = [
    Player(id: 'p1', name: 'りお', initialOrder: 0),
    Player(id: 'p2', name: 'マスラオ', initialOrder: 1),
  ];
  for (var i = 0; i < turns; i++) {
    for (final p in players) {
      p.scoreHistory.add((i % 12) + 1);
    }
  }
  return MolkkyMatch(players: players, limit: 1, type: MatchType.fixedSets);
}

Future<void> pumpGame(
  WidgetTester tester, {
  required int turns,
  Size size = const Size(390, 844),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: GameScreen(
        match: buildMatch(turns: turns),
        appUserId: 'u1',
        // 表に出る行数は **画面が持つターン数**で決まる (scoreHistory の
        // 長さではない)。中断から再開した形にして進めておく。
        resumeProgress: <String, dynamic>{
          'currentTurnInSet': turns,
          'currentPlayerIndex': 0,
          'isSetFinished': false,
        },
      ),
    ),
  );
  await tester.pump();
}

void main() {
  // GameScreen は LiveMatchService (Firestore) を持つので、Firebase が
  // 初期化されていないと組み立てられない。**描画を見たいだけ**なので、
  // core だけ差し替えて黙らせる。
  TestWidgetsFlutterBinding.ensureInitialized();
  setupFirebaseCoreMocks();
  setUpAll(() async {
    await Firebase.initializeApp();
  });

  testWidgets('**見出しの表と中身の表が別々にある**', (tester) async {
    await pumpGame(tester, turns: 3);
    // 見出しだけの表 (行なし) と中身だけの表 (見出し高さ 0) の 2 枚。
    final tables = tester.widgetList<DataTable>(find.byType(DataTable));
    expect(tables.length, 2, reason: 'スコア表が 2 枚になっていない');
    expect(tables.first.rows, isEmpty, reason: '1 枚目は見出しだけのはず');
    expect(tables.last.headingRowHeight, 0, reason: '2 枚目の見出しは隠すはず');
  });

  testWidgets('**列が揃っている** (見出しと中身の x 座標が一致)', (tester) async {
    await pumpGame(tester, turns: 3);
    final tables =
        tester.widgetList<DataTable>(find.byType(DataTable)).toList();
    expect(tables.length, 2);

    final headerBox = tester.renderObject<RenderBox>(
      find.byWidget(tables.first),
    );
    final bodyBox = tester.renderObject<RenderBox>(find.byWidget(tables.last));
    expect(
      bodyBox.size.width,
      closeTo(headerBox.size.width, 1.0),
      reason: '見出しと中身で表の幅が違う (列がずれる)',
    );
    expect(
      bodyBox.localToGlobal(Offset.zero).dx,
      closeTo(headerBox.localToGlobal(Offset.zero).dx, 0.5),
      reason: '見出しと中身の左端がずれている',
    );
  });

  testWidgets('**縦に長くても見出しは消えない** (中身だけがスクロールする)', (tester) async {
    await pumpGame(tester, turns: 40);
    // 見出しの表は縦スクロールの外に居る。
    final headerTable =
        tester.widgetList<DataTable>(find.byType(DataTable)).first;
    final scrollables = find.ancestor(
      of: find.byWidget(headerTable),
      matching: find.byType(SingleChildScrollView),
    );
    for (final sv in tester.widgetList<SingleChildScrollView>(scrollables)) {
      expect(
        sv.scrollDirection,
        Axis.horizontal,
        reason: '見出しが縦スクロールの中に入っている (スクロールで消える)',
      );
    }
  });

  testWidgets('**中身は縦にスクロールできる**', (tester) async {
    await pumpGame(tester, turns: 40);
    final bodyTable = tester.widgetList<DataTable>(find.byType(DataTable)).last;
    final vertical =
        find
            .ancestor(
              of: find.byWidget(bodyTable),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is SingleChildScrollView &&
                    w.scrollDirection == Axis.vertical,
              ),
            )
            .evaluate();
    expect(vertical, isNotEmpty, reason: '中身が縦スクロールに入っていない');

    // **画面に見えている所からドラッグする。** 表は viewport より
    // ずっと背が高いので、表の中心を掴もうとすると画面の外になる。
    final before = tester.getTopLeft(find.byWidget(bodyTable)).dy;
    await tester.dragFrom(
      Offset(tester.getCenter(find.byWidget(bodyTable)).dx, before + 40),
      const Offset(0, -200),
    );
    await tester.pump();
    final after = tester.getTopLeft(find.byWidget(bodyTable)).dy;
    expect(after, lessThan(before), reason: 'ドラッグしても動かない');
  });

  testWidgets('**全ターンぶんの行が作られる** (スクロールすれば全部見られる)', (tester) async {
    await pumpGame(tester, turns: 25);
    final bodyTable = tester.widgetList<DataTable>(find.byType(DataTable)).last;
    expect(bodyTable.rows.length, 25);
  });

  testWidgets('**最新のターンが一番上** (今のターンを見るのにスクロールが要らない)', (tester) async {
    await pumpGame(tester, turns: 25);
    final bodyTable = tester.widgetList<DataTable>(find.byType(DataTable)).last;
    // 1 列目はターン番号。**座標ではなく行の並びで見る** (得点にも
    // 同じ数字が出るので find.text では別のセルを掴む)。
    String turnOf(DataRow row) {
      final cell = row.cells.first.child as SizedBox;
      return ((cell.child as Center).child as Text).data!;
    }

    expect(turnOf(bodyTable.rows.first), '25');
    expect(turnOf(bodyTable.rows.last), '1');
  });
}
