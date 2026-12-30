import 'dart:async';
import 'dart:convert';

import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/external_artwork/album_matching.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:finamp/services/lyrics/lyrics_sources_settings.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';

final _log = Logger('ExternalLyrics');

class ExternalLyricsService {
  ExternalLyricsService([http.Client? client]) : _http = client ?? http.Client();

  final http.Client _http;
  static const _timeout = Duration(seconds: 12);
  static const _headers = {
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36',
  };

  Future<LyricDto?> fetchOrderedLyrics({
    required BaseItemDto item,
    required LyricsSourcesSettings settings,
    required JellyfinApiHelper jellyfinApiHelper,
    required bool hasEmbeddedOrServerLyrics,
    int? durationSeconds,
  }) async {
    final trackTitle = item.name ?? '';
    final trackArtist = item.artists?.firstOrNull ?? item.albumArtist ?? '';

    for (final source in settings.sources) {
      if (!source.enabled) continue;
      LyricDto? found;
      switch (source.type) {
        case LyricsSourceType.imported:
          if (hasEmbeddedOrServerLyrics) {
            try {
              found = await jellyfinApiHelper.getLyrics(itemId: item.id);
            } catch (e) {
              _log.warning("Failed to fetch Jellyfin lyrics for '${item.name}' (${item.id})", e);
            }
          }
        case LyricsSourceType.biniLyrics:
          found = await fetchBiniLyrics(title: trackTitle, artist: trackArtist, durationSeconds: durationSeconds);
        case LyricsSourceType.spicyLyrics:
          found = await fetchSpicyLyrics(
            title: trackTitle,
            artist: trackArtist,
            apiKey: settings.spicyLyricsApiKey,
            durationSeconds: durationSeconds,
          );
        case LyricsSourceType.genius:
          found = await fetchGeniusLyrics(title: trackTitle, artist: trackArtist, apiKey: settings.geniusApiKey);
      }
      if (found != null && (found.lyrics?.isNotEmpty ?? false)) {
        return found;
      }
    }
    return null;
  }

  Future<String?> _get(Uri uri, {Map<String, String>? extraHeaders}) async {
    final response = await _http.get(uri, headers: {..._headers, ...?extraHeaders}).timeout(_timeout);
    if (response.statusCode != 200) return null;
    return utf8.decode(response.bodyBytes, allowMalformed: true);
  }

  /// BiniLyrics (lrc.red) — returns word-synced or line-synced TTML without an API key.
  Future<LyricDto?> fetchBiniLyrics({required String title, required String artist, int? durationSeconds}) async {
    if (title.trim().isEmpty || artist.trim().isEmpty) return null;
    try {
      final body = await _get(Uri.https('lrc.red', '/api/v1', {'track': title, 'artist': artist}));
      if (body == null) return null;
      final decoded = jsonDecode(body);
      final results = (decoded is Map<String, dynamic> ? decoded['results'] : null) as List<dynamic>?;
      if (results == null || results.isEmpty) return null;

      final items = results.whereType<Map<String, dynamic>>().toList();
      final wantedArtist = normalizeText(artist);
      final wantedTitle = normalizeTrackTitle(title);

      items.sort((a, b) {
        double score(Map<String, dynamic> r) {
          var s = 0.0;
          final rArtist = normalizeText(r['artist_name'] as String? ?? '');
          final rTitle = normalizeTrackTitle(r['track_name'] as String? ?? '');
          if (rArtist == wantedArtist || rArtist.contains(wantedArtist) || wantedArtist.contains(rArtist)) {
            s += 100;
          }
          if (rTitle == wantedTitle) {
            s += 80;
          } else if (rTitle.contains(wantedTitle) || wantedTitle.contains(rTitle)) {
            s += 40;
          }
          if (r['timing_type'] == 'word') s += 15;
          final dur = (r['duration'] as num?)?.toInt();
          if (durationSeconds != null && dur != null) {
            s -= (dur - durationSeconds).abs().clamp(0, 60).toDouble();
          }
          return s;
        }

        return score(b).compareTo(score(a));
      });

      for (final item in items.take(3)) {
        final url = item['lyricsUrl'] as String?;
        if (url == null || url.isEmpty) continue;
        final ttml = await _get(Uri.parse(url));
        if (ttml == null || ttml.trim().isEmpty) continue;
        final parsed = parseTtmlLyrics(ttml, title: title, artist: artist);
        if (parsed != null) return parsed;
      }
    } catch (error) {
      _log.fine('BiniLyrics lookup failed for "$title" by $artist', error);
    }
    return null;
  }

