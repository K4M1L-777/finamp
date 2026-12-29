import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:finamp/services/queue_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:get_it/get_it.dart';
import 'package:logging/logging.dart';

import 'album_matching.dart';
import 'external_artwork_settings.dart';
import 'external_artwork_store.dart';

final _log = Logger('ExternalArtwork');

final externalArtworkStoreProvider = Provider((_) => ExternalArtworkStore());

/// Identifies the album of a track. Tracks of one album (including copies in
/// different codecs) share their artwork.
class ExternalArtworkRequest {
  ExternalArtworkRequest(this.track) : key = _cacheKey(track);

  final BaseItemDto track;
  final String key;

  static String _cacheKey(BaseItemDto track) {
    final album = normalizeText(track.album ?? '');
    final artist = normalizeText(track.albumArtist ?? track.artists?.firstOrNull ?? '');
    if (album.isNotEmpty && artist.isNotEmpty) {
      return '$artist|$album';
    }
    return track.albumId?.raw ?? '${track.albumArtist}|${track.album ?? track.name}';
  }

  @override
  bool operator ==(Object other) => other is ExternalArtworkRequest && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

Future<LocalAlbum> _loadLocalAlbum(BaseItemDto track, bool online) async {
  var tracks = <BaseItemDto>[];
  if (online && track.albumId != null) {
    try {
      tracks =
          await GetIt.instance<JellyfinApiHelper>().getItems(
            albumIds: [track.albumId!],
            includeItemTypes: 'Audio',
            recursive: true,
          ) ??
          [];
    } catch (error) {
      _log.warning('Could not load the track list, matching by album name only', error);
    }
  }
  final artists = <String>{if (track.albumArtist != null) track.albumArtist!, ...?track.artists};
  return LocalAlbum(
    title: track.album ?? track.name ?? '',
    artists: artists.toList(),
    trackTitles: [
      for (final t in tracks)
        if (t.name != null) t.name!,
    ],
    year: track.productionYear,
  );
}

Future<bool> _isDownloadAllowedByNetwork(ExternalArtworkDownloadNetwork policy) async {
  if (policy == ExternalArtworkDownloadNetwork.wifiAndCellular) return true;
  try {
    final results = await Connectivity().checkConnectivity();
    if (results.isEmpty || results.every((r) => r == ConnectivityResult.none)) return false;
    final hasWifiOrWired = results.any(
      (r) => r == ConnectivityResult.wifi || r == ConnectivityResult.ethernet,
    );
    final hasMobile = results.contains(ConnectivityResult.mobile);
    return switch (policy) {
      ExternalArtworkDownloadNetwork.wifiOnly => hasWifiOrWired || !hasMobile,
      ExternalArtworkDownloadNetwork.cellularOnly => hasMobile,
      ExternalArtworkDownloadNetwork.wifiAndCellular => true,
    };
  } catch (_) {
    return true;
  }
}

final externalArtworkProvider = StreamProvider.autoDispose.family<ExternalArtwork?, ExternalArtworkRequest>((
  ref,
  request,
) async* {
  final enabled = ref.watch(externalArtworkSettingsProvider.select((s) => s.enabled));
  if (!enabled) {
    yield null;
    return;
  }
  final storefront = ref.watch(externalArtworkSettingsProvider.select((s) => s.storefront));
  final animated = ref.watch(externalArtworkSettingsProvider.select((s) => s.animated));
  final networkPolicy = ref.watch(externalArtworkSettingsProvider.select((s) => s.downloadNetwork));
  final isOnlineSetting = !ref.watch(finampSettingsProvider.isOffline);
  final online = isOnlineSetting && await _isDownloadAllowedByNetwork(networkPolicy);
  // "await for" rather than "yield*", which would pass errors straight through
  // the catch below.
  var emitted = false;
  try {
    final artworks = ref
        .watch(externalArtworkStoreProvider)
        .resolve(
          key: request.key,
          album: () => _loadLocalAlbum(request.track, online),
          storefront: storefront,
          animated: animated,
          online: online,
        );
    await for (final artwork in artworks) {
      emitted = true;
      yield artwork;
    }
  } catch (error, stackTrace) {
    // The Jellyfin artwork (or an already emitted still cover) stays in place.
    _log.warning('Could not fetch external artwork', error, stackTrace);
    // Without any value the provider would look like it is loading for ever.
    if (!emitted) yield null;
  }
});

final _currentTrackForArtworkProvider = StreamProvider((_) => GetIt.instance<QueueService>().getCurrentTrackStream());

/// Artwork of the playing album, or null.
final currentExternalArtworkProvider = Provider<ExternalArtwork?>((ref) {
  final track = ref.watch(_currentTrackForArtworkProvider).valueOrNull?.baseItem;
  if (track == null) return null;
  if (!ref.watch(externalArtworkSettingsProvider.select((s) => s.enabled))) return null;
  return ref.watch(externalArtworkProvider(ExternalArtworkRequest(track))).valueOrNull;
});

/// True while the artwork of the playing album is still being looked up.
final currentExternalArtworkLoadingProvider = Provider<bool>((ref) {
  final track = ref.watch(_currentTrackForArtworkProvider).valueOrNull?.baseItem;
  if (track == null) return false;
  return ref.watch(externalArtworkProvider(ExternalArtworkRequest(track))).isLoading;
});

/// Active [AnimatedArtworkBackground] instances currently displaying a video.
/// Using a set of per-instance tokens prevents a disposing player (e.g. during
/// split-screen / miniplayer transitions) from hiding another active one.
final readyAnimatedArtworkTokensProvider = StateProvider<Set<Object>>((_) => const {});

/// Set while the animated artwork is on screen, which hides the player cover.
final animatedArtworkVisibleProvider = Provider<bool>(
  (ref) => ref.watch(readyAnimatedArtworkTokensProvider).isNotEmpty,
);
