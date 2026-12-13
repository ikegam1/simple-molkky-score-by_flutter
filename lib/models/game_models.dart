/// チームのメンバー 1 人。
///
/// **id を持つのが肝。** 並び順 (添字) で覚えると、セット間でチーム内の
/// 投げ順を変えた瞬間に、**過去の投擲が別人の成績になる**
/// (codex 指摘 2026-12-03)。記録は必ず id で持つ。
class TeamMember {
  final String id;
  final String name;

  const TeamMember({required this.id, required this.name});

  Map<String, dynamic> toJson() => <String, dynamic>{'id': id, 'name': name};

  factory TeamMember.fromJson(Map<String, dynamic> j) =>
      TeamMember(id: '${j['id']}', name: '${j['name']}');
}

class Player {
  final String id;
  final String name;
  final int initialOrder;
  int currentScore = 0;
  int consecutiveMisses = 0;
  bool isDisqualified = false;
  int setsWon = 0;
  List<int> scoreHistory = [];
  List<int> scoreSnapshot = []; // 各投擲前の currentScore を記録（アンドゥ用）
  // 各投擲前の consecutiveMisses を記録 (アンドゥ用)。
  // scoreSnapshot と 1:1 対応。undo 時にこれを pop することで、
  // 「非ミス投擲 → undo」の際も miss count を投擲前の状態に戻せる。
  // (元は last==0 のときだけ consecutiveMisses-- していたが、
  //  非ミス投擲を undo すると processThrow で miss=0 にリセットされた値が
  //  戻せず、直後にミスを入れても 3-miss 失格が発火しなかった。)
  List<int> missSnapshot = [];
  List<int> matchScoreHistory = [];
  List<int> setFinalScores = [];

  /// チームのメンバー。**空なら個人戦**。
  ///
  /// チーム戦では、この Player が「チーム」そのものになる。
  /// 得点・バースト・3 連続ミス失格・セット勝利は**すべてチーム単位**
  /// (公式ルール。ユーザ確認 2026-12-03) なので、**得点まわりのロジックは
  /// 個人戦と完全に同じものが使える**。個人は「今回それを投げる人」でしかない。
  List<TeamMember> members = [];

  /// 次に投げる人の位置 (members の添字)。
  List<TeamMember> get _m => members;
  int throwerIndex = 0;

  /// 投擲ごとの「投げる前の throwerIndex」。undo 用。
  /// scoreSnapshot / missSnapshot と 1:1 で動く。
  List<int> throwerSnapshot = [];

  Player({required this.id, required this.name, required this.initialOrder});

  bool get isTeam => _m.isNotEmpty;

  /// 画面に出す名前。
  ///
  /// チームは**付けた名前** (既定は「チーム1」)。開始前のダイアログで
  /// 変えられる (ユーザ要望 2026-12-03)。
  String get displayName => name;

  /// メンバーを `/` でつないだ名前。`たけうち/たけし/マスラオ`。
  ///
  /// **投げる人を示すところと、得点の短縮表示はこちらを使う。**
  /// チーム名に替えると、
  /// - スコア表のヘッダ: 誰が投げるか分からなくなる
  /// - 短縮表示: 既定名のままだと全チーム「チ」になり「チ9 - チ6」に戻る
  ///   (ユーザ指摘 2026-12-03)
  String get membersLabel => isTeam ? _m.map((e) => e.name).join('/') : name;

  /// 次に投げる人。個人戦なら null。
  TeamMember? get currentThrower =>
      isTeam ? _m[throwerIndex % _m.length] : null;

  /// 投げる直前に呼ぶ。**取り消しのための控えを 3 本まとめて積む。**
  ///
  /// 以前は得点とミス数を別々に積んでいて、片方を足し忘れる事故があった。
  /// 投擲者も足したので、**積む場所を 1 か所にまとめた**
  /// (codex 指摘 2026-12-03: 投擲処理は 37 点ルールや 100 均など
  /// 複数の経路があり、末尾に足すだけでは漏れる)。
  void beginThrow() {
    scoreSnapshot.add(currentScore);
    missSnapshot.add(consecutiveMisses);
    throwerSnapshot.add(throwerIndex);
  }

