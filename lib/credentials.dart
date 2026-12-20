import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The server password and API key.
///
/// On Android, iOS, macOS, and Windows, secrets are kept in the platform secure
/// store (KeyStore, Keychain, Credential Manager) rather than in plain
/// `SharedPreferences`.
///
/// On Linux, `flutter_secure_storage_linux` can abort the whole process with an
/// uncaught native `LibsecretError` when no `org.freedesktop.secrets` service
/// is running or the keyring is locked (common on Hyprland/Sway/minimal
/// sessions). Instead of touching `libsecret`, Linux stores secrets in a
/// user-only (`0600`) `credentials.json` inside the application support
/// directory (`0700`).
///
/// Values written by a build that predates this class are migrated out of plain
/// `SharedPreferences` on first use, so an existing login survives the upgrade.
/// Every call still degrades to `SharedPreferences` if the primary backend is
/// unavailable.
class Credentials {
  Credentials({
    FlutterSecureStorage? storage,
    bool? useFileStore,
    String? filePath,
  }) : _useFileStore = useFileStore ?? (!kIsWeb && Platform.isLinux),
       _filePathOverride = filePath,
       _storage = (useFileStore ?? (!kIsWeb && Platform.isLinux))
           ? storage
           : (storage ?? const FlutterSecureStorage());

  static const String passwordKey = 'password';
  static const String apiKeyKey = 'api_key';

  final bool _useFileStore;
  final String? _filePathOverride;
  final FlutterSecureStorage? _storage;
  bool _migrated = false;

  Future<String?> readPassword() => _read(passwordKey);

  Future<String?> readApiKey() => _read(apiKeyKey);

  Future<void> writePassword(String value) => _write(passwordKey, value);

  Future<void> writeApiKey(String value) => _write(apiKeyKey, value);

  /// Forgets both secrets in the active store and in plain preferences.
  Future<void> clear() async {
    _migrated = true;
    if (_useFileStore) {
      await _deleteFileStore();
    } else {
      for (final key in const [passwordKey, apiKeyKey]) {
        try {
          await _storage!.delete(key: key);
        } catch (e) {
          debugPrint('Secure store unavailable while deleting $key: $e');
        }
      }
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(passwordKey);
    await prefs.remove(apiKeyKey);
  }

  Future<String?> _read(String key) async {
    await _migrate();
    if (_useFileStore) {
      try {
        final data = await _readFileMap();
        final value = data[key];
        if (value != null && value.isNotEmpty) return value;
      } catch (e) {
        debugPrint('Credentials file unavailable while reading $key: $e');
      }
    } else {
      try {
        final value = await _storage!.read(key: key);
        if (value != null) return value;
      } catch (e) {
        debugPrint('Secure store unavailable while reading $key: $e');
      }
    }
    return (await SharedPreferences.getInstance()).getString(key);
  }

  Future<void> _write(String key, String value) async {
    await _migrate();
    final prefs = await SharedPreferences.getInstance();
    if (value.isEmpty) {
      await prefs.remove(key);
      if (_useFileStore) {
        try {
          final data = await _readFileMap();
          data.remove(key);
          await _writeFileMap(data);
        } catch (e) {
          debugPrint('Credentials file unavailable while deleting $key: $e');
        }
      } else {
        try {
          await _storage!.delete(key: key);
        } catch (e) {
          debugPrint('Secure store unavailable while deleting $key: $e');
        }
      }
      return;
    }

    if (_useFileStore) {
      try {
        final data = await _readFileMap();
        data[key] = value;
        await _writeFileMap(data);
        await prefs.remove(key);
      } catch (e) {
        debugPrint('Credentials file unavailable while writing $key: $e');
        await prefs.setString(key, value);
      }
      return;
    }

    try {
      await _storage!.write(key: key, value: value);
      // Never keep a plain copy next to the encrypted one.
      await prefs.remove(key);
    } catch (e) {
      debugPrint('Secure store unavailable while writing $key: $e');
      await prefs.setString(key, value);
    }
  }

  /// Moves secrets a previous version stored in plain preferences into the
  /// active store. Runs once per instance and leaves the plain value behind
  /// when the move fails, so the login is never lost.
  Future<void> _migrate() async {
    if (_migrated) return;
    _migrated = true;
    final prefs = await SharedPreferences.getInstance();
    if (_useFileStore) {
      final legacyEntries = <String, String>{};
      for (final key in const [passwordKey, apiKeyKey]) {
        final legacy = prefs.getString(key);
        if (legacy != null && legacy.isNotEmpty) {
          legacyEntries[key] = legacy;
        }
      }
      if (legacyEntries.isEmpty) return;
      try {
        final data = await _readFileMap();
        data.addAll(legacyEntries);
        await _writeFileMap(data);
        for (final key in legacyEntries.keys) {
          await prefs.remove(key);
        }
      } catch (e) {
        debugPrint('Credentials file unavailable while migrating: $e');
      }
      return;
    }

    for (final key in const [passwordKey, apiKeyKey]) {
      final legacy = prefs.getString(key);
      if (legacy == null || legacy.isEmpty) continue;
      try {
        await _storage!.write(key: key, value: legacy);
        await prefs.remove(key);
      } catch (e) {
        debugPrint('Secure store unavailable while migrating $key: $e');
      }
    }
  }

  Future<File> _resolveCredentialsFile() async {
    if (_filePathOverride != null) {
      return File(_filePathOverride);
    }
    final supportDir = await getApplicationSupportDirectory();
    return File('${supportDir.path}/credentials.json');
  }

  Future<Map<String, String>> _readFileMap() async {
    final file = await _resolveCredentialsFile();
    if (!await file.exists()) return <String, String>{};
    final raw = await file.readAsString();
    if (raw.trim().isEmpty) return <String, String>{};
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return <String, String>{};
    return <String, String>{
      for (final entry in decoded.entries)
        if (entry.value is String && (entry.value as String).isNotEmpty)
          entry.key.toString(): entry.value as String,
    };
  }

  Future<void> _writeFileMap(Map<String, String> data) async {
    final file = await _resolveCredentialsFile();
    if (data.isEmpty) {
      await _deleteFileStore();
      return;
    }
    final dir = file.parent;
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    await _chmod(dir.path, '700');

    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(data), flush: true);
    await _chmod(tmp.path, '600');
    await tmp.rename(file.path);
  }

  Future<void> _deleteFileStore() async {
    try {
      final file = await _resolveCredentialsFile();
      if (await file.exists()) {
        await file.delete();
      }
    } catch (e) {
      debugPrint('Credentials file unavailable while clearing: $e');
    }
  }

  Future<void> _chmod(String path, String mode) async {
    if (Platform.isWindows) return;
    try {
      await Process.run('chmod', [mode, path]);
    } catch (e) {
      debugPrint('Failed to chmod $mode on $path: $e');
    }
  }
}
