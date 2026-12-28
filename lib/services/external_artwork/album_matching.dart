/// Pure matching logic between library metadata and Apple Music albums.
///
/// Kept free of Flutter imports so it can be unit tested on its own.
library;

import 'package:diacritic/diacritic.dart';

/// An album title split into its plain name and the edition qualifiers.
class ParsedAlbumTitle {
  const ParsedAlbumTitle(this.base, this.editions);

  /// Normalized title without edition qualifiers.
  final String base;

  /// Normalized qualifiers, e.g. `deluxe`, `anniversary 50`, `taylor s`.
  final Set<String> editions;

  /// Editions that imply a different release (and possibly different artwork).
  /// A plain remaster usually keeps the same cover, so it is not one of them.
  Set<String> get hardEditions => editions.difference(const {'remaster'});
}

/// Metadata of the local album, as known to Jellyfin.
class LocalAlbum {
  const LocalAlbum({required this.title, required this.artists, this.trackTitles = const [], this.year});

  final String title;
  final List<String> artists;
  final List<String> trackTitles;
  final int? year;
}

/// An album returned by the iTunes Search API.
class AppleAlbum {
  const AppleAlbum({
    required this.id,
    required this.title,
    required this.artist,
    required this.url,
    required this.artworkUrl,
    this.trackCount,
    this.year,
  });

  final int id;
  final String title;
  final String artist;
  final String url;
  final String artworkUrl;
  final int? trackCount;
  final int? year;

  static AppleAlbum? fromJson(Map<String, dynamic> json) {
    final id = json['collectionId'];
    final title = json['collectionName'];
    final artist = json['artistName'];
    final url = json['collectionViewUrl'];
    final artwork = json['artworkUrl100'];
    if (id is! int || title is! String || artist is! String || url is! String || artwork is! String) {
      return null;
    }
    final released = json['releaseDate'];
    return AppleAlbum(
      id: id,
      title: title,
      artist: artist,
      url: url,
      artworkUrl: artwork,
      trackCount: json['trackCount'] is int ? json['trackCount'] as int : null,
      year: released is String && released.length >= 4 ? int.tryParse(released.substring(0, 4)) : null,
    );
  }

  static AppleAlbum? fromDeezerJson(Map<String, dynamic> json) {
    final id = json['id'];
    final title = json['title'];
    final artistObj = json['artist'];
    final artist = artistObj is Map<String, dynamic> ? artistObj['name'] : null;
    final artwork = json['cover_xl'] ?? json['cover_big'] ?? json['cover_medium'];
    if (id is! int || title is! String || artist is! String || artwork is! String || artwork.isEmpty) {
      return null;
    }
    return AppleAlbum(
      id: id,
      title: title,
      artist: artist,
      url: '',
      artworkUrl: artwork,
      trackCount: json['nb_tracks'] is int ? json['nb_tracks'] as int : null,
    );
  }
}

final _nonWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
final _bracketGroup = RegExp(r'[\(\[]([^\(\)\[\]]*)[\)\]]');
const _keywords =
    r'deluxe|edition|version|expanded|remaster(?:ed)?|anniversary|bonus|complete|collector.?s|platinum|special|'
    r'reissue|extended|live|acoustic|instrumental|demos?|remix(?:es|ed)?|unplugged|explicit|clean|standard|'
    r'legacy|tour|exclusive|international|digital|ost|soundtrack';
final _editionKeyword = RegExp('\\b(?:$_keywords)\\b', caseSensitive: false);
final _dashSuffix = RegExp(
  '(?:\\s+[-–—]\\s+|:\\s+)([^-–—:\\(\\)\\[\\]]*\\b(?:$_keywords)\\b[^-–—:\\(\\)\\[\\]]*)\$',
  caseSensitive: false,
);
final _bareDeluxe = RegExp(r'\s+((?:super\s+)?deluxe(?:\s+(?:edition|version))?)\s*$', caseSensitive: false);
final _releaseTypeSuffix = RegExp(r'\s+-\s+(?:single|ep)\s*$', caseSensitive: false);
final _featuring = RegExp(r'^\s*(?:feat\.?|ft\.?|featuring|with)\s', caseSensitive: false);

String normalizeText(String input) =>
    removeDiacritics(input).toLowerCase().replaceAll('&', ' and ').replaceAll(_nonWord, ' ').trim();