  /// 投げ終わりに呼ぶ。得点を記録して、**次の人に回す**。
  void endThrow(int points) {
    scoreHistory.add(points);
    if (isTeam) throwerIndex = (throwerIndex + 1) % _m.length;
  }

  /// 直前の投擲を取り消したときに、投擲者の位置を戻す。
  ///
  /// **得点とミス数の巻き戻しは呼び元が持っている** (経路ごとに作法が
  /// 違うため)。ここは投擲者だけを戻す。
  void undoThrowerStep() {
    if (throwerSnapshot.isNotEmpty) {
      throwerIndex = throwerSnapshot.removeLast();
    } else if (isTeam) {
      // 控えが無い = 想定外。**推測で動かさない。**
      throwerIndex = 0;
    }
  }

  int get totalMatchScore => setFinalScores.fold(0, (a, b) => a + b);
  int get totalMatchThrows => matchScoreHistory.length;

  void resetForNewSet() {
    currentScore = 0;
    consecutiveMisses = 0;
    isDisqualified = false;
    scoreHistory = [];
    scoreSnapshot = [];
    missSnapshot = [];
    // チーム内の投げ順は**セットごとに先頭へ戻す** (ユーザ決定 2026-12-03)。
    throwerIndex = 0;
    throwerSnapshot = [];
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'initialOrder': initialOrder,
    'currentScore': currentScore,
    'consecutiveMisses': consecutiveMisses,
    'isDisqualified': isDisqualified,
    'setsWon': setsWon,
    'scoreHistory': scoreHistory,
    'scoreSnapshot': scoreSnapshot,
    'missSnapshot': missSnapshot,
    'matchScoreHistory': matchScoreHistory,
    'members': members.map((e) => e.toJson()).toList(),
    'throwerIndex': throwerIndex,
    'throwerSnapshot': throwerSnapshot,
    'setFinalScores': setFinalScores,
  };

  factory Player.fromJson(Map<String, dynamic> j) {
    final p = Player(
      id: j['id'] as String,
      name: j['name'] as String,
      initialOrder: (j['initialOrder'] as num).toInt(),
    );
    p.currentScore = (j['currentScore'] as num?)?.toInt() ?? 0;
    p.consecutiveMisses = (j['consecutiveMisses'] as num?)?.toInt() ?? 0;
    p.isDisqualified = j['isDisqualified'] as bool? ?? false;
    p.setsWon = (j['setsWon'] as num?)?.toInt() ?? 0;
    p.scoreHistory = List<int>.from((j['scoreHistory'] as List?) ?? const []);
    p.scoreSnapshot = List<int>.from((j['scoreSnapshot'] as List?) ?? const []);
    // missSnapshot は 0.6.32 以前のスナップショットには含まれないので空 fallback。
    p.missSnapshot = List<int>.from((j['missSnapshot'] as List?) ?? const []);
    p.matchScoreHistory = List<int>.from(
      (j['matchScoreHistory'] as List?) ?? const [],
    );
    p.setFinalScores = List<int>.from(
      (j['setFinalScores'] as List?) ?? const [],
    );
    // **古いデータには members が無い。** 無ければ個人戦として読む
    // (チーム戦を入れる前のスナップショットや戦績がそのまま開ける)。
    p.members =
        ((j['members'] as List?) ?? const [])
            .map(
              (e) => TeamMember.fromJson(Map<String, dynamic>.from(e as Map)),
            )
            .toList();
    p.throwerIndex = (j['throwerIndex'] as num?)?.toInt() ?? 0;
    p.throwerSnapshot = List<int>.from(
      (j['throwerSnapshot'] as List?) ?? const [],
    );
    return p;
  }
}

