import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:sonata/models/models.dart';
import 'package:sonata/player/mpris_service.dart';

void main() {
  group('mprisTrackObjectPath', () {
    test('generates valid D-Bus object paths for arbitrary IDs', () {
      final pathRegex = RegExp(r'^(/[A-Za-z0-9_]+)+$');
      for (final id in [
        '',
        'simple-id',
        'nested/path:with?query=1&foo=bar',
        '日本語_曲名_123',
      ]) {
        final path = mprisTrackObjectPath(id);
        expect(pathRegex.hasMatch(path), isTrue, reason: 'Invalid path: $path');
      }
      expect(mprisTrackObjectPath('a'), isNot(mprisTrackObjectPath('b')));
      expect(mprisTrackObjectPath('same'), mprisTrackObjectPath('same'));
    });
  });

  group('mprisLoopStatus', () {
    test('maps repeat flag to MPRIS LoopStatus string', () {
      expect(mprisLoopStatus(false), 'None');
      expect(mprisLoopStatus(true), 'Track');
    });
  });

  group('buildMprisMetadata', () {
    test('populates standard MPRIS metadata keys including trackid', () {
      final track = Track(
        id: 'trk/1:2',
        title: 'Midnight',
        artist: 'Composer',
        album: 'Night Album',
        artistId: 'ar-1',
        albumId: 'al-1',
        duration: 185,
        coverArt: '',
        path: '/music/midnight.flac',
      );
      final meta = buildMprisMetadata(
        track,
        duration: const Duration(milliseconds: 185500),
        artUri: Uri.file('/tmp/cover.img'),
      );

      expect(
        meta['mpris:trackid'],
        DBusObjectPath(mprisTrackObjectPath(track.id)),
      );
      expect(meta['mpris:length'], const DBusInt64(185500000));
      expect(meta['xesam:title'], const DBusString('Midnight'));
      expect(meta['xesam:artist'], DBusArray.string(['Composer']));
      expect(meta['xesam:album'], const DBusString('Night Album'));
      expect(meta['mpris:artUrl'], const DBusString('file:///tmp/cover.img'));
    });
  });
}