  /// Spicy Lyrics (api.spicylyrics.org) — requires a developer/client Bearer key.
  Future<LyricDto?> fetchSpicyLyrics({
    required String title,
    required String artist,
    required String apiKey,
    int? durationSeconds,
  }) async {
    final key = apiKey.trim();
    if (key.isEmpty || title.trim().isEmpty || artist.trim().isEmpty) return null;
    try {
      final body = await _get(
        Uri.https('api.spicylyrics.org', '/v1/lyrics/search', {
          'title': title,
          'artist': artist,
          if (durationSeconds != null) 'duration': '$durationSeconds',
        }),
        extraHeaders: {'Authorization': 'Bearer $key'},
      );
      if (body == null) return null;
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) return null;
      final payload = decoded['Body'] ?? decoded['data'] ?? decoded;
      if (payload is Map<String, dynamic>) {
        final ttml = payload['ttml'] as String? ?? payload['Content'] as String?;
        if (ttml != null && ttml.contains('<tt')) {
          return parseTtmlLyrics(ttml, title: title, artist: artist);
        }
        final lrc = payload['lrc'] as String? ?? payload['syncedLyrics'] as String?;
        if (lrc != null && lrc.trim().isNotEmpty) {
          return parseLrcOrPlainLyrics(lrc, title: title, artist: artist);
        }
        final plain = payload['plainLyrics'] as String? ?? payload['text'] as String?;
        if (plain != null && plain.trim().isNotEmpty) {
          return parseLrcOrPlainLyrics(plain, title: title, artist: artist, forceUnsynced: true);
        }
      }
    } catch (error) {
      _log.fine('Spicy Lyrics lookup failed for "$title" by $artist', error);
    }
    return null;
  }

  /// Genius — uses official API when [apiKey] is provided, or public search endpoint.
  Future<LyricDto?> fetchGeniusLyrics({required String title, required String artist, String apiKey = ''}) async {
    if (title.trim().isEmpty || artist.trim().isEmpty) return null;
    try {
      final query = '${normalizeTrackTitle(title)} $artist';
      String? songUrl;

      if (apiKey.trim().isNotEmpty) {
        final body = await _get(
          Uri.https('api.genius.com', '/search', {'q': query}),
          extraHeaders: {'Authorization': 'Bearer ${apiKey.trim()}'},
        );
        if (body != null) {
          final decoded = jsonDecode(body) as Map<String, dynamic>;
          final hits = (decoded['response']?['hits'] as List<dynamic>?) ?? const [];
          songUrl = _pickGeniusHitUrl(
            hits.whereType<Map<String, dynamic>>().map((h) => h['result']).whereType<Map<String, dynamic>>(),
            title,
            artist,
          );
        }
      }

      if (songUrl == null) {
        final body = await _get(
          Uri.https('genius.com', '/api/search/multi', {'q': query}),
          extraHeaders: {'Accept': 'application/json'},
        );
        if (body != null && body.trimLeft().startsWith('{')) {
          final decoded = jsonDecode(body) as Map<String, dynamic>;
          final sections = (decoded['response']?['sections'] as List<dynamic>?) ?? const [];
          final results = <Map<String, dynamic>>[];
          for (final section in sections.whereType<Map<String, dynamic>>()) {
            final hits = (section['hits'] as List<dynamic>?) ?? const [];
            for (final hit in hits.whereType<Map<String, dynamic>>()) {
              if (hit['type'] == 'song' && hit['result'] is Map<String, dynamic>) {
                results.add(hit['result'] as Map<String, dynamic>);
              }
            }
          }
          songUrl = _pickGeniusHitUrl(results, title, artist);
        }
      }

      if (songUrl == null) return null;
      final html = await _get(Uri.parse(songUrl));
      if (html == null) return null;
      final text = _extractGeniusLyricsFromHtml(html);
      if (text == null || text.trim().isEmpty) return null;
      return parseLrcOrPlainLyrics(text, title: title, artist: artist, forceUnsynced: true);
    } catch (error) {
      _log.fine('Genius lookup failed for "$title" by $artist', error);
    }
    return null;
  }

  String? _pickGeniusHitUrl(Iterable<Map<String, dynamic>> results, String title, String artist) {
    final wantedArtist = normalizeText(artist);
    final wantedTitle = normalizeTrackTitle(title);
    for (final result in results) {
      final url = result['url'] as String?;
      final rTitle = normalizeTrackTitle(result['title'] as String? ?? '');
      final rArtist = normalizeText((result['primary_artist'] as Map<String, dynamic>?)?['name'] as String? ?? '');
      if (url == null || url.isEmpty) continue;
      final artistOk = rArtist == wantedArtist || rArtist.contains(wantedArtist) || wantedArtist.contains(rArtist);
      final titleOk = rTitle == wantedTitle || rTitle.contains(wantedTitle) || wantedTitle.contains(rTitle);
      if (artistOk && titleOk) return url;
    }
    return null;
  }
}

