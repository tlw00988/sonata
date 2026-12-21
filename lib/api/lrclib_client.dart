import 'package:dio/dio.dart';

import '../models/models.dart';

/// Fetches synced/plain lyrics from LRCLIB as a fallback when neither local
/// `.lrc` sidecar files nor the Navidrome/OpenSubsonic server provide lyrics.
class LrclibClient {
  static final Dio _dio = Dio(
    BaseOptions(
      baseUrl: 'https://lrclib.net',
      connectTimeout: const Duration(seconds: 6),
      receiveTimeout: const Duration(seconds: 6),
      headers: const {'User-Agent': 'Sonata/0.4.0'},
    ),
  );

  static final Map<String, String?> _cache = {};

  static String _cacheKey(Track track) =>
      '${track.artist.trim().toLowerCase()}|${track.title.trim().toLowerCase()}|${track.duration}';

  /// Returns synced LRC text when available, falling back to plain lyrics.
  /// Returns `null` on miss or network failure; misses are cached per session
  /// to avoid repeated requests while cycling through the queue.
  static Future<String?> fetchLyrics(Track track) async {
    final title = track.title.trim();
    final artist = track.artist.trim();
    if (title.isEmpty || artist.isEmpty) return null;

    final key = _cacheKey(track);
    if (_cache.containsKey(key)) return _cache[key];

    try {
      final params = <String, dynamic>{
        'track_name': title,
        'artist_name': artist,
      };
      final album = track.album.trim();
      if (album.isNotEmpty) {
        params['album_name'] = album;
      }
      if (track.duration > 0) {
        params['duration'] = track.duration;
      }

      final resp = await _dio.get<Map<String, dynamic>>(
        '/api/get',
        queryParameters: params,
      );
      final data = resp.data;
      if (data == null) {
        _cache[key] = null;
        return null;
      }
      final synced = (data['syncedLyrics'] as String?)?.trim();
      final plain = (data['plainLyrics'] as String?)?.trim();
      final result = (synced != null && synced.isNotEmpty)
          ? synced
          : ((plain != null && plain.isNotEmpty) ? plain : null);
      _cache[key] = result;
      return result;
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        _cache[key] = null;
      }
      return null;
    } catch (_) {
      return null;
    }
  }
}
