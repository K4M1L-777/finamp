import 'dart:io';

import 'package:file_sizes/file_sizes.dart';
import 'package:finamp/components/finamp_app_bar_back_button.dart';
import 'package:finamp/services/external_artwork/external_artwork_provider.dart';
import 'package:finamp/services/external_artwork/external_artwork_settings.dart';
import 'package:finamp/services/external_artwork/external_artwork_store.dart';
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
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton.icon(
                  icon: const Icon(Icons.checklist_outlined),
                  label: const Text('Manage'),
                  onPressed: () async {
                    await Navigator.of(context).push(
                      MaterialPageRoute<void>(builder: (_) => const _ManageExternalArtworksScreen()),
                    );
                    if (mounted) {
                      setState(() {
                        _cacheSize = ref.read(externalArtworkStoreProvider).size();
                      });
                    }
                  },
                ),
                const SizedBox(width: 4),
                const Icon(Icons.delete_outline),
              ],
            ),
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

class _ManageExternalArtworksScreen extends ConsumerStatefulWidget {
  const _ManageExternalArtworksScreen();

  @override
  ConsumerState<_ManageExternalArtworksScreen> createState() => _ManageExternalArtworksScreenState();
}

class _ManageExternalArtworksScreenState extends ConsumerState<_ManageExternalArtworksScreen> {
  late Future<List<CachedExternalArtwork>> _entries = ref.read(externalArtworkStoreProvider).listCached();
  final Set<String> _selectedPaths = {};

  void _reload() {
    setState(() {
      _selectedPaths.clear();
      _entries = ref.read(externalArtworkStoreProvider).listCached();
    });
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<CachedExternalArtwork>>(
      future: _entries,
      builder: (context, snapshot) {
        final items = snapshot.data ?? const <CachedExternalArtwork>[];
        final allSelected = items.isNotEmpty && _selectedPaths.length == items.length;
        final selectedItems = items.where((e) => _selectedPaths.contains(e.directory.path)).toList();
        final selectedBytes = selectedItems.fold<int>(0, (sum, e) => sum + e.bytes);

        return Scaffold(
          appBar: AppBar(
            title: Text(context.l10n.externalArtworkClearCache),
            leading: const FinampAppBarBackButton(),
            actions: [
              if (items.isNotEmpty)
                IconButton(
                  tooltip: allSelected ? 'Deselect all' : 'Select all',
                  icon: Icon(allSelected ? Icons.deselect : Icons.select_all),
                  onPressed: () {
                    setState(() {
                      if (allSelected) {
                        _selectedPaths.clear();
                      } else {
                        _selectedPaths
                          ..clear()
                          ..addAll(items.map((e) => e.directory.path));
                      }
                    });
                  },
                ),
            ],
          ),
          body: !snapshot.hasData
              ? const Center(child: CircularProgressIndicator.adaptive())
              : items.isEmpty
              ? Center(child: Text(context.l10n.externalArtworkNoMatch))
              : ListView.builder(
                  padding: const EdgeInsets.only(bottom: 96),
                  itemCount: items.length,
                  itemBuilder: (context, index) {
                    final item = items[index];
                    final selected = _selectedPaths.contains(item.directory.path);
                    return CheckboxListTile(
                      value: selected,
                      onChanged: (checked) {
                        setState(() {
                          if (checked == true) {
                            _selectedPaths.add(item.directory.path);
                          } else {
                            _selectedPaths.remove(item.directory.path);
                          }
                        });
                      },
                      secondary: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: item.coverPath != null
                            ? Image.file(
                                File(item.coverPath!),
                                width: 48,
                                height: 48,
                                fit: BoxFit.cover,
                                cacheWidth: 128,
                              )
                            : Container(
                                width: 48,
                                height: 48,
                                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                                child: const Icon(Icons.hide_image_outlined),
                              ),
                      ),
                      title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Row(
                        children: [
                          Text(FileSize.getSize(item.bytes)),
                          if (item.isAnimated) ...[
                            const SizedBox(width: 8),
                            const Icon(Icons.movie_outlined, size: 16),
                          ],
                          if (item.isMiss) ...[
                            const SizedBox(width: 8),
                            Text('(${context.l10n.externalArtworkNoMatch})'),
                          ],
                        ],
                      ),
                    );
                  },
                ),
          bottomNavigationBar: selectedItems.isEmpty
              ? null
              : SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: FilledButton.icon(
                      icon: const Icon(Icons.delete_outline),
                      label: Text('${selectedItems.length} (${FileSize.getSize(selectedBytes)})'),
                      onPressed: () async {
                        final store = ref.read(externalArtworkStoreProvider);
                        await store.deleteEntries(selectedItems.map((e) => e.directory));
                        ref.invalidate(externalArtworkProvider);
                        if (mounted) _reload();
                      },
                    ),
                  ),
                ),
        );
      },
    );
  }
}