final _pTag = RegExp(r'<p\b([^>]*)>(.*?)</p>', dotAll: true);
final _spanTag = RegExp(r'<span\b([^>]*)>(.*?)</span>', dotAll: true);
final _beginAttr = RegExp(r'''\bbegin=["']([^"']+)["']''');
final _endAttr = RegExp(r'''\bend=["']([^"']+)["']''');
final _anyTag = RegExp(r'<[^>]+>');

int? _parseTtmlTimeToTicks(String raw) {
  final value = raw.trim();
  if (value.isEmpty) return null;
  if (value.endsWith('ms')) {
    final ms = double.tryParse(value.substring(0, value.length - 2));
    return ms == null ? null : (ms * 10000).round();
  }
  if (value.endsWith('s')) {
    final s = double.tryParse(value.substring(0, value.length - 1));
    return s == null ? null : (s * 10000000).round();
  }
  final parts = value.split(':');
  double seconds = 0;
  if (parts.length == 1) {
    final s = double.tryParse(parts[0]);
    if (s == null) return null;
    seconds = s;
  } else if (parts.length == 2) {
    final m = int.tryParse(parts[0]);
    final s = double.tryParse(parts[1]);
    if (m == null || s == null) return null;
    seconds = m * 60 + s;
  } else if (parts.length == 3) {
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final s = double.tryParse(parts[2]);
    if (h == null || m == null || s == null) return null;
    seconds = h * 3600 + m * 60 + s;
  } else {
    return null;
  }
  return (seconds * 10000000).round();
}

String _decodeHtmlEntities(String input) => input
    .replaceAll('&amp;', '&')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&#x27;', "'")
    .replaceAll('&nbsp;', ' ');

