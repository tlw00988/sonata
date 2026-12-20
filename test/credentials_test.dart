import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sonata/credentials.dart';

void main() {
  late Directory tempDir;
  late String credPath;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('sonata_cred_test_');
    credPath = '${tempDir.path}/sub/credentials.json';
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('Linux file store writes, reads, and clears with 0600 perms', () async {
    final creds = Credentials(useFileStore: true, filePath: credPath);

    await creds.writePassword('secret-pass');
    await creds.writeApiKey('secret-key');

    expect(await creds.readPassword(), 'secret-pass');
    expect(await creds.readApiKey(), 'secret-key');

    final file = File(credPath);
    expect(await file.exists(), isTrue);

    if (!Platform.isWindows) {
      final stat = await file.stat();
      expect(stat.mode & 0x1FF, 0x180); // 0600
    }

    await creds.clear();
    expect(await file.exists(), isFalse);
    expect(await creds.readPassword(), isNull);
    expect(await creds.readApiKey(), isNull);
  });

  test('migrates legacy plain SharedPreferences into file store', () async {
    SharedPreferences.setMockInitialValues({
      Credentials.passwordKey: 'legacy-pass',
      Credentials.apiKeyKey: 'legacy-key',
    });

    final creds = Credentials(useFileStore: true, filePath: credPath);
    expect(await creds.readPassword(), 'legacy-pass');
    expect(await creds.readApiKey(), 'legacy-key');

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(Credentials.passwordKey), isNull);
    expect(prefs.getString(Credentials.apiKeyKey), isNull);
  });
}
