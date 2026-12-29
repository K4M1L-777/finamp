import 'dart:io';

import 'package:file_sizes/file_sizes.dart';
import 'package:finamp/components/finamp_app_bar_back_button.dart';
import 'package:finamp/services/external_artwork/external_artwork_provider.dart';
import 'package:finamp/services/external_artwork/external_artwork_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../extensions/localizations.dart';

class ExternalArtworkSettingsScreen extends ConsumerStatefulWidget {
  const ExternalArtworkSettingsScreen({super.key});

  static const routeName = "/settings/external-artwork";

  @override
  ConsumerState<ExternalArtworkSettingsScreen> createState() => _ExternalArtworkSettingsScreenState();
}

class _ExternalArtworkSettingsScreenState extends ConsumerState<ExternalArtworkSettingsScreen> {
  late Future<int> _cacheSize = ref.read(externalArtworkStoreProvider).size();

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(externalArtworkSettingsProvider);
    final notifier = ref.read(externalArtworkSettingsProvider.notifier);
    final artwork = ref.watch(currentExternalArtworkProvider);

    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.externalArtworksTitle), leading: FinampAppBarBackButton()),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 200.0),
        children: [
          SwitchListTile.adaptive(
            title: Text(context.l10n.externalArtworksEnable),
            subtitle: Text(context.l10n.externalArtworksEnableSubtitle),
            value: settings.enabled,
            onChanged: (value) => notifier.update(settings.copyWith(enabled: value)),
          ),
          SwitchListTile.adaptive(
            title: Text(context.l10n.animatedArtworks),
            subtitle: Text(context.l10n.animatedArtworksSubtitle),
            value: settings.animated,
            onChanged: settings.enabled ? (value) => notifier.update(settings.copyWith(animated: value)) : null,
          ),
          if (Platform.isAndroid)
            SwitchListTile.adaptive(
              title: Text(context.l10n.artworkOverLockScreen),
              subtitle: Text(context.l10n.artworkOverLockScreenSubtitle),
              value: settings.showOverLockScreen,
              onChanged: settings.animatedEnabled
                  ? (value) => notifier.update(settings.copyWith(showOverLockScreen: value))
                  : null,
            ),
          ListTile(
            title: Text(context.l10n.appleMusicStorefront),
            subtitle: TextFormField(
              key: ValueKey(settings.storefront),
              initialValue: settings.storefront,
              maxLength: 2,
              autocorrect: false,
              onFieldSubmitted: (value) {
                final code = value.trim().toLowerCase();
                if (RegExp(r'^[a-z]{2}$').hasMatch(code)) {
                  notifier.update(settings.copyWith(storefront: code));
                }
              },
            ),
          ),
          if (settings.enabled)
            ListTile(
              title: Text(context.l10n.externalArtworkCurrentMatch),
              subtitle: Text(artwork?.matchedTitle ?? context.l10n.externalArtworkNoMatch),
              trailing: artwork?.isAnimated ?? false ? const Icon(Icons.movie_outlined) : null,
            ),
          ListTile(
            title: Text(context.l10n.externalArtworkClearCache),
            subtitle: FutureBuilder<int>(
              future: _cacheSize,
              builder: (context, snapshot) => Text(snapshot.hasData ? FileSize.getSize(snapshot.data!) : '…'),
            ),
            trailing: const Icon(Icons.delete_outline),
            onTap: () async {
              final store = ref.read(externalArtworkStoreProvider);
              await store.clear();
              ref.invalidate(externalArtworkProvider);
              if (mounted) {
                setState(() {
                  _cacheSize = store.size();
                });
              }
            },
          ),
        ],
      ),
    );
  }
}
