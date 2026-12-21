import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Disk cache for remote OpenSubsonic audio streams.
///
/// Tracks are streamed immediately on first play while downloading to a `.part`
/// file in the background; once finished, the file is atomically renamed into
/// place and served directly on subsequent plays (including offline).
class AudioCacheService {
  static const int maxCacheBytes = 500 * 1024 * 1024; // 500 MB
  static const String _dirName = 'audio_cache';

  static final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(minutes: 5),
    ),
  );
  static final Set<String> _inFlight = {};

  static Future<Directory> _cacheDir() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}$_dirName');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static String _keyFor(String trackId) {
    final digest = sha1.convert(utf8.encode(trackId)).toString();
    return '$digest.audio';
  }

  /// Returns the local path when [trackId] is fully cached, or `null`.
  static Future<String?> getCachedPath(String trackId) async {
    if (kIsWeb || trackId.isEmpty) return null;
    try {
      final dir = await _cacheDir();
      final file = File(
        '${dir.path}${Platform.pathSeparator}${_keyFor(trackId)}',
      );
      if (!await file.exists()) return null;
      final len = await file.length();
      if (len <= 0) {
        await file.delete();
        return null;
      }
      // Refresh mtime for LRU eviction.
      unawaited(file.setLastModified(DateTime.now()).catchError((_) {}));
      return file.path;
    } catch (_) {
      return null;
    }
  }

  /// Downloads [url] for [trackId] in the background without blocking playback.
  static Future<void> cacheInBackground(String trackId, String url) async {
    if (kIsWeb || trackId.isEmpty || !url.startsWith('http')) return;
    if (_inFlight.contains(trackId)) return;
    _inFlight.add(trackId);
    File? partFile;
    try {
      final dir = await _cacheDir();
      final targetPath =
          '${dir.path}${Platform.pathSeparator}${_keyFor(trackId)}';
      final targetFile = File(targetPath);
      if (await targetFile.exists() && await targetFile.length() > 0) return;

      partFile = File('$targetPath.part');
      await _dio.download(url, partFile.path);
      final len = await partFile.length();
      if (len > 0) {
        await partFile.rename(targetPath);
        await _pruneIfNeeded(dir);
      } else if (await partFile.exists()) {
        await partFile.delete();
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Audio cache failed for $trackId: $e');
      }
      if (partFile != null) {
        try {
          if (await partFile.exists()) await partFile.delete();
        } catch (_) {}
      }
    } finally {
      _inFlight.remove(trackId);
    }
  }

  static Future<void> _pruneIfNeeded(Directory dir) async {
    try {
      final entries = <({File file, int size, DateTime modified})>[];
      var total = 0;
      await for (final entity in dir.list()) {
        if (entity is! File || !entity.path.endsWith('.audio')) continue;
        final stat = await entity.stat();
        entries.add((file: entity, size: stat.size, modified: stat.modified));
        total += stat.size;
      }
      if (total <= maxCacheBytes) return;

      entries.sort((a, b) => a.modified.compareTo(b.modified));
      for (final entry in entries) {
        if (total <= maxCacheBytes) break;
        try {
          await entry.file.delete();
          total -= entry.size;
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// Total size of all cached `.audio` files in bytes.
  static Future<int> getCacheSizeBytes() async {
    if (kIsWeb) return 0;
    try {
      final dir = await _cacheDir();
      var total = 0;
      await for (final entity in dir.list()) {
        if (entity is! File || !entity.path.endsWith('.audio')) continue;
        total += await entity.length();
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  /// Removes all cached audio files and stale `.part` downloads.
  static Future<void> clearCache() async {
    if (kIsWeb) return;
    try {
      final dir = await _cacheDir();
      await for (final entity in dir.list()) {
        if (entity is File) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }
}
