import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/queue_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:get_it/get_it.dart';

import 'lyrics/lyrics_provider.dart';
import 'metadata_provider.dart';

/// Provider to handle pre-fetching metadata for upcoming tracks
final currentTrackMetadataProvider = AutoDisposeProvider<AsyncValue<MetadataProvider?>>((ref) {
  final List<FinampQueueItem> precacheItems = GetIt.instance<QueueService>().peekQueue(
    next: 3,
    previous: 1,
    current: true,
  );
  for (final itemToPrecache in precacheItems) {
    BaseItemDto? base = itemToPrecache.baseItem;
    ref.listen(metadataProvider(base), (_, _) {});
    ref.read(
      metadataProvider(base),
    ); // forces it even in background https://github.com/rrousselGit/riverpod/issues/2671
    ref.listen(lyricsProvider(base), (_, _) {});
    ref.read(lyricsProvider(base));
  }

  final currentTrack = ref.watch(currentTrackProvider).value;
  if (currentTrack?.baseItem != null) {
    return ref.watch(metadataProvider(currentTrack!.baseItem));
  }
  return const AsyncValue.data(null);
});

/// Lyrics of the playing track.
final currentTrackLyricsProvider = Provider.autoDispose<AsyncValue<LyricDto?>>((ref) {
  final track = ref.watch(currentTrackProvider).value?.baseItem;
  if (track == null) return const AsyncValue.data(null);
  return ref.watch(lyricsProvider(track));
});

final currentTrackProvider = StreamProvider((_) => GetIt.instance<QueueService>().getCurrentTrackStream());
