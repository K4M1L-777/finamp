import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum LyricsSourceType {
  imported,
  spicyLyrics,
  biniLyrics,
  genius;

  String get id => name;

  static LyricsSourceType? fromId(String id) {
    for (final value in values) {
      if (value.id == id) return value;
    }
    return null;
  }
}

class LyricsSourceConfig {
  const LyricsSourceConfig({required this.type, this.enabled = true});

  final LyricsSourceType type;
  final bool enabled;

  LyricsSourceConfig copyWith({bool? enabled}) => LyricsSourceConfig(type: type, enabled: enabled ?? this.enabled);

  Map<String, dynamic> toJson() => {'id': type.id, 'enabled': enabled};

  static LyricsSourceConfig? fromJson(Map<String, dynamic> json) {
    final type = json['id'] is String ? LyricsSourceType.fromId(json['id'] as String) : null;
    if (type == null) return null;
    return LyricsSourceConfig(type: type, enabled: json['enabled'] as bool? ?? true);
  }
}

class LyricsSourcesSettings {
  const LyricsSourcesSettings({
    this.sources = defaultSources,
    this.spicyLyricsApiKey = '',
    this.geniusApiKey = '',
    this.appleMusicStyle = false,
    this.downloadLyricsWithMedia = true,
  });

  static const List<LyricsSourceConfig> defaultSources = [
    LyricsSourceConfig(type: LyricsSourceType.imported, enabled: true),
    LyricsSourceConfig(type: LyricsSourceType.spicyLyrics, enabled: true),
    LyricsSourceConfig(type: LyricsSourceType.biniLyrics, enabled: true),
    LyricsSourceConfig(type: LyricsSourceType.genius, enabled: true),
  ];

  final List<LyricsSourceConfig> sources;
  final String spicyLyricsApiKey;
  final String geniusApiKey;
  final bool appleMusicStyle;
  final bool downloadLyricsWithMedia;

  LyricsSourcesSettings copyWith({
    List<LyricsSourceConfig>? sources,
    String? spicyLyricsApiKey,
    String? geniusApiKey,
    bool? appleMusicStyle,
    bool? downloadLyricsWithMedia,
  }) => LyricsSourcesSettings(
    sources: sources ?? this.sources,
    spicyLyricsApiKey: spicyLyricsApiKey ?? this.spicyLyricsApiKey,
    geniusApiKey: geniusApiKey ?? this.geniusApiKey,
    appleMusicStyle: appleMusicStyle ?? this.appleMusicStyle,
    downloadLyricsWithMedia: downloadLyricsWithMedia ?? this.downloadLyricsWithMedia,
  );
}

class LyricsSourcesSettingsNotifier extends Notifier<LyricsSourcesSettings> {
  static const _prefix = 'lyricsSources.';

  @override
  LyricsSourcesSettings build() {
    _load();
    return const LyricsSourcesSettings();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('${_prefix}order');
    var loaded = <LyricsSourceConfig>[];
    if (raw != null) {
      try {
        final decoded = jsonDecode(raw) as List<dynamic>;
        loaded = decoded.whereType<Map<String, dynamic>>().map(LyricsSourceConfig.fromJson).nonNulls.toList();
      } catch (_) {}
    }
    // Ensure every known source appears exactly once (preserving saved order).
    final seen = <LyricsSourceType>{};
    final normalized = <LyricsSourceConfig>[
      for (final entry in loaded)
        if (seen.add(entry.type)) entry,
      for (final fallback in LyricsSourcesSettings.defaultSources)
        if (seen.add(fallback.type)) fallback,
    ];
    state = LyricsSourcesSettings(
      sources: normalized,
      spicyLyricsApiKey: prefs.getString('${_prefix}spicyLyricsApiKey') ?? '',
      geniusApiKey: prefs.getString('${_prefix}geniusApiKey') ?? '',
      appleMusicStyle: prefs.getBool('${_prefix}appleMusicStyle') ?? false,
      downloadLyricsWithMedia: prefs.getBool('${_prefix}downloadLyricsWithMedia') ?? true,
    );
  }

  Future<void> update(LyricsSourcesSettings value) async {
    state = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('${_prefix}order', jsonEncode(value.sources.map((e) => e.toJson()).toList()));
    await prefs.setString('${_prefix}spicyLyricsApiKey', value.spicyLyricsApiKey.trim());
    await prefs.setString('${_prefix}geniusApiKey', value.geniusApiKey.trim());
    await prefs.setBool('${_prefix}appleMusicStyle', value.appleMusicStyle);
    await prefs.setBool('${_prefix}downloadLyricsWithMedia', value.downloadLyricsWithMedia);
  }

  Future<void> reset() => update(const LyricsSourcesSettings());
}

final lyricsSourcesSettingsProvider = NotifierProvider<LyricsSourcesSettingsNotifier, LyricsSourcesSettings>(
  LyricsSourcesSettingsNotifier.new,
);
