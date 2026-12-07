// 「いつものプレイヤー」の名簿のテスト。
//
// **ここを取り違えると名簿が消える。** 手で登録したものなので、
// 履歴と違って失うと戻せない (ユーザ要望 2026-12-07)。
//
// 特に守りたいのは:
// ① 同じ名前を二重に持たないこと (大文字小文字・前後の空白は同じ扱い)
// ② 並びを勝手に変えないこと (登録した順に出す)
// ③ 名前を変えても並びが動かないこと
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_molkky_score/logic/regular_players.dart';

void main() {
  group('読み込み', () {
    test('空白だけの名前と重複は落とす', () {
      expect(
        decodeRegularPlayers(<String>['マスラオ', '  ', 'マスラオ', 'ホシノ']),
        <String>['マスラオ', 'ホシノ'],
      );
    });

    test('**並びは入っていた順のまま**', () {
      // 登録した順に出したいので、名前順に並べ替えない。
      expect(decodeRegularPlayers(<String>['ホシノ', 'あああ', 'マスラオ']), <String>[
        'ホシノ',
        'あああ',
        'マスラオ',
      ]);
    });

    test('前後の空白は落とす', () {
      expect(decodeRegularPlayers(<String>['  マスラオ ']), <String>['マスラオ']);
    });

    test('無ければ空', () {
      expect(decodeRegularPlayers(null), isEmpty);
    });
  });

  group('追加', () {
    test('末尾に足す', () {
      expect(addRegularPlayer(<String>['A'], 'B'), <String>['A', 'B']);
    });

    test('**同じ名前は足さない**', () {
      final before = <String>['マスラオ'];
      expect(addRegularPlayer(before, 'マスラオ'), same(before));
    });

    test('大文字小文字と空白の違いは同じ名前とみなす', () {
      final before = <String>['Taro'];
      expect(addRegularPlayer(before, ' taro '), same(before));
    });

    test('空白だけの名前は足さない', () {
      final before = <String>['A'];
      expect(addRegularPlayer(before, '   '), same(before));
    });
  });

  group('名前を変える', () {
    test('**並びは変わらない**', () {
      expect(renameRegularPlayer(<String>['A', 'B', 'C'], 'B', 'ビー'), <String>[
        'A',
        'ビー',
        'C',
      ]);
    });

    test('**変えた先が既にあるなら何もしない**', () {
      final before = <String>['A', 'B'];
      expect(renameRegularPlayer(before, 'A', 'B'), same(before));
    });

    test('大文字小文字だけの変更は通す', () {
      expect(renameRegularPlayer(<String>['taro'], 'taro', 'Taro'), <String>[
        'Taro',
      ]);
    });

    test('無い名前を変えようとしても何もしない', () {
      final before = <String>['A'];
      expect(renameRegularPlayer(before, 'X', 'Y'), same(before));
    });

    test('空白だけにはできない', () {
      final before = <String>['A'];
      expect(renameRegularPlayer(before, 'A', '  '), same(before));
    });
  });

  group('消す', () {
    test('消える', () {
      expect(removeRegularPlayer(<String>['A', 'B'], 'A'), <String>['B']);
    });

    test('無ければそのまま', () {
      final before = <String>['A'];
      expect(removeRegularPlayer(before, 'X'), same(before));
    });
  });

  group('もう入っているか', () {
    test('大文字小文字と空白を無視して見る', () {
      expect(isAlreadyEntered(<String>['Taro', 'Hanako'], ' taro '), isTrue);
      expect(isAlreadyEntered(<String>['Taro'], 'Jiro'), isFalse);
    });
  });
}