/// Adds the canonical form of one qualifier (the inside of a bracket) to [out].
void _addEditions(String raw, Set<String> out) {
  final text = normalizeText(raw);
  var known = false;
  if (RegExp(r'\bsuper deluxe\b').hasMatch(text)) {
    out.add('super deluxe');
    known = true;
  } else if (RegExp(r'\bdeluxe\b').hasMatch(text)) {
    out.add('deluxe');
    known = true;
  }
  final anniversary = RegExp(r'(\d+)\s*(?:th|st|nd|rd)?\s+anniversary').firstMatch(text);
  if (anniversary != null) {
    out.add('anniversary ${anniversary.group(1)}');
    known = true;
  } else if (text.contains('anniversary')) {
    out.add('anniversary');
    known = true;
  }
  if (RegExp(r'\bremaster(?:ed)?\b').hasMatch(text)) {
    out.add('remaster');
    known = true;
  }
  if (known) return;
  final rest = text.replaceAll(RegExp(r'\b(?:edition|version|standard|original|explicit|clean|the)\b'), ' ');
  final canonical = rest.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (canonical.isNotEmpty) out.add(canonical);
}

ParsedAlbumTitle parseAlbumTitle(String title) {
  final editions = <String>{};
  var rest = title.replaceFirst(_releaseTypeSuffix, '');

  rest = rest.replaceAllMapped(_bracketGroup, (match) {
    final inner = match.group(1)!;
    if (_featuring.hasMatch(inner)) return ' ';
    if (_editionKeyword.hasMatch(inner)) {
      _addEditions(inner, editions);
      return ' ';
    }
    return match.group(0)!;
  });

  for (final pattern in [_dashSuffix, _bareDeluxe]) {
    final match = pattern.firstMatch(rest.trimRight());
    if (match != null && match.start > 0) {
      _addEditions(match.group(1)!, editions);
      rest = rest.trimRight().substring(0, match.start);
    }
  }

  final base = normalizeText(rest);
  return ParsedAlbumTitle(base.isEmpty ? normalizeText(title) : base, editions);
}

String normalizeTrackTitle(String title) {
  var rest = title.replaceAllMapped(_bracketGroup, (match) {
    final inner = match.group(1)!;
    return _featuring.hasMatch(inner) || RegExp('remaster', caseSensitive: false).hasMatch(inner)
        ? ' '
        : match.group(0)!;
  });
  rest = rest.replaceFirst(RegExp(r'\s+-\s+(?:\d{4}\s+)?remaster(?:ed)?(?:\s+\d{4})?\s*$', caseSensitive: false), '');
  rest = rest.replaceFirst(RegExp(r'\s+(?:feat\.?|ft\.)\s.*$', caseSensitive: false), '');
  return normalizeText(rest);
}

final _artistSeparator = RegExp(
  r'\s*(?:,|&|;|/|\bfeat\.?\s|\bft\.\s|\bfeaturing\s|\band\b|\bx\b)\s*',
  caseSensitive: false,
);

bool _singleArtistMatches(String localArtist, String appleArtist) {
  final full = normalizeText(appleArtist);
  final fullCompact = full.replaceAll(' ', '');
  final parts = appleArtist.split(_artistSeparator).map(normalizeText).where((p) => p.isNotEmpty).toSet();
  final compactParts = parts.map((p) => p.replaceAll(' ', '')).toSet();
  final local = normalizeText(localArtist);
  if (local.isEmpty) return false;
  final localCompact = local.replaceAll(' ', '');
  if (local == full || localCompact == fullCompact || parts.contains(local) || compactParts.contains(localCompact)) {
    return true;
  }
  final localParts = localArtist.split(_artistSeparator).map(normalizeText).where((p) => p.isNotEmpty);
  return localParts.any((p) => p == full || p.replaceAll(' ', '') == fullCompact);
}

bool artistMatches(List<String> localArtists, String appleArtist) =>
    localArtists.any((artist) => _singleArtistMatches(artist, appleArtist));

double _artistScore(List<String> localArtists, String appleArtist) {
  if (localArtists.isEmpty) return 0;
  final primary = normalizeText(localArtists.first);
  final apple = normalizeText(appleArtist);
  if (primary.isNotEmpty && primary == apple) return 150;
  if (_singleArtistMatches(localArtists.first, appleArtist)) return 80;
  if (artistMatches(localArtists, appleArtist)) return 30;
  return 0;
}

/// Albums whose plain title and artist fit. Editions are decided by [pickAlbum].
List<AppleAlbum> shortlist(LocalAlbum local, Iterable<AppleAlbum> results) {
  final wanted = parseAlbumTitle(local.title).base.replaceAll(' ', '');
  final seen = <int>{};
  return [
    for (final album in results)
      if (parseAlbumTitle(album.title).base.replaceAll(' ', '') == wanted &&
          artistMatches(local.artists, album.artist) &&
          seen.add(album.id))
        album,
  ];
}

bool _sameSet(Set<String> a, Set<String> b) => a.length == b.length && a.containsAll(b);

/// Fraction of the local tracks which also appear on the Apple release.
double _coverage(Set<String> local, List<String> remote) {
  if (local.isEmpty) return 0;
  final names = remote.map(normalizeTrackTitle).toSet();
  return local.where(names.contains).length / local.length;
}

