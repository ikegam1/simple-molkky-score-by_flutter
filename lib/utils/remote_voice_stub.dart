import 'remote_voice_api.dart';

/// アプリ版では使えない ([RemoteVoice] の Web 版を参照)。
class RemoteVoice implements RemoteVoiceApi {
  RemoteVoice();

  @override
  bool get supported => false;

  @override
  void prepare() {}

  @override
  Future<Map<String, dynamic>> start({
    required String modelUrl,
    required List<String> grammar,
  }) async => <String, dynamic>{'ok': false, 'error': 'unsupported'};

  @override
  void stop() {}

  @override
  Map<String, dynamic> status({int sinceSeq = 0}) => <String, dynamic>{
    'supported': false,
    'running': false,
    'status': 'unsupported',
  };
}
