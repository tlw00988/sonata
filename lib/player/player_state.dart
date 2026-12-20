import 'dart:math';

import 'package:material_ui/material_ui.dart';
import '../models/models.dart';

enum PlaybackState { stopped, playing, paused, buffering, error }

class PlayerState extends ChangeNotifier {
  final Random _random = Random();
  final List<int> _shuffleHistory = [];

  Track? _currentTrack;
  List<Track> _queue = [];
  int _currentIndex = -1;
  PlaybackState _playbackState = PlaybackState.stopped;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double _volume = 1.0;
  bool _isShuffle = false;
  bool _isRepeat = false;
  Color? _themeColor;
  String? _lyrics;
  String? _error;
  bool _isFavorite = false;

  Track? get currentTrack => _currentTrack;
  List<Track> get queue => List.unmodifiable(_queue);
  int get currentIndex => _currentIndex;
  PlaybackState get playbackState => _playbackState;
  Duration get position => _position;
  Duration get duration => _duration;
  double get volume => _volume;
  bool get isShuffle => _isShuffle;
  bool get isRepeat => _isRepeat;
  Color? get themeColor => _themeColor;
  String? get lyrics => _lyrics;
  String? get error => _error;
  bool get isFavorite => _isFavorite;

  bool get isPlaying => _playbackState == PlaybackState.playing;
  bool get isPaused => _playbackState == PlaybackState.paused;
  bool get hasQueue => _queue.isNotEmpty;
  bool get hasCurrentTrack => _currentTrack != null;
  double get progress => _duration.inMilliseconds > 0
      ? (_position.inMilliseconds / _duration.inMilliseconds).clamp(0.0, 1.0)
      : 0.0;

  String get formattedPosition => _formatDuration(_position);
  String get formattedDuration => _formatDuration(_duration);

  String _formatDuration(Duration d) {
    final hours = d.inHours;
    final minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (hours > 0) {
      return '$hours:$minutes:$seconds';
    }
    return '$minutes:$seconds';
  }

  void setCurrentTrack(Track track, {int? index}) {
    _currentTrack = track;
    _isFavorite = track.starred;
    if (index != null) {
      _currentIndex = index;
    }
    _position = Duration.zero;
    _duration = Duration(seconds: track.duration);
    _error = null;
    notifyListeners();
  }

  void setQueue(List<Track> tracks, {int startIndex = 0}) {
    _shuffleHistory.clear();
    if (tracks.isEmpty) {
      clearQueue();
      return;
    }
    _queue = List.from(tracks);
    _currentIndex = startIndex.clamp(0, _queue.length - 1);
    setCurrentTrack(_queue[_currentIndex], index: _currentIndex);
  }

  void addToQueue(Track track) {
    _queue.add(track);
    notifyListeners();
  }

  void removeFromQueue(int index) {
    if (index >= 0 && index < _queue.length) {
      _queue.removeAt(index);
      _shuffleHistory.removeWhere((i) => i == index);
      for (var i = 0; i < _shuffleHistory.length; i++) {
        if (_shuffleHistory[i] > index) _shuffleHistory[i]--;
      }
      if (_queue.isEmpty) {
        _currentIndex = -1;
        _currentTrack = null;
        _isFavorite = false;
        _position = Duration.zero;
        _duration = Duration.zero;
      } else if (index < _currentIndex) {
        _currentIndex--;
      } else if (index == _currentIndex) {
        _currentIndex = _currentIndex.clamp(0, _queue.length - 1);
        final next = _queue[_currentIndex];
        _currentTrack = next;
        _isFavorite = next.starred;
        _position = Duration.zero;
        _duration = Duration(seconds: next.duration);
        _error = null;
      }
      notifyListeners();
    }
  }

  void clearQueue() {
    _queue.clear();
    _shuffleHistory.clear();
    _currentIndex = -1;
    _currentTrack = null;
    _position = Duration.zero;
    _duration = Duration.zero;
    notifyListeners();
  }

  void moveQueueItem(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _queue.length) return;
    if (newIndex < 0 || newIndex >= _queue.length) return;

    final item = _queue.removeAt(oldIndex);
    _queue.insert(newIndex, item);
    _shuffleHistory.clear();

