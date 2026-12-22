import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show Color;
import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:shared_preferences/shared_preferences.dart';
import 'linux_layer_dock.dart';
import 'linux_tray_service.dart';
import 'windows_tray_service.dart';
import 'mpris_service.dart';
import 'player_state.dart';
import '../models/models.dart';
import '../api/api.dart';
import '../main.dart' show audioHandler;

class PlayerController extends ChangeNotifier {
  late final mk.Player _player;
  final PlayerState _state;
  final List<StreamSubscription> _subscriptions = [];

  MusicRepository? _repository;
  MprisService? _mpris;
  LinuxLayerDockService? _layerDock;
  LinuxTrayService? _trayService;
  WindowsTrayService? _windowsTray;
  StreamSubscription? _mediaItemSub;

  /// 封面取色结果缓存，key 是已经解析好的封面地址。
  ///
  /// 循环播放回到同一首时直接复用上次的颜色（主题色继承），
  /// 取色失败不写缓存，下一次播放同一封面时会自动重试。
  final Map<String, Color?> _coverColorCache = {};

  /// 自增令牌，用于丢弃已经切歌之后才返回的过期取色结果。
  int _themeColorRequest = 0;

  /// 自增令牌，用于丢弃已经切歌之后才返回的过期歌词结果。
  int _lyricsRequest = 0;

  /// 自增令牌，防止快速连续切歌时旧的 playTrack 晚返回覆写当前曲目。
  int _playTrackRequest = 0;

  PlayerState get state => _state;

  PlayerController({PlayerState? state}) : _state = state ?? PlayerState() {
    mk.MediaKit.ensureInitialized();
    _player = mk.Player();
    _setupListeners();
    _bindAudioHandler();
    _startMpris();
    _startLayerDock();
    _startTray();
    _startWindowsTray();
  }

  void _startMpris() {
    if (kIsWeb || !Platform.isLinux) return;
    final mpris = MprisService(
      player: _player,
      state: _state,
      onPlay: play,
      onPause: pause,
      onStop: stop,
      onSeek: seek,
      onNext: playNext,
      onPrevious: playPrevious,
      onSetVolume: setVolume,
      onSetShuffle: setShuffle,
      onSetRepeat: setRepeat,
      onSetRepeatMode: setRepeatMode,
    );
    _mpris = mpris;
    _mediaItemSub = audioHandler.mediaItem.listen((item) {
      if (item != null) {
        mpris.updateArtUri(item.id, item.artUri);
      }
    });
    unawaited(mpris.start());
  }

  void _startLayerDock() {
    if (kIsWeb || (!Platform.isLinux && !Platform.isWindows)) return;
    final dock = LinuxLayerDockService(
      state: _state,
      onPlayPause: () => _state.isPlaying ? pause() : play(),
      onNext: playNext,
      onPrevious: playPrevious,
      onSeek: seek,
    );
    _layerDock = dock;
    dock.start();
  }

  bool get isLayerDockVisible => _layerDock?.isVisible ?? false;

  Future<bool> toggleLayerDock() async {
    final dock = _layerDock;
    if (dock == null) return false;
    final visible = await dock.toggle();
    notifyListeners();
    return visible;
  }

  void _startTray() {
    if (kIsWeb || !Platform.isLinux) return;
    final tray = LinuxTrayService(
      state: _state,
      onPlayPause: () => _state.isPlaying ? pause() : play(),
      onNext: playNext,
      onPrevious: playPrevious,
      onToggleDock: toggleLayerDock,
    );
    _trayService = tray;
    unawaited(tray.start());
  }

  void _startWindowsTray() {
    if (kIsWeb || !Platform.isWindows) return;
    final tray = WindowsTrayService(
      state: _state,
      onPlayPause: () => _state.isPlaying ? pause() : play(),
      onNext: playNext,
      onPrevious: playPrevious,
      onToggleDock: toggleLayerDock,
    );
    _windowsTray = tray;
    tray.start();
  }

  void _bindAudioHandler() {
    audioHandler.bind(
      _player,
      _state,
      _repository,
      onNext: playNext,
      onPrevious: playPrevious,
      onSeek: seek,
      onStop: _stopPlayerOnly,
      onSkipToQueueItem: playQueueIndex,
      onSetShuffle: setShuffle,
      onSetRepeat: setRepeat,
      onSetRepeatMode: setRepeatMode,
    );
  }

  void setRepository(MusicRepository? repository) {
    _repository = repository;
    _bindAudioHandler();
  }

