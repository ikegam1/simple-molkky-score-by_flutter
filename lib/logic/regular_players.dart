// 「いつものプレイヤー」の名簿。
//
// **プレイヤー名の履歴とは別物。** 履歴は「打った名前を自動で覚えたもの」で、
// こちらは**自分で登録したいつもの顔ぶれ**。履歴は増え続けるが、こちらは
// 手で足したものだけが並ぶ (ユーザ要望 2026-12-07)。
//
// 画面から切り離してあるのは、**取り違えると名簿が消えるから**。
// 重複の扱いと並び順をテストで固定しておきたい。
library;

import 'player_name_history.dart' show normalizePlayerName;

/// SharedPreferences に保存するキー。値は名前の文字列リスト。
const String kRegularPlayersPrefsKey = 'regular_players_v1';

/// 1 人分の名前の長さの上限。プレイヤー名と同じ。
const int kRegularPlayerNameMaxLength = 20;

/// 保存されていた値を読む。
///
/// **空白だけの名前と重複は落とす。** 並びは入っていた順のまま
/// (登録した順に出したいので、並べ替えない)。
List<String> decodeRegularPlayers(List<String>? raw) {
  if (raw == null) return const <String>[];
  final out = <String>[];
  final seen = <String>{};
  for (final e in raw) {
    final name = e.trim();
    if (name.isEmpty) continue;
    if (!seen.add(normalizePlayerName(name))) continue;
    out.add(name);
  }
  return out;
}

/// 末尾に足す。
///
/// **同じ名前は足さない** (大文字小文字と前後の空白は無視)。既にあれば
/// そのまま返す。空白だけの名前も足さない。
List<String> addRegularPlayer(List<String> current, String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return current;
  final key = normalizePlayerName(trimmed);
  if (current.any((e) => normalizePlayerName(e) == key)) return current;
  return <String>[...current, trimmed];
}

/// 名前を変える。**並びは変えない** (その場で書き換える)。
///
/// 変えた先が既にあるなら何もしない (重複を作らない)。ただし
/// **大文字小文字だけの変更は通す** (`taro` → `Taro`)。
List<String> renameRegularPlayer(List<String> current, String from, String to) {
  final trimmed = to.trim();
  if (trimmed.isEmpty) return current;
  final fromKey = normalizePlayerName(from);
  final index = current.indexWhere((e) => normalizePlayerName(e) == fromKey);
  if (index < 0) return current;
  final toKey = normalizePlayerName(trimmed);
  if (toKey != fromKey && current.any((e) => normalizePlayerName(e) == toKey)) {
    return current;
  }
  final out = <String>[...current];
  out[index] = trimmed;
  return out;
}

/// 消す。無ければそのまま。
List<String> removeRegularPlayer(List<String> current, String name) {
  final key = normalizePlayerName(name);
  final out = current.where((e) => normalizePlayerName(e) != key).toList();
  return out.length == current.length ? current : out;
}

/// その名前が、もう試合に入っているか。
///
/// 入っている人のボタンは押せないようにする (二重に入れない)。
bool isAlreadyEntered(Iterable<String> enteredNames, String name) {
  final key = normalizePlayerName(name);
  return enteredNames.any((e) => normalizePlayerName(e) == key);
}
