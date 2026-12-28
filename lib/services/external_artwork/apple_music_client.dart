import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'album_matching.dart';
import 'apple_parsing.dart';

/// Talks to the public iTunes Search API, public album pages and Apple's CDN.
/// No account, API key or token is used.
class AppleMusicClient {
  AppleMusicClient([http.Client? client]) : _http = client ?? http.Client();

  final http.Client _http;

  static const _headers = {'User-Agent': 'Mozilla/5.0 (compatible; Finamp external artwork)'};
  static const _timeout = Duration(seconds: 20);
  static const _maxVideoBytes = 400 * 1024 * 1024;

  Future<String> _getText(Uri uri) async {
    final response = await _http.get(uri, headers: _headers).timeout(_timeout);
    if (response.statusCode != 200) {
      throw HttpException('HTTP ${response.statusCode}', uri: uri);
    }
    return utf8.decode(response.bodyBytes, allowMalformed: true);
  }

  Future<List<Map<String, dynamic>>> _results(Uri uri) async {
    final body = jsonDecode(await _getText(uri)) as Map<String, dynamic>;
    return (body['results'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>().toList();
  }

  Future<List<AppleAlbum>> searchAlbums(String term, String storefront) async {
    final results = await _results(
      Uri.https('itunes.apple.com', '/search', {
        'term': term,
        'country': storefront,
        'media': 'music',
        'entity': 'album',
        'limit': '50',
      }),
    );
    return results.map(AppleAlbum.fromJson).nonNulls.toList();
  }

  Future<List<String>> trackTitles(int albumId, String storefront) async {
    final results = await _results(
      Uri.https('itunes.apple.com', '/lookup', {
        'id': '$albumId',
        'country': storefront,
        'entity': 'song',
        'limit': '200',
      }),
    );
    return [
      for (final r in results)
        if (r['wrapperType'] == 'track' && r['trackName'] is String) r['trackName'] as String,
    ];
  }

  Future<List<AppleAlbum>> searchDeezerAlbums(String term) async {
    final body =
        jsonDecode(await _getText(Uri.https('api.deezer.com', '/search/album', {'q': term, 'limit': '50'})))
            as Map<String, dynamic>;
    final data = (body['data'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>();
    return data.map(AppleAlbum.fromDeezerJson).nonNulls.toList();
  }

  Future<List<String>> deezerTrackTitles(int albumId) async {
    final body =
        jsonDecode(await _getText(Uri.https('api.deezer.com', '/album/$albumId/tracks', {'limit': '200'})))
            as Map<String, dynamic>;
    final data = (body['data'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>();
    return [
      for (final r in data)
        if (r['title'] is String) r['title'] as String,
    ];
  }

  Future<String> albumPage(String url) => _getText(Uri.parse(url));

  Future<List<HlsVariant>> variants(String masterUrl) async {
    final uri = Uri.parse(masterUrl);
    return parseMasterPlaylist(await _getText(uri), uri);
  }

  Future<List<HlsPart>?> parts(HlsVariant variant) async =>
      parseMediaPlaylist(await _getText(variant.uri), variant.uri);

  /// Streams [parts] into [target]. The file only appears once it is complete.
  Future<void> download(List<HlsPart> parts, File target) async {
    final temporary = File('${target.path}.part');
    final sink = temporary.openWrite();
    var total = 0;
    var complete = false;
    try {
      for (final part in parts) {
        final request = http.Request('GET', part.uri)..headers.addAll(_headers);
        final response = await _http.send(request).timeout(_timeout);
        if (response.statusCode != 200) {
          throw HttpException('HTTP ${response.statusCode}', uri: part.uri);
        }
        var received = 0;
        await for (final chunk in response.stream.timeout(_timeout)) {
          received += chunk.length;
          total += chunk.length;
          if (total > _maxVideoBytes) {
            throw HttpException('File too large', uri: part.uri);
          }
          sink.add(chunk);
        }
        final expected = response.contentLength;
        if (expected != null && received < expected) {
          throw HttpException('Truncated download', uri: part.uri);
        }
      }
      complete = true;
    } finally {
      await sink.close();
      if (!complete && temporary.existsSync()) temporary.deleteSync();
    }
    await temporary.rename(target.path);
  }
}
