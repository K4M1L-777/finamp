/// Pure parsing of Apple Music album pages and HLS playlists.
library;

import 'dart:convert';

final _serializedData = RegExp(r'''<script[^>]*id=["']serialized-server-data["'][^>]*>(.*?)</script>''', dotAll: true);
final _ambientVideo = RegExp(r'<amp-ambient-video\b[^>]*?\ssrc="([^"]+)"', dotAll: true);

bool _isAppleStream(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      uri.scheme == 'https' &&
      (uri.host.endsWith('.apple.com') || uri.host.endsWith('.mzstatic.com')) &&
      uri.path.endsWith('.m3u8');
}

void _collectStreams(Object? node, Set<String> out) {
  if (node is Map) {
    for (final value in node.values) {
      _collectStreams(value, out);
    }
  } else if (node is List) {
    for (final value in node) {
      _collectStreams(value, out);
    }
  } else if (node is String && _isAppleStream(node)) {
    out.add(node);
  }
}

/// Finds the album header object, so that streams belonging to other albums or
/// music videos listed further down the page are ignored.
void _collectHeaderStreams(Object? node, Set<String> out) {
  if (node is Map) {
    final id = node['id'];
    if (id is String && id.contains('album-detail-header')) {
      _collectStreams(node, out);
      return;
    }
    for (final value in node.values) {
      _collectHeaderStreams(value, out);
    }
  } else if (node is List) {
    for (final value in node) {
      _collectHeaderStreams(value, out);
    }
  }
}

/// Master playlist URLs of the animated artwork of the album shown on [html].
List<String> findMotionArtworkStreams(String html) {
  final found = <String>{};
  final data = _serializedData.firstMatch(html)?.group(1);
  if (data != null) {
    try {
      _collectHeaderStreams(jsonDecode(data), found);
    } on FormatException {
      // Fall through to the element below.
    }
  }
  for (final match in _ambientVideo.allMatches(html)) {
    final url = match.group(1)!.replaceAll('&amp;', '&');
    if (_isAppleStream(url)) found.add(url);
  }
  return found.toList();
}

class HlsVariant {
  const HlsVariant(this.uri, this.width, this.height, this.bandwidth, {this.isAvc = false});

  final Uri uri;
  final int width;
  final int height;
  final int bandwidth;
  final bool isAvc;

  int get pixels => width * height;

  bool get isSquare => (width / height - 1).abs() < 0.05;

  bool get isTall => (width / height - 0.75).abs() < 0.05;
}

final _resolution = RegExp(r'RESOLUTION=(\d+)x(\d+)');
final _bandwidth = RegExp(r'(?:^|[:,])BANDWIDTH=(\d+)');

/// Variants of a master playlist, best quality first. I-frame only streams are skipped.
List<HlsVariant> parseMasterPlaylist(String playlist, Uri base) {
  final lines = const LineSplitter().convert(playlist);
  final variants = <HlsVariant>[];
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (!line.startsWith('#EXT-X-STREAM-INF:')) continue;
    final size = _resolution.firstMatch(line);
    final uri = lines.skip(i + 1).map((l) => l.trim()).where((l) => l.isNotEmpty && !l.startsWith('#')).firstOrNull;
    if (size == null || uri == null) continue;
    final width = int.parse(size.group(1)!);
    final height = int.parse(size.group(2)!);
    if (width == 0 || height == 0) continue;
    variants.add(
      HlsVariant(
        base.resolve(uri),
        width,
        height,
        int.tryParse(_bandwidth.firstMatch(line)?.group(1) ?? '') ?? 0,
        isAvc: line.contains('avc1'),
      ),
    );
  }
  variants.sort((a, b) => b.pixels != a.pixels ? b.pixels - a.pixels : b.bandwidth - a.bandwidth);
  return variants;
}

/// One file of a media playlist.
class HlsPart {
  const HlsPart(this.uri);

  final Uri uri;
}

final _mapUri = RegExp(r'URI="([^"]+)"');

/// The parts which, downloaded in order, make up a playable fragmented MP4.
///
/// Returns null for encrypted or non-MP4 streams: those are not downloaded.
List<HlsPart>? parseMediaPlaylist(String playlist, Uri base) {
  final parts = <HlsPart>[];
  var hasMap = false;
  for (final raw in const LineSplitter().convert(playlist)) {
    final line = raw.trim();
    if (line.startsWith('#EXT-X-KEY:') && !line.contains('METHOD=NONE')) return null;
    if (line.startsWith('#EXT-X-MAP:')) {
      final uri = _mapUri.firstMatch(line)?.group(1);
      if (uri == null) return null;
      hasMap = true;
      parts.add(HlsPart(base.resolve(uri)));
    } else if (line.isNotEmpty && !line.startsWith('#')) {
      parts.add(HlsPart(base.resolve(line)));
    }
  }
  if (!hasMap) return null;
  // Apple serves one MP4 addressed by byte ranges: fetch that file once, whole.
  final files = {for (final part in parts) part.uri};
  return files.length == 1 ? [HlsPart(files.single)] : parts;
}

/// Rewrites an iTunes `artworkUrl100` to another size. [size] beyond the
/// original returns the original resolution.
String artworkUrlWithSize(String artworkUrl100, int size) =>
    artworkUrl100.replaceFirst(RegExp(r'/\d+x\d+[a-z]*(?:-\d+)?\.(?:jpg|png|webp)$'), '/${size}x${size}bb.jpg');