    if (oldIndex == _currentIndex) {
      _currentIndex = newIndex;
    } else if (oldIndex < _currentIndex && newIndex >= _currentIndex) {
      _currentIndex--;
    } else if (oldIndex > _currentIndex && newIndex <= _currentIndex) {
      _currentIndex++;
    }
    notifyListeners();
  }

  void setPlaybackState(PlaybackState state) {
    _playbackState = state;
    if (state == PlaybackState.stopped) {
      _error = null;
      _themeColor = null;
    } else if (state == PlaybackState.error) {
      _error ??= 'Playback error';
    } else {
      _error = null;
    }
    notifyListeners();
  }

  void setPosition(Duration position) {
    _position = position;
    notifyListeners();
  }

  void setDuration(Duration duration) {
    _duration = duration;
    notifyListeners();
  }

  void setVolume(double volume) {
    _volume = volume.clamp(0.0, 1.0);
    notifyListeners();
  }

  void setShuffle(bool enabled) {
    if (_isShuffle == enabled) return;
    _isShuffle = enabled;
    if (!_isShuffle) _shuffleHistory.clear();
    notifyListeners();
  }

  void toggleShuffle() => setShuffle(!_isShuffle);

  void setRepeat(bool enabled) {
    if (_isRepeat == enabled) return;
    _isRepeat = enabled;
    notifyListeners();
  }

  void toggleRepeat() => setRepeat(!_isRepeat);

  void setThemeColor(Color? color) {
    if (_themeColor == color) return;
    _themeColor = color;
    notifyListeners();
  }

  void setLyrics(String? lyrics) {
    _lyrics = lyrics;
    notifyListeners();
  }

  void setError(String? error) {
    _error = error;
    if (error != null) {
      _playbackState = PlaybackState.error;
    } else if (_playbackState == PlaybackState.error) {
      _playbackState = PlaybackState.stopped;
    }
    notifyListeners();
  }

  void setFavorite(bool favorite) {
    _isFavorite = favorite;
    if (_currentTrack != null) {
      _currentTrack = _currentTrack!.copyWith(starred: favorite);
      if (_currentIndex >= 0 && _currentIndex < _queue.length) {
        _queue[_currentIndex] = _queue[_currentIndex].copyWith(
          starred: favorite,
        );
      }
    }
    notifyListeners();
  }

  void toggleFavorite() {
    setFavorite(!_isFavorite);
  }

  int? _nextIndex() {
    if (_queue.isEmpty) return null;
    if (_isShuffle) {
      if (_queue.length == 1) return _isRepeat ? 0 : null;
      var candidate = _random.nextInt(_queue.length - 1);
      if (candidate >= _currentIndex) candidate++;
      return candidate;
    }
    final nextIndex = _currentIndex + 1;
    if (nextIndex < _queue.length) {
      return nextIndex;
    }
    return null;
  }

  int? _previousIndex() {
    if (_queue.isEmpty) return null;
    if (_isShuffle && _shuffleHistory.isNotEmpty) {
      return _shuffleHistory.last;
    }
    final prevIndex = _currentIndex - 1;
    if (prevIndex >= 0) {
      return prevIndex;
    }
    return null;
  }

  Track? getNextTrack() {
    final idx = _nextIndex();
    return idx != null ? _queue[idx] : null;
  }

  Track? getPreviousTrack() {
    final idx = _previousIndex();
    return idx != null ? _queue[idx] : null;
  }

  bool playNext() {
    final nextIdx = _nextIndex();
    if (nextIdx == null) return false;
    if (_isShuffle && _currentIndex >= 0 && _currentIndex < _queue.length) {
      _shuffleHistory.add(_currentIndex);
      if (_shuffleHistory.length > 50) {
        _shuffleHistory.removeAt(0);
      }
    }
    setCurrentTrack(_queue[nextIdx], index: nextIdx);
    return true;
  }

  bool playPrevious() {
    if (_queue.isEmpty) return false;
    if (_isShuffle && _shuffleHistory.isNotEmpty) {
      final prevIdx = _shuffleHistory.removeLast();
      if (prevIdx >= 0 && prevIdx < _queue.length) {
        setCurrentTrack(_queue[prevIdx], index: prevIdx);
        return true;
      }
    }
    final prevIdx = _currentIndex - 1;
    if (prevIdx >= 0) {
      setCurrentTrack(_queue[prevIdx], index: prevIdx);
      return true;
    }
    return false;
  }
}
