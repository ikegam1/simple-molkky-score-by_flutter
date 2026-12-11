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
  }) async {
    final token = generateRemoteToken();
    await _doc(token).set(<String, dynamic>{
      'liveId': liveId,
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
  });

  final String liveId;
  final bool enabled;
  final DateTime? expiresAt;

  /// 親機が最後に処理した入力の ID と、入れたか (true) 捨てたか (false)。
  final String? lastCommandId;
  final bool? lastCommandApplied;

  bool get isExpired =>
      expiresAt != null && expiresAt!.isBefore(DateTime.now());
}
