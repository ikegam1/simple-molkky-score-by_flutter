/// 子機の音声入力の窓口 (テストで差し替えられるように分けてある)。
abstract class RemoteVoiceApi {
  /// この環境で使えるか (分からないうちは true)。
  bool get supported;

  /// スクリプトを読み込んでおく (ページを開いたときに呼ぶ)。
  void prepare();

  /// 聞き取りを始める。**タップの処理から同期的に呼ぶこと** (iOS)。
  Future<Map<String, dynamic>> start({
    required String modelUrl,
    required List<String> grammar,
  });

  void stop();

  /// 状態と、[sinceSeq] より新しい聞き取り。
  Map<String, dynamic> status({int sinceSeq = 0});
}