String _looseTitle(String title) {
  var t = parseAlbumTitle(title).base;
  t = t.replaceFirst(RegExp(r'^(?:the|a|an)\s+'), '');
  t = t.replaceAll(RegExp(r'\b(?:disc|cd|vol|volume|part|pt)\s*\d+\b'), '').trim();
  return t.replaceAll(' ', '');
}

bool _looseTitleMatches(String a, String b) {
  if (a.isEmpty || b.isEmpty) return false;
  if (a == b) return true;
  final shorter = a.length <= b.length ? a : b;
  final longer = a.length <= b.length ? b : a;
  return shorter.length >= 4 && longer.startsWith(shorter);
}

/// Relaxed fallback shortlist when [shortlist] finds no exact title/artist match.
List<AppleAlbum> relaxedShortlist(LocalAlbum local, Iterable<AppleAlbum> results) {
  final wanted = _looseTitle(local.title);
  final isLocalCompilation = local.artists.any((a) {
    final n = normalizeText(a);
    return n == 'various artists' || n == 'various' || n == 'va';
  });
  final seen = <int>{};
  return [
    for (final album in results)
      if (_looseTitleMatches(_looseTitle(album.title), wanted) &&
          (artistMatches(local.artists, album.artist) ||
              (isLocalCompilation && normalizeText(album.artist) == 'various artists')) &&
          seen.add(album.id))
        album,
  ];
}

/// Chooses the release that corresponds to [local], or null when unsure.
///
/// [tracklists] maps [AppleAlbum.id] to that release's track titles. It may be
/// empty, in which case only titles, track counts and years are compared.
AppleAlbum? pickAlbum(
  LocalAlbum local,
  List<AppleAlbum> candidates, [
  Map<int, List<String>> tracklists = const {},
  bool allowEditionFallback = false,
]) {
  if (candidates.isEmpty) return null;
  final wanted = parseAlbumTitle(local.title);
  final localTracks = local.trackTitles.map(normalizeTrackTitle).where((t) => t.isNotEmpty).toSet();
  final localCount = local.trackTitles.length;

  double? coverage(AppleAlbum a) {
    final tracks = tracklists[a.id];
    return tracks == null || localTracks.isEmpty ? null : _coverage(localTracks, tracks);
  }

  bool sameEdition(AppleAlbum a) => _sameSet(parseAlbumTitle(a.title).hardEditions, wanted.hardEditions);

  // Strong evidence: (nearly) all local tracks and exactly the same number of them.
  bool proven(AppleAlbum a) => localCount >= 5 && (coverage(a) ?? 0) >= 0.9 && a.trackCount == localCount;

  var pool = candidates.where(sameEdition).toList();
  if (wanted.hardEditions.isEmpty) {
    // Files often omit "Deluxe" from the album name. Let the track list decide:
    // a release holding more of the local tracks beats the plain one.
    final everything = candidates.where((a) => (coverage(a) ?? 0) > 0).toList();
    final bestPlain = pool.map((a) => coverage(a) ?? 0).fold<double>(0, (m, c) => c > m ? c : m);
    final bestAny = everything.map((a) => coverage(a)!).fold<double>(0, (m, c) => c > m ? c : m);
    if (localTracks.length >= 5 && pool.isNotEmpty && bestAny >= 0.9 && bestAny - bestPlain > 0.01) {
      pool = everything.where((a) => coverage(a)! >= bestAny - 0.01).toList();
    }
  }
  if (pool.isEmpty) {
    pool = candidates.where(proven).toList();
  }
  // A track list which barely overlaps means this is some other release.
  pool = pool.where((a) => (coverage(a) ?? 1) >= 0.5).toList();
  if (pool.isEmpty && allowEditionFallback) {
    // Allow another edition only if the artist actually matches and tracks aren't
    // completely unrelated.
    pool = candidates
        .where((a) => artistMatches(local.artists, a.artist) && (coverage(a) ?? 1) >= 0.3)
        .toList();
  }
  if (pool.isEmpty) return null;

  double score(AppleAlbum a) {
    final parsed = parseAlbumTitle(a.title);
    var value = (coverage(a) ?? 0) * 1000 + _artistScore(local.artists, a.artist);
    if (sameEdition(a)) value += 200;
    if (parsed.editions.contains('remaster') == wanted.editions.contains('remaster')) value += 5;
    final count = a.trackCount;
    if (count != null && localCount > 0) {
      value += count == localCount ? 50 : -(count - localCount).abs().clamp(0, 40).toDouble();
    }
    if (a.year != null && local.year != null) {
      final difference = (a.year! - local.year!).abs();
      value += difference == 0 ? 20 : (difference == 1 ? 10 : 0);
    }
    return value;
  }

  pool.sort((a, b) => score(b).compareTo(score(a)));
  return pool.first;
}
