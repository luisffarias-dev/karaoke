import '../widgets/karaogo_modal.dart';
import '../widgets/karaogo_dialogs.dart';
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
import '../widgets/remote_qr_card.dart';

class QueueEntry {
  static int _nextId = 0;
  final String id = (++_nextId).toString();
  final SongMetadata song;
  final String singerName;

  QueueEntry({required this.song, required this.singerName});
}

class SongSelectScreen extends StatefulWidget {
  final SongRepository repository;
  final List<SongMetadata> catalog;
  final String currentUser;
  final String serverUrl;
  final String? remoteUrl;
  final String sdCardPath;
  final List<QueueEntry> queue;
  final ValueChanged<String> onUserChanged;
  final Future<void> Function(String url, String sdPath) onSettingsSaved;
  final Future<void> Function({String? selectSlug}) onCatalogRefresh;
  final void Function(SongMetadata song, String singer) onStartSing;
  final bool Function(SongMetadata song, String singer) onEnqueue;
  final void Function(int index) onRemoveQueueAt;
  final Future<void> Function(String slug) onDeleteSong;

  const SongSelectScreen({
    super.key,
    required this.repository,
    required this.catalog,
    required this.currentUser,
    required this.serverUrl,
    this.remoteUrl,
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
  final FocusNode _searchTextFocusNode = FocusNode();
  final AudioPlayer _lobbyPlayer = AudioPlayer();

  late final AnimationController _waveController;
  bool get _lowPower => !kIsWeb && Platform.isAndroid;
  List<SongMetadata>? _sortedCatalog;
  List<String>? _genresCache;
  List<String>? _requestersCache;
  List<SongMetadata>? _filteredCache;
  (String, String, String, bool, int)? _filterCacheKey;
  int _favoritesRevision = 0;
  bool _scrollScheduled = false;
  bool _scrollImmediate = false;

  @override
  void didUpdateWidget(covariant SongSelectScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sortedCatalog = null;
    _genresCache = null;
    _requestersCache = null;
    _filteredCache = null;
    _filterCacheKey = null;
    if (_navIndex == 1 && widget.queue.isEmpty && _focusZone == 1) {
      _focusZone = 0;
      _sidebarFocusIndex = 1;
      _queueIndex = 0;
    }
  }

  List<SongMetadata> get _orderedCatalog {
    final cached = _sortedCatalog;
    if (cached != null) return cached;
    final titles = <SongMetadata, String>{
      for (final song in widget.catalog) song: _normalizeForSort(song.title),
    };
    final sorted = List<SongMetadata>.of(widget.catalog)
      ..sort((a, b) {
        final result = titles[a]!.compareTo(titles[b]!);
        return result != 0 ? result : a.slug.compareTo(b.slug);
      });
    return _sortedCatalog = sorted;
  }

  int _queueIndex = 0;
  int _queueAction = 0;
  final ScrollController _queueScroll = ScrollController();
  int _navIndex = 0; // 0 = Biblioteca, 1 = Fila
  // 0 = Sidebar esquerda (Menu + Filtros), 1 = Lista central, 2 = Acoes direita, 3 = Busca topo
  int _focusZone = 1;
  // Indices da Sidebar:
  // 0 = Biblioteca, 1 = Fila, 2 = Baixar, 3 = Configuracoes,
  // 4 = Filtro Genero, 5 = Filtro Pedido por, 6 = Somente Favoritas, 7 = Ir para letra, 8 = Limpar Filtros
  int _sidebarFocusIndex = 0;
  // Indices da Coluna Direita (de cima para baixo):
  // Quando pode excluir: 0 = Favoritar (Estrela), 1 = Lixeira, 2 = Cantar Agora, 3 = Adicionar a Fila
  // Quando nao pode excluir (demo_track): 0 = Favoritar (Estrela), 1 = Cantar Agora, 2 = Adicionar a Fila
  int _actionFocusIndex = 2;
  bool _isEditingSearch = false;
  bool _isModalOpen = false;

  String _selectedGenre = 'TODOS';
  String _selectedRequester = 'TODOS';
  bool _onlyFavorites = false;
  int _selectedIndex = 0;
  int _emptyActionIndex = 0;
  final Set<String> _favorites = {};

  double _lobbyVolume = 0.45;
  bool _lobbyAudioReady = false;

  /// Altura dinamica de cada linha da lista acompanhando a escala de fonte da tela (celular -> TV 52")
  double _computeSongRowExtent(KaraogoScale scale) {
    final titleSize = scale.sp(15.5);
    final subSize = scale.sp(12.5);
    final contentHeight = (titleSize * 1.35) + (subSize * 1.35) + 28.0;
    return math.max(76.0, contentHeight.ceilToDouble());
  }

  @override
  void initState() {
    super.initState();
    _waveController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    if (!_lowPower) _waveController.repeat();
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

  Future<void> _pauseLobbyForSinging(SongMetadata song, {String? singer}) async {
    if (_lobbyAudioReady) {
      try {
        await _lobbyPlayer.pause();
      } catch (_) {}
    }
    widget.onStartSing(song, singer ?? 'KaraoGo');
  }

  @override
  void dispose() {
    _lobbyPlayer.dispose();
    _waveController.dispose();
    _queueScroll.dispose();
    _listScrollController.dispose();
    _searchController.dispose();
    _keyboardFocusNode.dispose();
    _searchTextFocusNode.dispose();
    super.dispose();
  }

  String get _activeStorageLabel {
    final custom = widget.sdCardPath.trim();
    if (custom.isEmpty) {
      return 'Padrão interno do aplicativo';
    }
    return custom;
  }

  bool get _hasActiveFilters =>
      _selectedGenre != 'TODOS' ||
      _selectedRequester != 'TODOS' ||
      _onlyFavorites ||
      _searchController.text.isNotEmpty;

  int get _maxSidebarIndex => _hasActiveFilters ? 8 : 7;

  List<String> get _availableGenres {
    if (_genresCache != null) return _genresCache!;
    final map = <String, String>{};
    for (final s in widget.catalog) {
      final raw = s.genre.trim();
      if (raw.isNotEmpty) {
        map.putIfAbsent(raw.toUpperCase(), () => raw);
      }
    }
    final list = map.values.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return _genresCache = ['TODOS', ...list];
  }

  List<String> get _availableRequesters {
    if (_requestersCache != null) return _requestersCache!;
    final map = <String, String>{};
    for (final s in widget.catalog) {
      final raw = s.requestedBy.trim();
      if (raw.isNotEmpty) {
        map.putIfAbsent(raw.toUpperCase(), () => raw);
      }
    }
    final list = map.values.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return _requestersCache = ['TODOS', ...list];
  }

  String _normalizeForSort(String value) {
    var text = value.trim().toLowerCase();

    const accents = {
      'á': 'a',
      'à': 'a',
      'â': 'a',
      'ã': 'a',
      'ä': 'a',
      'é': 'e',
      'è': 'e',
      'ê': 'e',
      'ë': 'e',
      'í': 'i',
      'ì': 'i',
      'î': 'i',
      'ï': 'i',
      'ó': 'o',
      'ò': 'o',
      'ô': 'o',
      'õ': 'o',
      'ö': 'o',
      'ú': 'u',
      'ù': 'u',
      'û': 'u',
      'ü': 'u',
      'ç': 'c',
      'ñ': 'n',
    };

    for (final entry in accents.entries) {
      text = text.replaceAll(entry.key, entry.value);
    }

    return text;
  }

  List<SongMetadata> get _filteredSongs {
    final q = _searchController.text.trim().toLowerCase();
    final key = (
      q,
      _selectedGenre,
      _selectedRequester,
      _onlyFavorites,
      _onlyFavorites ? _favoritesRevision : 0,
    );
    if (_filterCacheKey == key && _filteredCache != null) {
      return _filteredCache!;
    }
    final genres = _availableGenres;
    final requesters = _availableRequesters;

    final safeGenre = genres.contains(_selectedGenre)
        ? _selectedGenre
        : 'TODOS';

    final safeRequester = requesters.contains(_selectedRequester)
        ? _selectedRequester
        : 'TODOS';

    final songs = _orderedCatalog.where((song) {
      if (_onlyFavorites && !_favorites.contains(song.slug)) {
        return false;
      }

      if (safeGenre != 'TODOS' &&
          song.genre.trim().toUpperCase() != safeGenre.toUpperCase()) {
        return false;
      }

      if (safeRequester != 'TODOS' &&
          song.requestedBy.trim().toUpperCase() !=
              safeRequester.toUpperCase()) {
        return false;
      }

      if (q.isNotEmpty) {
        final matchTitle = song.title.toLowerCase().contains(q);
        final matchAuthor = song.requestedBy.toLowerCase().contains(q);
        final matchGenre = song.genre.toLowerCase().contains(q);

        if (!matchTitle && !matchAuthor && !matchGenre) {
          return false;
        }
      }

      return true;
    }).toList();

    _filterCacheKey = key;
    return _filteredCache = songs;
  }

  void _toggleFavorite(SongMetadata song) {
    final wasFav = _favorites.contains(song.slug);
    setState(() {
      _favoritesRevision++;
      if (wasFav) {
        _favorites.remove(song.slug);
      } else {
        _favorites.add(song.slug);
      }
    });
    _showSnack(
      wasFav
          ? '"${song.title}" removida das favoritas.'
          : '"${song.title}" adicionada às favoritas!',
    );
  }

  void _clearAllFilters() {
    setState(() {
      _selectedGenre = 'TODOS';
      _selectedRequester = 'TODOS';
      _onlyFavorites = false;
      _searchController.clear();
      _selectedIndex = 0;
      if (_sidebarFocusIndex > _maxSidebarIndex) {
        _sidebarFocusIndex = _maxSidebarIndex;
      }
    });
    _scrollToSelectedCenter(immediate: true);
  }

  void _enterSearchEditMode() {
    setState(() {
      _focusZone = 3;
      _isEditingSearch = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _searchTextFocusNode.requestFocus();
      }
    });
  }

  void _exitSearchEditMode({int nextZone = 3}) {
    _searchTextFocusNode.unfocus();
    _keyboardFocusNode.requestFocus();
    setState(() {
      _isEditingSearch = false;
      _focusZone = nextZone;
    });
  }

  String _letterForTitle(String title) {
    final normalized = _normalizeForSort(title).toUpperCase();
    if (normalized.isEmpty) return '#';
    final first = normalized[0];
    return 'ABCDEFGHIJKLMNOPQRSTUVWXYZ'.contains(first) ? first : '#';
  }

  Future<void> _openFilterPickerDialog({
    required bool isGenre,
    bool isAlphabet = false,
  }) async {
    if (_isModalOpen) return;

    final songs = isAlphabet ? _filteredSongs : <SongMetadata>[];
    final positions = <String, int>{};
    for (var i = 0; i < songs.length; i++) {
      positions.putIfAbsent(_letterForTitle(songs[i].title), () => i);
    }
    if (isAlphabet && positions.isEmpty) {
      _showSnack('Nenhuma música disponível com os filtros atuais.');
      return;
    }
    final items = isAlphabet
        ? '#ABCDEFGHIJKLMNOPQRSTUVWXYZ'
              .split('')
              .where(positions.containsKey)
              .toList()
        : isGenre
        ? _availableGenres
        : _availableRequesters;
    final current = isAlphabet
        ? _letterForTitle(
            songs[_selectedIndex.clamp(0, songs.length - 1)].title,
          )
        : isGenre
        ? _selectedGenre
        : _selectedRequester;
    final title = isAlphabet
        ? 'Ir para letra'
        : isGenre
        ? 'Selecionar Gênero'
        : 'Selecionar Quem Pediu';
    bool jumped = false;
    void choose(String chosen) {
      setState(() {
        if (isAlphabet) {
          _navIndex = 0;
          _selectedIndex = positions[chosen]!;
          jumped = true;
        } else {
          if (isGenre) {
            _selectedGenre = chosen;
          } else {
            _selectedRequester = chosen;
          }
          _selectedIndex = 0;
        }
      });
    }

    int focusedIdx = items
        .indexOf(current)
        .clamp(0, math.max(0, items.length - 1));
    final pickerScroll = ScrollController(
      initialScrollOffset: isAlphabet
          ? math.max(0.0, focusedIdx * 50.0 - 100.0)
          : 0.0,
    );
    final modalScopeNode = FocusScopeNode();
    final modalKeyNode = FocusNode();

    _keyboardFocusNode.unfocus();
    setState(() => _isModalOpen = true);

    try {
      await KaraogoDialogs.show<void>(
        context: context,
        useRootNavigator: true,
        barrierDismissible: true,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setModalState) {
            final screenSize = MediaQuery.sizeOf(ctx);
            final dialogWidth = (screenSize.width * 0.85).clamp(280.0, 420.0);
            final dialogHeight = (screenSize.height * 0.52).clamp(200.0, 340.0);

            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (ctx.mounted && !modalKeyNode.hasFocus) {
                modalScopeNode.requestFocus(modalKeyNode);
              }
            });

            return FocusScope(
              node: modalScopeNode,
              autofocus: true,
              child: Focus(
                focusNode: modalKeyNode,
                autofocus: true,
                onKeyEvent: (node, event) {
                  if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
                    return KeyEventResult.handled;
                  }
                  final key = event.logicalKey;

                  if (key == LogicalKeyboardKey.escape ||
                      key == LogicalKeyboardKey.goBack ||
                      key == LogicalKeyboardKey.browserBack ||
                      key == LogicalKeyboardKey.backspace) {
                    if (event is KeyDownEvent) {
                      Navigator.of(ctx).pop();
                    }
                    return KeyEventResult.handled;
                  }

                  if (key == LogicalKeyboardKey.arrowDown) {
                    final next = (focusedIdx + 1).clamp(0, items.length);
                    setModalState(() => focusedIdx = next);
                    if (next < items.length && pickerScroll.hasClients) {
                      pickerScroll.jumpTo(
                        (next * 50.0 - 100.0).clamp(
                          0.0,
                          pickerScroll.position.maxScrollExtent,
                        ),
                      );
                    }
                    return KeyEventResult.handled;
                  }

                  if (key == LogicalKeyboardKey.arrowUp) {
                    final prev = (focusedIdx - 1).clamp(0, items.length);
                    setModalState(() => focusedIdx = prev);
                    if (prev < items.length && pickerScroll.hasClients) {
                      pickerScroll.jumpTo(
                        (prev * 50.0 - 100.0).clamp(
                          0.0,
                          pickerScroll.position.maxScrollExtent,
                        ),
                      );
                    }
                    return KeyEventResult.handled;
                  }

                  if (key == LogicalKeyboardKey.arrowLeft ||
                      key == LogicalKeyboardKey.arrowRight) {
                    return KeyEventResult.handled;
                  }

                  if (event is KeyDownEvent &&
                      (key == LogicalKeyboardKey.enter ||
                          key == LogicalKeyboardKey.select ||
                          key == LogicalKeyboardKey.numpadEnter ||
                          key == LogicalKeyboardKey.gameButtonA ||
                          key == LogicalKeyboardKey.space)) {
                    if (focusedIdx >= items.length) {
                      Navigator.of(ctx).pop();
                      return KeyEventResult.handled;
                    }
                    final chosen = items[focusedIdx];
                    choose(chosen);
                    Navigator.of(ctx).pop();
                    _scrollToSelectedCenter(immediate: true);
                    return KeyEventResult.handled;
                  }

                  return KeyEventResult.handled;
                },
                child: KaraogoModal(
                  backgroundColor: const Color(0xFF151034),
                  insetPadding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 16,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: const BorderSide(
                      color: Color(0xFFA855F7),
                      width: 1.6,
                    ),
                  ),
                  title: Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      ExcludeFocus(
                        child: IconButton(
                          onPressed: () => Navigator.of(ctx).pop(),
                          icon: const Icon(
                            Icons.close_rounded,
                            color: Colors.white70,
                          ),
                        ),
                      ),
                    ],
                  ),
                  content: SizedBox(
                    width: dialogWidth,
                    height: dialogHeight,
                    child: ListView.separated(
                      controller: pickerScroll,
                      itemCount: items.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 6),
                      itemBuilder: (_, i) {
                        final opt = items[i];
                        final isFocused = i == focusedIdx;
                        final isCurrent = opt == current;
                        return ExcludeFocus(
                          child: InkWell(
                            onTap: () {
                              choose(opt);
                              Navigator.of(ctx).pop();
                              _scrollToSelectedCenter(immediate: true);
                            },
                            borderRadius: BorderRadius.circular(12),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 11,
                              ),
                              decoration: BoxDecoration(
                                color: isFocused
                                    ? const Color(
                                        0xFF9333EA,
                                      ).withValues(alpha: 0.45)
                                    : Colors.white.withValues(alpha: 0.05),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: isFocused
                                      ? const Color(0xFF38BDF8)
                                      : Colors.transparent,
                                  width: 1.6,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      opt == 'TODOS' ? 'Todos' : opt,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: isCurrent
                                            ? const Color(0xFFEC4899)
                                            : Colors.white,
                                        fontWeight: isCurrent || isFocused
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                  if (isCurrent)
                                    const Icon(
                                      Icons.check_rounded,
                                      color: Color(0xFFEC4899),
                                      size: 18,
                                    ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  actions: [
                    ExcludeFocus(
                      child: SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: () => Navigator.of(ctx).pop(),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            backgroundColor: focusedIdx == items.length
                                ? const Color(
                                    0xFF38BDF8,
                                  ).withValues(alpha: 0.25)
                                : Colors.white.withValues(alpha: 0.05),
                            side: BorderSide(
                              color: focusedIdx == items.length
                                  ? const Color(0xFF38BDF8)
                                  : Colors.white.withValues(alpha: 0.25),
                              width: focusedIdx == items.length ? 2.0 : 1.0,
                            ),
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          icon: const Icon(Icons.close_rounded, size: 18),
                          label: const Text(
                            'Fechar',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      );
    } finally {
      pickerScroll.dispose();
      modalKeyNode.dispose();
      modalScopeNode.dispose();
      if (mounted) {
        setState(() {
          _isModalOpen = false;
          _focusZone = jumped ? 1 : 0;
          _sidebarFocusIndex = isAlphabet
              ? 7
              : isGenre
              ? 4
              : 5;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _keyboardFocusNode.requestFocus();
            if (jumped) _scrollToSelectedCenter(immediate: true);
          }
        });
      }
    }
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
          _focusZone = widget.queue.isEmpty ? 0 : 1;
          _queueAction = 0;
        });
        break;
      case 2:
        _openServerCatalogModal();
        break;
      case 3:
        _openSettingsDialog();
        break;
      case 4:
        setState(() => _navIndex = 0);
        _openFilterPickerDialog(isGenre: true);
        break;
      case 5:
        setState(() => _navIndex = 0);
        _openFilterPickerDialog(isGenre: false);
        break;
      case 6:
        setState(() {
          _navIndex = 0;
          _onlyFavorites = !_onlyFavorites;
          _selectedIndex = 0;
          if (_sidebarFocusIndex > _maxSidebarIndex) {
            _sidebarFocusIndex = _maxSidebarIndex;
          }
        });
        _scrollToSelectedCenter(immediate: true);
        break;
      case 7:
        setState(() => _navIndex = 0);
        _openFilterPickerDialog(isGenre: false, isAlphabet: true);
        break;
      case 8:
        _clearAllFilters();
        break;
    }
  }

  void _activateRightAction(SongMetadata song) {
    final canDelete = song.slug != 'demo_track';
    final favIdx = 0;
    final deleteIdx = canDelete ? 1 : -1;
    final singIdx = canDelete ? 2 : 1;
    final queueIdx = canDelete ? 3 : 2;

    if (_actionFocusIndex == favIdx) {
      _toggleFavorite(song);
    } else if (_actionFocusIndex == deleteIdx) {
      widget.onDeleteSong(song.slug).then((_) {
        _showSnack('Música removida do armazenamento.');
      });
    } else if (_actionFocusIndex == singIdx) {
      _pauseLobbyForSinging(song);
    } else if (_actionFocusIndex == queueIdx) {
      final added = widget.onEnqueue(song, 'KaraoGo');
      _showSnack(added ? '"${song.title}" adicionada à fila!' : 'Música já na fila para este cantor ou fila cheia.');
    }
  }

  void _scrollToSelectedCenter({bool immediate = false}) {
    _scrollImmediate = _scrollImmediate || immediate;
    if (_scrollScheduled) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      final immediate = _scrollImmediate;
      _scrollImmediate = false;
      if (!mounted || !_listScrollController.hasClients) return;

      final scale = KaraogoScale.of(context);
      final rowExtent = _computeSongRowExtent(scale);
      final position = _listScrollController.position;
      final viewport = position.viewportDimension;
      final maxScroll = position.maxScrollExtent;
      if (maxScroll <= 0) return;

      final itemTop = _selectedIndex * rowExtent;
      final itemCenter = itemTop + (rowExtent * 0.5);
      final visibleTop = position.pixels;

      final comfortTop = visibleTop + (viewport * 0.25);
      final comfortBottom = visibleTop + (viewport * 0.75);

      if (!immediate &&
          itemCenter >= comfortTop &&
          itemCenter <= comfortBottom) {
        return;
      }

      final targetOffset = (itemCenter - (viewport * 0.5)).clamp(
        0.0,
        maxScroll,
      );

      if ((targetOffset - position.pixels).abs() < 2.0) return;

      if (immediate) {
        _listScrollController.jumpTo(targetOffset);
      } else {
        _listScrollController.animateTo(
          targetOffset,
          duration: Duration(milliseconds: _lowPower ? 100 : 240),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  void _moveSelection(int delta, int total) {
    if (total == 0) return;
    final next = (_selectedIndex.clamp(0, total - 1).toInt() + delta) % total;
    if (next == _selectedIndex) return;
    setState(() => _selectedIndex = next);
    _scrollToSelectedCenter();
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
        backgroundColor: isError
            ? const Color(0xFFBE123C)
            : const Color(0xFF7E22CE),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  /// Logo oficial dos cachorrinhos + nome karaoGo com escala ampla e nitida
  Widget _buildBrandLogo({
    required double height,
    double zoom = 1.15,
    Alignment alignment = Alignment.center,
  }) {
    final scale = KaraogoScale.of(context);
    return SizedBox(
      height: height,
      child: Align(
        alignment: alignment,
        child: ClipRect(
          child: Transform.scale(
            scale: 1.0,
            child: Image.asset(
              'assets/images/logo-karaogo2.webp',
              height: height,
              fit: BoxFit.contain,
              filterQuality: _lowPower ? FilterQuality.low : FilterQuality.high,
              errorBuilder: (_, __, ___) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [Color(0xFF9333EA), Color(0xFFEC4899)],
                      ),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(
                      Icons.mic_external_on_rounded,
                      color: Colors.white,
                      size: 18,
                    ),
                  ),
                  const SizedBox(width: 8),
                  RichText(
                    text: TextSpan(
                      style: TextStyle(
                        fontSize: scale.sp(20),
                        fontWeight: FontWeight.w800,
                      ),
                      children: const [
                        TextSpan(
                          text: 'karao',
                          style: TextStyle(color: Colors.white),
                        ),
                        TextSpan(
                          text: 'Go',
                          style: TextStyle(color: Color(0xFFEC4899)),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _defaultCoverThumb(
    String slug, {
    double width = 56,
    double height = 44,
    double radius = 10,
  }) {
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
          child: const Icon(
            Icons.music_note_rounded,
            color: Colors.white,
            size: 22,
          ),
        ),
      ),
    );
  }

  Future<void> _openServerCatalogModal() async {
    if (_isModalOpen || !mounted) return;

    List<RemoteSongInfo> remoteSongs = [];
    final Set<String> installedSlugs = widget.catalog
        .map((c) => c.slug)
        .toSet();
    bool loading = true;
    String? errorMsg;
    String? statusBanner;
    bool statusIsError = false;
    String? downloadingSlug;
    int focusArea = 1;
    int focusedRow = 0;
    final modalScrollCtrl = ScrollController();
    final modalScopeNode = FocusScopeNode();
    final modalFocus = FocusNode();

    void scrollToRow(int rowIdx) {
      if (!modalScrollCtrl.hasClients) return;
      const double rowExtent = 72.0;
      final viewport = modalScrollCtrl.position.viewportDimension;
      final maxScroll = modalScrollCtrl.position.maxScrollExtent;
      final target = ((rowIdx * rowExtent) - (viewport * 0.35)).clamp(
        0.0,
        maxScroll,
      );
      modalScrollCtrl.animateTo(
        target,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
      );
    }

    bool didInitialFetch = false;
    _keyboardFocusNode.unfocus();
    setState(() => _isModalOpen = true);

    try {
      await KaraogoDialogs.show<void>(
        context: context,
        useRootNavigator: true,
        builder: (ctx) {
          return StatefulBuilder(
            builder: (ctx, setModalState) {
              final screenSize = MediaQuery.sizeOf(ctx);
              final isNarrowModal = screenSize.width < 680;
              final modalWidth = (screenSize.width * 0.92).clamp(300.0, 880.0);
              final modalHeight = (screenSize.height * 0.86).clamp(
                320.0,
                620.0,
              );

              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (ctx.mounted &&
                    (ModalRoute.of(ctx)?.isCurrent ?? false) &&
                    !modalFocus.hasFocus) {
                  modalScopeNode.requestFocus(modalFocus);
                }
              });

              Future<void> loadList() async {
                setModalState(() {
                  loading = true;
                  errorMsg = null;
                });
                try {
                  final list = await widget.repository.fetchRemoteCatalog(
                    widget.serverUrl,
                  );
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
                          : SongRepository.defaultServerUrl;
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
                  await widget.repository.downloadAndInstallSong(
                    widget.serverUrl,
                    r.slug,
                  );
                  await widget.onCatalogRefresh(selectSlug: r.slug);
                  if (ctx.mounted) {
                    setModalState(() {
                      downloadingSlug = null;
                      installedSlugs.add(r.slug);
                      statusBanner =
                          '"${r.title}" salva em: $_activeStorageLabel';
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
                  : SongRepository.defaultServerUrl;
              final baseClean = rawBaseClean.replaceAll(RegExp(r'/+$'), '');

              return FocusScope(
                node: modalScopeNode,
                autofocus: true,
                child: Focus(
                  focusNode: modalFocus,
                  autofocus: true,
                  onKeyEvent: (node, event) {
                    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
                      return KeyEventResult.handled;
                    }
                    final key = event.logicalKey;
                    if (key == LogicalKeyboardKey.escape ||
                        key == LogicalKeyboardKey.goBack ||
                        key == LogicalKeyboardKey.browserBack ||
                        key == LogicalKeyboardKey.backspace) {
                      if (event is KeyDownEvent) {
                        Navigator.of(ctx).pop();
                      }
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
                        if (remoteSongs.isNotEmpty) {
                          scrollToRow(remoteSongs.length - 1);
                        }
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

                    if (event is KeyDownEvent &&
                        (key == LogicalKeyboardKey.enter ||
                            key == LogicalKeyboardKey.select ||
                            key == LogicalKeyboardKey.numpadEnter ||
                            key == LogicalKeyboardKey.gameButtonA ||
                            key == LogicalKeyboardKey.space)) {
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

                    return KeyEventResult.handled;
                  },
                  child: Dialog(
                    backgroundColor: Colors.transparent,
                    insetPadding: EdgeInsets.symmetric(
                      horizontal: isNarrowModal ? 12 : 28,
                      vertical: isNarrowModal ? 12 : 22,
                    ),
                    child: KaraogoModalPanel(
                      width: modalWidth,
                      height: modalHeight,
                      padding: EdgeInsets.all(isNarrowModal ? 14 : 22),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [Color(0xFF151034), Color(0xFF0E0B24)],
                        ),
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(
                          color: const Color(0xFFA855F7),
                          width: 1.8,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(
                              0xFF9333EA,
                            ).withValues(alpha: 0.38),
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
                                width: isNarrowModal ? 40 : 48,
                                height: isNarrowModal ? 40 : 48,
                                decoration: const BoxDecoration(
                                  shape: BoxShape.circle,
                                  gradient: LinearGradient(
                                    colors: [
                                      Color(0xFF9333EA),
                                      Color(0xFFEC4899),
                                    ],
                                  ),
                                ),
                                child: Icon(
                                  Icons.cloud_download_rounded,
                                  color: Colors.white,
                                  size: isNarrowModal ? 22 : 26,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Baixar do YouTube / Servidor',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: isNarrowModal ? 17 : 22,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'Destino ativo: $_activeStorageLabel',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Color(0xFF38BDF8),
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              ExcludeFocus(
                                child: IconButton(
                                  onPressed: () => Navigator.of(ctx).pop(),
                                  icon: const Icon(
                                    Icons.close_rounded,
                                    color: Colors.white70,
                                    size: 24,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              const Icon(
                                Icons.storage_rounded,
                                color: Color(0xFFA855F7),
                                size: 19,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Disponíveis no Servidor',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: isNarrowModal ? 14 : 16,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              ExcludeFocus(
                                child: OutlinedButton.icon(
                                  onPressed: loading
                                      ? null
                                      : () {
                                          setModalState(() => focusArea = 0);
                                          loadList();
                                        },
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.white,
                                    backgroundColor: focusArea == 0
                                        ? const Color(
                                            0xFF38BDF8,
                                          ).withValues(alpha: 0.25)
                                        : null,
                                    side: BorderSide(
                                      color: focusArea == 0
                                          ? const Color(0xFF38BDF8)
                                          : Colors.white.withValues(
                                              alpha: 0.25,
                                            ),
                                      width: focusArea == 0 ? 2.0 : 1.0,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 8,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                  ),
                                  icon: const Icon(
                                    Icons.refresh_rounded,
                                    size: 17,
                                  ),
                                  label: const Text(
                                    'Atualizar',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (statusBanner != null) ...[
                            const SizedBox(height: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                color: statusIsError
                                    ? const Color(
                                        0xFFBE123C,
                                      ).withValues(alpha: 0.28)
                                    : const Color(
                                        0xFF10B981,
                                      ).withValues(alpha: 0.22),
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
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          const SizedBox(height: 10),
                          Expanded(
                            child: loading
                                ? const Center(
                                    child: CircularProgressIndicator(
                                      color: Color(0xFFEC4899),
                                    ),
                                  )
                                : errorMsg != null
                                ? Center(
                                    child: Text(
                                      errorMsg!,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: Colors.white70,
                                        fontSize: 14,
                                      ),
                                    ),
                                  )
                                : remoteSongs.isEmpty
                                ? const Center(
                                    child: Text(
                                      'Nenhuma música disponível no servidor no momento.',
                                      style: TextStyle(
                                        color: Colors.white54,
                                        fontSize: 14,
                                      ),
                                    ),
                                  )
                                : ListView.separated(
                                    controller: modalScrollCtrl,
                                    itemCount: remoteSongs.length,
                                    separatorBuilder: (_, __) =>
                                        const SizedBox(height: 8),
                                    itemBuilder: (_, i) {
                                      final r = remoteSongs[i];
                                      final installed = installedSlugs.contains(
                                        r.slug,
                                      );
                                      final isRowFocused =
                                          focusArea == 1 && i == focusedRow;
                                      final isDownloading =
                                          downloadingSlug == r.slug;

                                      return ExcludeFocus(
                                        child: InkWell(
                                          onTap: () => setModalState(() {
                                            focusArea = 1;
                                            focusedRow = i;
                                          }),
                                          borderRadius: BorderRadius.circular(
                                            14,
                                          ),
                                          child: AnimatedContainer(
                                            duration: const Duration(
                                              milliseconds: 140,
                                            ),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 10,
                                              vertical: 8,
                                            ),
                                            decoration: BoxDecoration(
                                              gradient: isRowFocused
                                                  ? LinearGradient(
                                                      colors: [
                                                        const Color(
                                                          0xFF9333EA,
                                                        ).withValues(
                                                          alpha: 0.36,
                                                        ),
                                                        const Color(
                                                          0xFFEC4899,
                                                        ).withValues(
                                                          alpha: 0.16,
                                                        ),
                                                      ],
                                                    )
                                                  : null,
                                              color: isRowFocused
                                                  ? null
                                                  : Colors.white.withValues(
                                                      alpha: 0.04,
                                                    ),
                                              borderRadius:
                                                  BorderRadius.circular(14),
                                              border: Border.all(
                                                color: isRowFocused
                                                    ? const Color(0xFF38BDF8)
                                                    : Colors.white.withValues(
                                                        alpha: 0.08,
                                                      ),
                                                width: isRowFocused ? 1.8 : 1.0,
                                              ),
                                            ),
                                            child: Row(
                                              children: [
                                                ClipRRect(
                                                  borderRadius:
                                                      BorderRadius.circular(10),
                                                  child: r.hasCover
                                                      ? Image.network(
                                                          '$baseClean/api/songs/${r.slug}/cover',
                                                          width: isNarrowModal
                                                              ? 48
                                                              : 64,
                                                          height: isNarrowModal
                                                              ? 40
                                                              : 46,
                                                          fit: BoxFit.cover,
                                                          errorBuilder:
                                                              (
                                                                _,
                                                                __,
                                                                ___,
                                                              ) => _defaultCoverThumb(
                                                                r.slug,
                                                                width:
                                                                    isNarrowModal
                                                                    ? 48
                                                                    : 64,
                                                                height:
                                                                    isNarrowModal
                                                                    ? 40
                                                                    : 46,
                                                              ),
                                                        )
                                                      : _defaultCoverThumb(
                                                          r.slug,
                                                          width: isNarrowModal
                                                              ? 48
                                                              : 64,
                                                          height: isNarrowModal
                                                              ? 40
                                                              : 46,
                                                        ),
                                                ),
                                                const SizedBox(width: 10),
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Text(
                                                        r.title,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          color: Colors.white,
                                                          fontSize:
                                                              isNarrowModal
                                                              ? 14
                                                              : 15.5,
                                                          fontWeight:
                                                              FontWeight.w700,
                                                        ),
                                                      ),
                                                      const SizedBox(height: 2),
                                                      Text(
                                                        isNarrowModal
                                                            ? '${r.genre} • ${_formatDuration(r.durationSec)}'
                                                            : '${r.requestedBy} • ${r.genre}',
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: const TextStyle(
                                                          color: Colors.white60,
                                                          fontSize: 12,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                                if (!isNarrowModal) ...[
                                                  const SizedBox(width: 10),
                                                  Row(
                                                    children: [
                                                      const Icon(
                                                        Icons
                                                            .access_time_rounded,
                                                        color: Colors.white54,
                                                        size: 15,
                                                      ),
                                                      const SizedBox(width: 4),
                                                      Text(
                                                        _formatDuration(
                                                          r.durationSec,
                                                        ),
                                                        style: const TextStyle(
                                                          color: Colors.white70,
                                                          fontSize: 12.5,
                                                        ),
                                                      ),
                                                      const SizedBox(width: 12),
                                                      Text(
                                                        '${r.sizeMb.toStringAsFixed(2)} MB',
                                                        style: const TextStyle(
                                                          color: Colors.white70,
                                                          fontSize: 12.5,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ],
                                                const SizedBox(width: 10),
                                                installed
                                                    ? Container(
                                                        padding:
                                                            const EdgeInsets.symmetric(
                                                              horizontal: 12,
                                                              vertical: 7,
                                                            ),
                                                        decoration: BoxDecoration(
                                                          color: Colors.white
                                                              .withValues(
                                                                alpha: 0.1,
                                                              ),
                                                          borderRadius:
                                                              BorderRadius.circular(
                                                                20,
                                                              ),
                                                        ),
                                                        child: const Row(
                                                          mainAxisSize:
                                                              MainAxisSize.min,
                                                          children: [
                                                            Icon(
                                                              Icons
                                                                  .check_rounded,
                                                              color: Color(
                                                                0xFF38BDF8,
                                                              ),
                                                              size: 16,
                                                            ),
                                                            SizedBox(width: 4),
                                                            Text(
                                                              'Salva',
                                                              style: TextStyle(
                                                                color: Colors
                                                                    .white,
                                                                fontSize: 12,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w600,
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                      )
                                                    : Container(
                                                        decoration: BoxDecoration(
                                                          gradient:
                                                              const LinearGradient(
                                                                colors: [
                                                                  Color(
                                                                    0xFF9333EA,
                                                                  ),
                                                                  Color(
                                                                    0xFFEC4899,
                                                                  ),
                                                                ],
                                                              ),
                                                          borderRadius:
                                                              BorderRadius.circular(
                                                                20,
                                                              ),
                                                        ),
                                                        child: ElevatedButton.icon(
                                                          onPressed:
                                                              isDownloading
                                                              ? null
                                                              : () =>
                                                                    triggerDownload(
                                                                      r,
                                                                    ),
                                                          style: ElevatedButton.styleFrom(
                                                            backgroundColor:
                                                                Colors
                                                                    .transparent,
                                                            shadowColor: Colors
                                                                .transparent,
                                                            foregroundColor:
                                                                Colors.white,
                                                            padding:
                                                                EdgeInsets.symmetric(
                                                                  horizontal:
                                                                      isNarrowModal
                                                                      ? 12
                                                                      : 16,
                                                                  vertical: 8,
                                                                ),
                                                            shape: RoundedRectangleBorder(
                                                              borderRadius:
                                                                  BorderRadius.circular(
                                                                    20,
                                                                  ),
                                                            ),
                                                          ),
                                                          icon: isDownloading
                                                              ? const SizedBox(
                                                                  width: 14,
                                                                  height: 14,
                                                                  child: CircularProgressIndicator(
                                                                    strokeWidth:
                                                                        2,
                                                                    color: Colors
                                                                        .white,
                                                                  ),
                                                                )
                                                              : const Icon(
                                                                  Icons
                                                                      .download_rounded,
                                                                  size: 16,
                                                                ),
                                                          label: Text(
                                                            isDownloading
                                                                ? '...'
                                                                : 'Baixar',
                                                            style:
                                                                const TextStyle(
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .w700,
                                                                  fontSize:
                                                                      12.5,
                                                                ),
                                                          ),
                                                        ),
                                                      ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              const Icon(
                                Icons.folder_open_rounded,
                                color: Color(0xFFA855F7),
                                size: 20,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Destino: $_activeStorageLabel',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12,
                                    height: 1.3,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              ExcludeFocus(
                                child: OutlinedButton.icon(
                                  onPressed: () => Navigator.of(ctx).pop(),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.white,
                                    backgroundColor: focusArea == 2
                                        ? const Color(
                                            0xFF38BDF8,
                                          ).withValues(alpha: 0.25)
                                        : null,
                                    side: BorderSide(
                                      color: focusArea == 2
                                          ? const Color(0xFF38BDF8)
                                          : Colors.white.withValues(alpha: 0.3),
                                      width: focusArea == 2 ? 2.0 : 1.0,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 16,
                                      vertical: 10,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(22),
                                    ),
                                  ),
                                  icon: const Icon(
                                    Icons.close_rounded,
                                    size: 18,
                                  ),
                                  label: const Text(
                                    'Fechar',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          );
        },
      );
    } finally {
      modalScrollCtrl.dispose();
      modalFocus.dispose();
      modalScopeNode.dispose();
      if (mounted) {
        setState(() => _isModalOpen = false);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _keyboardFocusNode.requestFocus();
        });
      }
    }
  }

  Widget _emptyAction(
    int index,
    String label,
    IconData icon,
    VoidCallback action,
  ) {
    final focused =
        _focusZone == 1 &&
        index == _emptyActionIndex.clamp(0, _hasActiveFilters ? 2 : 1);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: OutlinedButton.icon(
        onPressed: () {
          setState(() {
            _focusZone = 1;
            _emptyActionIndex = index;
          });
          action();
        },
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.white,
          backgroundColor: focused
              ? const Color(0xFF9333EA)
              : const Color(0xFF151034),
          side: BorderSide(
            color: focused ? const Color(0xFF38BDF8) : Colors.white24,
            width: focused ? 2 : 1,
          ),
        ),
        icon: Icon(icon),
        label: Text(label),
      ),
    );
  }

  Future<String?> _pickAndroidFolder(BuildContext parent) async {
    return KaraogoDialogs.show<String>(
      context: parent,
      builder: (_) => const _KaraogoStoragePicker(),
    );
  }

  Future<void> _openSettingsDialog() async {
    if (_isModalOpen) return;

    String selectedFolder = widget.sdCardPath;
    double tempLobbyVol = _lobbyVolume;
    int cfgFocus = 0;
    int lastDeviceFocus = 4;
    int lastActionFocus = 2;
    final android = !kIsWeb && Platform.isAndroid;
    const deviceChannel = MethodChannel('karaoke/permissions');
    Future<void> deviceAction(String method) async {
      try {
        if (method == 'diagnostics') {
          final data = await deviceChannel.invokeMapMethod<String, dynamic>(method);
          if (!mounted || data == null) return;
          _showSnack('RAM livre: ${data['ramAvailableMb']} MB / ${data['ramTotalMb']} MB | App: ${data['appPssMb']} MB | Estado térmico: ${data['thermalStatus']} | Arquivos: ${data['storageAllowed'] == true ? 'autorizado' : 'verificar'}');
        } else {
          await deviceChannel.invokeMethod<void>(method);
        }
      } catch (e) {
        if (mounted) _showSnack('Configuração indisponível: $e', isError: true);
      }
    }
    final modalScopeNode = FocusScopeNode();
    final modalFocus = FocusNode();

    Future<void> pickFolder(BuildContext ctx, StateSetter setModalState) async {
      if (kIsWeb) return;
      // ignore: deprecated_member_use
      final picked = Platform.isAndroid
          ? await _pickAndroidFolder(ctx)
          : await FilePicker.getDirectoryPath(
              dialogTitle: 'Selecione a pasta no MicroSD ou Pendrive',
            );
      if (ctx.mounted && picked != null) {
        final normalized = widget.repository.normalizeStoragePath(picked);
        setModalState(() => selectedFolder = normalized);
      }
    }

    bool isSaving = false;

    Future<void> saveAndClose(BuildContext ctx) async {
      if (isSaving) return;

      isSaving = true;

      final effectiveUrl = widget.serverUrl.trim().isNotEmpty
          ? widget.serverUrl.trim()
          : SongRepository.defaultServerUrl;

      final folder = selectedFolder;

      try {
        await widget.repository.saveAppConfig(
          serverUrl: effectiveUrl,
          sdPath: folder,
          lobbyVolume: tempLobbyVol,
        );

        if (!ctx.mounted || !mounted) return;

        Navigator.of(ctx).pop();

        _showSnack('Atualizando biblioteca de músicas...');

        await widget.onSettingsSaved(effectiveUrl, folder);

        if (mounted) {
          _showSnack('Configurações salvas!');
        }
      } catch (e) {
        if (mounted) {
          _showSnack('Erro ao salvar: $e', isError: true);
        }
      } finally {
        isSaving = false;
      }
    }

    _keyboardFocusNode.unfocus();
    setState(() => _isModalOpen = true);

    try {
      await KaraogoDialogs.show<void>(
        context: context,
        useRootNavigator: true,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setModalState) {
            final dialogW = (MediaQuery.sizeOf(ctx).width * 0.88).clamp(
              280.0,
              520.0,
            );

            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (ctx.mounted &&
                  (ModalRoute.of(ctx)?.isCurrent ?? false) &&
                  !modalFocus.hasFocus) {
                modalScopeNode.requestFocus(modalFocus);
              }
            });

            return FocusScope(
              node: modalScopeNode,
              autofocus: true,
              child: Focus(
                focusNode: modalFocus,
                autofocus: true,
                onKeyEvent: (node, event) {
                  if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
                    return KeyEventResult.handled;
                  }
                  final key = event.logicalKey;

                  if (key == LogicalKeyboardKey.escape ||
                      key == LogicalKeyboardKey.goBack ||
                      key == LogicalKeyboardKey.browserBack ||
                      key == LogicalKeyboardKey.backspace) {
                    if (event is KeyDownEvent) {
                      Navigator.of(ctx).pop();
                    }
                    return KeyEventResult.handled;
                  }
                  if (key == LogicalKeyboardKey.arrowDown) {
                    setModalState(() {
                      if (cfgFocus == 0) { cfgFocus = 1; }
                      else if (cfgFocus == 1) { cfgFocus = android ? lastDeviceFocus : lastActionFocus; }
                      else if (cfgFocus >= 4) { lastDeviceFocus = cfgFocus; cfgFocus = lastActionFocus; }
                    });
                    return KeyEventResult.handled;
                  }
                  if (key == LogicalKeyboardKey.arrowUp) {
                    setModalState(() {
                      if (cfgFocus >= 4) { lastDeviceFocus = cfgFocus; cfgFocus = 1; }
                      else if (cfgFocus >= 2) { lastActionFocus = cfgFocus; cfgFocus = android ? lastDeviceFocus : 1; }
                      else { cfgFocus = 0; }
                    });
                    return KeyEventResult.handled;
                  }
                  if (key == LogicalKeyboardKey.arrowLeft) {
                    if (cfgFocus == 1) {
                      final next = (tempLobbyVol - 0.05).clamp(0.0, 1.0);
                      setModalState(() => tempLobbyVol = next);
                      _setLobbyVolume(next);
                    } else if (cfgFocus >= 4) {
                      setModalState(() => cfgFocus = 4 + (cfgFocus - 4 - 1) % 3);
                    } else if (cfgFocus >= 2) {
                      setModalState(() => cfgFocus = cfgFocus == 2 ? 3 : 2);
                    }
                    return KeyEventResult.handled;
                  }
                  if (key == LogicalKeyboardKey.arrowRight) {
                    if (cfgFocus == 1) {
                      final next = (tempLobbyVol + 0.05).clamp(0.0, 1.0);
                      setModalState(() => tempLobbyVol = next);
                      _setLobbyVolume(next);
                    } else if (cfgFocus >= 4) {
                      setModalState(() => cfgFocus = 4 + (cfgFocus - 4 + 1) % 3);
                    } else if (cfgFocus >= 2) {
                      setModalState(() => cfgFocus = cfgFocus == 2 ? 3 : 2);
                    }
                    return KeyEventResult.handled;
                  }
                  if (event is KeyDownEvent &&
                      (key == LogicalKeyboardKey.enter ||
                          key == LogicalKeyboardKey.select ||
                          key == LogicalKeyboardKey.numpadEnter ||
                          key == LogicalKeyboardKey.gameButtonA ||
                          key == LogicalKeyboardKey.space)) {
                    if (cfgFocus == 4) {
                      unawaited(deviceAction('wifiSettings'));
                    } else if (cfgFocus == 5) {
                      unawaited(deviceAction('storageSettings'));
                    } else if (cfgFocus == 6) {
                      unawaited(deviceAction('diagnostics'));
                    } else if (cfgFocus == 0) {
                      pickFolder(ctx, setModalState);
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
                  return KeyEventResult.handled;
                },
                child: KaraogoModal(
                  backgroundColor: const Color(0xFF141132),
                  insetPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 16,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: const BorderSide(
                      color: Color(0xFF9333EA),
                      width: 1.5,
                    ),
                  ),
                  title: const Row(
                    children: [
                      Icon(Icons.settings_rounded, color: Color(0xFFA855F7)),
                      SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Configurações KaraoGO!',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                  content: SizedBox(
                    width: dialogW,
                    child: SingleChildScrollView(
                      child: ExcludeFocus(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text(
                              'Repositório de Músicas (MicroSD / Pendrive):',
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: cfgFocus == 0
                                    ? const Color(
                                        0xFF38BDF8,
                                      ).withValues(alpha: 0.14)
                                    : Colors.white.withValues(alpha: 0.06),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: cfgFocus == 0
                                      ? const Color(0xFF38BDF8)
                                      : const Color(
                                          0xFF38BDF8,
                                        ).withValues(alpha: 0.35),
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
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: ElevatedButton.icon(
                                          onPressed: kIsWeb
                                              ? null
                                              : () {
                                                  setModalState(
                                                    () => cfgFocus = 0,
                                                  );
                                                  pickFolder(
                                                    ctx,
                                                    setModalState,
                                                  );
                                                },
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor: const Color(
                                              0xFF38BDF8,
                                            ),
                                            foregroundColor: const Color(
                                              0xFF090A18,
                                            ),
                                          ),
                                          icon: const Icon(
                                            Icons.folder_open_rounded,
                                            size: 18,
                                          ),
                                          label: const Text(
                                            'Selecionar Pasta',
                                            style: TextStyle(
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ),
                                      ),
                                      if (selectedFolder.isNotEmpty) ...[
                                        const SizedBox(width: 8),
                                        IconButton(
                                          tooltip: 'Limpar seleção',
                                          icon: const Icon(
                                            Icons.clear_rounded,
                                            color: Colors.white60,
                                          ),
                                          onPressed: () => setModalState(
                                            () => selectedFolder = '',
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 16),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: cfgFocus == 1
                                    ? const Color(
                                        0xFF38BDF8,
                                      ).withValues(alpha: 0.14)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: cfgFocus == 1
                                      ? const Color(0xFF38BDF8)
                                      : Colors.transparent,
                                  width: 1.6,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      IconButton(
                                        padding: EdgeInsets.zero,
                                        constraints: const BoxConstraints(),
                                        icon: Icon(
                                          tempLobbyVol == 0
                                              ? Icons.volume_off_rounded
                                              : Icons.volume_up_rounded,
                                          color: const Color(0xFFEC4899),
                                          size: 22,
                                        ),
                                        onPressed: () {
                                          final next = tempLobbyVol > 0
                                              ? 0.0
                                              : 0.45;
                                          setModalState(() {
                                            cfgFocus = 1;
                                            tempLobbyVol = next;
                                          });
                                          _setLobbyVolume(next);
                                        },
                                      ),
                                      const SizedBox(width: 10),
                                      const Expanded(
                                        child: Text(
                                          'Volume da Música da Tela',
                                          style: TextStyle(
                                            color: Colors.white70,
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        '${(tempLobbyVol * 100).round()}%',
                                        style: const TextStyle(
                                          color: Color(0xFF38BDF8),
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13,
                                        ),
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
                            if (android) ...[
                              const SizedBox(height: 12),
                              Wrap(spacing: 8, runSpacing: 8, children: [
                      for (final item in [(4, 'Wi-Fi', 'wifiSettings'), (5, 'Permissões', 'storageSettings'), (6, 'Diagnóstico', 'diagnostics')])
                        ExcludeFocus(child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            backgroundColor: cfgFocus == item.$1 ? const Color(0xFF164E63) : const Color(0xFF141132),
                            foregroundColor: Colors.white,
                            side: BorderSide(color: cfgFocus == item.$1 ? const Color(0xFF67E8F9) : Colors.white24, width: cfgFocus == item.$1 ? 3 : 1),
                          ),
                          onPressed: () { setModalState(() => cfgFocus = item.$1); unawaited(deviceAction(item.$3)); },
                          child: Text(item.$2),
                        )),
                              ]),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                  actions: [
                    ExcludeFocus(
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white70,
                          backgroundColor: cfgFocus == 2
                              ? const Color(0xFF38BDF8).withValues(alpha: 0.22)
                              : null,
                          side: BorderSide(
                            color: cfgFocus == 2
                                ? const Color(0xFF38BDF8)
                                : Colors.transparent,
                            width: 1.8,
                          ),
                        ),
                        onPressed: () => Navigator.of(ctx).pop(),
                        child: const Text('Cancelar'),
                      ),
                    ),
                    ExcludeFocus(
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          side: BorderSide(
                            color: cfgFocus == 3
                                ? const Color(0xFF38BDF8)
                                : Colors.transparent,
                            width: 2.2,
                          ),
                          backgroundColor: const Color(0xFF9333EA),
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () => saveAndClose(ctx),
                        child: const Text(
                          'Salvar',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      );
    } finally {
      modalFocus.dispose();
      modalScopeNode.dispose();
      if (mounted) {
        setState(() => _isModalOpen = false);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _keyboardFocusNode.requestFocus();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final songs = _filteredSongs;
    final safeIdx = songs.isEmpty
        ? 0
        : _selectedIndex.clamp(0, songs.length - 1);
    final SongMetadata? selectedSong = songs.isNotEmpty ? songs[safeIdx] : null;

    return KeyboardListener(
      focusNode: _keyboardFocusNode,
      autofocus: true,
      onKeyEvent: (event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) return;
        if (_isModalOpen || !(ModalRoute.of(context)?.isCurrent ?? true)) {
          return;
        }
        final key = event.logicalKey;

        if (_navIndex == 1) {
          final activate = event is KeyDownEvent && [
            LogicalKeyboardKey.enter, LogicalKeyboardKey.select,
            LogicalKeyboardKey.numpadEnter, LogicalKeyboardKey.gameButtonA,
          ].contains(key);
          if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack) {
            setState(() { _navIndex = 0; _focusZone = 0; _sidebarFocusIndex = 0; });
            return;
          }
          if (_focusZone == 0 || widget.queue.isEmpty) {
            if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown) {
              setState(() {
                _focusZone = 0;
                _sidebarFocusIndex = (_sidebarFocusIndex + (key == LogicalKeyboardKey.arrowDown ? 1 : -1)) % (_maxSidebarIndex + 1);
              });
            } else if (key == LogicalKeyboardKey.arrowRight && widget.queue.isNotEmpty) {
              setState(() { _focusZone = 1; _queueAction = 0; });
            } else if (activate) {
              _activateSidebarItem(_sidebarFocusIndex);
            }
            return;
          }
          final index = _queueIndex.clamp(0, widget.queue.length - 1).toInt();
          if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.arrowUp) {
            setState(() => _queueIndex = (index + (key == LogicalKeyboardKey.arrowDown ? 1 : -1)) % widget.queue.length);
            if (_queueScroll.hasClients) {
              _queueScroll.jumpTo((_queueIndex * 84.0).clamp(0.0, _queueScroll.position.maxScrollExtent).toDouble());
            }
          } else if (key == LogicalKeyboardKey.arrowLeft) {
            setState(() {
              if (_queueAction == 1) { _queueAction = 0; }
              else { _focusZone = 0; _sidebarFocusIndex = 1; }
            });
          } else if (key == LogicalKeyboardKey.arrowRight) {
            setState(() => _queueAction = 1);
          } else if (activate) {
            final entry = widget.queue[index];
            if (_queueAction == 0) {
              widget.onRemoveQueueAt(index);
              _pauseLobbyForSinging(entry.song, singer: entry.singerName);
            } else {
              _removeQueueEntry(entry);
            }
          }
          return;
        }

        if (_isEditingSearch || _searchTextFocusNode.hasFocus) {
          if (key == LogicalKeyboardKey.arrowDown) {
            _exitSearchEditMode(nextZone: 1);
            _scrollToSelectedCenter(immediate: true);
          } else if (key == LogicalKeyboardKey.arrowLeft) {
            _exitSearchEditMode(nextZone: 0);
          } else if (key == LogicalKeyboardKey.escape ||
              key == LogicalKeyboardKey.goBack) {
            _exitSearchEditMode(nextZone: 1);
          }
          return;
        }

        if (_focusZone == 3) {
          if (key == LogicalKeyboardKey.arrowDown) {
            setState(() => _focusZone = 1);
            _scrollToSelectedCenter(immediate: true);
          } else if (key == LogicalKeyboardKey.arrowLeft ||
              key == LogicalKeyboardKey.escape ||
              key == LogicalKeyboardKey.goBack) {
            setState(() => _focusZone = 0);
          } else if (key == LogicalKeyboardKey.arrowRight &&
              selectedSong != null) {
            setState(() {
              _focusZone = 2;
              _actionFocusIndex = selectedSong.slug != 'demo_track' ? 2 : 1;
            });
          } else if (event is KeyDownEvent &&
              (key == LogicalKeyboardKey.enter ||
                  key == LogicalKeyboardKey.select ||
                  key == LogicalKeyboardKey.numpadEnter ||
                  key == LogicalKeyboardKey.gameButtonA)) {
            _enterSearchEditMode();
          }
          return;
        }

        if (_focusZone == 1 && _navIndex == 0 && songs.isEmpty) {
          final actions = <VoidCallback>[
            if (_hasActiveFilters) _clearAllFilters,
            _openServerCatalogModal,
            _openSettingsDialog,
          ];
          final index = _emptyActionIndex.clamp(0, actions.length - 1);
          if (key == LogicalKeyboardKey.arrowDown ||
              key == LogicalKeyboardKey.arrowRight) {
            setState(
              () =>
                  _emptyActionIndex = (index + 1) % actions.length,
            );
            return;
          }
          if (key == LogicalKeyboardKey.arrowUp ||
              key == LogicalKeyboardKey.arrowLeft && index > 0) {
            setState(() => _emptyActionIndex = (index - 1) % actions.length);
            return;
          }
          if (event is KeyDownEvent &&
              (key == LogicalKeyboardKey.enter ||
                  key == LogicalKeyboardKey.select ||
                  key == LogicalKeyboardKey.numpadEnter ||
                  key == LogicalKeyboardKey.gameButtonA ||
                  key == LogicalKeyboardKey.space)) {
            actions[index]();
            return;
          }
        }

        if (key == LogicalKeyboardKey.arrowLeft) {
          if (_focusZone == 2 && selectedSong != null &&
              selectedSong.slug != 'demo_track' && _actionFocusIndex <= 1) {
            setState(() => _actionFocusIndex = 1 - _actionFocusIndex);
          } else {
            setState(() {
              if (_focusZone == 1) _sidebarFocusIndex = 7;
              if (_focusZone > 0) _focusZone--;
            });
          }
        } else if (key == LogicalKeyboardKey.arrowRight) {
          if (_focusZone == 0) {
            setState(() => _focusZone = _sidebarFocusIndex == 0 ? 3 : 1);
          } else if (_focusZone == 1 && selectedSong != null) {
            setState(() {
              _focusZone = 2;
              _actionFocusIndex = selectedSong.slug != 'demo_track' ? 2 : 1;
            });
          } else if (_focusZone == 2 && selectedSong != null &&
              selectedSong.slug != 'demo_track' && _actionFocusIndex <= 1) {
            setState(() => _actionFocusIndex = 1 - _actionFocusIndex);
          }
        } else if (key == LogicalKeyboardKey.arrowDown ||
            key == LogicalKeyboardKey.arrowUp) {
          final delta = key == LogicalKeyboardKey.arrowDown ? 1 : -1;
          if (_focusZone == 0) {
            setState(() => _sidebarFocusIndex =
                (_sidebarFocusIndex + delta) % (_maxSidebarIndex + 1));
          } else if (_focusZone == 1) {
            if (_navIndex == 0) _moveSelection(delta, songs.length);
          } else if (_focusZone == 2 && selectedSong != null) {
            final canDelete = selectedSong.slug != 'demo_track';
            final sing = canDelete ? 2 : 1;
            final queue = sing + 1;
            setState(() {
              final row = _actionFocusIndex < sing ? 0 :
                  (_actionFocusIndex == sing ? 1 : 2);
              final nextRow = (row + delta) % 3;
              _actionFocusIndex = nextRow == 0 ? 0 :
                  (nextRow == 1 ? sing : queue);
            });
          }
        } else if (event is KeyDownEvent &&
            (key == LogicalKeyboardKey.escape ||
                key == LogicalKeyboardKey.goBack)) {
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
        } else if (event is KeyDownEvent &&
            (key == LogicalKeyboardKey.enter ||
                key == LogicalKeyboardKey.select ||
                key == LogicalKeyboardKey.numpadEnter ||
                key == LogicalKeyboardKey.gameButtonA)) {
          if (_focusZone == 0) {
            _activateSidebarItem(_sidebarFocusIndex);
          } else if (_focusZone == 1 &&
              selectedSong != null &&
              _navIndex == 0) {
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
          animate: !_lowPower,
          scrimOpacity: 0.25,
          child: SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final w = constraints.maxWidth;
                final h = constraints.maxHeight;
                // 3 faixas de tela:
                // 1) Phone portrait (< 640px): 1 coluna + barra compacta
                // 2) Phone landscape / Tablet (640..1023px): Sidebar + Lista + barra compacta
                // 3) Desktop / TV 52" (>= 1024px): Sidebar + Lista + Preview direito
                final isPhonePortrait = w < 640;
                final showRightCard = w >= 1024 && h >= 440;
                final outerPad = isPhonePortrait
                    ? 8.0
                    : (w >= 1400 ? 22.0 : 14.0);
                final sidebarWidth = (w * 0.19).clamp(196.0, 310.0);

                return Padding(
                  padding: EdgeInsets.all(outerPad),
                  child: isPhonePortrait
                      ? Column(
                          children: [
                            _buildMobileTopHeader(),
                            const SizedBox(height: 8),
                            Expanded(
                              child: _navIndex == 1
                                  ? _buildQueueCenterView()
                                  : _buildCenterCatalogView(
                                      songs,
                                      safeIdx,
                                      showCompactFilters: true,
                                      isNarrowList: true,
                                    ),
                            ),
                            const SizedBox(height: 8),
                            _buildMobileCompactActionBar(selectedSong),
                          ],
                        )
                      : showRightCard
                      ? Row(
                          children: [
                            SizedBox(
                              width: sidebarWidth,
                              child: _buildLeftSidebar(isShortHeight: h < 560),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              flex: 6,
                              child: _navIndex == 1
                                  ? _buildQueueCenterView()
                                  : _buildCenterCatalogView(
                                      songs,
                                      safeIdx,
                                      showCompactFilters: false,
                                      isNarrowList: false,
                                    ),
                            ),
                            const SizedBox(width: 16),
                            Expanded(
                              flex: 4,
                              child: Column(
                                children: [
                                  Expanded(
                                    child: _buildRightPreviewCard(selectedSong),
                                  ),
                                  if (!kIsWeb && h >= 560) ...[
                                    const SizedBox(height: 12),
                                    RemoteQrCard(
                                      serverUrl: widget.remoteUrl,
                                      qrSize: (h * 0.18)
                                          .clamp(104.0, 176.0)
                                          .toDouble(),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        )
                      : Column(
                          children: [
                            Expanded(
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: (w * 0.27).clamp(185.0, 240.0),
                                    child: _buildLeftSidebar(
                                      isShortHeight: h < 540,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: _navIndex == 1
                                        ? _buildQueueCenterView()
                                        : _buildCenterCatalogView(
                                            songs,
                                            safeIdx,
                                            showCompactFilters: false,
                                            isNarrowList: w < 820,
                                          ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 8),
                            _buildMobileCompactActionBar(selectedSong),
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

  Widget _buildMobileTopHeader() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFF0C0922).withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: Row(
        children: [
          Expanded(
            child: _buildBrandLogo(
              height: 46,
              zoom: 1.25,
              alignment: Alignment.centerLeft,
            ),
          ),
          const SizedBox(width: 8),
          TextButton.icon(
            onPressed: () => setState(() => _navIndex = _navIndex == 0 ? 1 : 0),
            style: TextButton.styleFrom(
              foregroundColor: Colors.white,
              backgroundColor: _navIndex == 1
                  ? const Color(0xFF9333EA)
                  : Colors.white.withValues(alpha: 0.08),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            icon: Icon(
              _navIndex == 1
                  ? Icons.library_music_rounded
                  : Icons.queue_music_rounded,
              size: 16,
              color: const Color(0xFFEC4899),
            ),
            label: Text(
              _navIndex == 1 ? 'Lista' : 'Fila (${widget.queue.length})',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLeftSidebar({bool isShortHeight = false}) {
    final scale = KaraogoScale.of(context);
    final hasActiveFilters = _hasActiveFilters;
    final logoHeight = (scale.height * 0.16).clamp(60.0, 132.0);

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: 12,
        vertical: isShortHeight ? 8 : 12,
      ),
      decoration: BoxDecoration(
        color: const Color(0xFF0C0922).withValues(alpha: 0.66),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: _focusZone == 0
              ? const Color(0xFF38BDF8)
              : Colors.white.withValues(alpha: 0.12),
          width: _focusZone == 0 ? 1.8 : 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildBrandLogo(
            height: logoHeight,
            zoom: 1.24,
            alignment: Alignment.center,
          ),
          SizedBox(height: isShortHeight ? 6 : 10),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _sidebarButton(
                    icon: Icons.library_music_rounded,
                    label: 'Biblioteca',
                    active: _navIndex == 0,
                    dpadFocused: _focusZone == 0 && _sidebarFocusIndex == 0,
                    compact: isShortHeight,
                    onTap: () => _activateSidebarItem(0),
                  ),
                  const SizedBox(height: 5),
                  _sidebarButton(
                    icon: Icons.queue_music_rounded,
                    label: 'Fila (${widget.queue.length})',
                    active: _navIndex == 1,
                    dpadFocused: _focusZone == 0 && _sidebarFocusIndex == 1,
                    compact: isShortHeight,
                    onTap: () => _activateSidebarItem(1),
                  ),
                  const SizedBox(height: 5),
                  _sidebarButton(
                    icon: Icons.cloud_download_rounded,
                    label: 'Baixar Músicas',
                    active: false,
                    dpadFocused: _focusZone == 0 && _sidebarFocusIndex == 2,
                    compact: isShortHeight,
                    onTap: () => _activateSidebarItem(2),
                  ),
                  const SizedBox(height: 5),
                  _sidebarButton(
                    icon: Icons.settings_rounded,
                    label: 'Configurações',
                    active: false,
                    dpadFocused: _focusZone == 0 && _sidebarFocusIndex == 3,
                    compact: isShortHeight,
                    onTap: () => _activateSidebarItem(3),
                  ),
                  SizedBox(height: isShortHeight ? 8 : 12),
                  Row(
                    children: [
                      const Icon(
                        Icons.filter_list_rounded,
                        size: 13,
                        color: Color(0xFF38BDF8),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        'FILTROS',
                        style: TextStyle(
                          color: Colors.white54,
                          fontSize: scale.sp(10.5),
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.0,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Container(
                          height: 1,
                          color: Colors.white.withValues(alpha: 0.12),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _sidebarFilterItem(
                    icon: Icons.category_rounded,
                    label: 'Gênero',
                    value: _selectedGenre == 'TODOS' ? 'Todos' : _selectedGenre,
                    isFilterActive: _selectedGenre != 'TODOS',
                    dpadFocused: _focusZone == 0 && _sidebarFocusIndex == 4,
                    showChevron: true,
                    compact: isShortHeight,
                    onTap: () => _activateSidebarItem(4),
                  ),
                  const SizedBox(height: 5),
                  _sidebarFilterItem(
                    icon: Icons.person_rounded,
                    label: 'Pedido por',
                    value: _selectedRequester == 'TODOS'
                        ? 'Todos'
                        : _selectedRequester,
                    isFilterActive: _selectedRequester != 'TODOS',
                    dpadFocused: _focusZone == 0 && _sidebarFocusIndex == 5,
                    showChevron: true,
                    compact: isShortHeight,
                    onTap: () => _activateSidebarItem(5),
                  ),
                  const SizedBox(height: 5),
                  _sidebarFilterItem(
                    icon: _onlyFavorites
                        ? Icons.star_rounded
                        : Icons.star_border_rounded,
                    label: 'Favoritas',
                    value: _onlyFavorites ? 'Ativo' : 'Todas',
                    isFilterActive: _onlyFavorites,
                    dpadFocused: _focusZone == 0 && _sidebarFocusIndex == 6,
                    showChevron: false,
                    compact: isShortHeight,
                    onTap: () => _activateSidebarItem(6),
                  ),
                  const SizedBox(height: 5),
                  _sidebarFilterItem(
                    icon: Icons.sort_by_alpha_rounded,
                    label: 'Ir para letra',
                    value: 'A–Z',
                    isFilterActive: false,
                    dpadFocused: _focusZone == 0 && _sidebarFocusIndex == 7,
                    showChevron: true,
                    compact: isShortHeight,
                    onTap: () => _activateSidebarItem(7),
                  ),
                  if (hasActiveFilters) ...[
                    const SizedBox(height: 5),
                    _sidebarFilterItem(
                      icon: Icons.filter_alt_off_rounded,
                      label: 'Limpar Filtros',
                      value: '',
                      isFilterActive: true,
                      isClearButton: true,
                      dpadFocused: _focusZone == 0 && _sidebarFocusIndex == 8,
                      showChevron: false,
                      compact: isShortHeight,
                      onTap: () => _activateSidebarItem(8),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (!isShortHeight) ...[
            const SizedBox(height: 6),
            RepaintBoundary(
              child: AnimatedBuilder(
                animation: _waveController,
                builder: (_, __) {
                  return SizedBox(
                    height: 22,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: List.generate(18, (i) {
                        final phase =
                            (_waveController.value * 2 * math.pi) + (i * 0.45);
                        final h = 4.0 + (math.sin(phase).abs() * 16.0);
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
            ),
            const SizedBox(height: 4),
            Center(
              child: Text(
                '← na lista para filtrar',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Colors.white54,
                  fontSize: scale.sp(11),
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _keepSidebarFocusVisible(bool focused, Widget child) {
    return Builder(
      builder: (itemContext) {
        if (focused) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!itemContext.mounted ||
                !mounted ||
                _focusZone != 0 ||
                _isModalOpen) {
              return;
            }
            Scrollable.ensureVisible(itemContext, alignment: 0.5);
          });
        }
        return child;
      },
    );
  }

  Widget _sidebarButton({
    required IconData icon,
    required String label,
    required bool active,
    bool dpadFocused = false,
    bool compact = false,
    required VoidCallback onTap,
  }) {
    final scale = KaraogoScale.of(context);
    return _keepSidebarFocusVisible(
      dpadFocused,
      ExcludeFocus(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(13),
          child: AnimatedContainer(
            duration: Duration(milliseconds: _lowPower ? 0 : 160),
            padding: EdgeInsets.symmetric(
              horizontal: 11,
              vertical: compact ? 7 : 9,
            ),
            decoration: BoxDecoration(
              gradient: active
                  ? const LinearGradient(
                      colors: [Color(0xFF9333EA), Color(0xFFC026D3)],
                    )
                  : null,
              color: active
                  ? null
                  : (dpadFocused
                        ? const Color(0xFF38BDF8).withValues(alpha: 0.18)
                        : Colors.transparent),
              borderRadius: BorderRadius.circular(13),
              border: dpadFocused
                  ? Border.all(color: const Color(0xFF67E8F9), width: 3.0)
                  : null,
              boxShadow: active
                  ? [
                      BoxShadow(
                        color: const Color(0xFFA855F7).withValues(alpha: 0.45),
                        blurRadius: _lowPower ? 4 : 14,
                        offset: const Offset(0, 4),
                      ),
                    ]
                  : null,
            ),
            child: Row(
              children: [
                Icon(
                  icon,
                  color: active ? Colors.white : Colors.white70,
                  size: 18,
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: active ? Colors.white : Colors.white70,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                      fontSize: scale.sp(14),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _sidebarFilterItem({
    required IconData icon,
    required String label,
    required String value,
    required bool isFilterActive,
    required bool dpadFocused,
    required bool showChevron,
    bool isClearButton = false,
    bool compact = false,
    required VoidCallback onTap,
  }) {
    final scale = KaraogoScale.of(context);
    final borderColor = dpadFocused
        ? const Color(0xFF38BDF8)
        : (isClearButton
              ? const Color(0xFF38BDF8).withValues(alpha: 0.45)
              : (isFilterActive
                    ? const Color(0xFFEC4899)
                    : Colors.white.withValues(alpha: 0.12)));

    return _keepSidebarFocusVisible(
      dpadFocused,
      ExcludeFocus(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: AnimatedContainer(
            duration: Duration(milliseconds: _lowPower ? 0 : 140),
            padding: EdgeInsets.symmetric(
              horizontal: 10,
              vertical: compact ? 6 : 8,
            ),
            decoration: BoxDecoration(
              color: dpadFocused
                  ? const Color(0xFF38BDF8).withValues(alpha: 0.22)
                  : (isClearButton
                        ? const Color(0xFF38BDF8).withValues(alpha: 0.10)
                        : (isFilterActive
                              ? const Color(0xFF9333EA).withValues(alpha: 0.28)
                              : Colors.white.withValues(alpha: 0.04))),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: borderColor,
                width: dpadFocused ? 3.0 : 1.0,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: isClearButton
                      ? const Color(0xFF38BDF8)
                      : (isFilterActive
                            ? const Color(0xFFEC4899)
                            : const Color(0xFFA855F7)),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: isClearButton
                              ? const Color(0xFF38BDF8)
                              : Colors.white,
                          fontSize: scale.sp(12.5),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (value.isNotEmpty)
                        Text(
                          value,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: isFilterActive
                                ? const Color(0xFFF9A8D4)
                                : Colors.white60,
                            fontSize: scale.sp(11),
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                    ],
                  ),
                ),
                if (showChevron)
                  const Icon(
                    Icons.chevron_right_rounded,
                    color: Color(0xFF38BDF8),
                    size: 17,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFilterChipMobile({
    required String label,
    required IconData icon,
    required bool isActive,
    required VoidCallback onTap,
  }) {
    return ExcludeFocus(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: isActive
                ? const Color(0xFF9333EA).withValues(alpha: 0.45)
                : const Color(0xFF0C0922).withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isActive
                  ? const Color(0xFFEC4899)
                  : Colors.white.withValues(alpha: 0.16),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 15,
                color: isActive
                    ? const Color(0xFFEC4899)
                    : const Color(0xFFA855F7),
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCenterCatalogView(
    List<SongMetadata> songs,
    int safeIdx, {
    required bool showCompactFilters,
    required bool isNarrowList,
  }) {
    final scale = KaraogoScale.of(context);
    final isSearchButtonFocused = _focusZone == 3;
    final rowExtent = _computeSongRowExtent(scale);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showCompactFilters) ...[
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _buildFilterChipMobile(
                  label: _selectedGenre == 'TODOS'
                      ? 'Gênero: Todos'
                      : 'Gênero: $_selectedGenre',
                  icon: Icons.category_rounded,
                  isActive: _selectedGenre != 'TODOS',
                  onTap: () => _openFilterPickerDialog(isGenre: true),
                ),
                const SizedBox(width: 6),
                _buildFilterChipMobile(
                  label: _selectedRequester == 'TODOS'
                      ? 'Pedido: Todos'
                      : 'Pedido: $_selectedRequester',
                  icon: Icons.person_rounded,
                  isActive: _selectedRequester != 'TODOS',
                  onTap: () => _openFilterPickerDialog(isGenre: false),
                ),
                const SizedBox(width: 6),
                _buildFilterChipMobile(
                  label: 'Favoritas',
                  icon: _onlyFavorites
                      ? Icons.star_rounded
                      : Icons.star_border_rounded,
                  isActive: _onlyFavorites,
                  onTap: () => setState(() {
                    _onlyFavorites = !_onlyFavorites;
                    _selectedIndex = 0;
                  }),
                ),
                const SizedBox(width: 6),
                _buildFilterChipMobile(
                  label: 'A–Z',
                  icon: Icons.sort_by_alpha_rounded,
                  isActive: false,
                  onTap: () =>
                      _openFilterPickerDialog(isGenre: false, isAlphabet: true),
                ),
                if (_hasActiveFilters) ...[
                  const SizedBox(width: 6),
                  _buildFilterChipMobile(
                    label: 'Limpar',
                    icon: Icons.filter_alt_off_rounded,
                    isActive: true,
                    onTap: _clearAllFilters,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
        _isEditingSearch
            ? TextField(
                controller: _searchController,
                focusNode: _searchTextFocusNode,
                onChanged: (_) => setState(() => _selectedIndex = 0),
                onSubmitted: (_) => _exitSearchEditMode(nextZone: 1),
                style: TextStyle(color: Colors.white, fontSize: scale.sp(14.5)),
                decoration: InputDecoration(
                  prefixIcon: const Icon(
                    Icons.search_rounded,
                    color: Color(0xFF38BDF8),
                    size: 20,
                  ),
                  suffixIcon: IconButton(
                    icon: const Icon(
                      Icons.check_rounded,
                      color: Color(0xFF38BDF8),
                      size: 20,
                    ),
                    onPressed: () => _exitSearchEditMode(nextZone: 1),
                  ),
                  hintText: 'Digite o nome da música...',
                  hintStyle: const TextStyle(color: Colors.white54),
                  filled: true,
                  fillColor: const Color(0xFF0C0922).withValues(alpha: 0.78),
                  contentPadding: const EdgeInsets.symmetric(vertical: 10),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(
                      color: Color(0xFF38BDF8),
                      width: 1.8,
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(
                      color: Color(0xFF38BDF8),
                      width: 1.8,
                    ),
                  ),
                ),
              )
            : ExcludeFocus(
                child: InkWell(
                  onTap: _enterSearchEditMode,
                  borderRadius: BorderRadius.circular(14),
                  child: AnimatedContainer(
                    duration: Duration(milliseconds: _lowPower ? 0 : 140),
                    height: 42,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    decoration: BoxDecoration(
                      color: isSearchButtonFocused
                          ? const Color(0xFF38BDF8).withValues(alpha: 0.18)
                          : const Color(0xFF0C0922).withValues(alpha: 0.58),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: isSearchButtonFocused
                            ? const Color(0xFF38BDF8)
                            : Colors.white.withValues(alpha: 0.14),
                        width: isSearchButtonFocused ? 2.0 : 1.0,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.search_rounded,
                          color: isSearchButtonFocused
                              ? const Color(0xFF38BDF8)
                              : Colors.white60,
                          size: 20,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _searchController.text.isEmpty
                                ? 'Pesquisar por nome (OK para digitar)...'
                                : _searchController.text,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: _searchController.text.isEmpty
                                  ? Colors.white54
                                  : Colors.white,
                              fontSize: scale.sp(14),
                            ),
                          ),
                        ),
                        if (_searchController.text.isNotEmpty)
                          IconButton(
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                            icon: const Icon(
                              Icons.close_rounded,
                              color: Colors.white54,
                              size: 18,
                            ),
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _selectedIndex = 0);
                            },
                          ),
                      ],
                    ),
                  ),
                ),
              ),
        const SizedBox(height: 6),
        Row(
          children: [
            const Icon(
              Icons.folder_rounded,
              color: Color(0xFF38BDF8),
              size: 14,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                'Pasta ativa: $_activeStorageLabel',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Colors.white60,
                  fontSize: scale.sp(11.5),
                ),
              ),
            ),
            if (_hasActiveFilters)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFFEC4899).withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: const Color(0xFFEC4899).withValues(alpha: 0.5),
                  ),
                ),
                child: Text(
                  '${songs.length} encontrada(s)',
                  style: TextStyle(
                    color: const Color(0xFFF9A8D4),
                    fontSize: scale.sp(11),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Expanded(
          child: songs.isEmpty
              ? Center(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.music_off_rounded,
                          color: Colors.white38,
                          size: 44,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          widget.catalog.isEmpty
                              ? 'Seu acervo está vazio.'
                              : 'Nenhuma música encontrada com estes filtros.',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white70),
                        ),
                        const SizedBox(height: 12),
                        ExcludeFocus(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_hasActiveFilters)
                                _emptyAction(
                                  0,
                                  'Limpar filtros',
                                  Icons.filter_alt_off_rounded,
                                  _clearAllFilters,
                                ),
                              _emptyAction(
                                _hasActiveFilters ? 1 : 0,
                                'Baixar músicas',
                                Icons.cloud_download_rounded,
                                _openServerCatalogModal,
                              ),
                              _emptyAction(
                                _hasActiveFilters ? 2 : 1,
                                'Escolher armazenamento',
                                Icons.folder_open_rounded,
                                _openSettingsDialog,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.builder(
                  controller: _listScrollController,
                  itemCount: songs.length,
                  itemExtent: rowExtent,
                  itemBuilder: (_, idx) {
                    final song = songs[idx];
                    final isSelected = idx == safeIdx;
                    final isFav = _favorites.contains(song.slug);
                    final bars = 3 + (song.slug.hashCode.abs() % 6);

                    return ExcludeFocus(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 7),
                        child: InkWell(
                          key: ValueKey(song.slug),
                          onTap: () {
                            setState(() {
                              _focusZone = 1;
                              _selectedIndex = idx;
                            });
                            _scrollToSelectedCenter();
                          },
                          onDoubleTap: () => _pauseLobbyForSinging(song),
                          borderRadius: BorderRadius.circular(14),
                          child: AnimatedContainer(
                            duration: Duration(
                              milliseconds: _lowPower ? 0 : 140,
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              gradient: isSelected
                                  ? LinearGradient(
                                      colors: [
                                        const Color(
                                          0xFF9333EA,
                                        ).withValues(alpha: 0.52),
                                        const Color(
                                          0xFFEC4899,
                                        ).withValues(alpha: 0.28),
                                      ],
                                    )
                                  : null,
                              color: isSelected
                                  ? null
                                  : const Color(
                                      0xFF0E0B26,
                                    ).withValues(alpha: 0.62),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: isSelected
                                    ? (_focusZone == 1
                                          ? const Color(0xFF38BDF8)
                                          : const Color(0xFFEC4899))
                                    : Colors.white.withValues(alpha: 0.08),
                                width: isSelected ? 3.0 : 1.0,
                              ),
                              boxShadow: isSelected
                                  ? [
                                      BoxShadow(
                                        color: const Color(
                                          0xFFEC4899,
                                        ).withValues(alpha: 0.32),
                                        blurRadius: _lowPower ? 4 : 14,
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
                                          width: isNarrowList ? 38 : 44,
                                          height: isNarrowList ? 38 : 44,
                                          cacheWidth: _lowPower ? 96 : 150,
                                          fit: BoxFit.cover,
                                          errorBuilder: (_, __, ___) =>
                                              _defaultCoverThumb(
                                                song.slug,
                                                width: isNarrowList ? 38 : 44,
                                                height: isNarrowList ? 38 : 44,
                                              ),
                                        )
                                      : _defaultCoverThumb(
                                          song.slug,
                                          width: isNarrowList ? 38 : 44,
                                          height: isNarrowList ? 38 : 44,
                                        ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        song.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontWeight: isSelected
                                              ? FontWeight.w700
                                              : FontWeight.w600,
                                          fontSize: scale.sp(15.5),
                                          height: 1.18,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        song.requestedBy == 'Sistema'
                                            ? 'Catálogo Sistema'
                                            : 'Pedido por ${song.requestedBy} • ${song.genre}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: Colors.white70,
                                          fontSize: scale.sp(12.5),
                                          height: 1.15,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  _formatDuration(song.durationSec),
                                  style: TextStyle(
                                    color: Colors.white70,
                                    fontSize: scale.sp(13),
                                  ),
                                ),
                                if (!isNarrowList) ...[
                                  const SizedBox(width: 10),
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
                                              : Colors.white.withValues(
                                                  alpha: 0.12,
                                                ),
                                          borderRadius: BorderRadius.circular(
                                            2,
                                          ),
                                        ),
                                      );
                                    }),
                                  ),
                                ],
                                const SizedBox(width: 4),
                                IconButton(
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 32,
                                    minHeight: 32,
                                  ),
                                  visualDensity: VisualDensity.compact,
                                  icon: Icon(
                                    isFav
                                        ? Icons.star_rounded
                                        : Icons.star_border_rounded,
                                    color: isFav
                                        ? const Color(0xFFEC4899)
                                        : Colors.white38,
                                    size: 20,
                                  ),
                                  onPressed: () => _toggleFavorite(song),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  void _removeQueueEntry(QueueEntry entry) {
    if (!mounted || _isModalOpen) return;
    final index = widget.queue.indexWhere((q) => q.id == entry.id);
    if (index < 0) return;
    final remaining = widget.queue.length - 1;
    widget.onRemoveQueueAt(index);
    setState(() {
      if (remaining == 0) { _focusZone = 0; _sidebarFocusIndex = 1; }
      _queueIndex = remaining == 0
          ? 0
          : _queueIndex.clamp(0, remaining - 1).toInt();
    });
    _showSnack('"${entry.song.title}" removida da fila.');
    _keyboardFocusNode.requestFocus();
  }

  Widget _buildQueueCenterView() {
    final scale = KaraogoScale.of(context);
    return ExcludeFocus(
      child: Container(
        padding: const EdgeInsets.all(16),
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
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: scale.sp(19),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: () {
                    _activateSidebarItem(0);
                    _keyboardFocusNode.requestFocus();
                  },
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
                      controller: _queueScroll,
                      itemCount: widget.queue.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (_, i) {
                        final entry = widget.queue[i];
                        final focused = _focusZone == 1 && i == _queueIndex.clamp(0, widget.queue.length - 1);
                        return Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.06),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: focused ? const Color(0xFF38BDF8) : Colors.white12, width: focused ? 2 : 1),
                          ),
                          child: Row(
                            children: [
                              CircleAvatar(
                                radius: 14,
                                backgroundColor: const Color(0xFF9333EA),
                                child: Text(
                                  '${i + 1}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                  ),
                                ),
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
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w600,
                                        fontSize: scale.sp(15),
                                      ),
                                    ),
                                    Text(
                                      '${entry.singerName} • ${_formatDuration(entry.song.durationSec)}',
                                      style: TextStyle(
                                        color: const Color(0xFF38BDF8),
                                        fontSize: scale.sp(12.5),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                icon: Icon(
                                  Icons.play_arrow_rounded,
                                  color: focused && _queueAction == 0 ? const Color(0xFF38BDF8) : const Color(0xFFEC4899),
                                ),
                                onPressed: () {
                                  widget.onRemoveQueueAt(i);
                                  _pauseLobbyForSinging(entry.song, singer: entry.singerName);
                                },
                              ),
                              IconButton(
                                icon: Icon(
                                  Icons.delete_outline_rounded,
                                  color: focused && _queueAction == 1 ? const Color(0xFF38BDF8) : Colors.white54,
                                ),
                                onPressed: () => _removeQueueEntry(entry),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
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
          child: Text(
            'Selecione uma música',
            style: TextStyle(color: Colors.white70),
          ),
        ),
      );
    }

    final accent = _accentForSlug(song.slug);
    final isFav = _favorites.contains(song.slug);
    final bars = 3 + (song.slug.hashCode.abs() % 5);
    final canDelete = song.slug != 'demo_track';
    final isFavFocused = _focusZone == 2 && _actionFocusIndex == 0;
    final isDeleteFocused =
        canDelete && _focusZone == 2 && _actionFocusIndex == 1;
    final isSingFocused =
        _focusZone == 2 && _actionFocusIndex == (canDelete ? 2 : 1);
    final isQueueFocused =
        _focusZone == 2 && _actionFocusIndex == (canDelete ? 3 : 2);

    return ExcludeFocus(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              const Color(0xFF17103C).withValues(alpha: 0.72),
              const Color(0xFF0B0922).withValues(alpha: 0.78),
            ],
          ),
          borderRadius: BorderRadius.circular(26),
          border: Border.all(
            color: _focusZone == 2
                ? const Color(0xFF38BDF8)
                : const Color(0xFFA855F7).withValues(alpha: 0.42),
            width: _focusZone == 2 ? 1.8 : 1.3,
          ),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF9333EA).withValues(alpha: 0.22),
              blurRadius: _lowPower ? 4 : 24,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Stack(
          children: [
            Positioned(
              left: 4,
              top: 48,
              child: Icon(
                Icons.music_note_rounded,
                size: 28,
                color: const Color(0xFFA855F7).withValues(alpha: 0.35),
              ),
            ),
            Positioned(
              left: 10,
              top: 135,
              child: Icon(
                Icons.music_note_rounded,
                size: 22,
                color: const Color(0xFFEC4899).withValues(alpha: 0.28),
              ),
            ),
            Positioned(
              right: 6,
              top: 28,
              child: Icon(
                Icons.music_note_rounded,
                size: 26,
                color: const Color(0xFF38BDF8).withValues(alpha: 0.35),
              ),
            ),
            Positioned(
              right: 8,
              top: 118,
              child: Icon(
                Icons.music_note_rounded,
                size: 30,
                color: const Color(0xFFA855F7).withValues(alpha: 0.32),
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.32),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.16),
                        width: 1.2,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.45),
                          blurRadius: _lowPower ? 4 : 18,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(17),
                      child: _previewCoverImage(song, accent),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  song.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: scale.sp(21),
                    fontWeight: FontWeight.w800,
                    height: 1.18,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  song.requestedBy == 'Sistema'
                      ? 'Catálogo Sistema • ${song.genre}'
                      : 'Pedido por ${song.requestedBy} • ${song.genre}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: const Color(0xFFD8B4FE),
                    fontSize: scale.sp(13.5),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.08),
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.access_time_rounded,
                            size: 16,
                            color: Colors.white70,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            _formatDuration(song.durationSec),
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: scale.sp(13.5),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      Container(
                        width: 1,
                        height: 16,
                        color: Colors.white.withValues(alpha: 0.16),
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: List.generate(7, (b) {
                          final heights = [
                            6.0,
                            12.0,
                            15.0,
                            9.0,
                            14.0,
                            8.0,
                            11.0,
                          ];
                          final activeBar = b < bars;
                          return Container(
                            width: 3,
                            height: heights[b],
                            margin: const EdgeInsets.symmetric(horizontal: 1.2),
                            decoration: BoxDecoration(
                              color: activeBar
                                  ? const Color(0xFFA855F7)
                                  : Colors.white.withValues(alpha: 0.18),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          );
                        }),
                      ),
                      Container(
                        width: 1,
                        height: 16,
                        color: Colors.white.withValues(alpha: 0.16),
                      ),
                      InkWell(
                        onTap: () {
                          setState(() {
                            _focusZone = 2;
                            _actionFocusIndex = 0;
                          });
                          _toggleFavorite(song);
                        },
                        borderRadius: BorderRadius.circular(10),
                        child: AnimatedContainer(
                          duration: Duration(milliseconds: _lowPower ? 0 : 120),
                          padding: const EdgeInsets.all(5),
                          decoration: BoxDecoration(
                            color: isFavFocused
                                ? const Color(
                                    0xFFEC4899,
                                  ).withValues(alpha: 0.35)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(8),
                            border: isFavFocused
                                ? Border.all(
                                    color: const Color(0xFF38BDF8),
                                    width: 1.5,
                                  )
                                : null,
                          ),
                          child: Icon(
                            isFav
                                ? Icons.star_rounded
                                : Icons.star_border_rounded,
                            size: 20,
                            color: isFav
                                ? const Color(0xFFEC4899)
                                : (isFavFocused
                                      ? Colors.white
                                      : Colors.white70),
                          ),
                        ),
                      ),
                      if (canDelete) ...[
                        Container(
                          width: 1,
                          height: 16,
                          color: Colors.white.withValues(alpha: 0.16),
                        ),
                        InkWell(
                          onTap: () async {
                            setState(() {
                              _focusZone = 2;
                              _actionFocusIndex = 1;
                            });
                            await widget.onDeleteSong(song.slug);
                            _showSnack('Música removida do armazenamento.');
                          },
                          borderRadius: BorderRadius.circular(10),
                          child: AnimatedContainer(
                            duration: Duration(
                              milliseconds: _lowPower ? 0 : 120,
                            ),
                            padding: const EdgeInsets.all(5),
                            decoration: BoxDecoration(
                              color: isDeleteFocused
                                  ? const Color(
                                      0xFFBE123C,
                                    ).withValues(alpha: 0.45)
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(8),
                              border: isDeleteFocused
                                  ? Border.all(
                                      color: const Color(0xFF38BDF8),
                                      width: 1.5,
                                    )
                                  : null,
                            ),
                            child: Icon(
                              Icons.delete_outline_rounded,
                              size: 18,
                              color: isDeleteFocused
                                  ? Colors.white
                                  : Colors.white60,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Container(
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFFEC4899), Color(0xFF38BDF8)],
                    ),
                    borderRadius: BorderRadius.circular(28),
                    border: isSingFocused
                        ? Border.all(color: Colors.white, width: 2.2)
                        : null,
                    boxShadow: [
                      BoxShadow(
                        color: isSingFocused
                            ? const Color(0xFF38BDF8).withValues(alpha: 0.65)
                            : const Color(0xFFEC4899).withValues(alpha: 0.42),
                        blurRadius: _lowPower ? 4 : 16,
                        offset: const Offset(0, 5),
                      ),
                    ],
                  ),
                  child: ElevatedButton.icon(
                    onPressed: () => _pauseLobbyForSinging(song),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.transparent,
                      shadowColor: Colors.transparent,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(28),
                      ),
                    ),
                    icon: const Icon(Icons.play_arrow_rounded, size: 24),
                    label: Text(
                      'Cantar Agora',
                      style: TextStyle(
                        fontSize: scale.sp(16),
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () {
                    final added = widget.onEnqueue(song, 'KaraoGo');
                    _showSnack(added ? '"${song.title}" adicionada à fila!' : 'Música já na fila para este cantor ou fila cheia.');
                  },
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    backgroundColor: isQueueFocused
                        ? const Color(0xFF38BDF8).withValues(alpha: 0.22)
                        : Colors.white.withValues(alpha: 0.04),
                    side: BorderSide(
                      color: isQueueFocused
                          ? const Color(0xFF38BDF8)
                          : const Color(0xFFA855F7).withValues(alpha: 0.55),
                      width: isQueueFocused ? 2.2 : 1.4,
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(28),
                    ),
                  ),
                  icon: const Icon(Icons.add_rounded, size: 20),
                  label: Text(
                    'Adicionar à Fila',
                    style: TextStyle(
                      fontSize: scale.sp(14.5),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _previewCoverImage(SongMetadata song, Color accent) {
    if (!kIsWeb && song.coverPath != null) {
      return Image.file(
        File(song.coverPath!),
        fit: BoxFit.contain,
        width: double.infinity,
        height: double.infinity,
        cacheWidth: _lowPower ? 384 : 640,
        errorBuilder: (_, __, ___) => _previewArtFallback(accent),
      );
    }
    return Image.asset(
      'assets/images/default_cover.png',
      fit: BoxFit.contain,
      width: double.infinity,
      height: double.infinity,
      errorBuilder: (_, __, ___) => _previewArtFallback(accent),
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
            blurRadius: _lowPower ? 4 : 20,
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
            child: Icon(
              Icons.graphic_eq_rounded,
              size: 64,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileCompactActionBar(SongMetadata? song) {
    final isFav = song != null && _favorites.contains(song.slug);
    return ExcludeFocus(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xFF0C0922).withValues(alpha: 0.82),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: const Color(0xFFA855F7).withValues(alpha: 0.35),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.music_note_rounded,
                  color: Color(0xFFEC4899),
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    song?.title ?? 'Nenhuma música selecionada',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 14,
                    ),
                  ),
                ),
                if (song != null)
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 34,
                      minHeight: 34,
                    ),
                    icon: Icon(
                      isFav ? Icons.star_rounded : Icons.star_border_rounded,
                      color: isFav ? const Color(0xFFEC4899) : Colors.white70,
                      size: 21,
                    ),
                    onPressed: () => _toggleFavorite(song),
                    tooltip: 'Favoritar',
                  ),
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 34,
                    minHeight: 34,
                  ),
                  icon: const Icon(
                    Icons.cloud_download_rounded,
                    color: Color(0xFF38BDF8),
                    size: 20,
                  ),
                  onPressed: _openServerCatalogModal,
                  tooltip: 'Baixar Músicas',
                ),
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 34,
                    minHeight: 34,
                  ),
                  icon: const Icon(
                    Icons.settings_rounded,
                    color: Colors.white70,
                    size: 20,
                  ),
                  onPressed: _openSettingsDialog,
                  tooltip: 'Configurações',
                ),
              ],
            ),
            if (song != null) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: () => _pauseLobbyForSinging(song),
                      style: ElevatedButton.styleFrom(
                        side: const BorderSide(
                          color: Color(0xFF38BDF8),
                          width: 1.2,
                        ),
                        backgroundColor: const Color(0xFFEC4899),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 10),
                      ),
                      icon: const Icon(Icons.play_arrow_rounded, size: 19),
                      label: const Text(
                        'CANTAR',
                        style: TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        final added = widget.onEnqueue(song, 'KaraoGo');
                        _showSnack(added ? '"${song.title}" adicionada à fila!' : 'Música já na fila para este cantor ou fila cheia.');
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: BorderSide(
                          color: Colors.white.withValues(alpha: 0.3),
                        ),
                        padding: const EdgeInsets.symmetric(vertical: 10),
                      ),
                      icon: const Icon(Icons.add_rounded, size: 17),
                      label: Text(
                        'FILA (${widget.queue.length})',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _KaraogoStoragePicker extends StatefulWidget {
  const _KaraogoStoragePicker();
  @override
  State<_KaraogoStoragePicker> createState() => _KaraogoStoragePickerState();
}

class _KaraogoStoragePickerState extends State<_KaraogoStoragePicker> {
  final _focus = FocusNode();
  final _scroll = ScrollController();
  final List<Directory> _roots = [];
  final List<Directory> _history = [];
  List<Directory> _folders = [];
  int _index = 0;
  bool _loading = true;
  String? _error;
  Directory? get _current => _history.isEmpty ? null : _history.last;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _index = 0;
      _error = null;
    });
    final current = _current;
    final folders = <Directory>[];
    String? error;
    try {
      if (current == null) {
        _roots.clear();
        final internal = Directory('/storage/emulated/0');
        if (await internal.exists()) _roots.add(internal);
        try {
          await for (final item in Directory(
            '/storage',
          ).list(followLinks: false)) {
            final name = item.path.split('/').last;
            if (item is Directory &&
                name != 'emulated' &&
                name != 'self' &&
                !name.startsWith('.')) {
              _roots.add(item);
            }
          }
        } on FileSystemException {
          error =
              'Não foi possível listar todos os dispositivos. Confira as permissões de armazenamento.';
        }
        folders.addAll(_roots);
      } else {
        await for (final item in current.list(followLinks: false)) {
          final name = item.path.split('/').last;
          if (item is Directory &&
              !name.startsWith('.') &&
              name != 'Android' &&
              name.toLowerCase() != 'zips') {
            folders.add(item);
          }
        }
        folders.sort(
          (a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()),
        );
      }
    } catch (_) {
      error =
          'Não foi possível acessar esta pasta. Confira as permissões ou reconecte o dispositivo.';
    }
    if (!mounted) return;
    setState(() {
      _folders = folders;
      _error = error;
      _loading = false;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _focus.requestFocus();
  }

  void _back() {
    if (_loading) return;
    if (_history.isEmpty) {
      Navigator.of(context).pop();
      return;
    }
    _history.removeLast();
    _load();
  }

  List<({String label, IconData icon, VoidCallback action})> get _items => [
    if (_current == null)
      (
        label: 'Usar armazenamento padrão do aplicativo',
        icon: Icons.phone_android,
        action: () => Navigator.of(context).pop(''),
      ),
    if (_current != null && _error == null)
      (
        label: 'Usar esta pasta',
        icon: Icons.check_circle_outline,
        action: () => Navigator.of(context).pop(_current!.path),
      ),
    for (final folder in _folders)
      (
        label: folder.path == '/storage/emulated/0'
            ? 'Armazenamento interno'
            : _current == null
            ? 'USB / cartão SD (${folder.path.split('/').last})'
            : folder.path.split('/').last,
        icon: _current == null ? Icons.storage_rounded : Icons.folder_rounded,
        action: () {
          _history.add(folder);
          _load();
        },
      ),
    (
      label: _current == null ? 'Cancelar' : 'Voltar',
      icon: Icons.arrow_back_rounded,
      action: _back,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.handled;
        }
        if (_loading) return KeyEventResult.handled;
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.arrowDown ||
            key == LogicalKeyboardKey.arrowUp) {
          setState(
            () => _index =
                (_index + (key == LogicalKeyboardKey.arrowDown ? 1 : -1)).clamp(
                  0,
                  items.length - 1,
                ),
          );
          if (_scroll.hasClients) {
            _scroll.jumpTo(
              (_index * 56.0 - 56).clamp(0.0, _scroll.position.maxScrollExtent),
            );
          }
        } else if (event is KeyDownEvent) {
          if (key == LogicalKeyboardKey.escape ||
              key == LogicalKeyboardKey.goBack ||
              key == LogicalKeyboardKey.arrowLeft) {
            _back();
          } else if (key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.select ||
              key == LogicalKeyboardKey.numpadEnter ||
              key == LogicalKeyboardKey.gameButtonA ||
              key == LogicalKeyboardKey.space ||
              key == LogicalKeyboardKey.arrowRight) {
            items[_index].action();
          }
        }
        return KeyEventResult.handled;
      },
      child: KaraogoModal(
        backgroundColor: const Color(0xFF151034),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: Color(0xFFA855F7)),
        ),
        title: Text(
          _current == null ? 'Onde estão suas músicas?' : 'Escolher pasta',
          style: const TextStyle(color: Colors.white),
        ),
        content: SizedBox(
          width: 460,
          height: (MediaQuery.sizeOf(context).height * .48).clamp(120.0, 350.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _current?.path ?? 'Selecione um dispositivo com o acervo.',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white70),
              ),
              if (_error != null)
                Text(
                  _error!,
                  style: const TextStyle(color: Colors.orangeAccent),
                ),
              const SizedBox(height: 8),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : ExcludeFocus(
                        child: ListView.builder(
                          controller: _scroll,
                          itemExtent: 56,
                          itemCount: items.length,
                          itemBuilder: (_, i) => Padding(
                            padding: const EdgeInsets.only(bottom: 5),
                            child: OutlinedButton.icon(
                              onPressed: items[i].action,
                              style: OutlinedButton.styleFrom(
                                alignment: Alignment.centerLeft,
                                foregroundColor: Colors.white,
                                backgroundColor: i == _index
                                    ? const Color(0xFF9333EA)
                                    : Colors.transparent,
                                side: BorderSide(
                                  color: i == _index
                                      ? const Color(0xFF38BDF8)
                                      : Colors.white24,
                                  width: i == _index ? 2 : 1,
                                ),
                              ),
                              icon: Icon(items[i].icon),
                              label: Text(
                                items[i].label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
