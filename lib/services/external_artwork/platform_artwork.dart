import 'dart:io';

import 'package:finamp/services/queue_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:get_it/get_it.dart';
import 'package:logging/logging.dart';

import 'external_artwork_provider.dart';
import 'external_artwork_settings.dart';

final _log = Logger('PlatformArtwork');

/// iOS: animated artwork in MPNowPlayingInfoCenter (see AppDelegate.swift).
/// Android: showing the app above the lock screen (see MainActivity.kt).
const lockScreenArtworkChannel = MethodChannel('com.unicornsonlsd.finamp/lock_screen_artwork');

Future<void> _invoke(String method, [Object? arguments]) async {
  try {
    await lockScreenArtworkChannel.invokeMethod<void>(method, arguments);
  } catch (error) {
    _log.warning('$method failed', error);
  }
}

/// Keeps the iOS lock screen in step with the playing album.
void startLockScreenArtworkSync(ProviderContainer container) {
  if (!Platform.isIOS) return;
  void sync() {
    final artwork = container.read(currentExternalArtworkProvider);
    final settings = container.read(externalArtworkSettingsProvider);
    final track = GetIt.instance<QueueService>().getCurrentTrack()?.baseItem;
    if (artwork == null || !artwork.isAnimated || !settings.animatedEnabled || track == null) {
      _invoke('clearAnimatedArtwork');
    } else {
      _invoke('setAnimatedArtwork', {
        'albumTitle': track.album,
        'square': artwork.squareVideoPath,
        'tall': artwork.tallVideoPath,
      });
    }
  }

  container.listen(currentExternalArtworkProvider, (_, _) => sync());
  container.listen(externalArtworkSettingsProvider, (_, _) => sync());
}

Future<void> setShowOverLockScreen(bool value) async {
  if (Platform.isAndroid) await _invoke('setShowOverLockScreen', value);
}

Future<void> requestUnlock() async {
  if (Platform.isAndroid) await _invoke('requestUnlock');
}
