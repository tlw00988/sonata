import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart' as mk;

import '../models/models.dart';
import 'player_state.dart';

const String _mprisPath = '/org/mpris/MediaPlayer2';
const String _mprisRootInterface = 'org.mpris.MediaPlayer2';
const String _mprisPlayerInterface = 'org.mpris.MediaPlayer2.Player';
const String _mprisBusPrefix = 'org.mpris.MediaPlayer2.Sonata';
const String _desktopEntry = 'io.github.tlw00988.sonata';

/// Converts an arbitrary track ID into a valid D-Bus object path for MPRIS.
String mprisTrackObjectPath(String trackId) {
  final digest = sha256.convert(utf8.encode(trackId)).toString();
  return '/io/github/tlw00988/sonata/track/${digest.substring(0, 24)}';

}

/// Maps Sonata's single-track repeat flag to an MPRIS LoopStatus string.
String mprisLoopStatus(bool isRepeat) => isRepeat ? 'Track' : 'None';

/// Builds an MPRIS `Metadata` map (`a{sv}`) from a [Track] and optional
/// resolved [duration] / [artUri].
Map<String, DBusValue> buildMprisMetadata(
  Track track, {
  Duration? duration,
  Uri? artUri,
}) {
  final effectiveDuration = duration != null && duration > Duration.zero
      ? duration
      : (track.duration > 0 ? Duration(seconds: track.duration) : null);

  final map = <String, DBusValue>{
    'mpris:trackid': DBusObjectPath(mprisTrackObjectPath(track.id)),
    'xesam:title': DBusString(track.title),
    'xesam:artist': DBusArray.string([track.artist]),
    'xesam:album': DBusString(track.album),
  };
  if (effectiveDuration != null) {
    map['mpris:length'] = DBusInt64(effectiveDuration.inMicroseconds);
  }
  if (artUri != null) {
    map['mpris:artUrl'] = DBusString(artUri.toString());
  }
  return map;
}

/// Direct pure-Dart MPRIS2 implementation over `package:dbus` for Linux.
///
/// Replaces `audio_service_mpris` so desktop clients (Waybar, playerctl,
/// KDE/GNOME media controls) get proper `Identity`, `DesktopEntry`, valid
/// `mpris:trackid`, relative `Seek`, `SetPosition` + `Seeked`, bidirectional
/// `Volume`, `LoopStatus`, and `Shuffle`.
class MprisService {
  final mk.Player _player;
  final PlayerState _state;
  final Future<void> Function() _onPlay;
  final Future<void> Function() _onPause;
  final Future<void> Function() _onStop;
  final Future<void> Function(Duration) _onSeek;
  final Future<void> Function() _onNext;
  final Future<void> Function() _onPrevious;
  final Future<void> Function(double) _onSetVolume;
  final void Function(bool) _onSetShuffle;
  final void Function(bool) _onSetRepeat;

  DBusClient? _client;
  _MprisObject? _object;
  final List<StreamSubscription> _subscriptions = [];
  Uri? _currentArtUri;
  String? _currentArtTrackId;
  bool _disposed = false;

  String _lastPlaybackStatus = 'Stopped';
  String _lastMetadataKey = '';
  double _lastVolume = 1.0;
  String _lastLoopStatus = 'None';
  bool _lastShuffle = false;
  bool _lastCanGoNext = false;
  bool _lastCanGoPrevious = false;
  bool _lastCanPlay = false;
  bool _lastCanSeek = false;

  MprisService({
    required mk.Player player,
    required PlayerState state,
    required Future<void> Function() onPlay,
    required Future<void> Function() onPause,
    required Future<void> Function() onStop,
    required Future<void> Function(Duration) onSeek,
    required Future<void> Function() onNext,
    required Future<void> Function() onPrevious,
    required Future<void> Function(double) onSetVolume,
    required void Function(bool) onSetShuffle,
    required void Function(bool) onSetRepeat,
  }) : _player = player,
       _state = state,
       _onPlay = onPlay,
       _onPause = onPause,
       _onStop = onStop,
       _onSeek = onSeek,
       _onNext = onNext,
       _onPrevious = onPrevious,
       _onSetVolume = onSetVolume,
       _onSetShuffle = onSetShuffle,
       _onSetRepeat = onSetRepeat;

