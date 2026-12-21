import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import '../api/api.dart';
import '../app.dart' show UpdateRepositoryCallback;
import '../credentials.dart';
import '../l10n/app_localizations.dart';
import '../widgets/focus_highlight.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _serverUrlController = TextEditingController();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _apiKeyController = TextEditingController();

  bool _isConnected = false;
  bool _isTesting = false;
  bool _obscurePassword = true;
  bool _obscureApiKey = true;
  String? _connectionError;

  final LocalFileRepository _localRepository = LocalFileRepository();

  /// Folders scanned for local audio, as listed in settings.
  List<String> _musicDirs = [];

  /// Subset of [_musicDirs] that does not exist on disk anymore.
  final Set<String> _missingDirs = {};

  bool _musicDirsLoaded = false;

  /// 版本号读自 package_info（跟随 pubspec.yaml），不是写死的字符串。
  String _versionLabel = '';

  /// 开源仓库地址。
  static const String _repositoryUrl = 'https://github.com/tlw00988/sonata';

  @override
  void initState() {
    super.initState();
    _loadSettings();
    _loadMusicDirs();
    _loadVersion();
  }

  Future<void> _loadVersion() async {
    final info = await PackageInfo.fromPlatform();
    if (!mounted) return;
    setState(() {
      _versionLabel = '${info.version}+${info.buildNumber}';
    });
  }

  Future<void> _openRepository() async {
    final uri = Uri.parse(_repositoryUrl);
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } on Exception {
      opened = false;
    }
    // 打不开就直接把地址露出来，至少用户还能自己复制。
    if (!opened && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(_repositoryUrl)));
    }
  }

  @override
  void dispose() {
    _serverUrlController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _apiKeyController.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final credentials = Credentials();
    final password = await credentials.readPassword();
    final apiKey = await credentials.readApiKey();
    if (!mounted) return;
    setState(() {
      _serverUrlController.text = prefs.getString('server_url') ?? '';
      _usernameController.text = prefs.getString('username') ?? '';
      _passwordController.text = password ?? '';
      _apiKeyController.text = apiKey ?? '';
      _isConnected = prefs.getBool('is_connected') ?? false;
    });
  }

  Future<void> _saveSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final serverUrl = _serverUrlController.text.trim().replaceAll(
      RegExp(r'/+$'),
      '',
    );
    await prefs.setString('server_url', serverUrl);
    await prefs.setString('username', _usernameController.text.trim());
    await Credentials().writePassword(_passwordController.text.trim());
    await Credentials().writeApiKey(_apiKeyController.text.trim());
    await prefs.setBool('is_connected', true);
  }

  Future<void> _clearSettings() async {
    final prefs = await SharedPreferences.getInstance();
    // Only the server connection keys. Clearing everything would also wipe
    // the theme choice and the managed music folders.
    for (final key in ['server_url', 'username', 'is_connected']) {
      await prefs.remove(key);
    }
    await Credentials().clear();
  }

  Future<void> _loadMusicDirs() async {
    final dirs = await _localRepository.getScanDirectories();
    final missing = await _findMissingDirs(dirs);
    if (!mounted) return;
    setState(() {
      _musicDirs = dirs;
      _missingDirs
        ..clear()
        ..addAll(missing);
      _musicDirsLoaded = true;
    });
  }

  Future<Set<String>> _findMissingDirs(List<String> dirs) async {
    final missing = <String>{};
    for (final dir in dirs) {
      try {
        if (!await Directory(dir).exists()) missing.add(dir);
      } catch (e) {
        // Unreadable path: treat it as missing so the row is flagged.
        missing.add(dir);
      }
    }
    return missing;
  }

  Future<void> _addMusicDir() async {
    final loc = AppLocalizations.of(context)!;
    final path = await FilePicker.getDirectoryPath(dialogTitle: loc.addFolder);
    if (path == null || !mounted) return;

    final saved = await _localRepository.saveScanDirectories([
      ..._musicDirs,
      path,
    ]);
    final missing = await _findMissingDirs(saved);
    if (!mounted) return;
    setState(() {
      _musicDirs = saved;
      _missingDirs
        ..clear()
        ..addAll(missing);
    });
  }

  Future<void> _removeMusicDir(String path) async {
    final saved = await _localRepository.saveScanDirectories(
      _musicDirs.where((dir) => dir != path).toList(),
    );
    if (!mounted) return;
    setState(() {
      _musicDirs = saved;
      _missingDirs.remove(path);
    });
  }

  Future<void> _restoreDefaultMusicDirs() async {
    final defaults = await _localRepository.defaultDirectories();
    final saved = await _localRepository.saveScanDirectories(defaults);
    final missing = await _findMissingDirs(saved);
    if (!mounted) return;
    setState(() {
      _musicDirs = saved;
      _missingDirs
        ..clear()
        ..addAll(missing);
    });
  }

  Future<void> _testConnection() async {
    final loc = AppLocalizations.of(context)!;
    final apiKey = _apiKeyController.text.trim();
    final username = _usernameController.text.trim();
    final password = _passwordController.text.trim();

    if (apiKey.isEmpty && (username.isEmpty || password.isEmpty)) {
      setState(() {
        _connectionError = loc.enterApiKeyOrCredentials;
      });
      return;
    }

    final updateRepo = context.read<UpdateRepositoryCallback>();
    final serverUrl = _serverUrlController.text.trim().replaceAll(
      RegExp(r'/+$'),
      '',
    );

    setState(() {
      _isTesting = true;
      _connectionError = null;
    });

    try {
      final auth = apiKey.isNotEmpty
          ? SubsonicAuth(username: 'unused', apiKey: apiKey)
          : SubsonicAuth(username: username, password: password);
      final client = SubsonicClient(baseUrl: serverUrl, auth: auth);

      final failure = await client.pingWithReason();

      if (!mounted) return;

      if (failure == null) {
        _serverUrlController.text = serverUrl;
        await _saveSettings();
        if (!mounted) return;
        updateRepo(
          serverUrl,
          username: username,
          password: password,
          apiKey: apiKey,
        );
        setState(() {
          _isConnected = true;
          _connectionError = null;
        });
      } else {
        setState(() {
          _isConnected = false;
          _connectionError = loc.connectionError(
            '$failure${_lanHint(serverUrl)}',
          );
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isConnected = false;
        _connectionError = loc.connectionError(describeConnectionError(e));
      });
    } finally {
      if (mounted) {
        setState(() {
          _isTesting = false;
        });
      }
    }
  }

  /// 局域网地址连接失败时，附带最可能的两条排查方向。
  String _lanHint(String baseUrl) {
    final host = Uri.tryParse(baseUrl)?.host ?? '';
    final isLan =
        host == 'localhost' ||
        host == '127.0.0.1' ||
        host.endsWith('.local') ||
        RegExp(r'^10\.').hasMatch(host) ||
        RegExp(r'^192\.168\.').hasMatch(host) ||
        RegExp(r'^172\.(1[6-9]|2\d|3[01])\.').hasMatch(host);
    if (!isLan) return '';
    return '\n若服务器在局域网：确认手机与它在同一 Wi-Fi；'
        'iOS 需允许 Sonata 使用本地网络'
        '（设置 → Sonata → 本地网络）。';
  }

  Future<void> _disconnect() async {
    final clearRepo = context.read<Function()>();
    await _clearSettings();
    if (!mounted) return;
    setState(() {
      _serverUrlController.clear();
      _usernameController.clear();
      _passwordController.clear();
      _apiKeyController.clear();
      _isConnected = false;
      _connectionError = null;
    });
    clearRepo();
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: colorScheme.surface,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              loc.settingsTitle,
              style: TextStyle(
                color: colorScheme.onSurface,
                fontSize: 28,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 32),

            // Navidrome/OpenSubsonic Section
            _buildSectionHeader(loc.navidromeSection),
            const SizedBox(height: 16),

            _buildTextField(
              controller: _serverUrlController,
              label: loc.serverUrl,
              hint: loc.serverUrlHint,
              prefixIcon: Icons.link,
            ),
            const SizedBox(height: 16),

            _buildTextField(
              controller: _usernameController,
              label: loc.username,
              hint: loc.usernameHint,
              prefixIcon: Icons.person,
            ),
            const SizedBox(height: 16),

            _buildTextField(
              controller: _passwordController,
              label: loc.password,
              hint: loc.passwordHint,
              prefixIcon: Icons.lock,
              obscureText: _obscurePassword,
              onToggleObscure: () =>
                  setState(() => _obscurePassword = !_obscurePassword),
            ),
            const SizedBox(height: 16),

            _buildTextField(
              controller: _apiKeyController,
              label: loc.apiKey,
              hint: loc.apiKeyHint,
              prefixIcon: Icons.vpn_key,
              obscureText: _obscureApiKey,
              onToggleObscure: () =>
                  setState(() => _obscureApiKey = !_obscureApiKey),
            ),
            const SizedBox(height: 24),

            if (_connectionError != null)
              Container(
                padding: const EdgeInsets.all(12),
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: colorScheme.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.error_outline,
                      color: colorScheme.error,
                      size: 20,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        _connectionError!,
                        style: TextStyle(color: colorScheme.onErrorContainer),
                      ),
                    ),
                  ],
                ),
              ),

            if (_isConnected)
              Container(
                padding: const EdgeInsets.all(12),
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.check_circle,
                      color: colorScheme.primary,
                      size: 20,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        loc.connectedTo(_serverUrlController.text),
                        style: TextStyle(color: colorScheme.onPrimaryContainer),
                      ),
                    ),
                  ],
                ),
              ),

            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _isTesting ? null : _testConnection,
                    icon: _isTesting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.wifi_find),
                    label: Text(_isTesting ? loc.testing : loc.testConnection),
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                  ),
                ),
                if (_isConnected) ...[
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _disconnect,
                      icon: const Icon(Icons.link_off),
                      label: Text(loc.disconnect),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 32),

            // Appearance Section
            _buildSectionHeader(loc.appearance),
            const SizedBox(height: 16),

            _buildThemeModeTile(context),
            const SizedBox(height: 32),

            // Local Music Section
            _buildLocalMusicSection(),
            const SizedBox(height: 32),

            // About Section
            _buildSectionHeader(loc.about),
            const SizedBox(height: 16),

            _buildSettingTile(
              icon: Icons.info_outline,
              title: loc.version,
              subtitle: _versionLabel,
              onTap: null,
            ),
            _buildSettingTile(
              icon: Icons.open_in_new,
              title: 'GitHub',
              subtitle: _repositoryUrl,
              onTap: _openRepository,
            ),
            _buildSettingTile(
              icon: Icons.article_outlined,
              title: loc.licenses,
              subtitle: loc.openSourceLicenses,
              onTap: () => showLicensePage(context: context),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    final colorScheme = Theme.of(context).colorScheme;
    return Text(
      title,
      style: TextStyle(
        color: colorScheme.onSurfaceVariant,
        fontSize: 13,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.5,
      ),
    );
  }

  Widget _buildLocalMusicSection() {
    final loc = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: _buildSectionHeader(loc.localMusicSection)),
            TextButton.icon(
              onPressed: _addMusicDir,
              icon: const Icon(Icons.add, size: 18),
              label: Text(loc.addFolder),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          loc.localMusicDirsHint,
          style: TextStyle(color: colorScheme.onSurfaceVariant, fontSize: 12),
        ),
        const SizedBox(height: 16),
        if (!_musicDirsLoaded)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        else if (_musicDirs.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              children: [
                Icon(
                  Icons.folder_open,
                  color: colorScheme.onSurfaceVariant,
                  size: 32,
                ),
                const SizedBox(height: 8),
                Text(
                  loc.noLocalDirs,
                  style: TextStyle(
                    color: colorScheme.onSurfaceVariant,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          )
        else
          Container(
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              children: [
                for (var i = 0; i < _musicDirs.length; i++) ...[
                  if (i > 0)
                    Divider(height: 1, color: colorScheme.outlineVariant),
                  _buildMusicDirRow(_musicDirs[i]),
                ],
              ],
            ),
          ),
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _restoreDefaultMusicDirs,
            icon: const Icon(Icons.restart_alt, size: 18),
            label: Text(loc.restoreDefaultFolders),
          ),
        ),
      ],
    );
  }

  Widget _buildMusicDirRow(String path) {
    final loc = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;
    final isMissing = _missingDirs.contains(path);

    return Padding(
      padding: const EdgeInsets.only(left: 16, right: 4, top: 4, bottom: 4),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: (isMissing ? colorScheme.error : colorScheme.primary)
                  .withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              isMissing ? Icons.folder_off : Icons.folder,
              color: isMissing ? colorScheme.error : colorScheme.primary,
              size: 22,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  path,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colorScheme.onSurface, fontSize: 14),
                ),
                if (isMissing)
                  Text(
                    loc.folderMissing,
                    style: TextStyle(color: colorScheme.error, fontSize: 12),
                  ),
              ],
            ),
          ),
          IconButton(
            onPressed: () => _removeMusicDir(path),
            tooltip: loc.removeFolder,
            icon: Icon(
              Icons.delete_outline,
              color: colorScheme.onSurfaceVariant,
              size: 20,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData prefixIcon,
    bool obscureText = false,
    VoidCallback? onToggleObscure,
  }) {
    final colorScheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            color: colorScheme.onSurfaceVariant,
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 8),
        TextFormField(
          controller: controller,
          obscureText: obscureText,
          style: TextStyle(color: colorScheme.onSurface),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: TextStyle(
              color: colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
            ),
            prefixIcon: Icon(prefixIcon, color: colorScheme.onSurfaceVariant),
            suffixIcon: onToggleObscure != null
                ? IconButton(
                    icon: Icon(
                      obscureText
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      color: colorScheme.onSurfaceVariant,
                    ),
                    onPressed: onToggleObscure,
                  )
                : null,
            filled: true,
            fillColor: colorScheme.surfaceContainerHighest,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide.none,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(
                color: colorScheme.outline.withValues(alpha: 0.1),
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: colorScheme.primary, width: 2),
            ),
            errorBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: colorScheme.error),
            ),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 16,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSettingTile({
    required IconData icon,
    required String title,
    required String subtitle,
    VoidCallback? onTap,
  }) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: FocusHighlight(
        borderRadius: 12,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(12),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: colorScheme.outline.withValues(alpha: 0.1),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: colorScheme.primary.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(icon, color: colorScheme.primary, size: 22),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            color: colorScheme.onSurface,
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        Text(
                          subtitle,
                          style: TextStyle(
                            color: colorScheme.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (onTap != null)
                    Icon(
                      Icons.chevron_right,
                      color: colorScheme.onSurfaceVariant,
                      size: 22,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildThemeModeTile(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;
    final currentMode = context.read<ThemeMode>();

    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          _buildRadioTile(
            context: context,
            icon: Icons.brightness_auto,
            title: loc.systemTheme,
            subtitle: loc.systemThemeHint,
            value: ThemeMode.system,
            groupValue: currentMode,
          ),
          Divider(height: 1, color: colorScheme.outlineVariant),
          _buildRadioTile(
            context: context,
            icon: Icons.light_mode,
            title: loc.lightTheme,
            subtitle: loc.lightThemeHint,
            value: ThemeMode.light,
            groupValue: currentMode,
          ),
          Divider(height: 1, color: colorScheme.outlineVariant),
          _buildRadioTile(
            context: context,
            icon: Icons.dark_mode,
            title: loc.darkTheme,
            subtitle: loc.darkThemeHint,
            value: ThemeMode.dark,
            groupValue: currentMode,
          ),
        ],
      ),
    );
  }

  Widget _buildRadioTile({
    required BuildContext context,
    required IconData icon,
    required String title,
    required String subtitle,
    required ThemeMode value,
    required ThemeMode groupValue,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final isSelected = value == groupValue;
    final setThemeMode = context.read<Function(ThemeMode)>();

    return FocusHighlight(
      borderRadius: 16,
      child: InkWell(
        onTap: () => setThemeMode(value),
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: isSelected
                      ? colorScheme.primary.withValues(alpha: 0.15)
                      : colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  icon,
                  color: isSelected
                      ? colorScheme.primary
                      : colorScheme.onSurfaceVariant,
                  size: 22,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: colorScheme.onSurface,
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    Text(
                      subtitle,
                      style: TextStyle(
                        color: colorScheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              RadioGroup<ThemeMode>(
                groupValue: groupValue,
                onChanged: (v) => setThemeMode(v!),
                child: Radio<ThemeMode>(
                  value: value,
                  activeColor: colorScheme.primary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
