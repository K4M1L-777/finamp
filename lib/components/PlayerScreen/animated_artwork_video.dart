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
  const AnimatedArtworkVideo({required this.path, this.onReady, this.adaptive = true, super.key});

  final String path;
  final VoidCallback? onReady;

  /// When true, adapts to wide/tall containers with a soft edge fade instead of
  /// cropping heavily with [BoxFit.cover].
  final bool adaptive;

  @override
  ConsumerState<AnimatedArtworkVideo> createState() => _AnimatedArtworkVideoState();
}

class _AnimatedArtworkVideoState extends ConsumerState<AnimatedArtworkVideo> with WidgetsBindingObserver {
  VideoPlayerController? _controller;
  Timer? _resumeTimer;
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
    controller.addListener(_onControllerUpdate);
    setState(() => _controller = controller);
    _updatePlayback();
    widget.onReady?.call();
  }

  void _onControllerUpdate() {
    final controller = _controller;
    if (controller == null || !mounted) return;
    if (controller.value.hasError) {
      _log.warning('Animated artwork playback error: ${controller.value.errorDescription}');
      return;
    }
    final shouldPlay = _visible && _resumed && controller.value.isInitialized;
    if (!shouldPlay || controller.value.isPlaying || controller.value.isBuffering) {
      _resumeTimer?.cancel();
      _resumeTimer = null;
      return;
    }
    // Wait briefly so native ExoPlayer looping (REPEAT_MODE_ONE) can wrap
    // around cleanly without being interrupted by an extra play() call.
    _resumeTimer ??= Timer(const Duration(milliseconds: 250), () {
      _resumeTimer = null;
      final current = _controller;
      if (!mounted || current == null) return;
      if (_visible && _resumed && current.value.isInitialized && !current.value.isPlaying && !current.value.isBuffering) {
        unawaited(current.play());
      }
    });
  }

  void _updatePlayback() {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    final shouldPlay = _visible && _resumed;
    if (shouldPlay && !controller.value.isPlaying) {
      unawaited(controller.play());
    } else if (!shouldPlay && controller.value.isPlaying) {
      _resumeTimer?.cancel();
      _resumeTimer = null;
      unawaited(controller.pause());
    }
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
    _resumeTimer?.cancel();
    _resumeTimer = null;
    final controller = _controller;
    _controller = null;
    controller?.removeListener(_onControllerUpdate);
    unawaited(controller?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null || controller.value.size.isEmpty) {
      return const SizedBox.shrink();
    }
    final videoSize = controller.value.size;
    final videoAspect = videoSize.width / videoSize.height;

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final maxHeight = constraints.maxHeight;
        if (maxWidth <= 0 || maxHeight <= 0) return const SizedBox.shrink();
        final containerAspect = maxWidth / maxHeight;

        final video = FittedBox(
          fit: BoxFit.cover,
          child: SizedBox(
            width: videoSize.width,
            height: videoSize.height,
            child: RepaintBoundary(child: VideoPlayer(controller)),
          ),
        );

        if (!widget.adaptive) {
          return ClipRect(child: video);
        }

        // Wide / landscape container: fit full height on the left and fade the
        // right edge into the background behind the controls.
        if (containerAspect > videoAspect * 1.15) {
          final width = (maxHeight * videoAspect).clamp(0.0, maxWidth);
          return Align(
            alignment: Alignment.centerLeft,
            child: SizedBox(
              width: width,
              height: maxHeight,
              child: ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (bounds) => LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  stops: const [0.0, 0.50, 0.66, 0.80, 0.91, 1.0],
                  colors: [
                    Colors.white,
                    Colors.white,
                    Colors.white.withValues(alpha: 0.82),
                    Colors.white.withValues(alpha: 0.44),
                    Colors.white.withValues(alpha: 0.14),
                    Colors.transparent,
                  ],
                ).createShader(bounds),
                child: ClipRect(child: video),
              ),
            ),
          );
        }

        // Tall / portrait container: fit full width at the top and fade the
        // bottom edge into the background behind the controls.
        if (containerAspect < videoAspect * 0.85) {
          final height = (maxWidth / videoAspect).clamp(0.0, maxHeight);
          return Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: maxWidth,
              height: height,
              child: ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (bounds) => LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.0, 0.62, 0.76, 0.87, 0.95, 1.0],
                  colors: [
                    Colors.white,
                    Colors.white,
                    Colors.white.withValues(alpha: 0.82),
                    Colors.white.withValues(alpha: 0.42),
                    Colors.white.withValues(alpha: 0.12),
                    Colors.transparent,
                  ],
                ).createShader(bounds),
                child: ClipRect(child: video),
              ),
            ),
          );
        }

        return ClipRect(child: video);
      },
    );
  }
}
