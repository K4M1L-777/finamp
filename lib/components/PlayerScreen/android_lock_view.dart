import 'dart:async';
import 'dart:io';

import 'package:finamp/components/global_snackbar.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/services/external_artwork/external_artwork_provider.dart';
import 'package:finamp/services/external_artwork/platform_artwork.dart';
import 'package:finamp/services/music_player_background_task.dart';
import 'package:finamp/services/queue_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:get_it/get_it.dart';

import 'animated_artwork_video.dart';

/// While Finamp may appear above the Android lock screen, this covers the app
/// with [_AndroidLockView] for as long as the device is locked, so that the
/// library and settings cannot be reached without unlocking.
class AndroidLockGuard {
  Route<void>? _route;

  static AndroidLockGuard? _active;

  void start() {
    if (!Platform.isAndroid) return;
    _active = this;
    lockScreenArtworkChannel.setMethodCallHandler((call) async {
      if (call.method == 'lockStateChanged') _active?._setLocked(call.arguments == true);
    });
  }

  void stop() {
    if (_active == this) {
      _active = null;
      lockScreenArtworkChannel.setMethodCallHandler(null);
    }
    _setLocked(false);
  }

  void _setLocked(bool locked) {
    final navigator = GlobalSnackbar.navigatorState;
    if (navigator == null) return;
    if (locked && _route == null) {
      final route = PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => const _AndroidLockView(),
      );
      _route = route;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_route == route && navigator.mounted) {
          unawaited(navigator.push(route));
        }
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    } else if (!locked && _route != null) {
      final route = _route!;
      _route = null;
      // May be called while the tree is being torn down.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) navigator.removeRoute(route);
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }
}

class _AndroidLockView extends ConsumerWidget {
  const _AndroidLockView();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final queueService = GetIt.instance<QueueService>();
    final audioService = GetIt.instance<MusicPlayerBackgroundTask>();
    final artwork = ref.watch(currentExternalArtworkProvider);
    final path = animatedArtworkPathFor(artwork, MediaQuery.sizeOf(context));

    Widget button(IconData icon, VoidCallback onPressed, {double size = 48}) =>
        IconButton(onPressed: onPressed, iconSize: size, color: Colors.white, icon: Icon(icon));

    return PopScope(
      canPop: false,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Material(
          color: Colors.black,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (path != null) AnimatedArtworkVideo(key: ValueKey(path), path: path),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.center,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Colors.black87],
                  ),
                ),
              ),
              SafeArea(
                child: StreamBuilder<FinampQueueInfo?>(
                  stream: queueService.getQueueStream(),
                  initialData: queueService.getQueue(),
                  builder: (context, snapshot) {
                    final item = snapshot.data?.currentTrack?.item;
                    return Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        for (final (text, size) in [(item?.title, 22.0), (item?.artist, 16.0)])
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            child: Text(
                              text ?? '',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: Colors.white, fontSize: size),
                            ),
                          ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            button(Icons.skip_previous_rounded, () => queueService.skipByOffset(-1)),
                            StreamBuilder(
                              stream: audioService.playbackState,
                              builder: (context, state) => button(
                                state.data?.playing ?? false ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                () => unawaited(audioService.togglePlayback()),
                                size: 72,
                              ),
                            ),
                            button(Icons.skip_next_rounded, () => queueService.skipByOffset(1)),
                          ],
                        ),
                        button(Icons.lock_open_rounded, requestUnlock, size: 28),
                        const SizedBox(height: 24),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