class TurnRecord {
  final int turnNumber;
  final Map<String, int> scores;
  final Set<String> systemCalculatedPlayerIds;
  // 0=通常 / 1=◯囲み（単品狙い成功） / 2=□囲み（本数ガシャ成功）
  final Map<String, int> scoreAnnotations;

  /// このターンに**実際に投げた人**。`チーム id → メンバー id`。
  ///
  /// **個人別の成績はここからしか作れない。** Player.scoreHistory は
  /// `resetForNewSet()` で消えるので、セットを越える記録は SetRecord 側に
  /// 残すしかない (codex 指摘 2026-12-03)。
  ///
  /// 個人戦では空。チームでも、システムが埋めた得点には入れない。
  final Map<String, String> throwerIds;

  TurnRecord(
    this.turnNumber,
    this.scores, {
    Set<String>? systemCalculated,
    Map<String, int>? scoreAnnotations,
    Map<String, String>? throwerIds,
  }) : systemCalculatedPlayerIds = systemCalculated ?? {},
       scoreAnnotations = scoreAnnotations ?? {},
       throwerIds = throwerIds ?? {};
  Map<String, dynamic> toJson() => <String, dynamic>{
    'turnNumber': turnNumber,
    'scores': scores,
    'systemCalculatedPlayerIds': systemCalculatedPlayerIds.toList(),
    'scoreAnnotations': scoreAnnotations,
    'throwerIds': throwerIds,
  };

  factory TurnRecord.fromJson(Map<String, dynamic> j) => TurnRecord(
    (j['turnNumber'] as num).toInt(),
    Map<String, int>.from(
      (j['scores'] as Map).map((k, v) => MapEntry('$k', (v as num).toInt())),
    ),
    systemCalculated: Set<String>.from(
      (j['systemCalculatedPlayerIds'] as List?)?.map((e) => '$e') ?? const [],
    ),
    scoreAnnotations: Map<String, int>.from(
      (j['scoreAnnotations'] as Map?)?.map(
            (k, v) => MapEntry('$k', (v as num).toInt()),
          ) ??
          const {},
    ),
    // 古い記録には無い。**無いものを推測で埋めない** (誰が投げたか
    // 分からない投擲は、個人別の集計から外す)。
    throwerIds: Map<String, String>.from(
      (j['throwerIds'] as Map?)?.map((k, v) => MapEntry('$k', '$v')) ??
          const <String, String>{},
    ),
  );
}

class SetRecord {
  final int setNumber;
  final List<TurnRecord> turns = [];
  final Map<String, int> finalCumulativeScores = {};
  final List<String> playerOrder; // このセットの実際の投擲順
  final String starterPlayerId;
  SetRecord(this.setNumber, this.starterPlayerId, this.playerOrder);

  bool get hasContent => turns.isNotEmpty || finalCumulativeScores.isNotEmpty;
  Map<String, dynamic> toJson() => <String, dynamic>{
    'setNumber': setNumber,
    'starterPlayerId': starterPlayerId,
    'playerOrder': playerOrder,
    'turns': turns.map((t) => t.toJson()).toList(),
    'finalCumulativeScores': finalCumulativeScores,
  };

  factory SetRecord.fromJson(Map<String, dynamic> j) {
    final rec = SetRecord(
      (j['setNumber'] as num).toInt(),
      j['starterPlayerId'] as String,
      List<String>.from((j['playerOrder'] as List).map((e) => '$e')),
    );
    for (final t in (j['turns'] as List? ?? const [])) {
      rec.turns.add(TurnRecord.fromJson(Map<String, dynamic>.from(t as Map)));
    }
    rec.finalCumulativeScores.addAll(
      Map<String, int>.from(
        (j['finalCumulativeScores'] as Map?)?.map(
              (k, v) => MapEntry('$k', (v as num).toInt()),
            ) ??
            const {},
      ),
    );
    return rec;
  }
}

enum MatchType { raceTo, fixedSets, self5Turn, self6Turn, hyakin, threeGame }

class MolkkyMatch {
  List<Player> players;
  final int targetScore = 50;
  final int burstResetScore = 25;
  final int maxMisses = 3;

