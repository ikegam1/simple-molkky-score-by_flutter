import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// GameScreen は Firestore を持つので、ほかのテストと同じくソースで確かめる。
void main() {
  test('**100 均の 2 セット目でも投擲の印を記録する** (通常の分岐と同じ)', () {
    final src = File('lib/main.dart').readAsStringSync();
    final start = src.indexOf(
      '// === Hyakin Set 2 mode: custom throw processing',
    );
    final end = src.indexOf('// === End Hyakin Set 2 mode ===', start);
    expect(start, greaterThan(0));
    final hyakin = src.substring(start, end);
    final record = hyakin.indexOf(
      '_turnAnnotations[player.id] = _throwAnnotation',
    );
    final reset = hyakin.indexOf('_throwAnnotation = 0;');
    final save = hyakin.indexOf('scoreAnnotations: Map.from(_turnAnnotations)');
    expect(record, greaterThan(0), reason: '印を記録していない');
    expect(reset, greaterThan(record), reason: '記録したあと次の投擲のために戻す');
    expect(save, greaterThan(record), reason: 'ターンを保存する前に記録する');
    // 0 点 (ミス) には付けない。
    expect(hyakin, contains('_throwAnnotation != 0 && hyakinPoints != 0'));
  });
}
