import 'package:collection/collection.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/downloads_service.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/finamp_user_helper.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:get_it/get_it.dart';

/// Selected audio codec filter (uppercase, e.g. "FLAC", "EAC3", "MP3"), or
/// null when all codecs are shown.
final selectedCodecFilterProvider = StateProvider<String?>((_) => null);

bool supportsCodecFilter(ContentType tab) => switch (tab) {
  ContentType.albums || ContentType.tracks || ContentType.albumArtists || ContentType.performingArtists => true,
  _ => false,
};

class LibraryCodecIndex {
  const LibraryCodecIndex({
    required this.availableCodecs,
    required this.trackIdsByCodec,
    required this.albumIdsByCodec,
    required this.artistIdsByCodec,
  });

  static const empty = LibraryCodecIndex(
    availableCodecs: [],
    trackIdsByCodec: {},
    albumIdsByCodec: {},
    artistIdsByCodec: {},
  );

  final List<String> availableCodecs;
  final Map<String, Set<String>> trackIdsByCodec;
  final Map<String, Set<String>> albumIdsByCodec;
  final Map<String, Set<String>> artistIdsByCodec;

  Set<String> matchingIdsFor(ContentType tab, String codec) => switch (tab) {
    ContentType.tracks => trackIdsByCodec[codec] ?? const {},
    ContentType.albums => albumIdsByCodec[codec] ?? const {},
    ContentType.albumArtists || ContentType.performingArtists => artistIdsByCodec[codec] ?? const {},
    _ => const {},
  };

  bool matches(BaseItemDto item, ContentType tab, String codec) {
    if (tab == ContentType.tracks) {
      final direct = extractAudioCodec(item);
      if (direct != null) return direct == codec;
    }
    return matchingIdsFor(tab, codec).contains(item.id.raw);
  }
}

String? extractAudioCodec(BaseItemDto track) {
  final stream =
      track.mediaSources?.firstOrNull?.mediaStreams.firstWhereOrNull((s) => s.type == 'Audio') ??
      track.mediaStreams?.firstWhereOrNull((s) => s.type == 'Audio');
  final raw = stream?.codec?.trim();
  if (raw == null || raw.isEmpty) return null;
  return raw.toUpperCase();
}

final libraryCodecIndexProvider = FutureProvider<LibraryCodecIndex>((ref) async {
  final isOffline = ref.watch(finampSettingsProvider.isOffline);
  final libraryId = ref.watch(FinampUserHelper.finampCurrentUserProvider.select((u) => u?.currentView?.id));

  List<BaseItemDto> tracks;
  if (isOffline) {
    final downloadsService = GetIt.instance<DownloadsService>();
    final stubs = await downloadsService.getAllTracks(
      viewFilter: libraryId,
      nullableViewFilters: ref.watch(finampSettingsProvider.showDownloadsWithUnknownLibrary),
    );
    tracks = stubs.map((e) => e.baseItem).nonNulls.toList();
  } else {
    if (libraryId == null) return LibraryCodecIndex.empty;
    final jellyfinApiHelper = GetIt.instance<JellyfinApiHelper>();
    tracks =
        await jellyfinApiHelper.getItems(
          libraryFilter: libraryId,
          includeItemTypes: 'Audio',
          recursive: true,
          fields: 'MediaSources',
        ) ??
        const [];
  }

  final trackIdsByCodec = <String, Set<String>>{};
  final albumIdsByCodec = <String, Set<String>>{};
  final artistIdsByCodec = <String, Set<String>>{};

  for (final track in tracks) {
    final codec = extractAudioCodec(track);
    if (codec == null) continue;
    trackIdsByCodec.putIfAbsent(codec, () => <String>{}).add(track.id.raw);
    if (track.albumId != null) {
      albumIdsByCodec.putIfAbsent(codec, () => <String>{}).add(track.albumId!.raw);
    }
    if (track.artistItems case final artistItems?) {
      for (final artist in artistItems) {
        artistIdsByCodec.putIfAbsent(codec, () => <String>{}).add(artist.id.raw);
      }
    }
    if (track.albumArtists case final albumArtists?) {
      for (final artist in albumArtists) {
        artistIdsByCodec.putIfAbsent(codec, () => <String>{}).add(artist.id.raw);
      }
    }
  }

  final codecs = trackIdsByCodec.keys.toList()..sort();
  return LibraryCodecIndex(
    availableCodecs: codecs,
    trackIdsByCodec: trackIdsByCodec,
    albumIdsByCodec: albumIdsByCodec,
    artistIdsByCodec: artistIdsByCodec,
  );
});

/// Server pages filtered by codec so far, so that loading the next page does
/// not start again from the beginning of the library.
class CodecScan {
  static const _pageSize = 500;

  final List<BaseItemDto> _matches = [];
  int _offset = 0;
  bool _done = false;
  Future<void> _queue = Future<void>.value();

  /// Requests run one after another. Asking for the first page starts over, so
  /// that reloading the list shows new data.
  Future<List<BaseItemDto>> page({
    required int startIndex,
    required int limit,
    required Set<String> matchingIds,
    required Future<List<BaseItemDto>> Function(int offset, int pageSize) fetch,
  }) {
    final result = _queue.then((_) async {
      if (startIndex == 0) {
        _matches.clear();
        _offset = 0;
        _done = false;
      }
      while (!_done && _matches.length < startIndex + limit) {
        final items = await fetch(_offset, _pageSize);
        _matches.addAll(items.where((item) => matchingIds.contains(item.id.raw)));
        _offset += items.length;
        _done = items.length < _pageSize;
      }
      return _matches.skip(startIndex).take(limit).toList();
    });
    _queue = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }
}

/// Keyed by the request, the codec and the current library.
final codecScanProvider = Provider.autoDispose.family<CodecScan, (Object, String, String?)>((_, _) => CodecScan());
