import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:get_it/get_it.dart';
import 'package:logging/logging.dart';

import '../../models/jellyfin_models.dart';
import '../downloads_service.dart';
import '../finamp_settings_helper.dart';
import '../jellyfin_api_helper.dart';
import '../metadata_provider.dart';
import 'external_lyrics_service.dart';
import 'lyrics_sources_settings.dart';

final _log = Logger('LyricsProvider');
final _externalLyricsService = ExternalLyricsService();

/// Lyrics found online, kept while the app runs. Misses are not remembered, so
/// that a slow or unreachable service is asked again later.
final _externalCache = <(LyricsSourceType, String), LyricDto>{};
const _externalCacheSize = 100;

/// Lyrics of a track from the first enabled source which has them.
///
/// Separate from [metadataProvider], so that slow lyrics services do not delay
/// the rest of the track information.
final lyricsProvider = FutureProvider.autoDispose.family<LyricDto?, BaseItemDto>((ref, item) async {
  final sources = ref.watch(lyricsSourcesSettingsProvider.select((s) => s.sources));
  final spicyKey = ref.watch(lyricsSourcesSettingsProvider.select((s) => s.spicyLyricsApiKey));
  final geniusKey = ref.watch(lyricsSourcesSettingsProvider.select((s) => s.geniusApiKey));
  final isOffline = ref.watch(finampSettingsProvider.isOffline);

  final metadata = await ref.watch(metadataProvider(item).future);
  if (metadata == null) return null;

  final title = item.name ?? '';
  final artist = item.artists?.firstOrNull ?? item.albumArtist ?? '';
  final ticks = metadata.mediaSourceInfo.runTimeTicks;
  final durationSeconds = ticks == null ? null : ticks ~/ 10000000;

  Future<LyricDto?> imported() async {
    if (isOffline) {
      final downloaded = await GetIt.instance<DownloadsService>().getLyricsDownload(baseItem: item);
      if (downloaded?.lyricDto != null) return downloaded!.lyricDto;
    }
    if (!metadata.hasLyrics) return null;
    if (isOffline) return null;
    try {
      return await GetIt.instance<JellyfinApiHelper>().getLyrics(itemId: item.id);
    } catch (e) {
      _log.warning("Failed to fetch lyrics for '${item.name}' (${item.id}). Metadata might be stale", e);
      return null;
    }
  }

  Future<LyricDto?> external(LyricsSourceType type) async {
    if (isOffline) return null;
    final key = (type, item.id.raw);
    final cached = _externalCache[key];
    if (cached != null) return cached;
    final found = await switch (type) {
      LyricsSourceType.biniLyrics => _externalLyricsService.fetchBiniLyrics(
        title: title,
        artist: artist,
        durationSeconds: durationSeconds,
      ),
      LyricsSourceType.spicyLyrics => _externalLyricsService.fetchSpicyLyrics(
        title: title,
        artist: artist,
        apiKey: spicyKey,
        durationSeconds: durationSeconds,
      ),
      LyricsSourceType.genius => _externalLyricsService.fetchGeniusLyrics(
        title: title,
        artist: artist,
        apiKey: geniusKey,
      ),
      LyricsSourceType.imported => Future<LyricDto?>.value(),
    };
    if (found != null && (found.lyrics?.isNotEmpty ?? false)) {
      if (_externalCache.length >= _externalCacheSize) _externalCache.remove(_externalCache.keys.first);
      _externalCache[key] = found;
    }
    return found;
  }

  for (final source in sources) {
    if (!source.enabled) continue;
    final found = source.type == LyricsSourceType.imported ? await imported() : await external(source.type);
    if (found != null && (found.lyrics?.isNotEmpty ?? false)) return found;
  }
  return null;
});