  /// Connects to the session D-Bus and exports `/org/mpris/MediaPlayer2`.
  Future<void> start() async {
    if (_disposed || _client != null) return;
    try {
      final client = DBusClient.session();
      final obj = _MprisObject(this);
      await client.registerObject(obj);

      var reply = await client.requestName(
        _mprisBusPrefix,
        flags: {DBusRequestNameFlag.doNotQueue},
      );
      if (reply != DBusRequestNameReply.primaryOwner &&
          reply != DBusRequestNameReply.alreadyOwner) {
        await client.requestName(
          '$_mprisBusPrefix.instance$pid',
          flags: {DBusRequestNameFlag.doNotQueue},
        );
      }

      if (_disposed) {
        await client.close();
        return;
      }

      _client = client;
      _object = obj;
      _state.addListener(_syncProperties);
      _subscriptions.add(
        _player.stream.playing.listen((_) => _syncProperties()),
      );
      _subscriptions.add(
        _player.stream.completed.listen((_) => _syncProperties()),
      );
      _subscriptions.add(
        _player.stream.duration.listen((_) => _syncProperties()),
      );
      _subscriptions.add(
        _player.stream.volume.listen((_) => _syncProperties()),
      );
      _syncProperties(force: true);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('MPRIS initialization failed: $e');
      }
    }
  }

  /// Updates the resolved artwork URI for [trackId] (from `audioHandler`).
  void updateArtUri(String trackId, Uri? artUri) {
    _currentArtTrackId = trackId;
    _currentArtUri = artUri;
    _syncProperties();
  }

  String get _playbackStatus {
    if (_state.currentTrack == null ||
        _state.playbackState == PlaybackState.stopped) {
      return 'Stopped';
    }
    if (_player.state.playing || _state.isPlaying) {
      return 'Playing';
    }
    return 'Paused';
  }

  Map<String, DBusValue> get _metadata {
    final track = _state.currentTrack;
    if (track == null) return const {};
    final duration = _player.state.duration > Duration.zero
        ? _player.state.duration
        : (_state.duration > Duration.zero ? _state.duration : null);
    final art = _currentArtTrackId == track.id ? _currentArtUri : null;
    return buildMprisMetadata(track, duration: duration, artUri: art);
  }

  bool get _canGoNext => _state.getNextTrack() != null;
  bool get _canGoPrevious => _state.getPreviousTrack() != null;
  bool get _canPlay => _state.currentTrack != null;
  bool get _canSeek =>
      _state.currentTrack != null && _state.duration > Duration.zero;
  String get _loopStatus => mprisLoopStatus(_state.isRepeat);
  bool get _shuffle => _state.isShuffle;
  double get _volume => _state.volume.clamp(0.0, 1.0);
  int get _positionUs => _player.state.position.inMicroseconds;

  void _syncProperties({bool force = false}) {
    final obj = _object;
    if (obj == null || _disposed) return;

    final changed = <String, DBusValue>{};

    final status = _playbackStatus;
    if (force || status != _lastPlaybackStatus) {
      _lastPlaybackStatus = status;
      changed['PlaybackStatus'] = DBusString(status);
    }

    final track = _state.currentTrack;
    final durUs = _player.state.duration > Duration.zero
        ? _player.state.duration.inMicroseconds
        : _state.duration.inMicroseconds;
    final artStr = (track != null && _currentArtTrackId == track.id)
        ? (_currentArtUri?.toString() ?? '')
        : '';
    final metaKey = track == null
        ? ''
        : [
            track.id,
            track.title,
            track.artist,
            track.album,
            durUs,
            artStr,
          ].join('|');
    if (force || metaKey != _lastMetadataKey) {
      _lastMetadataKey = metaKey;
      changed['Metadata'] = DBusDict.stringVariant(_metadata);
    }

    final vol = _volume;
    if (force || (vol - _lastVolume).abs() > 0.001) {
      _lastVolume = vol;
      changed['Volume'] = DBusDouble(vol);
    }

    final loop = _loopStatus;
    if (force || loop != _lastLoopStatus) {
      _lastLoopStatus = loop;
      changed['LoopStatus'] = DBusString(loop);
    }

    final shuf = _shuffle;
    if (force || shuf != _lastShuffle) {
      _lastShuffle = shuf;
      changed['Shuffle'] = DBusBoolean(shuf);
    }

    final canNext = _canGoNext;
    if (force || canNext != _lastCanGoNext) {
      _lastCanGoNext = canNext;
      changed['CanGoNext'] = DBusBoolean(canNext);
    }

    final canPrev = _canGoPrevious;
    if (force || canPrev != _lastCanGoPrevious) {
      _lastCanGoPrevious = canPrev;
      changed['CanGoPrevious'] = DBusBoolean(canPrev);
    }

    final canPlay = _canPlay;
    if (force || canPlay != _lastCanPlay) {
      _lastCanPlay = canPlay;
      changed['CanPlay'] = DBusBoolean(canPlay);
      changed['CanPause'] = DBusBoolean(canPlay);
    }

    final canSeek = _canSeek;
    if (force || canSeek != _lastCanSeek) {
      _lastCanSeek = canSeek;
      changed['CanSeek'] = DBusBoolean(canSeek);
    }

    if (changed.isNotEmpty) {
      obj.emitPropertiesChanged(
        _mprisPlayerInterface,
        changedProperties: changed,
      );
    }
  }

  /// Emits the MPRIS `Seeked` signal after an explicit seek.
  void emitSeeked(Duration position) {
    final obj = _object;
    if (obj == null || _disposed) return;
    obj.emitSignal(_mprisPlayerInterface, 'Seeked', [
      DBusInt64(position.inMicroseconds),
    ]);
  }

  Future<void> dispose() async {
    _disposed = true;
    _state.removeListener(_syncProperties);
    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    _subscriptions.clear();
    final client = _client;
    _client = null;
    _object = null;
    if (client != null) {
      await client.close();
    }
  }
}

