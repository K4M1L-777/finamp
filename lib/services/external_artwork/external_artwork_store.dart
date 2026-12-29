import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'album_matching.dart';
import 'apple_music_client.dart';
import 'apple_parsing.dart';
import 'mp4_timestamps.dart';

final _log = Logger('ExternalArtwork');

/// Artwork of one album, as local files.
class ExternalArtwork {
  const ExternalArtwork({
    required this.matchedTitle,
    required this.coverPath,
    required this.systemCoverPath,
    this.squareVideoPath,
    this.tallVideoPath,
  });

  /// Name of the Apple Music release which was matched.
  final String matchedTitle;

  /// Original resolution cover, for the player.
  final String coverPath;

  /// Smaller cover for system media controls.
  final String systemCoverPath;

  final String? squareVideoPath;
  final String? tallVideoPath;

  bool get isAnimated => squareVideoPath != null || tallVideoPath != null;
}

/// Summary of one cached album directory on disk, for cache management.
class CachedExternalArtwork {
  const CachedExternalArtwork({
    required this.directory,
    required this.title,
    required this.bytes,
    this.coverPath,
    this.isAnimated = false,
    this.isMiss = false,
  });

  final Directory directory;
  final String title;
  final int bytes;
  final String? coverPath;
  final bool isAnimated;
  final bool isMiss;
}

/// Looks albums up and keeps the results on disk.
///
/// Every album has its own directory holding `manifest.json` and the files.
class ExternalArtworkStore {
  ExternalArtworkStore([AppleMusicClient? client]) : _client = client ?? AppleMusicClient();

  final AppleMusicClient _client;

  static const _missRetry = Duration(days: 7);
  static const _motionRetry = Duration(days: 14);
  static const _maxCacheBytes = 2 * 1024 * 1024 * 1024;
  static const _version = 1;

  // Work on the same album is serialized, so that files are not written twice.
  final Map<String, Future<void>> _locks = {};