  void _setupListeners() {
    _subscriptions.add(
      _player.stream.position.listen((position) {
        _state.setPosition(position);
      }),
    );

    _subscriptions.add(
      _player.stream.duration.listen((duration) {
        if (duration.inMilliseconds > 0) {
          _state.setDuration(duration);
        }
      }),
    );

    _subscriptions.add(
      _player.stream.playing.listen((playing) {
        if (playing) {
          _state.setPlaybackState(PlaybackState.playing);
        } else {
          if (_state.playbackState == PlaybackState.playing) {
            _state.setPlaybackState(PlaybackState.paused);
          }
        }
      }),
    );

    _subscriptions.add(
      _player.stream.completed.listen((completed) {
        if (completed) {
          _onCompletion();
        }
      }),
    );

    _subscriptions.add(
      _player.stream.buffering.listen((buffering) {
        if (buffering && _state.playbackState != PlaybackState.playing) {
          _state.setPlaybackState(PlaybackState.buffering);
        }
      }),
    );
  }

  void _onCompletion() {
    final finished = _state.currentTrack;
    if (finished != null && !finished.isLocal) {
      unawaited(scrobble(finished, submission: true));
    }

    if (_state.isRepeatOne && finished != null) {
      // 单曲循环不换曲目，封面地址也没变，主动把主题色再套用一次，
      // 避免循环回到同一首时主题色被清掉后不再恢复。
      _syncThemeColor(finished);
      unawaited(_restartCurrentTrack());
    } else if (_state.playNext() && _state.currentTrack != null) {
      playTrack(_state.currentTrack!);
    } else {
      _state.setPlaybackState(PlaybackState.stopped);
      unawaited(audioHandler.notifyStopped());
    }
  }

  String _getStreamUrl(Track track) {
    if (track.isLocal) return track.path;
    if (_repository != null && track.id.isNotEmpty) {
      return _repository!.getStreamUrl(track.id, estimateContentLength: true);
    }
    return track.path;
  }

  String _getCoverArtUrl(Track track) {
    if (track.coverArt.isEmpty) return '';
    if (track.coverArt.startsWith('http')) return track.coverArt;
    if (isLocalCoverPath(track.coverArt)) return track.coverArt;
    if (_repository != null) {
      return _repository!.getCoverArtUrl(track.coverArt, size: 500);
    }
    return track.coverArt;
  }

  Future<void> _restartCurrentTrack() async {
    final request = _playTrackRequest;
    try {
      await _player.seek(Duration.zero);
      if (request != _playTrackRequest) return;
      _state.setPosition(Duration.zero);
      _mpris?.emitSeeked(Duration.zero);
      await _player.play();
    } catch (e) {
      _state.setError('Failed to restart track: $e');
    }
  }

  Future<void> playTrack(Track track, {String? streamUrl}) async {
    final request = ++_playTrackRequest;
    try {
      _state.setError(null);

      final trackWithFullArt = track.copyWith(coverArt: _getCoverArtUrl(track));

      final url = streamUrl ?? _getStreamUrl(trackWithFullArt);

      if (url.isEmpty) {
        throw Exception('No stream URL available');
      }

      String playSource = url;
      if (!trackWithFullArt.isLocal && url.startsWith('http')) {
        final cachedPath = await AudioCacheService.getCachedPath(
          trackWithFullArt.id,
        );
        if (request != _playTrackRequest) return;
        if (cachedPath != null) {
          playSource = cachedPath;
        } else {
          unawaited(
            AudioCacheService.cacheInBackground(trackWithFullArt.id, url),
          );
        }
      }

      await _player.open(mk.Media(playSource));
      if (request != _playTrackRequest) return;

      _state.setCurrentTrack(trackWithFullArt);
      // 主题色在这里兜底：封面组件只在图片地址变化时才重新取色，
      // 循环播放同一首时地址不变，必须由播放流程自己补上。
      _syncThemeColor(trackWithFullArt);

      _fetchLyrics(trackWithFullArt);
      audioHandler.setTrack(trackWithFullArt);
      if (!trackWithFullArt.isLocal) {
        unawaited(scrobble(trackWithFullArt, submission: false));
      }
    } catch (e) {
      if (request != _playTrackRequest) return;
      _state.setError('Failed to play track: $e');
      if (kDebugMode) {
        print('Play error: $e');
      }
    }
  }

  static String _lyricsOffsetKey(String trackId) => 'lyrics_offset_$trackId';