DBusIntrospectProperty _roProp(String name, String sig) =>
    DBusIntrospectProperty(
      name,
      DBusSignature(sig),
      access: DBusPropertyAccess.read,
    );

DBusIntrospectProperty _rwProp(String name, String sig) =>
    DBusIntrospectProperty(
      name,
      DBusSignature(sig),
      access: DBusPropertyAccess.readwrite,
    );

DBusIntrospectArgument _inArg(String name, String sig) =>
    DBusIntrospectArgument(
      DBusSignature(sig),
      DBusArgumentDirection.in_,
      name: name,
    );

DBusIntrospectArgument _outArg(String name, String sig) =>
    DBusIntrospectArgument(
      DBusSignature(sig),
      DBusArgumentDirection.out,
      name: name,
    );

class _MprisObject extends DBusObject {
  final MprisService _service;

  _MprisObject(this._service) : super(DBusObjectPath(_mprisPath));

  @override
  List<DBusIntrospectInterface> introspect() {
    return [
      DBusIntrospectInterface(
        _mprisRootInterface,
        methods: [
          DBusIntrospectMethod('Raise'),
          DBusIntrospectMethod('Quit'),
        ],
        properties: [
          _roProp('CanQuit', 'b'),
          _roProp('CanRaise', 'b'),
          _roProp('HasTrackList', 'b'),
          _roProp('Identity', 's'),
          _roProp('DesktopEntry', 's'),
          _roProp('SupportedUriSchemes', 'as'),
          _roProp('SupportedMimeTypes', 'as'),
        ],
      ),
      DBusIntrospectInterface(
        _mprisPlayerInterface,
        methods: [
          DBusIntrospectMethod('Next'),
          DBusIntrospectMethod('Previous'),
          DBusIntrospectMethod('Pause'),
          DBusIntrospectMethod('PlayPause'),
          DBusIntrospectMethod('Stop'),
          DBusIntrospectMethod('Play'),
          DBusIntrospectMethod(
            'Seek',
            args: [
              _inArg('Offset', 'x'),
            ],
          ),
          DBusIntrospectMethod(
            'SetPosition',
            args: [
              _inArg('TrackId', 'o'),
              _inArg('Position', 'x'),
            ],
          ),
          DBusIntrospectMethod(
            'OpenUri',
            args: [
              _inArg('Uri', 's'),
            ],
          ),
        ],
        signals: [
          DBusIntrospectSignal(
            'Seeked',
            args: [
              _outArg('Position', 'x'),
            ],
          ),
        ],
        properties: [
          _roProp('PlaybackStatus', 's'),
          _rwProp('LoopStatus', 's'),
          _rwProp('Rate', 'd'),
          _rwProp('Shuffle', 'b'),
          _roProp('Metadata', 'a{sv}'),
          _rwProp('Volume', 'd'),
          _roProp('Position', 'x'),
          _roProp('MinimumRate', 'd'),
          _roProp('MaximumRate', 'd'),
          _roProp('CanGoNext', 'b'),
          _roProp('CanGoPrevious', 'b'),
          _roProp('CanPlay', 'b'),
          _roProp('CanPause', 'b'),
          _roProp('CanSeek', 'b'),
          _roProp('CanControl', 'b'),
        ],
      ),
    ];
  }

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall methodCall) async {
    if (methodCall.interface == _mprisRootInterface) {
      if (methodCall.name == 'Raise' || methodCall.name == 'Quit') {
        return DBusMethodSuccessResponse();
      }
      return DBusMethodErrorResponse.unknownMethod();
    }

    if (methodCall.interface != _mprisPlayerInterface) {
      return DBusMethodErrorResponse.unknownInterface();
    }

    switch (methodCall.name) {
      case 'Next':
        await _service._onNext();
        return DBusMethodSuccessResponse();
      case 'Previous':
        await _service._onPrevious();
        return DBusMethodSuccessResponse();
      case 'Pause':
        await _service._onPause();
        return DBusMethodSuccessResponse();
      case 'Play':
        await _service._onPlay();
        return DBusMethodSuccessResponse();
      case 'PlayPause':
        if (_service._playbackStatus == 'Playing') {
          await _service._onPause();
        } else {
          await _service._onPlay();
        }
        return DBusMethodSuccessResponse();
      case 'Stop':
        await _service._onStop();
        return DBusMethodSuccessResponse();
      case 'Seek':
        if (methodCall.values.length != 1 ||
            methodCall.values.first is! DBusInt64) {
          return DBusMethodErrorResponse.invalidArgs();
        }
        final offsetUs = (methodCall.values.first as DBusInt64).value;
        final currentUs = _service._positionUs;
        final maxUs = _service._state.duration.inMicroseconds;
        final targetUs = maxUs > 0
            ? (currentUs + offsetUs).clamp(0, maxUs)
            : (currentUs + offsetUs < 0 ? 0 : currentUs + offsetUs);
        await _service._onSeek(Duration(microseconds: targetUs));
        return DBusMethodSuccessResponse();
      case 'SetPosition':
        if (methodCall.values.length != 2 ||
            methodCall.values[0] is! DBusObjectPath ||
            methodCall.values[1] is! DBusInt64) {
          return DBusMethodErrorResponse.invalidArgs();
        }
        final track = _service._state.currentTrack;
        if (track == null) return DBusMethodSuccessResponse();
        final requestedPath = (methodCall.values[0] as DBusObjectPath).value;
        if (requestedPath != mprisTrackObjectPath(track.id)) {
          return DBusMethodSuccessResponse();
        }
        final posUs = (methodCall.values[1] as DBusInt64).value;
        final maxUs = _service._state.duration.inMicroseconds;
        if (posUs < 0 || (maxUs > 0 && posUs > maxUs)) {
          return DBusMethodSuccessResponse();
        }
        await _service._onSeek(Duration(microseconds: posUs));
        return DBusMethodSuccessResponse();
      case 'OpenUri':
        return DBusMethodSuccessResponse();
      default:
        return DBusMethodErrorResponse.unknownMethod();
    }
  }

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async {
    if (interface == _mprisRootInterface) {
      return switch (name) {
        'CanQuit' => DBusGetPropertyResponse(const DBusBoolean(false)),
        'CanRaise' => DBusGetPropertyResponse(const DBusBoolean(false)),
        'HasTrackList' => DBusGetPropertyResponse(const DBusBoolean(false)),
        'Identity' => DBusGetPropertyResponse(const DBusString('Sonata')),
        'DesktopEntry' => DBusGetPropertyResponse(
          const DBusString(_desktopEntry),
        ),
        'SupportedUriSchemes' => DBusGetPropertyResponse(DBusArray.string([])),
        'SupportedMimeTypes' => DBusGetPropertyResponse(DBusArray.string([])),
        _ => DBusMethodErrorResponse.unknownProperty(),
      };
    }

    if (interface == _mprisPlayerInterface) {
      return switch (name) {
        'PlaybackStatus' => DBusGetPropertyResponse(
          DBusString(_service._playbackStatus),
        ),
        'LoopStatus' => DBusGetPropertyResponse(
          DBusString(_service._loopStatus),
        ),
        'Rate' => DBusGetPropertyResponse(const DBusDouble(1.0)),
        'Shuffle' => DBusGetPropertyResponse(DBusBoolean(_service._shuffle)),
        'Metadata' => DBusGetPropertyResponse(
          DBusDict.stringVariant(_service._metadata),
        ),
        'Volume' => DBusGetPropertyResponse(DBusDouble(_service._volume)),
        'Position' => DBusGetPropertyResponse(DBusInt64(_service._positionUs)),
        'MinimumRate' => DBusGetPropertyResponse(const DBusDouble(1.0)),
        'MaximumRate' => DBusGetPropertyResponse(const DBusDouble(1.0)),
        'CanGoNext' => DBusGetPropertyResponse(
          DBusBoolean(_service._canGoNext),
        ),
        'CanGoPrevious' => DBusGetPropertyResponse(
          DBusBoolean(_service._canGoPrevious),
        ),
        'CanPlay' => DBusGetPropertyResponse(DBusBoolean(_service._canPlay)),
        'CanPause' => DBusGetPropertyResponse(DBusBoolean(_service._canPlay)),
        'CanSeek' => DBusGetPropertyResponse(DBusBoolean(_service._canSeek)),
        'CanControl' => DBusGetPropertyResponse(const DBusBoolean(true)),
        _ => DBusMethodErrorResponse.unknownProperty(),
      };
    }

    return DBusMethodErrorResponse.unknownInterface();
  }

  @override
  Future<DBusMethodResponse> setProperty(
    String interface,
    String name,
    DBusValue value,
  ) async {
    if (interface != _mprisPlayerInterface) {
      return DBusMethodErrorResponse.unknownInterface();
    }

    switch (name) {
      case 'Volume':
        if (value is! DBusDouble) return DBusMethodErrorResponse.invalidArgs();
        await _service._onSetVolume(value.value.clamp(0.0, 1.0));
        return DBusMethodSuccessResponse();
      case 'Shuffle':
        if (value is! DBusBoolean) return DBusMethodErrorResponse.invalidArgs();
        _service._onSetShuffle(value.value);
        return DBusMethodSuccessResponse();
      case 'LoopStatus':
        if (value is! DBusString) return DBusMethodErrorResponse.invalidArgs();
        final repeat = value.value == 'Track' || value.value == 'Playlist';
        _service._onSetRepeat(repeat);
        return DBusMethodSuccessResponse();
      case 'Rate':
        return DBusMethodSuccessResponse();
      default:
        return DBusMethodErrorResponse.propertyReadOnly();
    }
  }

  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async {
    if (interface == _mprisRootInterface) {
      return DBusGetAllPropertiesResponse({
        'CanQuit': const DBusBoolean(false),
        'CanRaise': const DBusBoolean(false),
        'HasTrackList': const DBusBoolean(false),
        'Identity': const DBusString('Sonata'),
        'DesktopEntry': const DBusString(_desktopEntry),
        'SupportedUriSchemes': DBusArray.string([]),
        'SupportedMimeTypes': DBusArray.string([]),
      });
    }

    if (interface == _mprisPlayerInterface) {
      return DBusGetAllPropertiesResponse({
        'PlaybackStatus': DBusString(_service._playbackStatus),
        'LoopStatus': DBusString(_service._loopStatus),
        'Rate': const DBusDouble(1.0),
        'Shuffle': DBusBoolean(_service._shuffle),
        'Metadata': DBusDict.stringVariant(_service._metadata),
        'Volume': DBusDouble(_service._volume),
        'Position': DBusInt64(_service._positionUs),
        'MinimumRate': const DBusDouble(1.0),
        'MaximumRate': const DBusDouble(1.0),
        'CanGoNext': DBusBoolean(_service._canGoNext),
        'CanGoPrevious': DBusBoolean(_service._canGoPrevious),
        'CanPlay': DBusBoolean(_service._canPlay),
        'CanPause': DBusBoolean(_service._canPlay),
        'CanSeek': DBusBoolean(_service._canSeek),
        'CanControl': const DBusBoolean(true),
      });
    }

    return DBusMethodErrorResponse.unknownInterface();
  }
}