LyricDto? parseTtmlLyrics(String ttml, {String? title, String? artist}) {
  final lines = <LyricLine>[];
  var hasAnyTimestamp = false;

  for (final pMatch in _pTag.allMatches(ttml)) {
    final pAttrs = pMatch.group(1) ?? '';
    final pBody = pMatch.group(2) ?? '';
    final pBegin = _beginAttr.firstMatch(pAttrs)?.group(1);
    final lineStart = pBegin != null ? _parseTtmlTimeToTicks(pBegin) : null;
    if (lineStart != null) hasAnyTimestamp = true;

    final spanMatches = _spanTag.allMatches(pBody).toList();
    if (spanMatches.isEmpty) {
      final plain = _decodeHtmlEntities(pBody.replaceAll(_anyTag, '')).trim();
      if (plain.isEmpty) continue;
      lines.add(LyricLine(text: plain, start: lineStart));
      continue;
    }

    final buffer = StringBuffer();
    final cues = <LyricLineCue>[];
    var cursor = 0;

    for (final span in spanMatches) {
      // Preserve whitespace or punctuation between spans.
      if (span.start > cursor) {
        final between = _decodeHtmlEntities(pBody.substring(cursor, span.start).replaceAll(_anyTag, ''));
        buffer.write(between);
      }
      cursor = span.end;

      final sAttrs = span.group(1) ?? '';
      final word = _decodeHtmlEntities((span.group(2) ?? '').replaceAll(_anyTag, ''));
      if (word.isEmpty) continue;
      final startPos = buffer.length;
      buffer.write(word);
      final endPos = buffer.length;

      final sBegin = _beginAttr.firstMatch(sAttrs)?.group(1);
      final sEnd = _endAttr.firstMatch(sAttrs)?.group(1);
      final cueStart = sBegin != null ? _parseTtmlTimeToTicks(sBegin) : null;
      final cueEnd = sEnd != null ? _parseTtmlTimeToTicks(sEnd) : null;
      if (cueStart != null) {
        hasAnyTimestamp = true;
        cues.add(LyricLineCue(position: startPos, start: cueStart, endPosition: endPos, end: cueEnd));
      }
    }
    if (cursor < pBody.length) {
      buffer.write(_decodeHtmlEntities(pBody.substring(cursor).replaceAll(_anyTag, '')));
    }

    final lineText = buffer.toString().trim();
    if (lineText.isEmpty) continue;
    lines.add(
      LyricLine(
        text: lineText,
        start: lineStart ?? (cues.isNotEmpty ? cues.first.start : null),
        cues: cues.isNotEmpty ? cues : null,
      ),
    );
  }

  if (lines.isEmpty) return null;
  return LyricDto(
    metadata: LyricMetadata(title: title, artist: artist, isSynced: hasAnyTimestamp),
    lyrics: lines,
  );
}

final _lrcLine = RegExp(r'^((?:\[\d{1,2}:\d{2}(?:[.:]\d{1,3})?\])+)(.*)$');
final _lrcTag = RegExp(r'\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]');

LyricDto? parseLrcOrPlainLyrics(String raw, {String? title, String? artist, bool forceUnsynced = false}) {
  final rawLines = const LineSplitter().convert(raw);
  final parsed = <LyricLine>[];
  var synced = false;

  for (final line in rawLines) {
    final trimmed = line.trim();
    if (!forceUnsynced) {
      final match = _lrcLine.firstMatch(trimmed);
      if (match != null) {
        final text = match.group(2)!.trim();
        for (final tag in _lrcTag.allMatches(match.group(1)!)) {
          final minutes = int.parse(tag.group(1)!);
          final seconds = int.parse(tag.group(2)!);
          final frac = tag.group(3) ?? '0';
          final millis = int.parse(frac.padRight(3, '0').substring(0, 3));
          final ticks = ((minutes * 60 + seconds) * 1000 + millis) * 10000;
          synced = true;
          parsed.add(LyricLine(text: text, start: ticks));
        }
        continue;
      }
      // Skip LRC metadata tags like [ar:...], [ti:...]
      if (RegExp(r'^\[[a-zA-Z]+:.*\]$').hasMatch(trimmed)) continue;
    }
    parsed.add(LyricLine(text: trimmed));
  }

  if (synced) {
    parsed.sort((a, b) => (a.start ?? 0).compareTo(b.start ?? 0));
  }
  while (parsed.isNotEmpty && (parsed.last.text?.isEmpty ?? true)) {
    parsed.removeLast();
  }
  if (parsed.isEmpty) return null;
  return LyricDto(
    metadata: LyricMetadata(title: title, artist: artist, isSynced: synced && !forceUnsynced),
    lyrics: parsed,
  );
}

String? _extractGeniusLyricsFromHtml(String html) {
  final containers = RegExp(r'<div[^>]*data-lyrics-container="true"[^>]*>(.*?)</div>', dotAll: true).allMatches(html);
  if (containers.isEmpty) return null;
  final buffer = StringBuffer();
  for (final m in containers) {
    var chunk = m.group(1) ?? '';
    chunk = chunk.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n');
    chunk = chunk.replaceAll(_anyTag, '');
    chunk = _decodeHtmlEntities(chunk).trim();
    if (chunk.isNotEmpty) {
      if (buffer.isNotEmpty) buffer.write('\n');
      buffer.write(chunk);
    }
  }
  final result = buffer.toString().trim();
  return result.isEmpty ? null : result;
}
