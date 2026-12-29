import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum ExternalArtworkDownloadNetwork {
  wifiOnly,
  cellularOnly,
  wifiAndCellular;

  static ExternalArtworkDownloadNetwork fromName(String? raw) =>
      values.firstWhere((e) => e.name == raw, orElse: () => wifiOnly);
}

/// Stored in shared preferences rather than in FinampSettings, to keep the
/// feature self contained.
class ExternalArtworkSettings {
  const ExternalArtworkSettings({
    this.enabled = false,
    this.animated = true,
    this.storefront = 'us',
    this.showOverLockScreen = false,
    this.downloadNetwork = ExternalArtworkDownloadNetwork.wifiOnly,
  });

  final bool enabled;
  final bool animated;

  /// Two letter Apple Music country code.
  final String storefront;

  /// Android only.
  final bool showOverLockScreen;

  /// Network types allowed for downloading external & animated artworks.
  final ExternalArtworkDownloadNetwork downloadNetwork;

  bool get animatedEnabled => enabled && animated;

  ExternalArtworkSettings copyWith({
    bool? enabled,
    bool? animated,
    String? storefront,
    bool? showOverLockScreen,
    ExternalArtworkDownloadNetwork? downloadNetwork,
  }) => ExternalArtworkSettings(
    enabled: enabled ?? this.enabled,
    animated: animated ?? this.animated,
    storefront: storefront ?? this.storefront,
    showOverLockScreen: showOverLockScreen ?? this.showOverLockScreen,
    downloadNetwork: downloadNetwork ?? this.downloadNetwork,
  );
}

String _deviceStorefront() {
  final match = RegExp(r'^[a-z]{2,3}[_-](?:[A-Za-z]{4}[_-])?([A-Z]{2})').firstMatch(Platform.localeName);
  return match?.group(1)!.toLowerCase() ?? 'us';
}

class ExternalArtworkSettingsNotifier extends Notifier<ExternalArtworkSettings> {
  static const _prefix = 'externalArtwork.';

  @override
  ExternalArtworkSettings build() {
    _load();
    return ExternalArtworkSettings(storefront: _deviceStorefront());
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    state = ExternalArtworkSettings(
      enabled: prefs.getBool('${_prefix}enabled') ?? false,
      animated: prefs.getBool('${_prefix}animated') ?? true,
      storefront: prefs.getString('${_prefix}storefront') ?? _deviceStorefront(),
      showOverLockScreen: prefs.getBool('${_prefix}showOverLockScreen') ?? false,
      downloadNetwork: ExternalArtworkDownloadNetwork.fromName(prefs.getString('${_prefix}downloadNetwork')),
    );
  }

  Future<void> update(ExternalArtworkSettings value) async {
    state = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('${_prefix}enabled', value.enabled);
    await prefs.setBool('${_prefix}animated', value.animated);
    await prefs.setString('${_prefix}storefront', value.storefront);
    await prefs.setBool('${_prefix}showOverLockScreen', value.showOverLockScreen);
    await prefs.setString('${_prefix}downloadNetwork', value.downloadNetwork.name);
  }
}

final externalArtworkSettingsProvider = NotifierProvider<ExternalArtworkSettingsNotifier, ExternalArtworkSettings>(
  ExternalArtworkSettingsNotifier.new,
);
