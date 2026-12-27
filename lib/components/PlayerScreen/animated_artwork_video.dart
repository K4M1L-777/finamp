import 'dart:async';
import 'dart:io';

import 'package:finamp/services/external_artwork/external_artwork_provider.dart';
import 'package:finamp/services/external_artwork/external_artwork_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:video_player/video_player.dart';

final _log = Logger('AnimatedArtwork');

/// Which of the two videos suits an area of [size].
String? animatedArtworkPathFor(ExternalArtwork? artwork, Size size) {
  if (artwork == null) return null;
  return size.width / size.height < 0.9
      ? artwork.tallVideoPath ?? artwork.squareVideoPath
      : artwork.squareVideoPath ?? artwork.tallVideoPath;
}

/// A muted, looping video covering its parent.
class AnimatedArtworkVideo extends ConsumerStatefulWidget {
  const AnimatedArtworkVideo({required this.path, this.onReady, super.key});

  final String path;
  final VoidCallback? onReady;

  @override
  ConsumerState<AnimatedArtworkVideo> createState() => _AnimatedArtworkVideoState();
}

class _AnimatedArtworkVideoState extends ConsumerState<AnimatedArtworkVideo> with WidgetsBindingObserver {
  VideoPlayerController? _controller;
  bool _visible = true;
  bool _resumed = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _resumed = state == null || state == AppLifecycleState.resumed;
    unawaited(_open());
  }

  Future<void> _open() async {
    final controller = VideoPlayerController.file(
      File(widget.path),
      // On Android, do not take audio focus away from the music. On iOS this
      // option must stay unset: a mixing session loses the lock screen controls.
      videoPlayerOptions: Platform.isAndroid ? VideoPlayerOptions(mixWithOthers: true) : null,
    );
    try {
      await controller.initialize();
      await controller.setVolume(0);
      await controller.setLooping(true);
    } catch (error, stackTrace) {
      _log.warning('Cannot play animated artwork', error, stackTrace);
      await controller.dispose();
      // Usually a resolution this decoder cannot handle: fetch a smaller one.
      if (mounted && File(widget.path).existsSync()) {
        final container = ProviderScope.containerOf(context, listen: false);
        await container.read(externalArtworkStoreProvider).rejectVideo(widget.path);
        container.invalidate(externalArtworkProvider);
      }
      return;
    }
    if (!mounted) {
      await controller.dispose();
      return;
    }
    setState(() => _controller = controller);
    _updatePlayback();
    widget.onReady?.call();
  }

  void _updatePlayback() {
    final controller = _controller;
    if (controller == null) return;
    unawaited(_visible && _resumed ? controller.play() : controller.pause());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // False while another full screen route covers this one.
    _visible = TickerMode.valuesOf(context).enabled;
    _updatePlayback();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // "inactive" is an unfocused desktop window, which should keep moving.
    _resumed = state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;
    _updatePlayback();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_controller?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) return const SizedBox.shrink();
    return ClipRect(
      child: FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(
          width: controller.value.size.width,
          height: controller.value.size.height,
          child: VideoPlayer(controller),
        ),
      ),
    );
  }
}
