import 'package:cloud_firestore/cloud_firestore.dart';

import '../logic/remote_input.dart';

/// 別のスマホ (子機) からの点数入力の受け渡し。
///
/// - `remoteInputs/{token}`: 入力用 URL の合言葉ごとの文書。
///   どの試合 (liveId) の入力か・受け付けるか (enabled)・持ち主。
/// - `remoteInputs/{token}/commands/{id}`: 子機が押したボタン 1 件ずつ。
///   親機が読んで処理し、消す。
///
/// 読み書きできる範囲は firestore.rules (easy-molkky-live リポジトリで
/// 一元管理) で決めている。子機は commands を**作るだけ**で、読めない。
class RemoteInputService {
  RemoteInputService({FirebaseFirestore? firestore})
    : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;
  static const _collection = 'remoteInputs';

  DocumentReference<Map<String, dynamic>> _doc(String token) =>
      _firestore.collection(_collection).doc(token);

  CollectionReference<Map<String, dynamic>> _commands(String token) =>
      _doc(token).collection('commands');

  /// 合言葉を作って登録する (親機)。
  Future<String> issueToken({
    required String liveId,
    required String ownerUid,
    required DateTime expiresAt,
    required String session,
  }) async {
    final token = generateRemoteToken();
    await _doc(token).set(<String, dynamic>{
      'liveId': liveId,
      'session': session,
      'ownerUid': ownerUid,
      'enabled': true,
      'createdAt': FieldValue.serverTimestamp(),
      'expiresAt': Timestamp.fromDate(expiresAt),
    });
    return token;
  }

  /// 受け付けのオン/オフ (親機)。
  Future<void> setEnabled(String token, bool enabled) =>
      _doc(token).update(<String, dynamic>{'enabled': enabled});

  /// 試合画面を離れた (親機)。受け付けを止め、「次の試合を待っている」
  /// ことを子機に知らせる。[kRemoteReuseWindow] 内に次の試合が始まれば
  /// [reattach] で付け替える。
  Future<void> release(String token) => _doc(token).update(<String, dynamic>{
    'enabled': false,
    'idle': true,
    'idleSince': FieldValue.serverTimestamp(),
  });

  /// 同じ入力用 URL を次の試合 ([liveId]) に付け替えて、受け付けを再開する
  /// (親機)。子機は liveId の変化を見て、新しい試合を表示する。
  /// [session] は新しい受け付けの回。前の回に押された入力を親機が弾く。
  Future<void> reattach(
    String token,
    String liveId, {
    required String session,
    bool enabled = true,
  }) => _doc(token).update(<String, dynamic>{
    'liveId': liveId,
    'session': session,
    'enabled': enabled,
    'idle': false,
  });

  /// 前の試合のときに届いて残っている入力を、入れずに消す (親機)。
  /// 付け替えの直後に呼ぶ。
  Future<void> clearCommands(String token) async {
    final q = await _commands(token).get();
    for (final d in q.docs) {
      await d.reference.delete();
    }
  }

  /// 届いた入力を古い順に流す (親機)。
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> watchCommands(
    String token,
  ) {
    return _commands(token).orderBy('createdAt').snapshots().map((q) => q.docs);
  }

  /// 処理した入力を消す (親機)。
  Future<void> deleteCommand(String token, String id) =>
      _commands(token).doc(id).delete();

  /// 入力を入れたか捨てたかを子機に返す (親機)。
  ///
  /// 子機は入力を読めない (ルールで持ち主だけ) ので、合言葉の文書に
  /// 最後に処理した入力の ID と結果を書く。子機は自分の ID と比べる。
  /// **親機の状態が変わったことだけで「入った」と言わない** ため
  /// (親機で手入力しても状態は変わる。codex 指摘 2026-12-11)。
  Future<void> ack(String token, String commandId, {required bool applied}) =>
      _doc(token).update(<String, dynamic>{
        'lastCommandId': commandId,
        'lastCommandApplied': applied,
      });

  /// 合言葉の中身を見る (子機)。無ければ null。
  Stream<RemoteTokenInfo?> watchToken(String token) {
    return _doc(token).snapshots().map((snap) {
      final data = snap.data();
      if (!snap.exists || data == null) return null;
      final liveId = data['liveId'];
      if (liveId is! String) return null;
      return RemoteTokenInfo(
        liveId: liveId,
        enabled: (data['enabled'] as bool?) ?? false,
        expiresAt: (data['expiresAt'] as Timestamp?)?.toDate(),
        lastCommandId: data['lastCommandId'] as String?,
        lastCommandApplied: data['lastCommandApplied'] as bool?,
        idle: (data['idle'] as bool?) ?? false,
        session: data['session'] as String?,
        idleSince: (data['idleSince'] as Timestamp?)?.toDate(),
      );
    });
  }

  /// 入力の ID を先に作る (子機)。
  ///
  /// **書き込みの完了を待ってから ID を知るのでは遅い。** Web では最初の
  /// 書き込みの完了通知が数秒遅れることがあり、その間に親機の返事
  /// (lastCommandId) が先に届いて見落としていた (2026-12-11 の実機確認)。
  String newCommandId(String token) => _commands(token).doc().id;

  /// ボタンが押されたことを伝える (子機)。[id] は [newCommandId] で作ったもの。
  Future<void> sendCommand(String token, String id, RemoteCommand cmd) {
    return _commands(token).doc(id).set(<String, dynamic>{
      ...cmd.toMap(),
      // 並べ替えに使う。子機の時計はずれているかもしれないのでサーバの時刻。
      'createdAt': FieldValue.serverTimestamp(),
    });
  }
}

class RemoteTokenInfo {
  const RemoteTokenInfo({
    required this.liveId,
    required this.enabled,
    this.expiresAt,
    this.lastCommandId,
    this.lastCommandApplied,
    this.idle = false,
    this.idleSince,
    this.session,
  });

  final String liveId;
  final bool enabled;
  final DateTime? expiresAt;

  /// 親機が最後に処理した入力の ID と、入れたか (true) 捨てたか (false)。
  final String? lastCommandId;
  final bool? lastCommandApplied;

  /// 親機が試合画面を離れ、次の試合を待っている。
  final bool idle;

  /// 待ち始めた時刻 (サーバの時刻)。書き込みの直後は null のことがある。
  final DateTime? idleSince;

  /// 受け付けの回。親機が発行・付け替えのたびに変える。子機は押したときの
  /// 値を [RemoteCommand.expectedSession] に入れて送る。
  final String? session;

  /// 待ち始めてから [kRemoteReuseWindow] を過ぎた (もう付け替えられない)。
  bool idleExpired(DateTime now) =>
      idle &&
      idleSince != null &&
      now.difference(idleSince!) > kRemoteReuseWindow;

  bool get isExpired =>
      expiresAt != null && expiresAt!.isBefore(DateTime.now());
}
