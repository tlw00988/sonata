import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import '../api/api.dart';
import '../player/player.dart';
import '../models/models.dart';
import '../tv/tv.dart';
import '../l10n/app_localizations.dart';
import '../widgets/focus_highlight.dart';
import 'package:file_picker/file_picker.dart';
import 'package:permission_handler/permission_handler.dart';

String _resolveCoverArt(BuildContext context, String id) {
  return resolveCoverUrl(context, id) ?? '';
}

/// Merges [incoming] local tracks into [existing], deduplicating by file path
/// while preserving existing order.
List<Track> mergeLocalTracks(List<Track> existing, List<Track> incoming) {
  final seen = <String>{for (final t in existing) t.path};
  final merged = List<Track>.from(existing);
  for (final track in incoming) {
    if (seen.add(track.path)) {
      merged.add(track);
    }
  }
  return merged;
}

/// Filters [localTracks] case-insensitively across title, artist, and album.
List<Track> filterLocalTracks(List<Track> localTracks, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return const [];
  return localTracks.where((track) {
    return track.title.toLowerCase().contains(q) ||
        track.artist.toLowerCase().contains(q) ||
        track.album.toLowerCase().contains(q);
  }).toList();
}

/// Hands control back to the player once playback starts from a detail
/// route. Those routes are pushed on top of the bottom navigation, so
/// without popping them the tab switch stays invisible.
void _returnToPlayer(BuildContext context) {
  context.read<ValueNotifier<int>>().value = 0;
  Navigator.of(context).popUntil((route) => route.isFirst);
}

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  MusicRepository? _repository;
  final LocalFileRepository _localRepository = LocalFileRepository();
  bool _isLoading = false;
  bool _isScanningLocal = false;
  String? _error;

  // Data
  List<Track> _songs = [];
  List<Album> _albums = [];
  List<Artist> _artists = [];
  List<Playlist> _playlists = [];
  List<Track> _localTracks = [];

  /// 遥控器"菜单 + ←/→"在专辑之间翻页时的游标，-1 表示还没进过专辑页。
  int _albumCursor = -1;

  /// 自增令牌，防止切换或断开服务器时旧的曲库请求晚返回覆盖当前状态。
  int _loadDataRequest = 0;

  TvInputController? _tv;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 5, vsync: this);
    LocalFileRepository.scanDirectoriesVersion.addListener(
      _onScanDirectoriesChanged,
    );
    _loadData();
  }

  void _onScanDirectoriesChanged() {
    if (!mounted) return;
    _scanLocalFiles();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Subscribe to repository changes so login / server switch / disconnect
    // updates the library immediately without restarting the app.
    final repo = Provider.of<MusicRepository?>(context);
    if (repo != _repository) {
      _repository = repo;
      if (_repository != null) {
        _loadAllData();
      } else {
        _loadDataRequest++;
        _songs = [];
        _albums = [];
        _artists = [];
        _playlists = [];
        _error = null;
        _isLoading = false;
        _albumCursor = -1;
      }
    }
    // 注册曲库这一部分按键语义：菜单 + 上下切分区、菜单 + 左右翻专辑。
    _tv = context.read<TvInputController>()
      ..goLibraryTab = _selectLibraryTab
      ..albumDelta = _stepAlbum;
  }

  @override
  void dispose() {
    LocalFileRepository.scanDirectoriesVersion.removeListener(
      _onScanDirectoriesChanged,
    );
    _tv?.goLibraryTab = null;
    _tv?.albumDelta = null;
    _tv = null;
    _tabController.dispose();
    super.dispose();
  }

  void _selectLibraryTab(int index) {
    if (index < 0 || index >= _tabController.length) return;
    _tabController.animateTo(index);
  }

  /// 菜单 + ←/→：在曲库的专辑分区里按顺序翻专辑详情。
  void _stepAlbum(int delta) {
    if (_repository == null || _albums.isEmpty) return;
    final int next;
    if (_albumCursor < 0) {
      // 还没进过专辑页：往右从头开始，往左从尾开始。
      next = delta > 0 ? 0 : _albums.length - 1;
    } else {
      next = (_albumCursor + delta).clamp(0, _albums.length - 1);
    }
    _albumCursor = next;
    _tabController.animateTo(1);

    final navigator = Navigator.of(context);
    // 详情页压在底部导航之上，不先退回主页，换专辑和换 tab 都看不见。
    navigator.popUntil((route) => route.isFirst);
    navigator.push(
      MaterialPageRoute(
        builder: (context) =>
            AlbumDetailScreen(album: _albums[next], repository: _repository!),
      ),
    );
  }

  void _loadData() {
    // Repository is now obtained from Provider in didChangeDependencies
  }

  Future<void> _loadAllData() async {
    final repo = _repository;
    if (repo == null) return;
    final request = ++_loadDataRequest;

    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final songsFuture = repo.getSongs(size: 500);
      final albumsFuture = repo.getAlbums(size: 500);
      final artistsFuture = repo.getArtists(size: 500);
      final playlistsFuture = repo.getPlaylists();

      final songs = await songsFuture;
      final albums = await albumsFuture;
      final artists = await artistsFuture;
      final playlists = await playlistsFuture;

      if (!mounted || request != _loadDataRequest) return;
      setState(() {
        _songs = songs;
        _albums = albums;
        _artists = artists;
        _playlists = playlists;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted || request != _loadDataRequest) return;
      final loc = AppLocalizations.of(context)!;
      setState(() {
        _error = loc.failedToLoadLibrary(e.toString());
        _isLoading = false;
      });
    }
  }

  Future<void> _refresh() async {
    if (_tabController.index == 4) {
      await _scanLocalFiles();
    } else {
      await _loadAllData();
    }
  }

  Future<bool> _ensureAudioPermission() async {
    final status = await ensureLocalAudioPermission();
    if (status.isGranted || status.isLimited) return true;
    if (!mounted) return false;
    setState(() {
      _error = 'Audio storage permission is required to scan local files.';
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text(
          'Audio storage permission is required to scan local files.',
        ),
        action: status.isPermanentlyDenied
            ? SnackBarAction(
                label: 'Settings',
                onPressed: openAppSettings,
              )
            : null,
      ),
    );
    return false;
  }

  Future<void> _scanLocalFiles() async {
    if (!await _ensureAudioPermission()) return;
    if (!mounted) return;
    setState(() {
      _isScanningLocal = true;
      _error = null;
    });

    try {
      final tracks = await _localRepository.scanForAudioFiles();
      if (!mounted) return;
      setState(() {
        _localTracks = tracks;
        _isScanningLocal = false;
      });
    } catch (e) {
      if (!mounted) return;
      final loc = AppLocalizations.of(context)!;
      setState(() {
        _isScanningLocal = false;
        _error = loc.failedToScanLocalFiles(e.toString());
      });
    }
  }

  Future<void> _scanFolder() async {
    final loc = AppLocalizations.of(context)!;
    final dirPath = await FilePicker.getDirectoryPath(
      dialogTitle: loc.selectFolderToScan,
    );
    if (dirPath == null) return;

    // Remember the folder so the next "scan local folders" (and the list in
    // Settings) includes it instead of silently dropping the pick.
    final known = await _localRepository.getScanDirectories();
    final updated = LocalFileRepository.normalizeDirList([...known, dirPath]);
    if (updated.length != known.length) {
      await _localRepository.saveScanDirectories(updated);
    }

    if (!await _ensureAudioPermission()) return;
    if (!mounted) return;
    setState(() {
      _isScanningLocal = true;
      _error = null;
    });

    try {
      final tracks = await _localRepository.scanDirectory(dirPath);
      if (!mounted) return;
      setState(() {
        _localTracks = mergeLocalTracks(_localTracks, tracks);
        _isScanningLocal = false;
      });
    } catch (e) {
      if (!mounted) return;
      final loc = AppLocalizations.of(context)!;
      setState(() {
        _isScanningLocal = false;
        _error = loc.failedToScanFolder(e.toString());
      });
    }
  }

  Future<void> _pickAudioFiles() async {
    final loc = AppLocalizations.of(context)!;
    try {
      final files = await FilePicker.pickFiles(type: FileType.audio);

      if (files.isNotEmpty) {
        final tracks = <Track>[];
        for (final file in files) {
          final path = file.path;
          if (path == null || path.isEmpty) continue;
          final track = await _localRepository.trackFromFile(
            path,
            unknownArtist: loc.unknownArtist,
            unknownAlbum: loc.localFiles,
          );
          if (track != null) tracks.add(track);
        }

        if (!mounted) return;
        setState(() {
          _localTracks = mergeLocalTracks(_localTracks, tracks);
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = loc.failedToPickFiles(e.toString());
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;
    final accentColor = colorScheme.primary;

    return Scaffold(
      backgroundColor: colorScheme.surface,
      body: SafeArea(
        child: Column(
          children: [
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    loc.libraryTitle,
                    style: TextStyle(
                      color: colorScheme.onSurface,
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Row(
                    children: [
                      if (_isLoading)
                        const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      else
                        IconButton(
                          icon: Icon(
                            Icons.refresh,
                            color: colorScheme.onSurface,
                            size: 26,
                          ),
                          onPressed: _refresh,
                        ),
                      IconButton(
                        icon: Icon(
                          Icons.search,
                          color: colorScheme.onSurface,
                          size: 26,
                        ),
                        onPressed: () => _showSearch(context),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // Connection status / error
            if (_error != null)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                color: colorScheme.errorContainer,
                child: Text(
                  _error!,
                  style: TextStyle(
                    color: colorScheme.onErrorContainer,
                    fontSize: 13,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),

            // Tab bar
            TabBar(
              controller: _tabController,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              indicatorColor: accentColor,
              indicatorWeight: 3,
              labelColor: colorScheme.onSurface,
              unselectedLabelColor: colorScheme.onSurfaceVariant,
              labelStyle: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
              unselectedLabelStyle: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
              tabs: [
                Tab(text: loc.songsTab),
                Tab(text: loc.albumsTab),
                Tab(text: loc.artistsTab),
                Tab(text: loc.playlistsTab),
                Tab(text: loc.localFilesTab),
              ],
            ),

            // Tab content
            Expanded(
              child: TabBarView(
                controller: _tabController,
                children: [
                  _buildSongsTab(),
                  _buildAlbumsTab(),
                  _buildArtistsTab(),
                  _buildPlaylistsTab(),
                  _buildLocalFilesTab(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSongsTab() {
    final loc = AppLocalizations.of(context)!;
    if (_isLoading) return _buildLoadingIndicator();
    if (_songs.isEmpty) {
      return _buildEmptyState(
        icon: Icons.music_note_outlined,
        title: loc.noSongs,
        subtitle: _error ?? loc.noSongsHint,
      );
    }

    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: _songs.length,
        separatorBuilder: (context, index) => Divider(
          height: 1,
          thickness: 0.5,
          color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.1),
          indent: 72,
          endIndent: 16,
        ),
        itemBuilder: (context, index) {
          final track = _songs[index];
          return _LibraryTrackTile(
            track: track,
            onTap: () => _playTrack(context, track, index),
            onAddToQueue: () => _addToQueue(track),
          );
        },
      ),
    );
  }

  Widget _buildAlbumsTab() {
    final loc = AppLocalizations.of(context)!;
    if (_isLoading) return _buildLoadingIndicator();
    if (_albums.isEmpty) {
      return _buildEmptyState(
        icon: Icons.album_outlined,
        title: loc.noAlbums,
        subtitle: _error ?? loc.noAlbumsHint,
      );
    }

    return RefreshIndicator(
      onRefresh: _refresh,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final crossAxisCount = _albumGridCrossAxisCount(constraints.maxWidth);
          return GridView.builder(
            padding: const EdgeInsets.all(16),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: crossAxisCount,
              childAspectRatio: 0.8,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
            ),
            itemCount: _albums.length,
            itemBuilder: (context, index) {
              final album = _albums[index];
              return _AlbumGridTile(
                album: album,
                onTap: () => _navigateToAlbum(context, album),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildArtistsTab() {
    final loc = AppLocalizations.of(context)!;
    if (_isLoading) return _buildLoadingIndicator();
    if (_artists.isEmpty) {
      return _buildEmptyState(
        icon: Icons.person_outline,
        title: loc.noArtists,
        subtitle: _error ?? loc.noArtistsHint,
      );
    }

    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: _artists.length,
        separatorBuilder: (context, index) => Divider(
          height: 1,
          thickness: 0.5,
          color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.1),
          indent: 72,
          endIndent: 16,
        ),
        itemBuilder: (context, index) {
          final artist = _artists[index];
          return _ArtistListTile(
            artist: artist,
            onTap: () => _navigateToArtist(context, artist),
          );
        },
      ),
    );
  }

  Widget _buildPlaylistsTab() {
    final loc = AppLocalizations.of(context)!;
    if (_isLoading) return _buildLoadingIndicator();
    if (_playlists.isEmpty) {
      return _buildEmptyState(
        icon: Icons.queue_music_outlined,
        title: loc.noPlaylists,
        subtitle: _error ?? loc.noPlaylistsHint,
        actionLabel: loc.createPlaylist,
        onAction: () {},
      );
    }

    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.separated(
        padding: const EdgeInsets.all(16),
        itemCount: _playlists.length,
        separatorBuilder: (context, index) => const SizedBox(height: 12),
        itemBuilder: (context, index) {
          final playlist = _playlists[index];
          return _PlaylistTile(
            playlist: playlist,
            onTap: () => _navigateToPlaylist(context, playlist),
          );
        },
      ),
    );
  }

  Widget _buildLocalFilesTab() {
    final loc = AppLocalizations.of(context)!;
    return RefreshIndicator(
      onRefresh: _scanLocalFiles,
      child: _localTracks.isEmpty
          ? _buildEmptyState(
              icon: Icons.folder_outlined,
              title: loc.noLocalFiles,
              subtitle: _isScanningLocal ? loc.scanning : (_error ?? loc.scanLocalHint),
              actionLabel: _isScanningLocal ? null : loc.scanDefaultFolders,
              onAction: _isScanningLocal ? null : _scanLocalFiles,
              secondActionLabel: _isScanningLocal ? null : loc.pickFolder,
              onSecondAction: _isScanningLocal ? null : _scanFolder,
            )
          : ListView.separated(
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: _localTracks.length + 1,
              separatorBuilder: (context, index) => Divider(
                height: 1,
                thickness: 0.5,
                color: Theme.of(
                  context,
                ).colorScheme.outline.withValues(alpha: 0.1),
                indent: 72,
                endIndent: 16,
              ),
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        Icon(
                          Icons.folder,
                          color: Theme.of(context).colorScheme.primary,
                          size: 28,
                        ),
                        const SizedBox(width: 12),
                        Text(
                          loc.localTracksCount(_localTracks.length),
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.onSurface,
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          icon: Icon(
                            Icons.create_new_folder,
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                          onPressed: _scanFolder,
                          tooltip: loc.scanFolder,
                        ),
                        IconButton(
                          icon: Icon(
                            Icons.file_open,
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                          onPressed: _pickAudioFiles,
                          tooltip: loc.addAudioFiles,
                        ),
                        if (_isScanningLocal)
                          const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        else
                          IconButton(
                            icon: Icon(
                              Icons.refresh,
                              color: Theme.of(
                                context,
                              ).colorScheme.onSurfaceVariant,
                            ),
                            onPressed: _scanLocalFiles,
                            tooltip: loc.rescan,
                          ),
                      ],
                    ),
                  );
                }
                final track = _localTracks[index - 1];
                return _LibraryTrackTile(
                  track: track,
                  onTap: () => _playLocalTrack(context, track, index - 1),
                  onAddToQueue: () => _addToQueue(track),
                );
              },
            ),
    );
  }

  Widget _buildLoadingIndicator() {
    final loc = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(color: colorScheme.primary),
          const SizedBox(height: 16),
          Text(
            loc.loadingLibrary,
            style: TextStyle(color: colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState({
    required IconData icon,
    required String title,
    required String subtitle,
    String? actionLabel,
    VoidCallback? onAction,
    String? secondActionLabel,
    VoidCallback? onSecondAction,
  }) {
    final colorScheme = Theme.of(context).colorScheme;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 100,
              height: 100,
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest,
                shape: BoxShape.circle,
              ),
              child: Icon(
                icon,
                size: 48,
                color: colorScheme.onSurfaceVariant.withValues(alpha: 0.3),
              ),
            ),
            const SizedBox(height: 24),
            Text(
              title,
              style: TextStyle(
                color: colorScheme.onSurface,
                fontSize: 22,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              subtitle,
              style: TextStyle(
                color: colorScheme.onSurfaceVariant,
                fontSize: 15,
              ),
              textAlign: TextAlign.center,
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 24),
              ElevatedButton.icon(
                onPressed: onAction,
                icon: const Icon(Icons.add, size: 20),
                label: Text(actionLabel),
              ),
            ],
            if (secondActionLabel != null && onSecondAction != null) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: onSecondAction,
                icon: const Icon(Icons.folder_open, size: 20),
                label: Text(secondActionLabel),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _playTrack(BuildContext context, Track track, int index) {
    // Create queue from all songs starting at index
    final controller = context.read<PlayerController>();
    controller.playQueue(_songs, startIndex: index);
  }

  void _addToQueue(Track track) {
    final loc = AppLocalizations.of(context)!;
    context.read<PlayerController>().addToQueue(track);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(loc.addedToQueue(track.title)),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _playLocalTrack(BuildContext context, Track track, int index) {
    final controller = context.read<PlayerController>();
    controller.playQueue(_localTracks, startIndex: index);
  }

  void _navigateToAlbum(BuildContext context, Album album) {
    // 手指点开的专辑要记进游标，否则遥控器的"上一个 / 下一个专辑"会从
    // 上一次翻到的地方接着算，跟屏幕上正看着的这张对不上。
    _albumCursor = _albums.indexOf(album);
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) =>
            AlbumDetailScreen(album: album, repository: _repository!),
      ),
    );
  }

  void _navigateToArtist(BuildContext context, Artist artist) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) =>
            ArtistDetailScreen(artist: artist, repository: _repository!),
      ),
    );
  }

  void _navigateToPlaylist(BuildContext context, Playlist playlist) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) =>
            PlaylistDetailScreen(playlist: playlist, repository: _repository!),
      ),
    );
  }

  void _showSearch(BuildContext context) {
    showSearch(
      context: context,
      delegate: _MusicSearchDelegate(
        repository: _repository,
        localTracks: _localTracks,
      ),
    );
  }
}

// Search delegate that searches both remote repository (debounced) and local tracks
class _MusicSearchDelegate extends SearchDelegate<String> {
  final MusicRepository? repository;
  final List<Track> localTracks;

  _MusicSearchDelegate({required this.repository, required this.localTracks});

  @override
  List<Widget> buildActions(BuildContext context) {
    return [
      IconButton(icon: const Icon(Icons.clear), onPressed: () => query = ''),
    ];
  }

  @override
  Widget buildLeading(BuildContext context) {
    return IconButton(
      icon: const Icon(Icons.arrow_back),
      onPressed: () => close(context, ''),
    );
  }

  @override
  Widget buildResults(BuildContext context) {
    return _DebouncedSearchResults(
      query: query,
      repository: repository,
      localTracks: localTracks,
      immediate: true,
      onTrackSelected: (track) => close(context, track.id),
    );
  }

  @override
  Widget buildSuggestions(BuildContext context) {
    return _DebouncedSearchResults(
      query: query,
      repository: repository,
      localTracks: localTracks,
      immediate: false,
      onTrackSelected: (track) => close(context, track.id),
    );
  }
}

class _DebouncedSearchResults extends StatefulWidget {
  final String query;
  final MusicRepository? repository;
  final List<Track> localTracks;
  final bool immediate;
  final ValueChanged<Track> onTrackSelected;

  const _DebouncedSearchResults({
    required this.query,
    required this.repository,
    required this.localTracks,
    required this.immediate,
    required this.onTrackSelected,
  });

  @override
  State<_DebouncedSearchResults> createState() =>
      _DebouncedSearchResultsState();
}

class _DebouncedSearchResultsState extends State<_DebouncedSearchResults> {
  Timer? _debounce;
  int _requestId = 0;
  bool _isSearchingRemote = false;
  List<Track> _remoteResults = const [];
  String? _remoteError;

  @override
  void initState() {
    super.initState();
    _scheduleRemoteSearch();
  }

  @override
  void didUpdateWidget(covariant _DebouncedSearchResults oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query != widget.query ||
        oldWidget.repository != widget.repository) {
      _scheduleRemoteSearch();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  void _scheduleRemoteSearch() {
    _debounce?.cancel();
    final trimmed = widget.query.trim();
    if (trimmed.isEmpty || widget.repository == null) {
      _requestId++;
      if (_isSearchingRemote ||
          _remoteResults.isNotEmpty ||
          _remoteError != null) {
        setState(() {
          _isSearchingRemote = false;
          _remoteResults = const [];
          _remoteError = null;
        });
      }
      return;
    }

    final req = ++_requestId;
    setState(() {
      _isSearchingRemote = true;
      _remoteError = null;
    });

    final delay = widget.immediate
        ? Duration.zero
        : const Duration(milliseconds: 300);
    _debounce = Timer(delay, () async {
      try {
        final results = await widget.repository!.search(
          query: trimmed,
          songCount: 50,
        );
        if (!mounted || req != _requestId) return;
        setState(() {
          _remoteResults = results;
          _isSearchingRemote = false;
        });
      } catch (e) {
        if (!mounted || req != _requestId) return;
        setState(() {
          _remoteError = e.toString();
          _isSearchingRemote = false;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;
    final trimmed = widget.query.trim();

    if (trimmed.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.search,
              size: 64,
              color: colorScheme.onSurfaceVariant.withValues(alpha: 0.3),
            ),
            const SizedBox(height: 16),
            Text(
              loc.searchHint,
              style: TextStyle(
                color: colorScheme.onSurfaceVariant,
                fontSize: 16,
              ),
            ),
          ],
        ),
      );
    }

    final localMatches = filterLocalTracks(widget.localTracks, trimmed);
    if (widget.repository == null && widget.localTracks.isEmpty) {
      return Center(
        child: Text(
          loc.notConnected,
          style: TextStyle(color: colorScheme.onSurfaceVariant),
        ),
      );
    }

    final combined = <Track>[..._remoteResults, ...localMatches];

    if (_isSearchingRemote && combined.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_remoteError != null && combined.isEmpty) {
      return Center(
        child: Text(
          loc.searchFailed(_remoteError!),
          style: TextStyle(color: colorScheme.error),
        ),
      );
    }

    if (combined.isEmpty) {
      return Center(
        child: Text(
          loc.noResultsFor(widget.query),
          style: TextStyle(color: colorScheme.onSurfaceVariant),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: combined.length,
      itemBuilder: (context, index) {
        final track = combined[index];
        final provider = track.coverArt.isNotEmpty
            ? coverImageProvider(context, track.coverArt)
            : null;
        return ListTile(
          leading: ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: provider != null
                ? Image(
                    image: provider,
                    width: 48,
                    height: 48,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Icon(
                      Icons.music_note,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  )
                : SizedBox(
                    width: 48,
                    height: 48,
                    child: Icon(
                      Icons.music_note,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
          ),
          title: Text(track.title),
          subtitle: Text('${track.artist} • ${track.album}'),
          onTap: () {
            final controller = context.read<PlayerController>();
            controller.playQueue(combined, startIndex: index);
            widget.onTrackSelected(track);
          },
        );
      },
    );
  }
}

// Library item widgets
class _LibraryTrackTile extends StatelessWidget {
  final Track track;
  final VoidCallback onTap;
  final VoidCallback onAddToQueue;

  const _LibraryTrackTile({
    required this.track,
    required this.onTap,
    required this.onAddToQueue,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return FocusHighlight(
      borderRadius: 8,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          onLongPress: onAddToQueue,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child:
                      track.coverArt.isNotEmpty &&
                          coverImageProvider(context, track.coverArt) != null
                      ? Image(
                          image: coverImageProvider(context, track.coverArt)!,
                          width: 48,
                          height: 48,
                          fit: BoxFit.cover,
                        )
                      : Container(
                          width: 48,
                          height: 48,
                          color: colorScheme.surfaceContainerHighest,
                          child: Icon(
                            Icons.music_note,
                            color: colorScheme.onSurfaceVariant.withValues(
                              alpha: 0.3,
                            ),
                          ),
                        ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        track.title,
                        style: TextStyle(
                          color: colorScheme.onSurface,
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        '${track.artist} • ${track.album}',
                        style: TextStyle(
                          color: colorScheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                Text(
                  track.formattedDuration,
                  style: TextStyle(
                    color: colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
                    fontSize: 12,
                    fontFamily: 'monospace',
                  ),
                ),
                IconButton(
                  icon: Icon(
                    Icons.add,
                    color: colorScheme.onSurfaceVariant,
                    size: 20,
                  ),
                  onPressed: onAddToQueue,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 40,
                    minHeight: 40,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AlbumGridTile extends StatelessWidget {
  final Album album;
  final VoidCallback onTap;

  const _AlbumGridTile({required this.album, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return FocusHighlight(
      borderRadius: 12,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(12),
                  ),
                  child: Builder(
                    builder: (context) {
                      final provider = album.coverArt.isNotEmpty
                          ? coverImageProvider(context, album.coverArt)
                          : null;
                      final fallback = Container(
                        width: double.infinity,
                        color: colorScheme.surfaceContainerHighest,
                        child: Icon(
                          Icons.album,
                          size: 48,
                          color: colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.3,
                          ),
                        ),
                      );
                      if (provider == null) return fallback;
                      return Image(
                        image: provider,
                        width: double.infinity,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => fallback,
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                album.name,
                style: TextStyle(
                  color: colorScheme.onSurface,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                album.artist,
                style: TextStyle(
                  color: colorScheme.onSurfaceVariant,
                  fontSize: 11,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ArtistListTile extends StatelessWidget {
  final Artist artist;
  final VoidCallback onTap;

  const _ArtistListTile({required this.artist, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;

    return FocusHighlight(
      borderRadius: 8,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Builder(
                  builder: (context) {
                    final provider = artist.coverArt.isNotEmpty
                        ? coverImageProvider(context, artist.coverArt)
                        : null;
                    final fallback = Container(
                      width: 48,
                      height: 48,
                      color: colorScheme.surfaceContainerHighest,
                      child: Icon(
                        Icons.person,
                        color: colorScheme.onSurfaceVariant.withValues(
                          alpha: 0.3,
                        ),
                      ),
                    );
                    return ClipOval(
                      child: provider != null
                          ? Image(
                              image: provider,
                              width: 48,
                              height: 48,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => fallback,
                            )
                          : fallback,
                    );
                  },
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        artist.name,
                        style: TextStyle(
                          color: colorScheme.onSurface,
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      Text(
                        loc.artistStats(artist.albumCount, artist.songCount),
                        style: TextStyle(
                          color: colorScheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, color: colorScheme.onSurfaceVariant),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PlaylistTile extends StatelessWidget {
  final Playlist playlist;
  final VoidCallback onTap;

  const _PlaylistTile({required this.playlist, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;

    return FocusHighlight(
      borderRadius: 12,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Builder(
                    builder: (context) {
                      final provider = playlist.coverArt.isNotEmpty
                          ? coverImageProvider(context, playlist.coverArt)
                          : null;
                      final fallback = Container(
                        width: 56,
                        height: 56,
                        color: colorScheme.surfaceContainerHighest,
                        child: Icon(
                          Icons.queue_music,
                          color: colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.3,
                          ),
                          size: 28,
                        ),
                      );
                      if (provider == null) return fallback;
                      return Image(
                        image: provider,
                        width: 56,
                        height: 56,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => fallback,
                      );
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        playlist.name,
                        style: TextStyle(
                          color: colorScheme.onSurface,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        loc.playlistStats(
                          playlist.songCount,
                          _formatDuration(playlist.duration),
                        ),
                        style: TextStyle(
                          color: colorScheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, color: colorScheme.onSurfaceVariant),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _formatDuration(int milliseconds) {
    final minutes = milliseconds ~/ 60000;
    final hours = minutes ~/ 60;
    final remainingMinutes = minutes % 60;
    if (hours > 0) {
      return '${hours}h ${remainingMinutes}m';
    }
    return '${remainingMinutes}m';
  }
}

// Detail screens
class AlbumDetailScreen extends StatefulWidget {
  final Album album;
  final MusicRepository repository;

  const AlbumDetailScreen({
    super.key,
    required this.album,
    required this.repository,
  });

  @override
  State<AlbumDetailScreen> createState() => _AlbumDetailScreenState();
}

class _AlbumDetailScreenState extends State<AlbumDetailScreen> {
  List<Track> _tracks = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadTracks();
  }

  Future<void> _loadTracks() async {
    try {
      final tracks = await widget.repository.getSongsByAlbum(widget.album.id);
      if (!mounted) return;
      setState(() {
        _tracks = tracks;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: colorScheme.surface,
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            expandedHeight: 200,
            pinned: true,
            backgroundColor: colorScheme.surface,
            leading: Padding(
              padding: const EdgeInsets.all(8),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colorScheme.surface.withValues(alpha: 0.72),
                  shape: BoxShape.circle,
                ),
                child: IconButton(
                  icon: Icon(
                    Icons.arrow_back_rounded,
                    color: colorScheme.onSurface,
                    size: 22,
                  ),
                  padding: EdgeInsets.zero,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
            ),
            flexibleSpace: FlexibleSpaceBar(
              background: Stack(
                fit: StackFit.expand,
                children: [
                  widget.album.coverArt.isNotEmpty
                      ? Image.network(
                          _resolveCoverArt(context, widget.album.coverArt),
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => Container(
                            color: colorScheme.surfaceContainerHighest,
                          ),
                        )
                      : Container(color: colorScheme.surfaceContainerHighest),
                  Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.transparent,
                          colorScheme.surface.withValues(alpha: 0.9),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.album.name,
                    style: TextStyle(
                      color: colorScheme.onSurface,
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    widget.album.artist,
                    style: TextStyle(
                      color: colorScheme.onSurfaceVariant,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Text(
                        loc.songsCount(widget.album.songCount),
                        style: TextStyle(
                          color: colorScheme.onSurfaceVariant,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(width: 16),
                      if (widget.album.year > 0)
                        Text(
                          '${widget.album.year}',
                          style: TextStyle(
                            color: colorScheme.onSurfaceVariant,
                            fontSize: 13,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  Row(
                    children: [
                      ElevatedButton.icon(
                        onPressed: () => _playAlbum(context),
                        icon: const Icon(Icons.play_arrow, size: 20),
                        label: Text(loc.play),
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 24,
                            vertical: 12,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      OutlinedButton.icon(
                        onPressed: () => _addAlbumToQueue(context),
                        icon: const Icon(Icons.add, size: 20),
                        label: Text(loc.addToQueue),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 24,
                            vertical: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  if (_isLoading)
                    const Center(child: CircularProgressIndicator())
                  else if (_tracks.isEmpty)
                    Text(
                      loc.noTracksFound,
                      style: TextStyle(color: colorScheme.onSurfaceVariant),
                    )
                  else
                    ..._tracks.asMap().entries.map((entry) {
                      final index = entry.key;
                      final track = entry.value;
                      return _LibraryTrackTile(
                        track: track,
                        onTap: () => _playTrack(context, index),
                        onAddToQueue: () =>
                            context.read<PlayerController>().addToQueue(track),
                      );
                    }),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _playAlbum(BuildContext context) {
    if (_tracks.isNotEmpty) {
      context.read<PlayerController>().playQueue(_tracks);
      _returnToPlayer(context);
    }
  }

  void _addAlbumToQueue(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    for (final track in _tracks) {
      context.read<PlayerController>().addToQueue(track);
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(loc.addedTracksToQueue(_tracks.length))),
    );
  }

  void _playTrack(BuildContext context, int index) {
    context.read<PlayerController>().playQueue(_tracks, startIndex: index);
    _returnToPlayer(context);
  }
}

class ArtistDetailScreen extends StatefulWidget {
  final Artist artist;
  final MusicRepository repository;

  const ArtistDetailScreen({
    super.key,
    required this.artist,
    required this.repository,
  });

  @override
  State<ArtistDetailScreen> createState() => _ArtistDetailScreenState();
}

class _ArtistDetailScreenState extends State<ArtistDetailScreen> {
  List<Album> _albums = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadAlbums();
  }

  Future<void> _loadAlbums() async {
    try {
      final albums = await widget.repository.getArtistAlbums(widget.artist.id);
      if (!mounted) return;
      setState(() {
        _albums = albums;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: colorScheme.surface,
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            expandedHeight: 250,
            pinned: true,
            backgroundColor: colorScheme.surface,
            leading: Padding(
              padding: const EdgeInsets.all(8),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colorScheme.surface.withValues(alpha: 0.72),
                  shape: BoxShape.circle,
                ),
                child: IconButton(
                  icon: Icon(
                    Icons.arrow_back_rounded,
                    color: colorScheme.onSurface,
                    size: 22,
                  ),
                  padding: EdgeInsets.zero,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
            ),
            flexibleSpace: FlexibleSpaceBar(
              background: Stack(
                fit: StackFit.expand,
                children: [
                  widget.artist.coverArt.isNotEmpty
                      ? Image.network(
                          _resolveCoverArt(context, widget.artist.coverArt),
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => Container(
                            color: colorScheme.surfaceContainerHighest,
                          ),
                        )
                      : Container(color: colorScheme.surfaceContainerHighest),
                  Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.transparent,
                          colorScheme.surface.withValues(alpha: 0.9),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.artist.name,
                    style: TextStyle(
                      color: colorScheme.onSurface,
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    loc.artistStats(
                      widget.artist.albumCount,
                      widget.artist.songCount,
                    ),
                    style: TextStyle(
                      color: colorScheme.onSurfaceVariant,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 24),
                  if (_isLoading)
                    const Center(child: CircularProgressIndicator())
                  else if (_albums.isEmpty)
                    Text(
                      loc.noAlbumsFound,
                      style: TextStyle(color: colorScheme.onSurfaceVariant),
                    )
                  else
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final crossAxisCount = _albumGridCrossAxisCount(
                          constraints.maxWidth,
                        );
                        return GridView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: crossAxisCount,
                                childAspectRatio: 0.85,
                                crossAxisSpacing: 16,
                                mainAxisSpacing: 16,
                              ),
                          itemCount: _albums.length,
                          itemBuilder: (context, index) {
                            final album = _albums[index];
                            return _AlbumGridTile(
                              album: album,
                              onTap: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (context) => AlbumDetailScreen(
                                    album: album,
                                    repository: widget.repository,
                                  ),
                                ),
                              ),
                            );
                          },
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class PlaylistDetailScreen extends StatefulWidget {
  final Playlist playlist;
  final MusicRepository repository;

  const PlaylistDetailScreen({
    super.key,
    required this.playlist,
    required this.repository,
  });

  @override
  State<PlaylistDetailScreen> createState() => _PlaylistDetailScreenState();
}

class _PlaylistDetailScreenState extends State<PlaylistDetailScreen> {
  List<Track> _tracks = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadTracks();
  }

  Future<void> _loadTracks() async {
    try {
      final playlist = await widget.repository.getPlaylist(widget.playlist.id);
      if (!mounted) return;
      setState(() {
        _tracks = playlist?.tracks ?? [];
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: colorScheme.surface,
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            expandedHeight: 250,
            pinned: true,
            backgroundColor: colorScheme.surface,
            leading: Padding(
              padding: const EdgeInsets.all(8),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colorScheme.surface.withValues(alpha: 0.72),
                  shape: BoxShape.circle,
                ),
                child: IconButton(
                  icon: Icon(
                    Icons.arrow_back_rounded,
                    color: colorScheme.onSurface,
                    size: 22,
                  ),
                  padding: EdgeInsets.zero,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
            ),
            flexibleSpace: FlexibleSpaceBar(
              background: Stack(
                fit: StackFit.expand,
                children: [
                  widget.playlist.coverArt.isNotEmpty
                      ? Image.network(
                          _resolveCoverArt(context, widget.playlist.coverArt),
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => Container(
                            color: colorScheme.surfaceContainerHighest,
                          ),
                        )
                      : Container(color: colorScheme.surfaceContainerHighest),
                  Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.transparent,
                          colorScheme.surface.withValues(alpha: 0.9),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.playlist.name,
                    style: TextStyle(
                      color: colorScheme.onSurface,
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    loc.playlistStats(
                      widget.playlist.songCount,
                      _formatDuration(widget.playlist.duration),
                    ),
                    style: TextStyle(
                      color: colorScheme.onSurfaceVariant,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 24),
                  Row(
                    children: [
                      ElevatedButton.icon(
                        onPressed: () => _playPlaylist(context),
                        icon: const Icon(Icons.play_arrow, size: 20),
                        label: Text(loc.play),
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 24,
                            vertical: 12,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      OutlinedButton.icon(
                        onPressed: () => _addToQueue(context),
                        icon: const Icon(Icons.add, size: 20),
                        label: Text(loc.addToQueue),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 24,
                            vertical: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  if (_isLoading)
                    const Center(child: CircularProgressIndicator())
                  else if (_tracks.isEmpty)
                    Text(
                      loc.noTracksFound,
                      style: TextStyle(color: colorScheme.onSurfaceVariant),
                    )
                  else
                    ..._tracks.asMap().entries.map((entry) {
                      final index = entry.key;
                      final track = entry.value;
                      return _LibraryTrackTile(
                        track: track,
                        onTap: () => _playTrack(context, index),
                        onAddToQueue: () =>
                            context.read<PlayerController>().addToQueue(track),
                      );
                    }),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _playPlaylist(BuildContext context) {
    if (_tracks.isNotEmpty) {
      context.read<PlayerController>().playQueue(_tracks);
      _returnToPlayer(context);
    }
  }

  void _addToQueue(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    for (final track in _tracks) {
      context.read<PlayerController>().addToQueue(track);
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(loc.addedTracksToQueue(_tracks.length))),
    );
  }

  void _playTrack(BuildContext context, int index) {
    context.read<PlayerController>().playQueue(_tracks, startIndex: index);
    _returnToPlayer(context);
  }

  String _formatDuration(int milliseconds) {
    final minutes = milliseconds ~/ 60000;
    final hours = minutes ~/ 60;
    final remainingMinutes = minutes % 60;
    if (hours > 0) {
      return '${hours}h ${remainingMinutes}m';
    }
    return '${remainingMinutes}m';
  }
}

int _albumGridCrossAxisCount(double width) {
  if (width > 1200) return 6;
  if (width > 900) return 5;
  if (width > 600) return 4;
  if (width > 400) return 3;
  return 2;
}
