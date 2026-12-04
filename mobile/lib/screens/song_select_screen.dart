import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/song_models.dart';
import '../services/song_repository.dart';
import '../widgets/karaogo_background.dart';
import '../widgets/karaogo_scale.dart';

class QueueEntry {
  final SongMetadata song;
  final String singerName;

  QueueEntry({required this.song, required this.singerName});
}

class SongSelectScreen extends StatefulWidget {
  final SongRepository repository;
  final List<SongMetadata> catalog;
  final String currentUser;
  final String serverUrl;
  final String sdCardPath;
  final List<QueueEntry> queue;
  final ValueChanged<String> onUserChanged;
  final Future<void> Function(String url, String sdPath) onSettingsSaved;
  final Future<void> Function({String? selectSlug}) onCatalogRefresh;
  final void Function(SongMetadata song, String singer) onStartSing;
  final void Function(SongMetadata song, String singer) onEnqueue;
  final void Function(int index) onRemoveQueueAt;
  final Future<void> Function(String slug) onDeleteSong;

  const SongSelectScreen({
    super.key,
    required this.repository,
    required this.catalog,
    required this.currentUser,
    required this.serverUrl,
    required this.sdCardPath,
    required this.queue,
    required this.onUserChanged,
    required this.onSettingsSaved,
    required this.onCatalogRefresh,
    required this.onStartSing,
    required this.onEnqueue,
    required this.onRemoveQueueAt,
    required this.onDeleteSong,
  });

  @override
  State<SongSelectScreen> createState() => _SongSelectScreenState();
}