  Future<T> _locked<T>(String key, Future<T> Function() action) {
    final result = (_locks[key] ?? Future<void>.value()).then((_) => action());
    _locks[key] = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<Directory> _root() async =>
      Directory(path.join((await getApplicationSupportDirectory()).path, 'external_artwork'));

  Future<Directory> _directory(String key) async {
    // FNV-1a, which is stable between runs unlike String.hashCode.
    var hash = 0x811c9dc5;
    for (final byte in utf8.encode(key)) {
      hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
    }
    final readable = key.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    final prefix = readable.substring(0, readable.length > 40 ? 40 : readable.length);
    return Directory(path.join((await _root()).path, '${prefix}_${hash.toRadixString(16)}'));
  }

  Map<String, dynamic>? _read(Directory directory) {
    final file = File(path.join(directory.path, 'manifest.json'));
    if (!file.existsSync()) return null;
    try {
      final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      return json['version'] == _version ? json : null;
    } catch (error) {
      _log.warning('Ignoring broken artwork manifest', error);
      return null;
    }
  }

  Future<void> _write(Directory directory, Map<String, dynamic> manifest) async {
    await directory.create(recursive: true);
    final temporary = File(path.join(directory.path, 'manifest.json.part'));
    await temporary.writeAsString(jsonEncode({...manifest, 'version': _version}), flush: true);
    await temporary.rename(path.join(directory.path, 'manifest.json'));
  }

  ExternalArtwork? _fromManifest(Directory directory, Map<String, dynamic>? manifest) {
    if (manifest == null || manifest['title'] is! String) return null;
    String? existing(String name) {
      final file = File(path.join(directory.path, name));
      return file.existsSync() ? file.path : null;
    }

    final cover = existing('cover.jpg');
    if (cover == null) return null;
    return ExternalArtwork(
      matchedTitle: manifest['title'] as String,
      coverPath: cover,
      systemCoverPath: existing('system.jpg') ?? cover,
      squareVideoPath: existing('square.mp4'),
      tallVideoPath: existing('tall.mp4'),
    );
  }

  /// Emits the still cover as soon as it is available, then again once the
  /// animated artwork has been downloaded. Emits null when there is no match.
  Stream<ExternalArtwork?> resolve({
    required String key,
    required Future<LocalAlbum> Function() album,
    required String storefront,
    required bool animated,
    required bool online,
  }) async* {
    final directory = await _directory('$storefront|$key');
    var manifest = _read(directory);
    var cached = _fromManifest(directory, manifest);

    if (cached == null) {
      final missed = DateTime.tryParse(manifest?['missed'] as String? ?? '');
      if (!online || (missed != null && DateTime.now().difference(missed) < _missRetry)) {
        yield null;
        return;
      }
      manifest = await _locked(directory.path, () => _fetchCover(directory, album, storefront));
      cached = _fromManifest(directory, manifest);
    }
    yield cached;
    if (cached == null || !animated || !online || !_needsMotion(cached, manifest!)) return;

    final updated = await _locked(directory.path, () => _fetchMotion(directory));
    yield _fromManifest(directory, updated);
    unawaited(_trim(keep: directory.path));
  }

  /// Albums without animated artwork are asked again now and then, in case it
  /// was added (or the page could not be understood).
  bool _needsMotion(ExternalArtwork artwork, Map<String, dynamic> manifest) {
    // Animated artworks are fetched from Apple Music only.
    if (manifest['url'] is! String || (manifest['url'] as String).isEmpty) return false;
    final checked = DateTime.tryParse(manifest['motionChecked'] as String? ?? '');
    if (checked == null) return true;
    return !artwork.isAnimated && DateTime.now().difference(checked) > _motionRetry;
  }

  Future<Map<String, dynamic>?> _fetchCover(
    Directory directory,
    Future<LocalAlbum> Function() loadAlbum,
    String storefront,
  ) async {
    final current = _read(directory);
    if (_fromManifest(directory, current) != null) return current;

    final local = await loadAlbum();
    if (local.title.trim().isEmpty || local.artists.isEmpty) return null;
    final plainTitle = parseAlbumTitle(local.title).base;

    Future<AppleAlbum?> searchIn(String store) async {
      // Network errors are thrown, so that they are retried and not remembered as a miss.
      var results = await _client.searchAlbums('${local.artists.first} $plainTitle', store);
      var candidates = shortlist(local, results);
      if (candidates.isEmpty) {
        final titleResults = await _client.searchAlbums(plainTitle, store);
        candidates = shortlist(local, titleResults);
        if (candidates.isEmpty) {
          candidates = relaxedShortlist(local, [...results, ...titleResults]);
        }
      }

      final tracklists = <int, List<String>>{};
      // Several releases of the same name: compare track lists to tell them apart.
      if (candidates.length > 1 || (candidates.isNotEmpty && pickAlbum(local, candidates) == null)) {
        for (final candidate in candidates.take(6)) {
          tracklists[candidate.id] = await _client.trackTitles(candidate.id, store);
        }
      }

      return pickAlbum(local, candidates, tracklists, true);
    }

    var match = await searchIn(storefront);
    if (match == null && storefront.toLowerCase() != 'us') {
      match = await searchIn('us');
    }

    if (match != null) {
      await directory.create(recursive: true);
      await _client.download([
        HlsPart(Uri.parse(artworkUrlWithSize(match.artworkUrl, 1500))),
      ], File(path.join(directory.path, 'system.jpg')));
      // Apple's mzstatic CDN rejects dimensions above 10000 with HTTP 400.
      await _client.download([
        HlsPart(Uri.parse(artworkUrlWithSize(match.artworkUrl, 10000))),
      ], File(path.join(directory.path, 'cover.jpg')));
      final manifest = <String, dynamic>{'title': match.title, 'url': match.url, 'source': 'apple'};
      await _write(directory, manifest);
      return manifest;
    }

    // Fallback to Deezer for static covers only when Apple Music has no match.
    AppleAlbum? deezerMatch;
    try {
      var results = await _client.searchDeezerAlbums('${local.artists.first} $plainTitle');
      var candidates = shortlist(local, results);
      if (candidates.isEmpty) {
        final titleResults = await _client.searchDeezerAlbums(plainTitle);
        candidates = shortlist(local, titleResults);
        if (candidates.isEmpty) {
          candidates = relaxedShortlist(local, [...results, ...titleResults]);
        }
      }
      final tracklists = <int, List<String>>{};
      if (candidates.length > 1 || (candidates.isNotEmpty && pickAlbum(local, candidates) == null)) {
        for (final candidate in candidates.take(6)) {
          tracklists[candidate.id] = await _client.deezerTrackTitles(candidate.id);
        }
      }
      deezerMatch = pickAlbum(local, candidates, tracklists, true);
    } catch (error) {
      _log.warning('Deezer fallback search failed', error);
    }

    if (deezerMatch == null) {
      _log.info('No Apple Music or Deezer match for "${local.title}" by ${local.artists.first}');
      final miss = {'missed': DateTime.now().toIso8601String()};
      await _write(directory, miss);
      return miss;
    }

    await directory.create(recursive: true);
    final coverFile = File(path.join(directory.path, 'cover.jpg'));
    await _client.download([HlsPart(Uri.parse(deezerMatch.artworkUrl))], coverFile);
    await coverFile.copy(path.join(directory.path, 'system.jpg'));
    // Intentionally omit 'url' so animated artworks are only ever fetched from Apple Music.
    final manifest = <String, dynamic>{'title': deezerMatch.title, 'source': 'deezer'};
    await _write(directory, manifest);
    return manifest;
  }

  /// Downloads the best square and tall animated artwork of the matched album.
  Future<Map<String, dynamic>?> _fetchMotion(Directory directory) async {
    final manifest = _read(directory);
    final current = _fromManifest(directory, manifest);
    if (manifest == null || current == null || !_needsMotion(current, manifest)) return manifest;

    final streams = findMotionArtworkStreams(await _client.albumPage(manifest['url'] as String));
    final variants = <HlsVariant>[];
    for (final stream in streams) {
      variants.addAll(await _client.variants(stream));
    }
    variants.sort((a, b) => b.pixels != a.pixels ? b.pixels - a.pixels : b.bandwidth - a.bandwidth);

    final sizes = <String, dynamic>{...?(manifest['sizes'] as Map<String, dynamic>?)};
    final limits = manifest['limits'] as Map<String, dynamic>?;

    Future<void> fetch(String name, bool Function(HlsVariant) shape) async {
      final target = File(path.join(directory.path, name));
      if (target.existsSync()) return;
      final limit = limits?[name] as int?;
      final matching = variants.where((v) => shape(v) && (limit == null || v.pixels < limit)).toList();
      // Prefer <= 1440px variants so mobile devices don't download 30-40 MB 4K
      // HEVC loops that load slowly and stutter on hardware decoders.
      final capped = matching.where((v) => v.width <= 1440 && v.height <= 1440).toList();
      if (Platform.isAndroid) {
        // On Android, H.264 (avc1) hardware decoders loop fMP4 seamlessly
        // without the keyframe re-init pause seen on some HEVC decoders.
        capped.sort((a, b) {
          if (a.isAvc != b.isAvc) return a.isAvc ? -1 : 1;
          return b.pixels != a.pixels ? b.pixels - a.pixels : b.bandwidth - a.bandwidth;
        });
      }
      final ordered = [...capped, ...matching.where((v) => v.width > 1440 || v.height > 1440)];
      for (final variant in ordered) {
        final parts = await _client.parts(variant);
        if (parts == null) continue;
        await _client.download(parts, target);
        try {
          if (await rebaseMp4Timestamps(target)) _log.info('Moved the start of $name to zero');
        } catch (error, stackTrace) {
          _log.warning('Could not check the timestamps of $name', error, stackTrace);
        }
        sizes[name] = variant.pixels;
        _log.info('Downloaded ${variant.width}x${variant.height} animated artwork');
        return;
      }
    }

    await fetch('square.mp4', (v) => v.isSquare);
    await fetch('tall.mp4', (v) => v.isTall);
    final updated = {...manifest, 'sizes': sizes, 'motionChecked': DateTime.now().toIso8601String()};
    await _write(directory, updated);
    return updated;
  }

  /// Called when a device cannot decode a video: it is deleted and the next
  /// fetch takes a smaller variant.
  Future<void> rejectVideo(String videoPath) async {
    final file = File(videoPath);
    final directory = file.parent;
    final name = path.basename(videoPath);
    await _locked(directory.path, () async {
      final manifest = _read(directory);
      final pixels = (manifest?['sizes'] as Map<String, dynamic>?)?[name] as int?;
      if (manifest == null || pixels == null || !file.existsSync()) return;
      file.deleteSync();
      await _write(directory, {
        ...manifest,
        'limits': {...?(manifest['limits'] as Map<String, dynamic>?), name: pixels},
        'motionChecked': null,
      });
    });
  }

  Future<void> clear() async {
    final root = await _root();
    if (!root.existsSync()) return;
    // File by file: Windows refuses to delete a video which is still open.
    final entities = await root.list(recursive: true, followLinks: false).toList();
    for (final file in entities.whereType<File>()) {
      try {
        await file.delete();
      } on FileSystemException catch (error) {
        _log.warning('Could not delete ${file.path}', error);
      }
    }
  }

  Future<List<CachedExternalArtwork>> listCached() async {
    final root = await _root();
    if (!root.existsSync()) return const [];
    final items = <CachedExternalArtwork>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final manifest = _read(entity);
      var bytes = 0;
      await for (final file in entity.list(recursive: true, followLinks: false)) {
        if (file is File) bytes += await file.length();
      }
      final systemCover = File(path.join(entity.path, 'system.jpg'));
      final fullCover = File(path.join(entity.path, 'cover.jpg'));
      final coverPath = systemCover.existsSync()
          ? systemCover.path
          : (fullCover.existsSync() ? fullCover.path : null);
      final isAnimated =
          File(path.join(entity.path, 'square.mp4')).existsSync() ||
          File(path.join(entity.path, 'tall.mp4')).existsSync();
      final isMiss = manifest?['missed'] != null;
      final title = manifest?['title'] as String? ?? path.basename(entity.path);
      items.add(
        CachedExternalArtwork(
          directory: entity,
          title: title,
          bytes: bytes,
          coverPath: coverPath,
          isAnimated: isAnimated,
          isMiss: isMiss,
        ),
      );
    }
    items.sort((a, b) {
      if (a.isMiss != b.isMiss) return a.isMiss ? 1 : -1;
      return b.bytes.compareTo(a.bytes);
    });
    return items;
  }

  Future<void> deleteEntries(Iterable<Directory> directories) async {
    for (final dir in directories) {
      if (dir.existsSync()) await dir.delete(recursive: true);
    }
  }

  Future<int> size() async {
    final root = await _root();
    if (!root.existsSync()) return 0;
    var total = 0;
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is File) total += await entity.length();
    }
    return total;
  }

  /// Removes the least recently downloaded albums once the cache grows too big.
  Future<void> _trim({required String keep}) async {
    try {
      var total = await size();
      if (total <= _maxCacheBytes) return;
      final albums = (await _root()).listSync().whereType<Directory>().toList()
        ..sort((a, b) => a.statSync().modified.compareTo(b.statSync().modified));
      for (final album in albums) {
        if (total <= _maxCacheBytes) break;
        if (album.path == keep) continue;
        final bytes = album.listSync().whereType<File>().fold<int>(0, (sum, f) => sum + f.lengthSync());
        await album.delete(recursive: true);
        total -= bytes;
      }
    } catch (error, stackTrace) {
      _log.warning('Could not trim the artwork cache', error, stackTrace);
    }
  }
}
