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
  final List<VideoPlayerController?> _controllers = [null, null];
  int _activeIndex = 0;
  bool _swapping = false;
  Timer? _resumeTimer;
  bool _visible = true;
  bool _resumed = true;

  VideoPlayerController? get _activeController => _controllers[_activeIndex];
  // Off: one decoder with native looping. The pause the second one was hiding
  // came from video files not starting at zero, see mp4_timestamps.dart.
  bool get _useDualLoop => false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _resumed = state == null || state == AppLifecycleState.resumed;
    unawaited(_open());
  }

  Future<VideoPlayerController> _createInitializedController({required bool looping}) async {
    final controller = VideoPlayerController.file(
      File(widget.path),
      // On Android, do not take audio focus away from the music. On iOS this
      // option must stay unset: a mixing session loses the lock screen controls.
      videoPlayerOptions: Platform.isAndroid ? VideoPlayerOptions(mixWithOthers: true) : null,
    );
    await controller.initialize();
    await controller.setVolume(0);
    await controller.setLooping(looping);
    return controller;
  }

  Future<void> _open() async {
    VideoPlayerController primary;
    try {
      primary = await _createInitializedController(looping: !_useDualLoop);
    } catch (error, stackTrace) {
      _log.warning('Cannot play animated artwork', error, stackTrace);
      // Usually a resolution this decoder cannot handle: fetch a smaller one.
      if (mounted && File(widget.path).existsSync()) {
        final container = ProviderScope.containerOf(context, listen: false);
        await container.read(externalArtworkStoreProvider).rejectVideo(widget.path);
        container.invalidate(externalArtworkProvider);
      }
      return;
    }
    if (!mounted) {
      await primary.dispose();
      return;
    }
    primary.addListener(_onControllerUpdate);
    _controllers[0] = primary;
    setState(() {});
    _updatePlayback();
    widget.onReady?.call();

    if (_useDualLoop && primary.value.duration > const Duration(milliseconds: 600)) {
      try {
        final secondary = await _createInitializedController(looping: false);
        if (!mounted) {
          await secondary.dispose();
          return;
        }
        secondary.addListener(_onControllerUpdate);
        _controllers[1] = secondary;
        if (mounted) setState(() {});
      } catch (error) {
        _log.fine('Secondary loop controller unavailable, falling back to single loop', error);
        await primary.setLooping(true);
      }
    } else if (_useDualLoop) {
      await primary.setLooping(true);
    }
  }

  void _swapToStandby() {
    if (_swapping) return;
    final current = _controllers[_activeIndex];
    final nextIndex = 1 - _activeIndex;
    final next = _controllers[nextIndex];
    if (current == null || next == null || !next.value.isInitialized) return;

    _swapping = true;
    unawaited(next.play());
    setState(() {
      _activeIndex = nextIndex;
    });

    Future<void>.delayed(const Duration(milliseconds: 80), () async {
      try {
        if (!mounted) return;
        await current.pause();
        await current.seekTo(Duration.zero);
      } finally {
        _swapping = false;
      }
    });
  }

  void _onControllerUpdate() {
    final controller = _activeController;
    if (controller == null || !mounted) return;
    if (controller.value.hasError) {
      _log.warning('Animated artwork playback error: ${controller.value.errorDescription}');
      return;
    }

    final shouldPlay = _visible && _resumed && controller.value.isInitialized;
    if (!shouldPlay) return;

    if (_useDualLoop && _controllers[1] != null && !_swapping) {
      final duration = controller.value.duration;
      final position = controller.value.position;
      if (duration > Duration.zero &&
          (controller.value.isCompleted || position >= duration - const Duration(milliseconds: 120))) {
        _swapToStandby();
        return;
      }
    }

    if (controller.value.isPlaying || controller.value.isBuffering) {
      _resumeTimer?.cancel();
      _resumeTimer = null;
      return;
    }
    // Wait briefly so native looping can wrap around cleanly without being
    // interrupted by an extra play() call.
    _resumeTimer ??= Timer(const Duration(milliseconds: 250), () {
      _resumeTimer = null;
      final current = _activeController;
      if (!mounted || current == null) return;
      if (_visible &&
          _resumed &&
          current.value.isInitialized &&
          !current.value.isPlaying &&
          !current.value.isBuffering) {
        unawaited(current.play());
      }
    });
  }

  void _updatePlayback() {
    final controller = _activeController;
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
    for (var i = 0; i < _controllers.length; i++) {
      final controller = _controllers[i];
      _controllers[i] = null;
      controller?.removeListener(_onControllerUpdate);
      unawaited(controller?.dispose());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = _activeController;
    if (active == null || active.value.size.isEmpty) {
      return const SizedBox.shrink();
    }
    final videoSize = active.value.size;
    final videoAspect = videoSize.width / videoSize.height;

    Widget buildPlayerSurface(VideoPlayerController controller) => FittedBox(
      fit: BoxFit.cover,
      child: SizedBox(
        width: videoSize.width,
        height: videoSize.height,
        child: RepaintBoundary(child: VideoPlayer(controller)),
      ),
    );

    final standbyIndex = 1 - _activeIndex;
    final standby = _controllers[standbyIndex];
    final video = (standby != null && standby.value.isInitialized)
        ? Stack(
            fit: StackFit.expand,
            children: [
              // Keep standby surface underneath so frame 0 is pre-decoded and ready.
              Positioned.fill(child: buildPlayerSurface(standby)),
              Positioned.fill(child: buildPlayerSurface(active)),
            ],
          )
        : buildPlayerSurface(active);

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final maxHeight = constraints.maxHeight;
        if (maxWidth <= 0 || maxHeight <= 0) return const SizedBox.shrink();
        final containerAspect = maxWidth / maxHeight;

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