  Future<void> _loadLyricsOffset(Track track, int request) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final offsetMs = prefs.getInt(_lyricsOffsetKey(track.id)) ?? 0;
      if (request == _lyricsRequest) {
        _state.setLyricsOffset(Duration(milliseconds: offsetMs));
      }
    } catch (_) {
      // Ignore preference read errors.
    }
  }

  Future<void> adjustLyricsOffset(Duration delta) async {
    final track = _state.currentTrack;
    if (track == null) return;
    final next = _state.lyricsOffset + delta;
    _state.setLyricsOffset(next);
    try {
      final prefs = await SharedPreferences.getInstance();
      final ms = _state.lyricsOffset.inMilliseconds;
      if (ms == 0) {
        await prefs.remove(_lyricsOffsetKey(track.id));
      } else {
        await prefs.setInt(_lyricsOffsetKey(track.id), ms);
      }
    } catch (_) {
      // Ignore preference write errors.
    }
  }

  Future<void> resetLyricsOffset() async {
    final track = _state.currentTrack;
    if (track == null) return;
    _state.setLyricsOffset(Duration.zero);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_lyricsOffsetKey(track.id));
    } catch (_) {
      // Ignore preference write errors.
    }
  }

  Future<void> _fetchLyrics(Track track) async {
    final request = ++_lyricsRequest;
    _state.setLyrics(null);
    _state.setLyricsOffset(Duration.zero);
    unawaited(_loadLyricsOffset(track, request));

    String? lyrics;
    if (track.isLocal) {
      try {
        lyrics = await loadLocalLyrics(track.path);
      } catch (_) {}
    } else if (_repository != null) {
      try {
        lyrics = await _repository!.getLyricsBySongId(track.id);
        if ((lyrics == null || lyrics.isEmpty) &&
            track.title.isNotEmpty &&
            track.artist.isNotEmpty) {
          lyrics = await _repository!.getLyrics(track.artist, track.title);
        }
      } catch (_) {}
    }

    if (lyrics == null || lyrics.isEmpty) {
      lyrics = await LrclibClient.fetchLyrics(track);
    }

    if (request == _lyricsRequest) {
      _state.setLyrics(lyrics);
    }
  }

  Future<void> play() async {
    try {
      await _player.play();
    } catch (e) {
      _state.setError('Failed to play: $e');
    }
  }

  Future<void> pause() async {
    try {
      await _player.pause();
    } catch (e) {
      _state.setError('Failed to pause: $e');
    }
  }

  Future<void> _stopPlayerOnly() async {
    _playTrackRequest++;
    _lyricsRequest++;
    _themeColorRequest++;
    try {
      await _player.stop();
      _state.setPlaybackState(PlaybackState.stopped);
      _state.setPosition(Duration.zero);
    } catch (e) {
      _state.setError('Failed to stop: $e');
    }
  }

  Future<void> stop() async {
    await _stopPlayerOnly();
    await audioHandler.notifyStopped();
  }

  Future<void> seek(Duration position) async {
    if (_state.currentTrack == null) return;
    try {
      await _player.seek(position);
      _state.setPosition(position);
      _mpris?.emitSeeked(position);
    } catch (e) {
      _state.setError('Failed to seek: $e');
    }
  }

  Future<void> setVolume(double volume) async {
    try {
      await _player.setVolume(volume.clamp(0.0, 1.0) * 100);
      _state.setVolume(volume.clamp(0.0, 1.0));
    } catch (e) {
      _state.setError('Failed to set volume: $e');
    }
  }

  Future<void> playNext() async {
    if (_state.playNext() && _state.currentTrack != null) {
      await playTrack(_state.currentTrack!);
    }
  }

  Future<void> playPrevious() async {
    if (_state.currentTrack != null && _state.position.inSeconds >= 3) {
      await seek(Duration.zero);
      return;
    }
    if (_state.playPrevious() && _state.currentTrack != null) {
      await playTrack(_state.currentTrack!);
    } else if (_state.currentTrack != null) {
      await seek(Duration.zero);
    }
  }

  Future<void> playQueueIndex(int index) async {
    if (index < 0 || index >= _state.queue.length) return;
    final track = _state.queue[index];
    _state.setCurrentTrack(track, index: index);
    await playTrack(track);
  }

  Future<void> playQueue(List<Track> tracks, {int startIndex = 0}) async {
    if (tracks.isEmpty) return;
    final tracksWithArt = tracks
        .map((t) => t.copyWith(coverArt: _getCoverArtUrl(t)))
        .toList();
    _state.setQueue(tracksWithArt, startIndex: startIndex);
    if (_state.currentTrack != null) {
      await playTrack(_state.currentTrack!);
    }
  }

  Future<void> addToQueue(Track track) async {
    final trackWithArt = track.copyWith(coverArt: _getCoverArtUrl(track));
    _state.addToQueue(trackWithArt);
  }

  Future<void> removeFromQueue(int index) async {
    if (index < 0 || index >= _state.queue.length) return;
    final removedCurrent = index == _state.currentIndex;
    _state.removeFromQueue(index);
    if (!_state.hasQueue) {
      await stop();
    } else if (removedCurrent && _state.currentTrack != null) {
      await playTrack(_state.currentTrack!);
    }
  }

  Future<void> clearQueue() async {
    _state.clearQueue();
    await stop();
  }

  void setShuffle(bool enabled) {
    _state.setShuffle(enabled);
  }

  void setRepeat(bool enabled) {
    _state.setRepeat(enabled);
  }

  void setRepeatMode(RepeatMode mode) {
    _state.setRepeatMode(mode);
  }

  /// Clears server-backed tracks from the queue after disconnecting from a
  /// Navidrome/Subsonic server, stopping playback if a remote track was active.
  Future<void> clearRemoteTracksOnDisconnect() async {
    final removedCurrent = _state.removeRemoteTracks();
    if (!_state.hasQueue) {
      await stop();
    } else if (removedCurrent && _state.currentTrack != null) {
      await playTrack(_state.currentTrack!);
    }
  }

  void updateThemeColor(Color? color) {
    _state.setThemeColor(color);
  }

  /// 让主题色跟随 [track] 的封面。
  ///
  /// 结果按封面地址缓存：命中缓存时同步生效，循环播放回到同一首可以立刻
  /// 继承到上一次的主题色；未命中则异步取色，期间切换到别的曲目会被
  /// [_themeColorRequest] 拦截，取色失败则保持当前主题色不变。
  Future<void> _syncThemeColor(Track track) async {
    final cover = _getCoverArtUrl(track);
    if (cover.isEmpty) return;

    final cached = _coverColorCache[cover];
    if (cached != null) {
      _applyThemeColor(cached);
      return;
    }

    final request = ++_themeColorRequest;
    final color = await _extractThemeColor(cover);
    if (request != _themeColorRequest) return;
    if (color == null) return;
    _coverColorCache[cover] = color;
    _applyThemeColor(color);
  }

  void _applyThemeColor(Color color) {
    if (_state.themeColor != color) {
      _state.setThemeColor(color);
    }
  }

  Future<Color?> _extractThemeColor(String cover) async {
    try {
      final provider = coverColorImageProvider(cover);
      if (provider == null) return null;
      return await extractColorFromCover(provider);
    } catch (e) {
      if (kDebugMode) print('ThemeColor: extract failed: $e');
      return null;
    }
  }

  void updateLyrics(String? lyrics) {
    _state.setLyrics(lyrics);
  }

  Future<void> toggleFavorite(Track track) async {
    if (_repository == null || track.isLocal) return;

    final targetFavorite = !_state.isFavorite;
    try {
      final ok = targetFavorite
          ? await _repository!.star(track.id)
          : await _repository!.unstar(track.id);
      if (ok && _state.currentTrack?.id == track.id) {
        _state.setFavorite(targetFavorite);
      }
    } catch (e) {
      if (kDebugMode) print('Failed to toggle favorite: $e');
    }
  }

  Future<void> scrobble(Track track, {bool submission = true}) async {
    if (_repository == null || track.isLocal) return;

    try {
      await _repository!.scrobble(track.id, submission: submission);
    } catch (e) {
      if (kDebugMode) print('Failed to scrobble: $e');
    }
  }

  @override
  void dispose() {
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _subscriptions.clear();
    _mediaItemSub?.cancel();
    _mediaItemSub = null;
    if (_windowsTray != null) {
      _windowsTray!.dispose();
      _windowsTray = null;
    }
    if (_trayService != null) {
      unawaited(_trayService!.dispose());
      _trayService = null;
    }
    if (_layerDock != null) {
      _layerDock!.dispose();
      _layerDock = null;
    }
    if (_mpris != null) {
      unawaited(_mpris!.dispose());
      _mpris = null;
    }
    audioHandler.unbind();
    _player.dispose();
    super.dispose();
  }
}
