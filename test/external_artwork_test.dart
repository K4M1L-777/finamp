import 'dart:convert';

import 'package:finamp/services/external_artwork/album_matching.dart';
import 'package:finamp/services/external_artwork/apple_parsing.dart';
import 'package:flutter_test/flutter_test.dart';

AppleAlbum album(int id, String title, int tracks, {String artist = 'Taylor Swift', int year = 2022}) => AppleAlbum(
  id: id,
  title: title,
  artist: artist,
  url: 'https://music.apple.com/us/album/x/$id',
  artworkUrl: 'https://is1-ssl.mzstatic.com/image/thumb/a/b.jpg/100x100bb.jpg',
  trackCount: tracks,
  year: year,
);

List<String> songs(int count) => [for (var i = 1; i <= count; i++) 'Song $i'];

LocalAlbum local(String title, int tracks, {String artist = 'Taylor Swift'}) =>
    LocalAlbum(title: title, artists: [artist], trackTitles: songs(tracks), year: 2022);

void main() {
  final standard = album(1, 'Midnights', 13);
  final deluxe = album(2, 'Midnights (Deluxe Edition)', 20);
  final both = [deluxe, standard];
  final tracklists = {1: songs(13), 2: songs(20)};

  group('album titles', () {
    test('editions are separated from the name', () {
      expect(parseAlbumTitle('Midnights (Deluxe Edition)').base, 'midnights');
      expect(parseAlbumTitle('Midnights (Deluxe Edition)').editions, {'deluxe'});
      expect(parseAlbumTitle('Midnights - Deluxe').editions, {'deluxe'});
      expect(parseAlbumTitle('Midnights Deluxe Version').editions, {'deluxe'});
      expect(parseAlbumTitle('Abbey Road [2019 Remaster]').hardEditions, isEmpty);
      expect(parseAlbumTitle('1989 (Taylor\'s Version)').editions, {'taylor s'});
      expect(parseAlbumTitle('Nevermind (30th Anniversary Super Deluxe)').editions, {'super deluxe', 'anniversary 30'});
    });

    test('brackets which belong to the name are kept', () {
      expect(parseAlbumTitle('(What\'s the Story) Morning Glory?').base, 'what s the story morning glory');
      expect(parseAlbumTitle('Deluxe').base, 'deluxe');
      expect(parseAlbumTitle('Anti-Hero - Single').base, 'anti hero');
    });
  });

  group('matching', () {
    test('plain and deluxe by name', () {
      expect(pickAlbum(local('Midnights', 13), both)!.id, 1);
      expect(pickAlbum(local('Midnights (Deluxe)', 20), both)!.id, 2);
    });

    test('untagged deluxe files are recognised by their tracks', () {
      expect(pickAlbum(local('Midnights', 20), both, tracklists)!.id, 2);
      expect(pickAlbum(local('Midnights', 13), both, tracklists)!.id, 1);
    });

    test('a partly owned album stays with the edition its name says', () {
      expect(pickAlbum(local('Midnights', 5), both, tracklists)!.id, 1);
      expect(pickAlbum(local('Midnights (Deluxe)', 8), both, tracklists)!.id, 2);
    });

    test('another edition is not used without proof', () {
      expect(pickAlbum(local('Midnights (Deluxe)', 3), [standard]), isNull);
      expect(pickAlbum(local('1989', 3), [album(3, '1989 (Taylor\'s Version)', 21)]), isNull);
    });

    test('unrelated releases are rejected', () {
      expect(shortlist(local('Midnights', 13), [album(4, 'Midnights', 10, artist: 'Someone Else')]), isEmpty);
      expect(shortlist(local('Midnights', 13), [album(5, 'Midnight Memories', 14)]), isEmpty);
      expect(
        pickAlbum(
          local('Midnights', 13),
          [standard],
          {
            1: ['Other 1', 'Other 2'],
          },
        ),
        isNull,
      );
    });

    test('featured artists in either place', () {
      expect(artistMatches(['Jay-Z'], 'Jay-Z & Kanye West'), isTrue);
      expect(artistMatches(['Beyoncé'], 'Beyonce'), isTrue);
    });
  });

  group('parsing', () {
    const master = 'https://mvod.itunes.apple.com/a/master.m3u8';

    test('only the album header streams are used', () {
      final data = jsonEncode([
        {
          'sections': [
            {
              'id': 'album-detail-header - 1',
              'items': [
                {'video': master},
              ],
            },
            {
              'id': 'more-by-artist',
              'items': [
                {'video': 'https://mvod.itunes.apple.com/other.m3u8'},
              ],
            },
          ],
        },
      ]);
      final html = '<script type="application/json" id="serialized-server-data">$data</script>';
      expect(findMotionArtworkStreams(html), [master]);
      expect(findMotionArtworkStreams('<amp-ambient-video class="x" src="$master"></amp-ambient-video>'), [master]);
      expect(findMotionArtworkStreams('<amp-ambient-video src="https://example.com/a.m3u8">'), isEmpty);
    });

    test('variants are ordered by resolution then bandwidth', () {
      final variants = parseMasterPlaylist('''
#EXTM3U
#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=9,BANDWIDTH=10,RESOLUTION=486x486
low.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=20,RESOLUTION=2160x2160
high.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=30,RESOLUTION=2160x2160
best.m3u8
#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=99,RESOLUTION=3840x3840,URI="iframe.m3u8"
''', Uri.parse(master));
      expect(variants.map((v) => v.uri.pathSegments.last), ['best.m3u8', 'high.m3u8', 'low.m3u8']);
      expect(variants.first.isSquare, isTrue);
    });

    test('byte ranges of one file are fetched once; encrypted streams never', () {
      final base = Uri.parse(master);
      final parts = parseMediaPlaylist('''
#EXT-X-MAP:URI="v.mp4",BYTERANGE="10@0"
#EXTINF:2,
#EXT-X-BYTERANGE:100@10
v.mp4
''', base);
      expect(parts!.single.uri.pathSegments.last, 'v.mp4');
      expect(parseMediaPlaylist('#EXT-X-KEY:METHOD=SAMPLE-AES,URI="k"\n#EXT-X-MAP:URI="v.mp4"\n', base), isNull);
    });

    test('artwork size is replaced', () {
      expect(artworkUrlWithSize(album(1, 'a', 1).artworkUrl, 1500), endsWith('/b.jpg/1500x1500bb.jpg'));
    });
  });
}
