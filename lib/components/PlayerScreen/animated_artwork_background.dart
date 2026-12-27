import 'dart:async';

import 'package:finamp/services/external_artwork/external_artwork_provider.dart';
import 'package:finamp/services/external_artwork/external_artwork_settings.dart';
import 'package:finamp/services/external_artwork/platform_artwork.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'android_lock_view.dart';
import 'player_split_screen_scaffold.dart';
import 'animated_artwork_video.dart';

/// Full screen animated artwork behind the player.
class AnimatedArtworkBackground extends ConsumerStatefulWidget {
  const AnimatedArtworkBackground({super.key});

  @override
  ConsumerState<AnimatedArtworkBackground> createState() => _AnimatedArtworkBackgroundState();
}

class _AnimatedArtworkBackgroundState extends ConsumerState<AnimatedArtworkBackground> {
  late final StateController<Set<Object>> _tokens = ref.read(readyAnimatedArtworkTokensProvider.notifier);
  final Object _token = Object();
  String? _readyPath;
  AndroidLockGuard? _lockGuard;

  void _setVisible(bool value) {
    // Providers must not be modified while the tree is being built or torn down.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_tokens.mounted) return;
      final current = _tokens.state;
      final has = current.contains(_token);
      if (value && !has) {
        _tokens.state = {...current, _token};
      } else if (!value && has) {
        _tokens.state = {...current}..remove(_token);
      }
    });
  }

  void _setOverLockScreen(bool value) {
    if (value == (_lockGuard != null)) return;
    if (value) {
      _lockGuard = AndroidLockGuard()..start();
      unawaited(setShowOverLockScreen(true));
    } else {
      final guard = _lockGuard!;
      _lockGuard = null;
      // Keep the lock view up until the app can no longer appear above the lock
      // screen, so that nothing behind it shows in between.
      unawaited(setShowOverLockScreen(false).whenComplete(guard.stop));
    }
  }

  @override
  void initState() {
    super.initState();
    _tokens;
  }

  @override
  void dispose() {
    _setOverLockScreen(false);
    _setVisible(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(externalArtworkSettingsProvider);
    final artwork = ref.watch(currentExternalArtworkProvider);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final loading = ref.watch(currentExternalArtworkLoadingProvider);
    final visible = ref.watch(animatedArtworkVisibleProvider);

    return Positioned.fill(
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Wide / landscape windows render the animated artwork inside the
          // album card instead of stretching it across the full screen.
          final isWide = constraints.maxWidth > constraints.maxHeight * 1.15;
          final path = settings.animatedEnabled && !reduceMotion && !isWide
              ? animatedArtworkPathFor(artwork, constraints.biggest)
              : null;
          if (path != _readyPath && _readyPath != null) {
            _readyPath = null;
            _setVisible(false);
          }
          // The split screen player sits outside of the navigator, so the lock
          // view could not cover it.
          final allowOverLock = path != null && settings.showOverLockScreen && !usingPlayerSplitScreen;
          // Do not flicker while the next album is being looked up.
          if (!(loading && settings.showOverLockScreen)) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _setOverLockScreen(allowOverLock);
            });
          }
          if (path == null) return const SizedBox.shrink();
          final base = Theme.brightnessOf(context) == Brightness.dark ? Colors.black : Colors.white;
          return Stack(
            fit: StackFit.expand,
            children: [
              AnimatedArtworkVideo(
                key: ValueKey(path),
                path: path,
                onReady: () {
                  _readyPath = path;
                  _setVisible(true);
                },
              ),
              // Keeps the title and controls readable.
              if (visible)
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: constraints.maxWidth > constraints.maxHeight * 1.15
                        ? LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            stops: const [0.0, 0.18],
                            colors: [
                              base.withValues(alpha: 0.55),
                              base.withValues(alpha: 0.0),
                            ],
                          )
                        : LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            stops: const [0.0, 0.2, 0.55, 1.0],
                            colors: [
                              base.withValues(alpha: 0.55),
                              base.withValues(alpha: 0.0),
                              base.withValues(alpha: 0.25),
                              base.withValues(alpha: 0.85),
                            ],
                          ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