class _SongSelectScreenState extends State<SongSelectScreen>
    with SingleTickerProviderStateMixin {
  final ScrollController _listScrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _keyboardFocusNode = FocusNode();
  final AudioPlayer _lobbyPlayer = AudioPlayer();

  late final AnimationController _waveController;

  int _navIndex = 0; // 0 = Biblioteca, 1 = Fila
  int _focusZone = 1; // 0 = Sidebar esquerda, 1 = Lista central, 2 = Acoes direita
  int _sidebarFocusIndex = 0;
  int _actionFocusIndex = 0;
  String _selectedFilter = 'TODOS';
  int _selectedIndex = 0;
  final Set<String> _favorites = {};

  double _lobbyVolume = 0.45;
  bool _lobbyAudioReady = false;

  @override
  void initState() {
    super.initState();
    _waveController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat();
    _initLobbyMusic();
  }

  Future<void> _initLobbyMusic() async {
    if (!kIsWeb && Platform.isWindows) return;
    try {
      final cfg = await widget.repository.loadAppConfig();
      final savedVol = (cfg['lobby_volume'] as num?)?.toDouble();
      if (savedVol != null && mounted) {
        setState(() => _lobbyVolume = savedVol.clamp(0.0, 1.0));
      }

      String? foundAsset;
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      final availableAssets = manifest.listAssets();
      for (final candidate in [
        'audio/lobby_bgm.ogg',
        'audio/lobby_bgm.mp3',
        'audio/lobby_bgm.wav',
      ]) {
        if (availableAssets.contains('assets/$candidate')) {
          foundAsset = candidate;
          break;
        }
      }

      if (foundAsset != null) {
        await _lobbyPlayer.setReleaseMode(ReleaseMode.loop);
        await _lobbyPlayer.setVolume(_lobbyVolume);
        await _lobbyPlayer.play(AssetSource(foundAsset));
        _lobbyAudioReady = true;
      }
    } catch (_) {}
  }

  Future<void> _setLobbyVolume(double v) async {
    final clamped = v.clamp(0.0, 1.0);
    setState(() => _lobbyVolume = clamped);
    if (_lobbyAudioReady) {
      await _lobbyPlayer.setVolume(clamped);
    }
    await widget.repository.saveAppConfig(lobbyVolume: clamped);
  }

  Future<void> _pauseLobbyForSinging(SongMetadata song) async {
    if (_lobbyAudioReady) {
      try {
        await _lobbyPlayer.pause();
      } catch (_) {}
    }
    widget.onStartSing(song, widget.currentUser);
  }

  @override
  void dispose() {
    _lobbyPlayer.dispose();
    _waveController.dispose();
    _listScrollController.dispose();
    _searchController.dispose();
    _keyboardFocusNode.dispose();
    super.dispose();
  }

  List<String> get _filterPills {
    final set = <String>{'TODOS', 'FAVORITAS'};
    for (final s in widget.catalog) {
      if (s.genre.trim().isNotEmpty && s.genre.trim().toUpperCase() != 'OUTROS') {
        set.add(s.genre.trim().toUpperCase());
      }
      if (s.requestedBy.trim().isNotEmpty) {
        set.add(s.requestedBy.trim().toUpperCase());
      }
    }
    return set.toList();
  }

  List<SongMetadata> get _filteredSongs {
    final q = _searchController.text.trim().toLowerCase();
    return widget.catalog.where((song) {
      if (_selectedFilter == 'FAVORITAS') {
        if (!_favorites.contains(song.slug)) return false;
      } else if (_selectedFilter != 'TODOS') {
        final matchGenre = song.genre.trim().toUpperCase() == _selectedFilter;
        final matchUser = song.requestedBy.trim().toUpperCase() == _selectedFilter;
        if (!matchGenre && !matchUser) {
          return false;
        }
      }
      if (q.isNotEmpty) {
        final matchTitle = song.title.toLowerCase().contains(q);
        final matchAuthor = song.requestedBy.toLowerCase().contains(q);
        final matchGenre = song.genre.toLowerCase().contains(q);
        if (!matchTitle && !matchAuthor && !matchGenre) return false;
      }
      return true;
    }).toList();
  }

  void _activateSidebarItem(int index) {
    setState(() {
      _sidebarFocusIndex = index;
    });
    switch (index) {
      case 0:
        setState(() {
          _navIndex = 0;
          _focusZone = 1;
        });
        break;
      case 1:
        setState(() {
          _navIndex = 1;
          _focusZone = 1;
        });
        break;
      case 2:
        _openServerCatalogModal();
        break;
      case 3:
        _openSettingsDialog();
        break;
    }
  }

  void _activateRightAction(SongMetadata song) {
    if (_actionFocusIndex == 0) {
      _pauseLobbyForSinging(song);
    } else if (_actionFocusIndex == 1) {
      widget.onEnqueue(song, widget.currentUser);
      _showSnack('"${song.title}" adicionada à fila!');
    } else if (_actionFocusIndex == 2 && song.slug != 'demo_track') {
      widget.onDeleteSong(song.slug).then((_) {
        _showSnack('Música removida do armazenamento.');
      });
    }
  }

  void _moveSelection(int delta, int total) {
    if (total == 0) return;
    final next = (_selectedIndex + delta).clamp(0, total - 1);
    if (next == _selectedIndex) return;
    setState(() => _selectedIndex = next);
    if (_listScrollController.hasClients) {
      final targetOffset = (next * 66.0 - 120.0).clamp(
        0.0,
        _listScrollController.position.maxScrollExtent,
      );
      _listScrollController.animateTo(
        targetOffset,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    }
  }

  String _formatDuration(double sec) {
    if (sec <= 0) return '--:--';
    final total = sec.round();
    final m = (total ~/ 60).toString();
    final s = (total % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Color _accentForSlug(String slug) {
    const palette = [
      Color(0xFFA855F7),
      Color(0xFFEC4899),
      Color(0xFF38BDF8),
      Color(0xFF8B5CF6),
      Color(0xFFF43F5E),
    ];
    return palette[slug.hashCode.abs() % palette.length];
  }

  void _showSnack(String msg, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: const TextStyle(color: Colors.white)),
        backgroundColor: isError ? const Color(0xFFBE123C) : const Color(0xFF7E22CE),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Widget _defaultCoverThumb(String slug, {double width = 56, double height = 44, double radius = 10}) {
    final accent = _accentForSlug(slug);
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Image.asset(
        'assets/images/default_cover.png',
        width: width,
        height: height,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => Container(
          width: width,
          height: height,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [accent, const Color(0xFF1E1B4B)],
            ),
          ),
          child: const Icon(Icons.music_note_rounded, color: Colors.white, size: 22),
        ),
      ),
    );
  }

  Future<void> _openServerCatalogModal() async {
    List<RemoteSongInfo> remoteSongs = [];
    final Set<String> installedSlugs = widget.catalog.map((c) => c.slug).toSet();
    bool loading = true;
    String? errorMsg;
    String? statusBanner;
    bool statusIsError = false;
    String? downloadingSlug;
    int focusArea = 1;
    int focusedRow = 0;
    final modalScrollCtrl = ScrollController();

    if (!mounted) return;

    void scrollToRow(int rowIdx) {
      if (!modalScrollCtrl.hasClients) return;
      const double rowExtent = 72.0;
      final viewport = modalScrollCtrl.position.viewportDimension;
      final maxScroll = modalScrollCtrl.position.maxScrollExtent;
      final target = ((rowIdx * rowExtent) - (viewport * 0.35)).clamp(0.0, maxScroll);
      modalScrollCtrl.animateTo(
        target,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
      );
    }

    bool didInitialFetch = false;
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            Future<void> loadList() async {
              setModalState(() {
                loading = true;
                errorMsg = null;
              });
              try {
                final list = await widget.repository.fetchRemoteCatalog(widget.serverUrl);
                if (ctx.mounted) {
                  setModalState(() {
                    remoteSongs = list;
                    loading = false;
                    focusedRow = 0;
                    focusArea = list.isNotEmpty ? 1 : 0;
                  });
                }
              } catch (e) {
                if (ctx.mounted) {
                  setModalState(() {
                    loading = false;
                    focusArea = 0;
                    final usedUrl = widget.serverUrl.trim().isNotEmpty
                        ? widget.serverUrl.trim()
                        : 'http://localhost:3000';
                    errorMsg = 'Erro em $usedUrl: $e';
                  });
                }
              }
            }

            if (!didInitialFetch) {
              didInitialFetch = true;
              Future.microtask(loadList);
            }

            Future<void> triggerDownload(RemoteSongInfo r) async {
              if (downloadingSlug != null) return;
              setModalState(() {
                downloadingSlug = r.slug;
                statusBanner = 'Baixando "${r.title}"... aguarde.';
                statusIsError = false;
              });
              try {
                await widget.repository.downloadAndInstallSong(widget.serverUrl, r.slug);
                await widget.onCatalogRefresh(selectSlug: r.slug);
                if (ctx.mounted) {
                  setModalState(() {
                    downloadingSlug = null;
                    installedSlugs.add(r.slug);
                    statusBanner = '"${r.title}" salva no acervo offline!';
                    statusIsError = false;
                  });
                }
              } catch (e) {
                if (ctx.mounted) {
                  setModalState(() {
                    downloadingSlug = null;
                    statusBanner = 'Falha ao baixar "${r.title}": $e';
                    statusIsError = true;
                  });
                }
              }
            }

            final rawBaseClean = widget.serverUrl.trim().isNotEmpty
                ? widget.serverUrl.trim()
                : 'http://localhost:3000';
            final baseClean = rawBaseClean.replaceAll(RegExp(r'/+$'), '');

            return Focus(
              autofocus: true,
              onKeyEvent: (node, event) {
                if (event is! KeyDownEvent) return KeyEventResult.ignored;
                final key = event.logicalKey;
                if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack) {
                  Navigator.of(ctx).pop();
                  return KeyEventResult.handled;
                }

                if (key == LogicalKeyboardKey.arrowDown) {
                  if (focusArea == 0) {
                    setModalState(() {
                      if (remoteSongs.isNotEmpty) {
                        focusArea = 1;
                        focusedRow = 0;
                      } else {
                        focusArea = 2;
                      }
                    });
                    if (remoteSongs.isNotEmpty) scrollToRow(0);
                  } else if (focusArea == 1) {
                    if (focusedRow < remoteSongs.length - 1) {
                      final next = focusedRow + 1;
                      setModalState(() => focusedRow = next);
                      scrollToRow(next);
                    } else {
                      setModalState(() => focusArea = 2);
                    }
                  }
                  return KeyEventResult.handled;
                }

                if (key == LogicalKeyboardKey.arrowUp) {
                  if (focusArea == 2) {
                    setModalState(() {
                      if (remoteSongs.isNotEmpty) {
                        focusArea = 1;
                        focusedRow = remoteSongs.length - 1;
                      } else {
                        focusArea = 0;
                      }
                    });
                    if (remoteSongs.isNotEmpty) scrollToRow(remoteSongs.length - 1);
                  } else if (focusArea == 1) {
                    if (focusedRow > 0) {
                      final prev = focusedRow - 1;
                      setModalState(() => focusedRow = prev);
                      scrollToRow(prev);
                    } else {
                      setModalState(() => focusArea = 0);
                    }
                  }
                  return KeyEventResult.handled;
                }

                if (key == LogicalKeyboardKey.enter ||
                    key == LogicalKeyboardKey.select ||
                    key == LogicalKeyboardKey.numpadEnter ||
                    key == LogicalKeyboardKey.gameButtonA) {
                  if (focusArea == 0) {
                    if (!loading) loadList();
                  } else if (focusArea == 1 && remoteSongs.isNotEmpty) {
                    final r = remoteSongs[focusedRow];
                    if (!installedSlugs.contains(r.slug)) {
                      triggerDownload(r);
                    }
                  } else if (focusArea == 2) {
                    Navigator.of(ctx).pop();
                  }
                  return KeyEventResult.handled;
                }

                return KeyEventResult.ignored;
              },
              child: Dialog(
                backgroundColor: Colors.transparent,
                insetPadding: const EdgeInsets.symmetric(horizontal: 28, vertical: 22),
                child: Container(
                  width: 820,
                  height: 540,
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0xFF151034), Color(0xFF0E0B24)],
                    ),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: const Color(0xFFA855F7), width: 1.8),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFF9333EA).withValues(alpha: 0.38),
                        blurRadius: 28,
                      ),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 48,
                            height: 48,
                            decoration: const BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: LinearGradient(
                                colors: [Color(0xFF9333EA), Color(0xFFEC4899)],
                              ),
                            ),
                            child: const Icon(Icons.cloud_download_rounded, color: Colors.white, size: 26),
                          ),
                          const SizedBox(width: 14),
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Baixar do YouTube / Servidor',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 22,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                SizedBox(height: 2),
                                Text(
                                  'Selecione uma música para baixar e adicionar ao seu acervo offline.',
                                  style: TextStyle(color: Colors.white70, fontSize: 13),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            onPressed: () => Navigator.of(ctx).pop(),
                            icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 26),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          const Icon(Icons.storage_rounded, color: Color(0xFFA855F7), size: 20),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              'Disponíveis no Servidor',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          OutlinedButton.icon(
                            onPressed: loading
                                ? null
                                : () {
                                    setModalState(() => focusArea = 0);
                                    loadList();
                                  },
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              backgroundColor: focusArea == 0
                                  ? const Color(0xFF38BDF8).withValues(alpha: 0.25)
                                  : null,
                              side: BorderSide(
                                color: focusArea == 0
                                    ? const Color(0xFF38BDF8)
                                    : Colors.white.withValues(alpha: 0.25),
                                width: focusArea == 0 ? 2.0 : 1.0,
                              ),
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                            ),
                            icon: const Icon(Icons.refresh_rounded, size: 18),
                            label: const Text('Atualizar', style: TextStyle(fontWeight: FontWeight.w700)),
                          ),
                        ],
                      ),
                      if (statusBanner != null) ...[
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                          decoration: BoxDecoration(
                            color: statusIsError
                                ? const Color(0xFFBE123C).withValues(alpha: 0.28)
                                : const Color(0xFF10B981).withValues(alpha: 0.22),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: statusIsError
                                  ? const Color(0xFFF43F5E)
                                  : const Color(0xFF34D399),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                statusIsError
                                    ? Icons.error_outline_rounded
                                    : Icons.check_circle_outline_rounded,
                                color: statusIsError
                                    ? const Color(0xFFFDA4AF)
                                    : const Color(0xFF6EE7B7),
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  statusBanner!,
                                  style: const TextStyle(color: Colors.white, fontSize: 12.5),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Expanded(
                        child: loading
                            ? const Center(
                                child: CircularProgressIndicator(color: Color(0xFFEC4899)),
                              )
                            : errorMsg != null
                                ? Center(
                                    child: Text(
                                      errorMsg!,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(color: Colors.white70, fontSize: 14),
                                    ),
                                  )
                                : remoteSongs.isEmpty
                                    ? const Center(
                                        child: Text(
                                          'Nenhuma música disponível no servidor no momento.',
                                          style: TextStyle(color: Colors.white54, fontSize: 14),
                                        ),
                                      )
                                    : ListView.separated(
                                        controller: modalScrollCtrl,
                                        itemCount: remoteSongs.length,
                                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                                        itemBuilder: (_, i) {
                                          final r = remoteSongs[i];
                                          final installed = installedSlugs.contains(r.slug);
                                          final isRowFocused = focusArea == 1 && i == focusedRow;
                                          final isDownloading = downloadingSlug == r.slug;

                                          return InkWell(
                                            onTap: () => setModalState(() {
                                              focusArea = 1;
                                              focusedRow = i;
                                            }),
                                            borderRadius: BorderRadius.circular(14),
                                            child: AnimatedContainer(
                                              duration: const Duration(milliseconds: 140),
                                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                                              decoration: BoxDecoration(
                                                gradient: isRowFocused
                                                    ? LinearGradient(
                                                        colors: [
                                                          const Color(0xFF9333EA).withValues(alpha: 0.36),
                                                          const Color(0xFFEC4899).withValues(alpha: 0.16),
                                                        ],
                                                      )
                                                    : null,
                                                color: isRowFocused
                                                    ? null
                                                    : Colors.white.withValues(alpha: 0.04),
                                                borderRadius: BorderRadius.circular(14),
                                                border: Border.all(
                                                  color: isRowFocused
                                                      ? const Color(0xFF38BDF8)
                                                      : Colors.white.withValues(alpha: 0.08),
                                                  width: isRowFocused ? 1.8 : 1.0,
                                                ),
                                              ),
                                              child: Row(
                                                children: [
                                                  ClipRRect(
                                                    borderRadius: BorderRadius.circular(10),
                                                    child: r.hasCover
                                                        ? Image.network(
                                                            '$baseClean/api/songs/${r.slug}/cover',
                                                            width: 64,
                                                            height: 46,
                                                            fit: BoxFit.cover,
                                                            errorBuilder: (_, __, ___) =>
                                                                _defaultCoverThumb(r.slug, width: 64, height: 46),
                                                          )
                                                        : _defaultCoverThumb(r.slug, width: 64, height: 46),
                                                  ),
                                                  const SizedBox(width: 14),
                                                  Expanded(
                                                    child: Column(
                                                      crossAxisAlignment: CrossAxisAlignment.start,
                                                      children: [
                                                        Text(
                                                          r.title,
                                                          maxLines: 1,
                                                          overflow: TextOverflow.ellipsis,
                                                          style: const TextStyle(
                                                            color: Colors.white,
                                                            fontSize: 15.5,
                                                            fontWeight: FontWeight.w700,
                                                          ),
                                                        ),
                                                        const SizedBox(height: 2),
                                                        Text(
                                                          '${r.requestedBy} • ${r.genre}',
                                                          maxLines: 1,
                                                          overflow: TextOverflow.ellipsis,
                                                          style: const TextStyle(
                                                            color: Colors.white60,
                                                            fontSize: 12.5,
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                  const SizedBox(width: 12),
                                                  Row(
                                                    children: [
                                                      const Icon(Icons.access_time_rounded,
                                                          color: Colors.white54, size: 15),
                                                      const SizedBox(width: 4),
                                                      Text(
                                                        _formatDuration(r.durationSec),
                                                        style: const TextStyle(
                                                            color: Colors.white70, fontSize: 12.5),
                                                      ),
                                                      const SizedBox(width: 12),
                                                      Text(
                                                        '${r.sizeMb.toStringAsFixed(2)} MB',
                                                        style: const TextStyle(
                                                            color: Colors.white70, fontSize: 12.5),
                                                      ),
                                                    ],
                                                  ),
                                                  const SizedBox(width: 16),
                                                  installed
                                                      ? Container(
                                                          padding: const EdgeInsets.symmetric(
                                                              horizontal: 14, vertical: 8),
                                                          decoration: BoxDecoration(
                                                            color: Colors.white.withValues(alpha: 0.1),
                                                            borderRadius: BorderRadius.circular(20),
                                                          ),
                                                          child: const Row(
                                                            mainAxisSize: MainAxisSize.min,
                                                            children: [
                                                              Icon(Icons.check_rounded,
                                                                  color: Color(0xFF38BDF8), size: 16),
                                                              SizedBox(width: 5),
                                                              Text(
                                                                'Salva',
                                                                style: TextStyle(
                                                                    color: Colors.white,
                                                                    fontSize: 12.5,
                                                                    fontWeight: FontWeight.w600),
                                                              ),
                                                            ],
                                                          ),
                                                        )
                                                      : Container(
                                                          decoration: BoxDecoration(
                                                            gradient: const LinearGradient(
                                                              colors: [Color(0xFF9333EA), Color(0xFFEC4899)],
                                                            ),
                                                            borderRadius: BorderRadius.circular(20),
                                                          ),
                                                          child: ElevatedButton.icon(
                                                            onPressed: isDownloading
                                                                ? null
                                                                : () => triggerDownload(r),
                                                            style: ElevatedButton.styleFrom(
                                                              backgroundColor: Colors.transparent,
                                                              shadowColor: Colors.transparent,
                                                              foregroundColor: Colors.white,
                                                              padding: const EdgeInsets.symmetric(
                                                                  horizontal: 16, vertical: 9),
                                                              shape: RoundedRectangleBorder(
                                                                  borderRadius: BorderRadius.circular(20)),
                                                            ),
                                                            icon: isDownloading
                                                                ? const SizedBox(
                                                                    width: 14,
                                                                    height: 14,
                                                                    child: CircularProgressIndicator(
                                                                        strokeWidth: 2, color: Colors.white),
                                                                  )
                                                                : const Icon(Icons.download_rounded, size: 17),
                                                            label: Text(
                                                              isDownloading ? 'Baixando...' : 'Baixar',
                                                              style: const TextStyle(
                                                                  fontWeight: FontWeight.w700, fontSize: 13),
                                                            ),
                                                          ),
                                                        ),
                                                ],
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          const Icon(Icons.info_outline_rounded, color: Color(0xFFA855F7), size: 22),
                          const SizedBox(width: 10),
                          const Expanded(
                            child: Text(
                              'As músicas baixadas ficarão disponíveis offline\npara você cantar a qualquer momento.',
                              style: TextStyle(color: Colors.white70, fontSize: 12.5, height: 1.3),
                            ),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => Navigator.of(ctx).pop(),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              backgroundColor: focusArea == 2
                                  ? const Color(0xFF38BDF8).withValues(alpha: 0.25)
                                  : null,
                              side: BorderSide(
                                color: focusArea == 2
                                    ? const Color(0xFF38BDF8)
                                    : Colors.white.withValues(alpha: 0.3),
                                width: focusArea == 2 ? 2.0 : 1.0,
                              ),
                              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
                            ),
                            icon: const Icon(Icons.close_rounded, size: 18),
                            label: const Text('Fechar (Esc)', style: TextStyle(fontWeight: FontWeight.w600)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
    modalScrollCtrl.dispose();
  }

  Future<void> _openSettingsDialog() async {
    String selectedFolder = widget.sdCardPath;
    double tempLobbyVol = _lobbyVolume;
    int cfgFocus = 0;

    Future<void> pickFolder(StateSetter setModalState) async {
      if (kIsWeb) return;
      // ignore: deprecated_member_use
      final picked = await FilePicker.getDirectoryPath(
        dialogTitle: 'Selecione a pasta no MicroSD ou Pendrive',
      );
      if (picked != null && picked.trim().isNotEmpty) {
        setModalState(() => selectedFolder = picked.trim());
      }
    }

    Future<void> saveAndClose(BuildContext ctx) async {
      try {
        final effectiveUrl = widget.serverUrl.trim().isNotEmpty
            ? widget.serverUrl.trim()
            : 'http://localhost:3000';
        await widget.repository.saveAppConfig(
          serverUrl: effectiveUrl,
          sdPath: selectedFolder,
          lobbyVolume: tempLobbyVol,
        );
        await widget.onSettingsSaved(effectiveUrl, selectedFolder);
        _showSnack('Configurações salvas!');
      } catch (e) {
        _showSnack('Erro ao salvar: $e', isError: true);
      } finally {
        if (ctx.mounted) Navigator.of(ctx).pop();
      }
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => Focus(
          autofocus: true,
          onKeyEvent: (node, event) {
            if (event is! KeyDownEvent) return KeyEventResult.ignored;
            final key = event.logicalKey;

            if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack) {
              Navigator.of(ctx).pop();
              return KeyEventResult.handled;
            }
            if (key == LogicalKeyboardKey.arrowDown) {
              setModalState(() => cfgFocus = (cfgFocus + 1).clamp(0, 3));
              return KeyEventResult.handled;
            }
            if (key == LogicalKeyboardKey.arrowUp) {
              setModalState(() => cfgFocus = (cfgFocus - 1).clamp(0, 3));
              return KeyEventResult.handled;
            }
            if (key == LogicalKeyboardKey.arrowLeft) {
              if (cfgFocus == 1) {
                final next = (tempLobbyVol - 0.05).clamp(0.0, 1.0);
                setModalState(() => tempLobbyVol = next);
                _setLobbyVolume(next);
              } else if (cfgFocus == 3) {
                setModalState(() => cfgFocus = 2);
              }
              return KeyEventResult.handled;
            }
            if (key == LogicalKeyboardKey.arrowRight) {
              if (cfgFocus == 1) {
                final next = (tempLobbyVol + 0.05).clamp(0.0, 1.0);
                setModalState(() => tempLobbyVol = next);
                _setLobbyVolume(next);
              } else if (cfgFocus == 2) {
                setModalState(() => cfgFocus = 3);
              }
              return KeyEventResult.handled;
            }
            if (key == LogicalKeyboardKey.enter ||
                key == LogicalKeyboardKey.select ||
                key == LogicalKeyboardKey.numpadEnter ||
                key == LogicalKeyboardKey.gameButtonA) {
              if (cfgFocus == 0) {
                pickFolder(setModalState);
              } else if (cfgFocus == 1) {
                final next = tempLobbyVol > 0 ? 0.0 : 0.45;
                setModalState(() => tempLobbyVol = next);
                _setLobbyVolume(next);
              } else if (cfgFocus == 2) {
                Navigator.of(ctx).pop();
              } else if (cfgFocus == 3) {
                saveAndClose(ctx);
              }
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: AlertDialog(
            backgroundColor: const Color(0xFF141132),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: const BorderSide(color: Color(0xFF9333EA), width: 1.5),
            ),
            title: const Row(
              children: [
                Icon(Icons.settings_rounded, color: Color(0xFFA855F7)),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Configurações KaraoGO!',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 500,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Pasta de Músicas (MicroSD / Pendrive / Armazenamento):',
                    style: TextStyle(color: Colors.white70, fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: cfgFocus == 0
                          ? const Color(0xFF38BDF8).withValues(alpha: 0.14)
                          : Colors.white.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: cfgFocus == 0
                            ? const Color(0xFF38BDF8)
                            : const Color(0xFF38BDF8).withValues(alpha: 0.35),
                        width: cfgFocus == 0 ? 1.8 : 1.0,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          selectedFolder.isEmpty
                              ? 'Padrão interno do aplicativo (nenhum MicroSD selecionado)'
                              : selectedFolder,
                          style: const TextStyle(color: Colors.white, fontSize: 12.5),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: ElevatedButton.icon(
                                onPressed: kIsWeb
                                    ? null
                                    : () {
                                        setModalState(() => cfgFocus = 0);
                                        pickFolder(setModalState);
                                      },
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF38BDF8),
                                  foregroundColor: const Color(0xFF090A18),
                                ),
                                icon: const Icon(Icons.folder_open_rounded, size: 18),
                                label: const Text('Selecionar Pasta', style: TextStyle(fontWeight: FontWeight.bold)),
                              ),
                            ),
                            if (selectedFolder.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              IconButton(
                                tooltip: 'Limpar seleção',
                                icon: const Icon(Icons.clear_rounded, color: Colors.white60),
                                onPressed: () => setModalState(() => selectedFolder = ''),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: cfgFocus == 1
                          ? const Color(0xFF38BDF8).withValues(alpha: 0.14)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: cfgFocus == 1 ? const Color(0xFF38BDF8) : Colors.transparent,
                        width: 1.6,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.volume_up_rounded, color: Color(0xFFEC4899), size: 20),
                            const SizedBox(width: 8),
                            const Expanded(
                              child: Text(
                                'Volume da Música (Tela de Seleção)',
                                style: TextStyle(color: Colors.white70, fontSize: 12.5, fontWeight: FontWeight.w600),
                              ),
                            ),
                            Text(
                              '${(tempLobbyVol * 100).round()}%',
                              style: const TextStyle(color: Color(0xFF38BDF8), fontWeight: FontWeight.bold, fontSize: 13),
                            ),
                          ],
                        ),
                        Slider(
                          value: tempLobbyVol,
                          min: 0.0,
                          max: 1.0,
                          activeColor: const Color(0xFFEC4899),
                          inactiveColor: Colors.white12,
                          onChanged: (val) {
                            setModalState(() {
                              cfgFocus = 1;
                              tempLobbyVol = val;
                            });
                            _setLobbyVolume(val);
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white70,
                  backgroundColor: cfgFocus == 2
                      ? const Color(0xFF38BDF8).withValues(alpha: 0.22)
                      : null,
                  side: BorderSide(
                    color: cfgFocus == 2 ? const Color(0xFF38BDF8) : Colors.transparent,
                    width: 1.8,
                  ),
                ),
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Cancelar'),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  side: BorderSide(
                    color: cfgFocus == 3 ? const Color(0xFF38BDF8) : Colors.transparent,
                    width: 2.2,
                  ),
                  backgroundColor: const Color(0xFF9333EA),
                  foregroundColor: Colors.white,
                ),
                onPressed: () => saveAndClose(ctx),
                child: const Text('Salvar', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final songs = _filteredSongs;
    final safeIdx = songs.isEmpty ? 0 : _selectedIndex.clamp(0, songs.length - 1);
    final SongMetadata? selectedSong = songs.isNotEmpty ? songs[safeIdx] : null;

    return KeyboardListener(
      focusNode: _keyboardFocusNode,
      autofocus: true,
      onKeyEvent: (event) {
        if (event is! KeyDownEvent) return;
        final key = event.logicalKey;

        final primaryFocus = FocusManager.instance.primaryFocus;
        final isTypingInSearch = primaryFocus != null && primaryFocus != _keyboardFocusNode;
        if (isTypingInSearch) {
          if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.escape) {
            _keyboardFocusNode.requestFocus();
            setState(() => _focusZone = 1);
          }
          return;
        }

        if (key == LogicalKeyboardKey.arrowLeft) {
          setState(() {
            if (_focusZone > 0) _focusZone--;
          });
        } else if (key == LogicalKeyboardKey.arrowRight) {
          setState(() {
            if (_focusZone == 0) {
              _focusZone = 1;
            } else if (_focusZone == 1 && selectedSong != null) {
              _focusZone = 2;
              _actionFocusIndex = 0;
            }
          });
        } else if (key == LogicalKeyboardKey.arrowDown) {
          if (_focusZone == 0) {
            setState(() => _sidebarFocusIndex = (_sidebarFocusIndex + 1).clamp(0, 3));
          } else if (_focusZone == 1) {
            if (_navIndex == 0) _moveSelection(1, songs.length);
          } else if (_focusZone == 2 && selectedSong != null) {
            final maxAct = selectedSong.slug != 'demo_track' ? 2 : 1;
            setState(() => _actionFocusIndex = (_actionFocusIndex + 1).clamp(0, maxAct));
          }
        } else if (key == LogicalKeyboardKey.arrowUp) {
          if (_focusZone == 0) {
            setState(() => _sidebarFocusIndex = (_sidebarFocusIndex - 1).clamp(0, 3));
          } else if (_focusZone == 1) {
            if (_navIndex == 0) _moveSelection(-1, songs.length);
          } else if (_focusZone == 2) {
            setState(() => _actionFocusIndex = (_actionFocusIndex - 1).clamp(0, 2));
          }
        } else if (key == LogicalKeyboardKey.escape ||
            key == LogicalKeyboardKey.goBack) {
          if (_navIndex == 1) {
            setState(() {
              _navIndex = 0;
              _focusZone = 1;
            });
          } else if (_focusZone == 2) {
            setState(() => _focusZone = 1);
          } else if (_focusZone == 1) {
            setState(() => _focusZone = 0);
          }
        } else if (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.select ||
            key == LogicalKeyboardKey.numpadEnter) {
          if (_focusZone == 0) {
            _activateSidebarItem(_sidebarFocusIndex);
          } else if (_focusZone == 1 && selectedSong != null && _navIndex == 0) {
            _pauseLobbyForSinging(selectedSong);
          } else if (_focusZone == 2 && selectedSong != null) {
            _activateRightAction(selectedSong);
          }
        }
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF0A0B1A),
        body: KaraogoBackground(
          variant: KaraogoBgVariant.catalog,
          scrimOpacity: 0.25,
          child: SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final isCompact = constraints.maxWidth < 760;
                return Padding(
                  padding: EdgeInsets.all(isCompact ? 10 : 18),
                  child: isCompact
                      ? Column(
                          children: [
                            Expanded(
                              flex: 6,
                              child: _navIndex == 1
                                  ? _buildQueueCenterView()
                                  : _buildCenterCatalogView(songs, safeIdx),
                            ),
                            const SizedBox(height: 10),
                            _buildMobileCompactActionBar(selectedSong),
                          ],
                        )
                      : Row(
                          children: [
                            _buildLeftSidebar(),
                            const SizedBox(width: 16),
                            Expanded(
                              flex: 6,
                              child: _navIndex == 1
                                  ? _buildQueueCenterView()
                                  : _buildCenterCatalogView(songs, safeIdx),
                            ),
                            const SizedBox(width: 18),
                            Expanded(
                              flex: 4,
                              child: _buildRightPreviewCard(selectedSong),
                            ),
                          ],
                        ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLeftSidebar() {
    final scale = KaraogoScale.of(context);
    return Container(
      width: scale.isTv ? 260 : 220,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
      decoration: BoxDecoration(
        color: const Color(0xFF0C0922).withValues(alpha: 0.62),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: _focusZone == 0
              ? const Color(0xFF38BDF8)
              : Colors.white.withValues(alpha: 0.12),
          width: _focusZone == 0 ? 1.8 : 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFF9333EA), Color(0xFFEC4899)],
                  ),
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFFEC4899).withValues(alpha: 0.45),
                      blurRadius: 12,
                    ),
                  ],
                ),
                child: const Icon(Icons.mic_external_on_rounded, color: Colors.white, size: 22),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: RichText(
                    text: TextSpan(
                      style: TextStyle(fontSize: scale.sp(22), fontWeight: FontWeight.w800, letterSpacing: 0.4),
                      children: const [
                        TextSpan(text: 'Karao', style: TextStyle(color: Colors.white)),
                        TextSpan(text: 'GO!', style: TextStyle(color: Color(0xFFEC4899))),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),
          _sidebarButton(
            icon: Icons.library_music_rounded,
            label: 'Biblioteca',
            active: _navIndex == 0,
            dpadFocused: _focusZone == 0 && _sidebarFocusIndex == 0,
            onTap: () => _activateSidebarItem(0),
          ),
          const SizedBox(height: 8),
          _sidebarButton(
            icon: Icons.queue_music_rounded,
            label: 'Fila (${widget.queue.length})',
            active: _navIndex == 1,
            dpadFocused: _focusZone == 0 && _sidebarFocusIndex == 1,
            onTap: () => _activateSidebarItem(1),
          ),
          const SizedBox(height: 8),
          _sidebarButton(
            icon: Icons.cloud_download_rounded,
            label: 'Baixar Músicas',
            active: false,
            dpadFocused: _focusZone == 0 && _sidebarFocusIndex == 2,
            onTap: () => _activateSidebarItem(2),
          ),
          const SizedBox(height: 8),
          _sidebarButton(
            icon: Icons.folder_special_rounded,
            label: 'Pasta / Config',
            active: false,
            dpadFocused: _focusZone == 0 && _sidebarFocusIndex == 3,
            onTap: () => _activateSidebarItem(3),
          ),
          const Spacer(),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
            ),
            child: Row(
              children: [
                InkWell(
                  onTap: () => _setLobbyVolume(_lobbyVolume > 0 ? 0.0 : 0.45),
                  child: Icon(
                    _lobbyVolume == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                    color: const Color(0xFF38BDF8),
                    size: 18,
                  ),
                ),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                      overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                    ),
                    child: Slider(
                      value: _lobbyVolume,
                      min: 0.0,
                      max: 1.0,
                      activeColor: const Color(0xFFEC4899),
                      inactiveColor: Colors.white12,
                      onChanged: _setLobbyVolume,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          AnimatedBuilder(
            animation: _waveController,
            builder: (_, __) {
              return SizedBox(
                height: 36,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: List.generate(18, (i) {
                    final phase = (_waveController.value * 2 * math.pi) + (i * 0.45);
                    final h = 6.0 + (math.sin(phase).abs() * 26.0);
                    return Expanded(
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 1.2),
                        height: h,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(3),
                          gradient: const LinearGradient(
                            begin: Alignment.bottomCenter,
                            end: Alignment.topCenter,
                            colors: [Color(0xFF7E22CE), Color(0xFF38BDF8)],
                          ),
                        ),
                      ),
                    );
                  }),
                ),
              );
            },
          ),
          const SizedBox(height: 6),
          Center(
            child: Text(
              'Cante. Divirta-se.',
              style: TextStyle(color: Colors.white70, fontSize: scale.sp(12.5), fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sidebarButton({
    required IconData icon,
    required String label,
    required bool active,
    bool dpadFocused = false,
    required VoidCallback onTap,
  }) {
    final scale = KaraogoScale.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          gradient: active
              ? const LinearGradient(
                  colors: [Color(0xFF9333EA), Color(0xFFC026D3)],
                )
              : null,
          color: active
              ? null
              : (dpadFocused ? const Color(0xFF38BDF8).withValues(alpha: 0.18) : Colors.transparent),
          borderRadius: BorderRadius.circular(14),
          border: dpadFocused
              ? Border.all(color: const Color(0xFF38BDF8), width: 1.8)
              : null,
          boxShadow: active
              ? [
                  BoxShadow(
                    color: const Color(0xFFA855F7).withValues(alpha: 0.45),
                    blurRadius: 14,
                    offset: const Offset(0, 4),
                  ),
                ]
              : null,
        ),
        child: Row(
          children: [
            Icon(icon, color: active ? Colors.white : Colors.white70, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: active ? Colors.white : Colors.white70,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  fontSize: scale.sp(15),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCenterCatalogView(List<SongMetadata> songs, int safeIdx) {
    final scale = KaraogoScale.of(context);
    final pills = _filterPills;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _searchController,
          onChanged: (_) => setState(() => _selectedIndex = 0),
          style: TextStyle(color: Colors.white, fontSize: scale.sp(15)),
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search_rounded, color: Colors.white60),
            suffixIcon: _searchController.text.isNotEmpty
                ? IconButton(
                    icon: const Icon(Icons.close_rounded, color: Colors.white54, size: 18),
                    onPressed: () {
                      _searchController.clear();
                      setState(() => _selectedIndex = 0);
                    },
                  )
                : null,
            hintText: 'Pesquisar músicas ou tag...',
            hintStyle: const TextStyle(color: Colors.white54),
            filled: true,
            fillColor: const Color(0xFF0C0922).withValues(alpha: 0.58),
            contentPadding: const EdgeInsets.symmetric(vertical: 12),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: const BorderSide(color: Color(0xFFA855F7), width: 1.5),
            ),
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 38,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: pills.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, i) {
              final pill = pills[i];
              final selected = _selectedFilter == pill;
              return ChoiceChip(
                label: Text(
                  pill == 'TODOS' ? 'Todos' : pill,
                  style: TextStyle(
                    color: selected ? Colors.white : Colors.white70,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    fontSize: scale.sp(13),
                  ),
                ),
                selected: selected,
                selectedColor: const Color(0xFF9333EA),
                backgroundColor: const Color(0xFF0C0922).withValues(alpha: 0.6),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                  side: BorderSide(
                    color: selected ? const Color(0xFFEC4899) : Colors.white12,
                  ),
                ),
                onSelected: (_) => setState(() {
                  _selectedFilter = pill;
                  _selectedIndex = 0;
                }),
              );
            },
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: songs.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.music_off_rounded, color: Colors.white38, size: 48),
                      const SizedBox(height: 10),
                      const Text(
                        'Nenhuma música encontrada nesta pasta.',
                        style: TextStyle(color: Colors.white70),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 10,
                        children: [
                          ElevatedButton.icon(
                            onPressed: _openServerCatalogModal,
                            style: ElevatedButton.styleFrom(
                              side: const BorderSide(color: Color(0xFF38BDF8), width: 1.2),
                              backgroundColor: const Color(0xFF9333EA),
                              foregroundColor: Colors.white,
                            ),
                            icon: const Icon(Icons.cloud_download_rounded),
                            label: const Text('Baixar Músicas'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _openSettingsDialog,
                            icon: const Icon(Icons.folder_open_rounded),
                            label: const Text('Escolher Pasta SD', style: TextStyle(color: Colors.white)),
                          ),
                        ],
                      ),
                    ],
                  ),
                )
              : ListView.separated(
                  controller: _listScrollController,
                  itemCount: songs.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, idx) {
                    final song = songs[idx];
                    final isSelected = idx == safeIdx;
                    final isFav = _favorites.contains(song.slug);
                    final bars = 3 + (song.slug.hashCode.abs() % 6);

                    return InkWell(
                      onTap: () => setState(() => _selectedIndex = idx),
                      onDoubleTap: () => _pauseLobbyForSinging(song),
                      borderRadius: BorderRadius.circular(14),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        decoration: BoxDecoration(
                          gradient: isSelected
                              ? LinearGradient(
                                  colors: [
                                    const Color(0xFF9333EA).withValues(alpha: 0.52),
                                    const Color(0xFFEC4899).withValues(alpha: 0.28),
                                  ],
                                )
                              : null,
                          color: isSelected ? null : const Color(0xFF0E0B26).withValues(alpha: 0.62),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: isSelected
                                ? const Color(0xFFEC4899)
                                : Colors.white.withValues(alpha: 0.08),
                            width: isSelected ? 1.6 : 1.0,
                          ),
                          boxShadow: isSelected
                              ? [
                                  BoxShadow(
                                    color: const Color(0xFFEC4899).withValues(alpha: 0.32),
                                    blurRadius: 14,
                                  ),
                                ]
                              : null,
                        ),
                        child: Row(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(10),
                              child: (!kIsWeb && song.coverPath != null)
                                  ? Image.file(
                                      File(song.coverPath!),
                                      width: 44,
                                      height: 44,
                                      cacheWidth: 150,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) =>
                                          _defaultCoverThumb(song.slug, width: 44, height: 44),
                                    )
                                  : _defaultCoverThumb(song.slug, width: 44, height: 44),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    song.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
                                      fontSize: scale.sp(16),
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    song.requestedBy == 'Sistema'
                                        ? 'Catálogo Sistema'
                                        : 'Pedido por ${song.requestedBy} • ${song.genre}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(color: Colors.white70, fontSize: scale.sp(13)),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              _formatDuration(song.durationSec),
                              style: TextStyle(color: Colors.white70, fontSize: scale.sp(13)),
                            ),
                            const SizedBox(width: 10),
                            if (!scale.isMobile)
                              Row(
                                children: List.generate(8, (b) {
                                  final activeBar = b < bars;
                                  return Container(
                                    width: 3,
                                    height: 12,
                                    margin: const EdgeInsets.only(right: 2),
                                    decoration: BoxDecoration(
                                      color: activeBar
                                          ? const Color(0xFFA855F7)
                                          : Colors.white.withValues(alpha: 0.12),
                                      borderRadius: BorderRadius.circular(2),
                                    ),
                                  );
                                }),
                              ),
                            const SizedBox(width: 6),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              icon: Icon(
                                isFav ? Icons.star_rounded : Icons.star_border_rounded,
                                color: isFav ? const Color(0xFFEC4899) : Colors.white38,
                                size: 20,
                              ),
                              onPressed: () {
                                setState(() {
                                  if (isFav) {
                                    _favorites.remove(song.slug);
                                  } else {
                                    _favorites.add(song.slug);
                                  }
                                });
                              },
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildQueueCenterView() {
    final scale = KaraogoScale.of(context);
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xFF0C0922).withValues(alpha: 0.62),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.queue_music_rounded, color: Color(0xFFEC4899)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Fila de Músicas (${widget.queue.length})',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.white, fontSize: scale.sp(19), fontWeight: FontWeight.w700),
                ),
              ),
              TextButton.icon(
                onPressed: () => setState(() => _navIndex = 0),
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                label: const Text('Voltar'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: widget.queue.isEmpty
                ? const Center(
                    child: Text(
                      'A fila está vazia. Selecione uma música e clique em "+ ADICIONAR À FILA".',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white70),
                    ),
                  )
                : ListView.separated(
                    itemCount: widget.queue.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (_, i) {
                      final entry = widget.queue[i];
                      return Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.06),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: Colors.white12),
                        ),
                        child: Row(
                          children: [
                            CircleAvatar(
                              radius: 14,
                              backgroundColor: const Color(0xFF9333EA),
                              child: Text('${i + 1}', style: const TextStyle(color: Colors.white, fontSize: 12)),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    entry.song.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: scale.sp(15)),
                                  ),
                                  Text(
                                    _formatDuration(entry.song.durationSec),
                                    style: TextStyle(color: const Color(0xFF38BDF8), fontSize: scale.sp(12.5)),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.play_arrow_rounded, color: Color(0xFFEC4899)),
                              onPressed: () {
                                widget.onRemoveQueueAt(i);
                                _pauseLobbyForSinging(entry.song);
                              },
                            ),
                            IconButton(
                              icon: const Icon(Icons.delete_outline_rounded, color: Colors.white54),
                              onPressed: () => widget.onRemoveQueueAt(i),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildRightPreviewCard(SongMetadata? song) {
    final scale = KaraogoScale.of(context);
    if (song == null) {
      return Container(
        decoration: BoxDecoration(
          color: const Color(0xFF0C0922).withValues(alpha: 0.52),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
        ),
        child: const Center(
          child: Text('Selecione uma música', style: TextStyle(color: Colors.white70)),
        ),
      );
    }

    final accent = _accentForSlug(song.slug);

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xFF0C0922).withValues(alpha: 0.50),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: const Color(0xFFA855F7).withValues(alpha: 0.32)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 5,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: (!kIsWeb && song.coverPath != null)
                        ? Image.file(
                            File(song.coverPath!),
                            fit: BoxFit.cover,
                            width: double.infinity,
                            height: double.infinity,
                            cacheWidth: 300,
                            errorBuilder: (_, __, ___) => _previewArtFallback(accent),
                          )
                        : Image.asset(
                            'assets/images/default_cover.png',
                            fit: BoxFit.cover,
                            width: double.infinity,
                            height: double.infinity,
                            errorBuilder: (_, __, ___) => _previewArtFallback(accent),
                          ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  flex: 6,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        song.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: scale.sp(24),
                          fontWeight: FontWeight.w800,
                          height: 1.15,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        song.requestedBy == 'Sistema'
                            ? 'Catálogo Sistema'
                            : 'Pedido por ${song.requestedBy}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: const Color(0xFFEC4899),
                          fontSize: scale.sp(14.5),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 14),
                      _metaRow(Icons.category_rounded, song.genre),
                      const SizedBox(height: 6),
                      _metaRow(Icons.language_rounded, song.language.isEmpty ? 'Auto' : song.language.toUpperCase()),
                      const SizedBox(height: 6),
                      _metaRow(Icons.access_time_rounded, _formatDuration(song.durationSec)),
                      const Spacer(),
                      if (song.slug != 'demo_track')
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton.icon(
                            style: TextButton.styleFrom(
                              backgroundColor: (_focusZone == 2 && _actionFocusIndex == 2)
                                  ? const Color(0xFFBE123C).withValues(alpha: 0.35)
                                  : null,
                              side: (_focusZone == 2 && _actionFocusIndex == 2)
                                  ? const BorderSide(color: Color(0xFF38BDF8), width: 1.6)
                                  : null,
                            ),
                            onPressed: () async {
                              await widget.onDeleteSong(song.slug);
                              _showSnack('Música removida do armazenamento.');
                            },
                            icon: Icon(
                              Icons.delete_outline_rounded,
                              size: 16,
                              color: (_focusZone == 2 && _actionFocusIndex == 2) ? Colors.white : Colors.white54,
                            ),
                            label: Text(
                              'Excluir',
                              style: TextStyle(
                                color: (_focusZone == 2 && _actionFocusIndex == 2) ? Colors.white : Colors.white54,
                                fontSize: scale.sp(12.5),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Container(
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF9333EA), Color(0xFFEC4899)],
              ),
              borderRadius: BorderRadius.circular(28),
              border: (_focusZone == 2 && _actionFocusIndex == 0)
                  ? Border.all(color: const Color(0xFF38BDF8), width: 2.4)
                  : null,
              boxShadow: [
                BoxShadow(
                  color: (_focusZone == 2 && _actionFocusIndex == 0)
                      ? const Color(0xFF38BDF8).withValues(alpha: 0.65)
                      : const Color(0xFFEC4899).withValues(alpha: 0.48),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: ElevatedButton.icon(
              onPressed: () => _pauseLobbyForSinging(song),
              style: ElevatedButton.styleFrom(
                side: const BorderSide(color: Color(0xFF38BDF8), width: 1.2),
                backgroundColor: Colors.transparent,
                shadowColor: Colors.transparent,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
              ),
              icon: const Icon(Icons.play_arrow_rounded, size: 24),
              label: Text(
                'CANTAR AGORA',
                style: TextStyle(fontSize: scale.sp(16), fontWeight: FontWeight.w800, letterSpacing: 0.8),
              ),
            ),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: () {
              widget.onEnqueue(song, widget.currentUser);
              _showSnack('"${song.title}" adicionada à fila!');
            },
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              backgroundColor: (_focusZone == 2 && _actionFocusIndex == 1)
                  ? const Color(0xFF38BDF8).withValues(alpha: 0.22)
                  : null,
              side: BorderSide(
                color: (_focusZone == 2 && _actionFocusIndex == 1)
                    ? const Color(0xFF38BDF8)
                    : Colors.white.withValues(alpha: 0.32),
                width: (_focusZone == 2 && _actionFocusIndex == 1) ? 2.2 : 1.4,
              ),
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
            ),
            icon: const Icon(Icons.add_rounded, size: 20),
            label: Text(
              'ADICIONAR À FILA',
              style: TextStyle(fontSize: scale.sp(14), fontWeight: FontWeight.w700, letterSpacing: 0.6),
            ),
          ),
        ],
      ),
    );
  }

  Widget _previewArtFallback(Color accent) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            accent.withValues(alpha: 0.85),
            const Color(0xFF4C1D95).withValues(alpha: 0.85),
            const Color(0xFF0F172A).withValues(alpha: 0.85),
          ],
        ),
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: 0.35),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Stack(
        children: [
          Positioned(
            right: -12,
            bottom: -12,
            child: Icon(
              Icons.mic_rounded,
              size: 110,
              color: Colors.white.withValues(alpha: 0.14),
            ),
          ),
          const Center(
            child: Icon(Icons.graphic_eq_rounded, size: 64, color: Colors.white),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileCompactActionBar(SongMetadata? song) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFF0C0922).withValues(alpha: 0.78),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFA855F7).withValues(alpha: 0.35)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(Icons.music_note_rounded, color: Color(0xFFEC4899), size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  song?.title ?? 'Nenhuma música selecionada',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 15),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.cloud_download_rounded, color: Color(0xFF38BDF8)),
                onPressed: _openServerCatalogModal,
                tooltip: 'Baixar Músicas',
              ),
              IconButton(
                icon: const Icon(Icons.folder_special_rounded, color: Colors.white70),
                onPressed: _openSettingsDialog,
                tooltip: 'Pasta SD / Config',
              ),
            ],
          ),
          if (song != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: () => _pauseLobbyForSinging(song),
                    style: ElevatedButton.styleFrom(
                      side: const BorderSide(color: Color(0xFF38BDF8), width: 1.2),
                      backgroundColor: const Color(0xFFEC4899),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    icon: const Icon(Icons.play_arrow_rounded, size: 20),
                    label: const Text('CANTAR', style: TextStyle(fontWeight: FontWeight.w800)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      widget.onEnqueue(song, widget.currentUser);
                      _showSnack('"${song.title}" adicionada à fila!');
                    },
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: BorderSide(color: Colors.white.withValues(alpha: 0.3)),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: Text('FILA (${widget.queue.length})', style: const TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _metaRow(IconData icon, String text) {
    final scale = KaraogoScale.of(context);
    return Row(
      children: [
        Icon(icon, size: 15, color: const Color(0xFFA855F7)),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Colors.white70, fontSize: scale.sp(14)),
          ),
        ),
      ],
    );
  }
}