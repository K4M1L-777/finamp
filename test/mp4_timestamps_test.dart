import 'dart:io';
import 'dart:typed_data';

import 'package:finamp/services/external_artwork/mp4_timestamps.dart';
import 'package:flutter_test/flutter_test.dart';

List<int> uint32(int value) => (ByteData(4)..setUint32(0, value)).buffer.asUint8List();

List<int> box(String type, List<int> body) => [...uint32(8 + body.length), ...type.codeUnits, ...body];

List<int> fragment(int decodeTime) => box(
  'moof',
  box('traf', [
    ...box('tfhd', [...uint32(0), ...uint32(1)]),
    ...box('tfdt', [...uint32(0), ...uint32(decodeTime)]),
  ]),
);

void main() {
  test('the first fragment moves to zero and the rest follow', () async {
    final directory = await Directory.systemTemp.createTemp('mp4');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/a.mp4');
    final media = box('mdat', [1, 2, 3]);
    await file.writeAsBytes([...fragment(10000), ...media, ...fragment(12000), ...media]);

    expect(await rebaseMp4Timestamps(file), isTrue);
    expect(await file.readAsBytes(), [...fragment(0), ...media, ...fragment(2000), ...media]);
    expect(await rebaseMp4Timestamps(file), isFalse);
  });
}
