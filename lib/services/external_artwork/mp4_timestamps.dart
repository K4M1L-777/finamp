/// Makes the timeline of a fragmented MP4 start at zero.
///
/// Fragments cut from an HLS stream can start later than zero (often at 10 s).
/// A player looping such a file holds still for that long before every round.
library;

import 'dart:io';
import 'dart:typed_data';

/// Rewrites, in place, the decode times of [file]. Returns true if anything
/// had to be changed. The size of the file stays the same.
Future<bool> rebaseMp4Timestamps(File file) async {
  // FileMode.append opens for reading and writing without truncating.
  final access = await file.open(mode: FileMode.append);
  try {
    final length = await access.length();
    // First time seen for each track, separately for "tfdt" and "sidx".
    final decodeStarts = <int, int>{};
    final indexStarts = <int, int>{};
    var changed = false;
    var position = 0;
    while (position + 8 <= length) {
      await access.setPosition(position);
      final header = ByteData.sublistView(await access.read(16));
      var size = header.getUint32(0);
      if (size == 1 && header.lengthInBytes == 16) size = header.getUint64(8);
      if (size == 0) size = length - position;
      if (size < 8 || position + size > length) break;
      final type = _type(header, 4);
      // Only these two are read into memory, never the media data.
      if (type == 'moof' || type == 'sidx') {
        await access.setPosition(position);
        final bytes = await access.read(size);
        final data = ByteData.sublistView(bytes);
        final patched = type == 'moof' ? _patchFragment(data, decodeStarts) : _patchIndex(data, indexStarts);
        if (patched) {
          await access.setPosition(position);
          await access.writeFrom(bytes);
          changed = true;
        }
      }
      position += size;
    }
    return changed;
  } finally {
    await access.close();
  }
}

String _type(ByteData data, int offset) =>
    String.fromCharCodes([for (var i = 0; i < 4; i++) data.getUint8(offset + i)]);

/// The boxes of type [wanted] directly inside the box occupying [start]..[end].
Iterable<(int, int)> _children(ByteData data, int start, int end, String wanted) sync* {
  var position = start + 8;
  while (position + 8 <= end) {
    final size = data.getUint32(position);
    if (size < 8 || position + size > end) return;
    if (_type(data, position + 4) == wanted) yield (position, position + size);
    position += size;
  }
}

/// Subtracts the first value seen for [track] from the number at [offset].
bool _shift(ByteData data, int offset, bool wide, int track, Map<int, int> starts) {
  final value = wide ? data.getUint64(offset) : data.getUint32(offset);
  final start = starts.putIfAbsent(track, () => value);
  if (start == 0 || value < start) return false;
  if (wide) {
    data.setUint64(offset, value - start);
  } else {
    data.setUint32(offset, value - start);
  }
  return true;
}

bool _patchFragment(ByteData data, Map<int, int> starts) {
  var changed = false;
  for (final (trafStart, trafEnd) in _children(data, 0, data.lengthInBytes, 'traf')) {
    final header = _children(data, trafStart, trafEnd, 'tfhd').firstOrNull;
    if (header == null) continue;
    final track = data.getUint32(header.$1 + 12);
    for (final (box, _) in _children(data, trafStart, trafEnd, 'tfdt')) {
      // size, type, version and flags, baseMediaDecodeTime
      if (_shift(data, box + 12, data.getUint8(box + 8) == 1, track, starts)) changed = true;
    }
  }
  return changed;
}

bool _patchIndex(ByteData data, Map<int, int> starts) {
  // size, type, version and flags, reference_ID, timescale, earliest_presentation_time
  return _shift(data, 20, data.getUint8(8) == 1, data.getUint32(12), starts);
}
