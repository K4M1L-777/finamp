import 'package:finamp/components/SettingsScreen/finamp_settings_dropdown.dart';
import 'package:finamp/components/finamp_app_bar_back_button.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

import '../extensions/localizations.dart';
import '../models/finamp_models.dart';
import '../services/finamp_settings_helper.dart';
import '../services/lyrics/lyrics_sources_settings.dart';

class LyricsSettingsScreen extends ConsumerStatefulWidget {
  const LyricsSettingsScreen({super.key});
  static const routeName = "/settings/lyrics";
  @override
  ConsumerState<LyricsSettingsScreen> createState() => _LyricsSettingsScreenState();
}

class _LyricsSettingsScreenState extends ConsumerState<LyricsSettingsScreen> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(AppLocalizations.of(context)!.lyricsScreen),
        leading: FinampAppBarBackButton(),
        actions: [
          FinampSettingsHelper.makeSettingsResetButtonWithDialog(context, () {
            FinampSettingsHelper.resetLyricsSettings();
            ref.read(lyricsSourcesSettingsProvider.notifier).reset();
          }),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 200.0),
        children: const [
          AppleMusicLyricsStyleToggle(),
          ShowLyricsTimestampsToggle(),
          ShowLyricsScreenAlbumPreludeToggle(),
          LyricsAlignmentSelector(),
          LyricsFontSizeSelector(),
          Divider(height: 32),
          LyricsSourcesSection(),
        ],
      ),
    );
  }
}

class AppleMusicLyricsStyleToggle extends ConsumerWidget {
  const AppleMusicLyricsStyleToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(lyricsSourcesSettingsProvider);
    final notifier = ref.read(lyricsSourcesSettingsProvider.notifier);
    return SwitchListTile.adaptive(
      title: const Text('Apple Music lyrics style'),
      subtitle: const Text('Bold dynamic lyrics with blurred inactive lines and smooth word-by-word fill'),
      value: settings.appleMusicStyle,
      onChanged: (value) => notifier.update(settings.copyWith(appleMusicStyle: value)),
    );
  }
}

class ShowLyricsTimestampsToggle extends ConsumerWidget {
  const ShowLyricsTimestampsToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SwitchListTile.adaptive(
      title: Text(AppLocalizations.of(context)!.showLyricsTimestampsTitle),
      subtitle: Text(AppLocalizations.of(context)!.showLyricsTimestampsSubtitle),
      value: ref.watch(finampSettingsProvider.showLyricsTimestamps),
      onChanged: FinampSetters.setShowLyricsTimestamps,
    );
  }
}

class LyricsAlignmentSelector extends ConsumerWidget {
  const LyricsAlignmentSelector({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListTile(
      title: Text(AppLocalizations.of(context)!.lyricsAlignmentTitle),
      subtitle: Column(
        spacing: 4.0,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(AppLocalizations.of(context)!.lyricsAlignmentSubtitle),
          FinampSettingsDropdown<LyricsAlignment>(
            dropdownItems: LyricsAlignment.values
                .map(
                  (e) => DropdownMenuEntry<LyricsAlignment>(
                    value: e,
                    label: e.toLocalisedString(context.l10n),
                    leadingIcon: switch (e) {
                      LyricsAlignment.start => Icon(
                        Directionality.of(context) == TextDirection.rtl
                            ? TablerIcons.align_right
                            : TablerIcons.align_left,
                      ),
                      LyricsAlignment.center => const Icon(TablerIcons.align_center),
                      LyricsAlignment.end => Icon(
                        Directionality.of(context) == TextDirection.rtl
                            ? TablerIcons.align_left
                            : TablerIcons.align_right,
                      ),
                    },
                  ),
                )
                .toList(),
            selectedValue: ref.watch(finampSettingsProvider.lyricsAlignment),
            onSelected: FinampSetters.setLyricsAlignment.ifNonNull,
          ),
        ],
      ),
    );
  }
}