  /// セット数 / 先取数。
  ///
  /// **final ではない。** セット間に「2 先 → 3 先」「10 番 → 12 番」と
  /// 増やせるようにしたため (ユーザ要望 2026-09-19)。増やすのは
  /// [extendLimit] からだけで、減らすことはできない。
  int limit;
  final MatchType type;
  final int? turnLimitPerSet;
  final int? matchTimeLimitSeconds;
  int currentSetIndex = 1;

  /// **final ではない。** 中断した試合を再開するとき、保存時の値に戻すため
  /// (試合の識別や経過時間の基準になるので、再開で作り直すとずれる)。
  DateTime startTime;

  List<SetRecord> completedSets = [];
  SetRecord currentSetRecord;
  int consecutiveSuccesses = 0; // for self5Turn mode

  /// 子機 (別のスマホ) から入った入力の数。
  ///
  /// 利用状況の統計で「子機を使ったか」を見るため (ユーザ要望
  /// 2026-12-14)。**null は「数えていない」** (この項目を持たない古い版で
  /// 始めて再開した試合)。0 (使っていない) と混ぜない。
  int? remoteInputs = 0;

  MolkkyMatch({
    required this.players,
    required this.limit,
    required this.type,
    this.turnLimitPerSet,
    this.matchTimeLimitSeconds,
  }) : startTime = DateTime.now(),
       currentSetRecord = SetRecord(
         1,
         players.first.id,
         players.map((p) => p.id).toList(),
       );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'players': players.map((p) => p.toJson()).toList(),
    'limit': limit,
    'type': type.name,
    'turnLimitPerSet': turnLimitPerSet,
    'matchTimeLimitSeconds': matchTimeLimitSeconds,
    'currentSetIndex': currentSetIndex,
    'startTime': startTime.toIso8601String(),
    'completedSets': completedSets.map((s) => s.toJson()).toList(),
    'currentSetRecord': currentSetRecord.toJson(),
    'consecutiveSuccesses': consecutiveSuccesses,
    'remoteInputs': remoteInputs,
  };

  factory MolkkyMatch.fromJson(Map<String, dynamic> j) {
    final players =
        (j['players'] as List)
            .map((p) => Player.fromJson(Map<String, dynamic>.from(p as Map)))
            .toList();
    final match = MolkkyMatch(
      players: players,
      limit: (j['limit'] as num).toInt(),
      type: MatchType.values.firstWhere(
        (t) => t.name == j['type'],
        orElse: () => MatchType.raceTo,
      ),
      turnLimitPerSet: (j['turnLimitPerSet'] as num?)?.toInt(),
      matchTimeLimitSeconds: (j['matchTimeLimitSeconds'] as num?)?.toInt(),
    );
    match.currentSetIndex = (j['currentSetIndex'] as num?)?.toInt() ?? 1;
    final startIso = j['startTime'] as String?;
    if (startIso != null) {
      match.startTime = DateTime.parse(startIso);
    }
    match.completedSets =
        ((j['completedSets'] as List?) ?? const [])
            .map((e) => SetRecord.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
    if (j['currentSetRecord'] != null) {
      match.currentSetRecord = SetRecord.fromJson(
        Map<String, dynamic>.from(j['currentSetRecord'] as Map),
      );
    }
    match.consecutiveSuccesses =
        (j['consecutiveSuccesses'] as num?)?.toInt() ?? 0;
    // 無ければ null (古い版で始めた試合。数えていない)。
    match.remoteInputs = (j['remoteInputs'] as num?)?.toInt();
    return match;
  }

  /// 子機からの入力を 1 つ数える (数えていない試合では何もしない)。
  void countRemoteInput() {
    final n = remoteInputs;
    if (n != null) remoteInputs = n + 1;
  }

  bool get _isCurrentSetAlreadyFinalized =>
      completedSets.any((s) => s.setNumber == currentSetRecord.setNumber);

  void finalizeCurrentSetIfNeeded() {
    if (_isCurrentSetAlreadyFinalized) return;

    for (var p in players) {
      currentSetRecord.finalCumulativeScores[p.id] = p.currentScore;
      p.setFinalScores.add(p.currentScore);
    }
    completedSets.add(currentSetRecord);
  }

  bool get isMatchOver {
    if (type == MatchType.self5Turn || type == MatchType.self6Turn)
      return false; // managed explicitly in GameScreen
    if (type == MatchType.hyakin) return completedSets.length >= 2;
    if (type == MatchType.threeGame) return completedSets.length >= 3;
    // 修正: completedSets.length で判定することで、指定セット数が「完了」するまで終わらないようにする
    if (type == MatchType.fixedSets) return completedSets.length >= limit;
    for (var p in players) {
      if (p.setsWon >= limit) {
        if (limit == 11) return matchWinner != null;
        return true;
      }
    }
    return false;
  }

  /// 3番: 合計点1位が複数いる場合（共同優勝）は draw として扱う
  bool get isThreeGameCoWin =>
      type == MatchType.threeGame &&
      completedSets.length >= 3 &&
      threeGameTopScorers.length > 1;

  /// 3番の合計点最高プレイヤー全員を返す（共同優勝判定用）
  List<Player> get threeGameTopScorers {
    if (type != MatchType.threeGame || completedSets.length < 3) return [];
    final maxScore = players
        .map((p) => p.totalMatchScore)
        .reduce((a, b) => a > b ? a : b);
    return players.where((p) => p.totalMatchScore == maxScore).toList();
  }

  /// 2番・10番の fixedSets で、全セット完了後にセット数・合計点数が同じ場合は引き分け
  bool get isMatchDraw {
    if (type == MatchType.threeGame) return isThreeGameCoWin;
    if (type != MatchType.fixedSets) return false;
    if (limit != 2 && limit != 10) return false;
    if (completedSets.length < limit) return false;
    if (players.length < 2) return false;
    final sorted = List<Player>.from(players)..sort((a, b) {
      final sc = b.setsWon.compareTo(a.setsWon);
      if (sc != 0) return sc;
      return b.totalMatchScore.compareTo(a.totalMatchScore);
    });
    return sorted[0].setsWon == sorted[1].setsWon &&
        sorted[0].totalMatchScore == sorted[1].totalMatchScore;
  }

  Player? get matchWinner {
    // 3番: 合計点で順位付け（共同優勝の場合は initialOrder 最小を代表として返す）
    if (type == MatchType.threeGame) {
      if (completedSets.length < 3) return null;
      if (isThreeGameCoWin)
        return null; // 共同優勝は matchWinner = null（draw ダイアログで表示）
      final sorted = List<Player>.from(players)..sort((a, b) {
        if (b.totalMatchScore != a.totalMatchScore)
          return b.totalMatchScore.compareTo(a.totalMatchScore);
        return a.initialOrder.compareTo(b.initialOrder);
      });
      return sorted.first;
    }
    if (type == MatchType.hyakin) {
      if (completedSets.length < 2) return null;
      final sorted = List<Player>.from(players);
      sorted.sort((a, b) {
        if (b.totalMatchScore != a.totalMatchScore)
          return b.totalMatchScore.compareTo(a.totalMatchScore);
        return a.totalMatchThrows.compareTo(b.totalMatchThrows);
      });
      return sorted.first;
    }
    if (type == MatchType.fixedSets) {
      // マッチが終わっていない（全セット完了していない）場合は勝者を決めない
      if (completedSets.length < limit) return null;
      // 引き分け判定（2番・10番のみ）
      if (isMatchDraw) return null;
      final sorted = List<Player>.from(players);
      sorted.sort((a, b) {
        if (b.setsWon != a.setsWon) return b.setsWon.compareTo(a.setsWon);
        if (b.totalMatchScore != a.totalMatchScore)
          return b.totalMatchScore.compareTo(a.totalMatchScore);
        return a.totalMatchThrows.compareTo(b.totalMatchThrows);
      });
      return sorted.first;
    } else {
      for (var p in players) {
        if (p.setsWon >= limit) {
          if (limit == 11) {
            int secondMax = 0;
            for (var other in players)
              if (other != p && other.setsWon > secondMax)
                secondMax = other.setsWon;
            if (p.setsWon >= 10 && secondMax >= 10) {
              if (p.setsWon - secondMax >= 2) return p;
              return null;
            }
          }
          return p;
        }
      }
    }
    return null;
  }

  /// 次のセットの投げ順を計算して返す。**[players] は変更しない。**
  ///
  /// 順序は [limit] に依存する (raceTo の最終セット付近は合計点順、
  /// 2 番の 2 セット目は逆順)。セット間に limit を変えられるようにしたため、
  /// 「この limit ならどういう順序になるか」を副作用なしに求められる必要が
  /// ある。ダイアログでのプレビューにも使う。
  ///
  /// [forLimit] を渡すと、その値で計算する (既定は現在の [limit])。
  List<Player> nextSetOrder({int? forLimit}) {
    final effectiveLimit = forLimit ?? limit;
    final nextIndex = currentSetIndex + 1;
    final ordered = List<Player>.from(players);

    bool shouldSortByScore = false;
    // 11先はデュース後も投げ順を変えない（合計点による並び替えなし）
    if (type == MatchType.raceTo && effectiveLimit != 11) {
      final decidingSetThreshold = (players.length * (effectiveLimit - 1)) + 1;
      if (nextIndex >= decidingSetThreshold) shouldSortByScore = true;
    }

    if (shouldSortByScore) {
      ordered.sort((a, b) {
        if (b.totalMatchScore != a.totalMatchScore) {
          return b.totalMatchScore.compareTo(a.totalMatchScore);
        }
        if (a.totalMatchThrows != b.totalMatchThrows) {
          return a.totalMatchThrows.compareTo(b.totalMatchThrows);
        }
        return a.initialOrder.compareTo(b.initialOrder);
      });
      return ordered;
    }
    if ((type == MatchType.fixedSets &&
            effectiveLimit == 2 &&
            nextIndex == 2) ||
        (type == MatchType.hyakin && nextIndex == 2)) {
      return ordered.reversed.toList();
    }
    if (ordered.length > 1) {
      final first = ordered.removeAt(0);
      ordered.add(first);
    }
    return ordered;
  }

  /// セット数 / 先取数を増やす。**減らすことはできない。**
  ///
  /// セット間に「2 先 → 3 先」「10 番 → 12 番」と延長するためのもの
  /// (ユーザ要望 2026-09-19)。対象は raceTo / fixedSets のみ。百均や
  /// セルフ練習はセット数の概念が違うので受け付けない。
  bool extendLimit(int newLimit) {
    if (type != MatchType.raceTo && type != MatchType.fixedSets) return false;
    if (newLimit <= limit) return false;
    limit = newLimit;
    return true;
  }

  // 次のセットの準備 (基本ロジック)
  void prepareNextSet({bool manualOrder = false}) {
    // 現在のセットの結果を記録（重複追加防止）
    finalizeCurrentSetIfNeeded();

    // マッチがここで終了判定になる場合は、新しいセットレコードを作らない
    if (isMatchOver) return;

    int nextIndex = currentSetIndex + 1;

    if (!manualOrder) {
      players = nextSetOrder();
    }

    currentSetIndex = nextIndex;
    currentSetRecord = SetRecord(
      currentSetIndex,
      players.first.id,
      players.map((p) => p.id).toList(),
    );
    for (var p in players) p.resetForNewSet();
  }

  // 手動で調整した順序を適用する
  void applyManualOrder(List<Player> newOrder) {
    players = List.from(newOrder);
    // prepareNextSet で作成された currentSetRecord を新しい順序で更新
    currentSetRecord = SetRecord(
      currentSetIndex,
      players.first.id,
      players.map((p) => p.id).toList(),
    );
  }
}