class LyricsFontSizeSelector extends ConsumerWidget {
  const LyricsFontSizeSelector({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListTile(
      title: Text(AppLocalizations.of(context)!.lyricsFontSizeTitle),
      subtitle: Column(
        spacing: 4.0,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(AppLocalizations.of(context)!.lyricsFontSizeSubtitle),
          FinampSettingsDropdown<LyricsFontSize>(
            dropdownItems: LyricsFontSize.values
                .map((e) => DropdownMenuEntry<LyricsFontSize>(value: e, label: e.toLocalisedString(context.l10n)))
                .toList(),
            selectedValue: ref.watch(finampSettingsProvider.lyricsFontSize),
            onSelected: FinampSetters.setLyricsFontSize.ifNonNull,
          ),
        ],
      ),
    );
  }
}

class ShowLyricsScreenAlbumPreludeToggle extends ConsumerWidget {
  const ShowLyricsScreenAlbumPreludeToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SwitchListTile.adaptive(
      title: Text(AppLocalizations.of(context)!.showLyricsScreenAlbumPreludeTitle),
      subtitle: Text(AppLocalizations.of(context)!.showLyricsScreenAlbumPreludeSubtitle),
      value: ref.watch(finampSettingsProvider.showLyricsScreenAlbumPrelude),
      onChanged: FinampSetters.setShowLyricsScreenAlbumPrelude,
    );
  }
}

class LyricsSourcesSection extends ConsumerWidget {
  const LyricsSourcesSection({super.key});

  String _title(LyricsSourceType type) => switch (type) {
    LyricsSourceType.imported => 'Imported lyrics',
    LyricsSourceType.spicyLyrics => 'Spicy Lyrics',
    LyricsSourceType.biniLyrics => 'BiniLyrics',
    LyricsSourceType.genius => 'Genius',
  };

  String _subtitle(LyricsSourceType type) => switch (type) {
    LyricsSourceType.imported => 'Embedded tags & .lrc files from your Jellyfin library / downloads',
    LyricsSourceType.spicyLyrics => 'Word-synced lyrics from api.spicylyrics.org (requires API key)',
    LyricsSourceType.biniLyrics => 'Word & line-synced TTML lyrics from lrc.red',
    LyricsSourceType.genius => 'Unsynced lyrics from genius.com',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(lyricsSourcesSettingsProvider);
    final notifier = ref.read(lyricsSourcesSettingsProvider.notifier);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: Text(
            'Lyrics sources (asked in order)',
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        ReorderableListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          itemCount: settings.sources.length,
          onReorder: (oldIndex, newIndex) {
            final updated = List<LyricsSourceConfig>.of(settings.sources);
            if (newIndex > oldIndex) newIndex -= 1;
            final moved = updated.removeAt(oldIndex);
            updated.insert(newIndex, moved);
            notifier.update(settings.copyWith(sources: updated));
          },
          itemBuilder: (context, index) {
            final entry = settings.sources[index];
            return ListTile(
              key: ValueKey(entry.type),
              leading: ReorderableDragStartListener(
                index: index,
                child: const Icon(Icons.drag_handle),
              ),
              title: Text('${index + 1}. ${_title(entry.type)}'),
              subtitle: Text(_subtitle(entry.type)),
              trailing: Switch.adaptive(
                value: entry.enabled,
                onChanged: (enabled) {
                  final updated = [
                    for (var i = 0; i < settings.sources.length; i++)
                      if (i == index) entry.copyWith(enabled: enabled) else settings.sources[i],
                  ];
                  notifier.update(settings.copyWith(sources: updated));
                },
              ),
            );
          },
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: TextFormField(
            key: ValueKey('spicy_${settings.spicyLyricsApiKey}'),
            initialValue: settings.spicyLyricsApiKey,
            decoration: const InputDecoration(
              labelText: 'Spicy Lyrics API key (optional)',
              hintText: 'Bearer key from developers.spicylyrics.org',
              border: OutlineInputBorder(),
            ),
            onFieldSubmitted: (value) => notifier.update(settings.copyWith(spicyLyricsApiKey: value.trim())),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: TextFormField(
            key: ValueKey('genius_${settings.geniusApiKey}'),
            initialValue: settings.geniusApiKey,
            decoration: const InputDecoration(
              labelText: 'Genius API token (optional)',
              hintText: 'Client access token from genius.com/api-clients',
              border: OutlineInputBorder(),
            ),
            onFieldSubmitted: (value) => notifier.update(settings.copyWith(geniusApiKey: value.trim())),
          ),
        ),
      ],
    );
  }
}
