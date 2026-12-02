import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/song_models.dart';
import '../services/song_repository.dart';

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

  late final AnimationController _waveController;

  int _navIndex = 0; // 0 = Biblioteca, 1 = Fila
  String _selectedFilter = 'TODOS';
  int _selectedIndex = 0;
  final Set<String> _favorites = {};

  @override
  void initState() {
    super.initState();
    _waveController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat();
  }

  @override
  void dispose() {
    _waveController.dispose();
    _listScrollController.dispose();
    _searchController.dispose();
    _keyboardFocusNode.dispose();
    super.dispose();
  }

  List<String> get _filterPills {
    final set = <String>{
      'TODOS',
      'FAVORITAS',
      if (widget.currentUser.trim().isNotEmpty) widget.currentUser.trim().toUpperCase(),
    };
    for (final s in widget.catalog) {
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
        if (song.requestedBy.trim().toUpperCase() != _selectedFilter) {
          return false;
        }
      }
      if (q.isNotEmpty) {
        final matchTitle = song.title.toLowerCase().contains(q);
        final matchAuthor = song.requestedBy.toLowerCase().contains(q);
        if (!matchTitle && !matchAuthor) return false;
      }
      return true;
    }).toList();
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

  Future<void> _openYouTubeAndServerModal() async {
    final urlCtrl = TextEditingController();
    final titleCtrl = TextEditingController();
    final signerCtrl = TextEditingController(text: widget.currentUser);
    String statusText = '';
    double progress = 0.0;
    bool busy = false;
    List<RemoteSongInfo> remoteSongs = [];
    bool loadingRemote = true;

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            if (loadingRemote) {
              loadingRemote = false;
              widget.repository.fetchRemoteCatalog(widget.serverUrl).then((list) {
                if (ctx.mounted) {
                  setModalState(() => remoteSongs = list);
                }
              }).catchError((e) {
                if (ctx.mounted) {
                  setModalState(() => statusText = 'Servidor offline: $e');
                }
              });
            }

            Future<void> submitLink() async {
              final link = urlCtrl.text.trim();
              if (link.isEmpty || busy) return;
              setModalState(() {
                busy = true;
                progress = 0.08;
                statusText = 'Enviando link para o servidor...';
              });
              try {
                final job = await widget.repository.submitYouTubeUrl(
                  widget.serverUrl,
                  link,
                  requestedBy: signerCtrl.text.trim().isEmpty ? widget.currentUser : signerCtrl.text.trim(),
                  customTitle: titleCtrl.text.trim(),
                );
                while (ctx.mounted) {
                  await Future.delayed(const Duration(seconds: 2));
                  final st = await widget.repository.getJobStatus(widget.serverUrl, job.jobId);
                  if (!ctx.mounted) break;
                  setModalState(() {
                    progress = (st.progress / 100.0).clamp(0.05, 1.0);
                    statusText = st.message;
                  });
                  if (st.status == 'completed' && st.slug != null) {
                    await widget.repository.downloadAndInstallSong(
                      widget.serverUrl,
                      st.slug!,
                      overrideRequestedBy: signerCtrl.text.trim(),
                    );
                    await widget.onCatalogRefresh(selectSlug: st.slug);
                    if (ctx.mounted) Navigator.of(ctx).pop();
                    _showSnack('Música "${st.title ?? st.slug}" adicionada!');
                    break;
                  } else if (st.status == 'failed') {
                    setModalState(() {
                      busy = false;
                      statusText = 'Falha: ${st.error ?? "Erro desconhecido"}';
                    });
                    break;
                  }
                }
              } catch (e) {
                if (ctx.mounted) {
                  setModalState(() {
                    busy = false;
                    statusText = 'Erro: $e';
                  });
                }
              }
            }

            return AlertDialog(
              backgroundColor: const Color(0xFF141132),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: const BorderSide(color: Color(0xFF9333EA), width: 1.5),
              ),
              title: const Row(
                children: [
                  Icon(Icons.cloud_download_rounded, color: Color(0xFFEC4899)),
                  SizedBox(width: 10),
                  Text('Baixar do YouTube / Servidor', style: TextStyle(color: Colors.white)),
                ],
              ),
              content: SizedBox(
                width: 640,
                height: 430,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: urlCtrl,
                      style: const TextStyle(color: Colors.white),
                      decoration: _inputDeco('Cole a URL do YouTube (https://youtu.be/...)'),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: TextField(
                            controller: titleCtrl,
                            style: const TextStyle(color: Colors.white),
                            decoration: _inputDeco('Título opcional (ex: Evidências)'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: signerCtrl,
                            style: const TextStyle(color: Colors.white),
                            decoration: _inputDeco('Pedido por'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        ElevatedButton.icon(
                          onPressed: busy ? null : submitLink,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF9333EA),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          icon: const Icon(Icons.auto_awesome),
                          label: const Text('Processar'),
                        ),
                      ],
                    ),
                    if (statusText.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      LinearProgressIndicator(
                        value: busy ? progress : null,
                        backgroundColor: Colors.white12,
                        color: const Color(0xFFEC4899),
                      ),
                      const SizedBox(height: 6),
                      Text(statusText, style: const TextStyle(color: Colors.white70, fontSize: 12)),
                    ],
                    const SizedBox(height: 14),
                    const Text(
                      'Disponíveis no Servidor (clique para instalar offline):',
                      style: TextStyle(color: Colors.white70, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: remoteSongs.isEmpty
                          ? const Center(
                              child: Text(
                                'Nenhuma música remota listada ainda.',
                                style: TextStyle(color: Colors.white38),
                              ),
                            )
                          : ListView.separated(
                              itemCount: remoteSongs.length,
                              separatorBuilder: (_, __) => const Divider(color: Colors.white10, height: 1),
                              itemBuilder: (_, i) {
                                final r = remoteSongs[i];
                                final installed = widget.catalog.any((c) => c.slug == r.slug);
                                return ListTile(
                                  dense: true,
                                  title: Text(r.title, style: const TextStyle(color: Colors.white)),
                                  subtitle: Text(
                                    'Pedido por: ${r.requestedBy} • ${_formatDuration(r.durationSec)} • ${r.sizeMb} MB',
                                    style: const TextStyle(color: Colors.white54, fontSize: 12),
                                  ),
                                  trailing: installed
                                      ? const Chip(
                                          label: Text('Instalada', style: TextStyle(color: Colors.white, fontSize: 11)),
                                          backgroundColor: Color(0xFF1E293B),
                                        )
                                      : ElevatedButton(
                                          onPressed: () async {
                                            setModalState(() => statusText = 'Baixando ${r.title}...');
                                            await widget.repository.downloadAndInstallSong(widget.serverUrl, r.slug);
                                            await widget.onCatalogRefresh(selectSlug: r.slug);
                                            if (ctx.mounted) setModalState(() {});
                                          },
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor: const Color(0xFFEC4899),
                                            foregroundColor: Colors.white,
                                          ),
                                          child: const Text('Baixar'),
                                        ),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('Fechar', style: TextStyle(color: Colors.white70)),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _openSettingsDialog() async {
    final userCtrl = TextEditingController(text: widget.currentUser);
    final urlCtrl = TextEditingController(text: widget.serverUrl);
    final sdCtrl = TextEditingController(text: widget.sdCardPath);

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF141132),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: Color(0xFF9333EA), width: 1.5),
        ),
        title: const Row(
          children: [
            Icon(Icons.settings_rounded, color: Color(0xFFA855F7)),
            SizedBox(width: 10),
            Text('Configurações KaraoGO!', style: TextStyle(color: Colors.white)),
          ],
        ),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: userCtrl,
                style: const TextStyle(color: Colors.white),
                decoration: _inputDeco('Seu Nome / Cantor Atual'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: urlCtrl,
                style: const TextStyle(color: Colors.white),
                decoration: _inputDeco('URL do Servidor Python (ex: http://192.168.0.10:3000)'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: sdCtrl,
                style: const TextStyle(color: Colors.white),
                decoration: _inputDeco('Caminho Cartão SD / Pendrive (opcional)'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancelar', style: TextStyle(color: Colors.white60)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF9333EA),
              foregroundColor: Colors.white,
            ),
            onPressed: () async {
              final newName = userCtrl.text.trim();
              if (newName.isNotEmpty) {
                widget.onUserChanged(newName);
              }
              await widget.onSettingsSaved(urlCtrl.text.trim(), sdCtrl.text.trim());
              if (ctx.mounted) Navigator.of(ctx).pop();
              _showSnack('Configurações salvas!');
            },
            child: const Text('Salvar'),
          ),
        ],
      ),
    );
  }

  InputDecoration _inputDeco(String hint) {
    return InputDecoration(
      hintText: hint,
      hintStyle: const TextStyle(color: Colors.white38, fontSize: 13),
      filled: true,
      fillColor: Colors.white.withValues(alpha: 0.06),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFFEC4899), width: 1.5),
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
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          _moveSelection(1, songs.length);
        } else if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
          _moveSelection(-1, songs.length);
        } else if ((event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.select) &&
            selectedSong != null &&
            _navIndex == 0) {
          widget.onStartSing(selectedSong, widget.currentUser);
        }
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF0A0B1A),
        body: Container(
          decoration: const BoxDecoration(
            gradient: RadialGradient(
              center: Alignment(0.75, -0.2),
              radius: 1.35,
              colors: [
                Color(0xFF2B125A),
                Color(0xFF12102E),
                Color(0xFF090A18),
              ],
            ),
          ),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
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
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLeftSidebar() {
    return Container(
      width: 210,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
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
              RichText(
                text: const TextSpan(
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, letterSpacing: 0.4),
                  children: [
                    TextSpan(text: 'Karao', style: TextStyle(color: Colors.white)),
                    TextSpan(text: 'GO!', style: TextStyle(color: Color(0xFFEC4899))),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          InkWell(
            onTap: _openSettingsDialog,
            borderRadius: BorderRadius.circular(12),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  const Icon(Icons.person_rounded, color: Color(0xFF38BDF8), size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      widget.currentUser,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13),
                    ),
                  ),
                  const Icon(Icons.edit_rounded, color: Colors.white38, size: 14),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          _sidebarButton(
            icon: Icons.library_music_rounded,
            label: 'Biblioteca',
            active: _navIndex == 0,
            onTap: () => setState(() => _navIndex = 0),
          ),
          const SizedBox(height: 8),
          _sidebarButton(
            icon: Icons.queue_music_rounded,
            label: 'Fila (${widget.queue.length})',
            active: _navIndex == 1,
            onTap: () => setState(() => _navIndex = 1),
          ),
          const SizedBox(height: 8),
          _sidebarButton(
            icon: Icons.cloud_download_rounded,
            label: 'YouTube / Rede',
            active: false,
            onTap: _openYouTubeAndServerModal,
          ),
          const SizedBox(height: 8),
          _sidebarButton(
            icon: Icons.settings_rounded,
            label: 'Configurações',
            active: false,
            onTap: _openSettingsDialog,
          ),
          const Spacer(),
          AnimatedBuilder(
            animation: _waveController,
            builder: (_, __) {
              return SizedBox(
                height: 44,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: List.generate(18, (i) {
                    final phase = (_waveController.value * 2 * math.pi) + (i * 0.45);
                    final h = 8.0 + (math.sin(phase).abs() * 32.0);
                    return Container(
                      width: 5,
                      height: h,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(3),
                        gradient: const LinearGradient(
                          begin: Alignment.bottomCenter,
                          end: Alignment.topCenter,
                          colors: [Color(0xFF7E22CE), Color(0xFF38BDF8)],
                        ),
                      ),
                    );
                  }),
                ),
              );
            },
          ),
          const SizedBox(height: 8),
          const Center(
            child: Text(
              'Cante. Divirta-se.',
              style: TextStyle(color: Colors.white54, fontSize: 12, fontWeight: FontWeight.w500),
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
    required VoidCallback onTap,
  }) {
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
          color: active ? null : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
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
                style: TextStyle(
                  color: active ? Colors.white : Colors.white70,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  fontSize: 14,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCenterCatalogView(List<SongMetadata> songs, int safeIdx) {
    final pills = _filterPills;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _searchController,
          onChanged: (_) => setState(() => _selectedIndex = 0),
          style: const TextStyle(color: Colors.white, fontSize: 14),
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search_rounded, color: Colors.white54),
            suffixIcon: _searchController.text.isNotEmpty
                ? IconButton(
                    icon: const Icon(Icons.close_rounded, color: Colors.white54, size: 18),
                    onPressed: () {
                      _searchController.clear();
                      setState(() => _selectedIndex = 0);
                    },
                  )
                : null,
            hintText: 'Pesquisar músicas ou cantor...',
            hintStyle: const TextStyle(color: Colors.white38),
            filled: true,
            fillColor: Colors.white.withValues(alpha: 0.06),
            contentPadding: const EdgeInsets.symmetric(vertical: 12),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: const BorderSide(color: Color(0xFFA855F7), width: 1.5),
            ),
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 36,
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
                    fontSize: 12,
                  ),
                ),
                selected: selected,
                selectedColor: const Color(0xFF9333EA),
                backgroundColor: Colors.white.withValues(alpha: 0.06),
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
                      const Icon(Icons.music_off_rounded, color: Colors.white24, size: 48),
                      const SizedBox(height: 10),
                      const Text(
                        'Nenhuma música encontrada neste filtro.',
                        style: TextStyle(color: Colors.white54),
                      ),
                      const SizedBox(height: 12),
                      ElevatedButton.icon(
                        onPressed: _openYouTubeAndServerModal,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF9333EA),
                          foregroundColor: Colors.white,
                        ),
                        icon: const Icon(Icons.cloud_download_rounded),
                        label: const Text('Baixar do YouTube'),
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
                    final accent = _accentForSlug(song.slug);
                    final bars = 3 + (song.slug.hashCode.abs() % 6);

                    return InkWell(
                      onTap: () => setState(() => _selectedIndex = idx),
                      onDoubleTap: () => widget.onStartSing(song, widget.currentUser),
                      borderRadius: BorderRadius.circular(14),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                        decoration: BoxDecoration(
                          gradient: isSelected
                              ? LinearGradient(
                                  colors: [
                                    const Color(0xFF9333EA).withValues(alpha: 0.42),
                                    const Color(0xFFEC4899).withValues(alpha: 0.22),
                                  ],
                                )
                              : null,
                          color: isSelected ? null : Colors.white.withValues(alpha: 0.04),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: isSelected
                                ? const Color(0xFFEC4899)
                                : Colors.white.withValues(alpha: 0.06),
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
                            Container(
                              width: 42,
                              height: 42,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(10),
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [accent, const Color(0xFF1E1B4B)],
                                ),
                              ),
                              child: const Icon(Icons.music_note_rounded, color: Colors.white, size: 22),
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
                                      fontSize: 14,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Pedido por ${song.requestedBy}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(color: Colors.white54, fontSize: 11.5),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              _formatDuration(song.durationSec),
                              style: const TextStyle(color: Colors.white70, fontSize: 12),
                            ),
                            const SizedBox(width: 12),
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
                            const SizedBox(width: 8),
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
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.queue_music_rounded, color: Color(0xFFEC4899)),
              const SizedBox(width: 10),
              Text(
                'Fila de Cantores (${widget.queue.length})',
                style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: () => setState(() => _navIndex = 0),
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                label: const Text('Voltar à Biblioteca'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: widget.queue.isEmpty
                ? const Center(
                    child: Text(
                      'A fila está vazia. Selecione uma música e clique em "+ ADICIONAR À FILA".',
                      style: TextStyle(color: Colors.white54),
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
                          color: Colors.white.withValues(alpha: 0.05),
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
                                  Text(entry.song.title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                                  Text('Cantor: ${entry.singerName}', style: const TextStyle(color: Color(0xFF38BDF8), fontSize: 12)),
                                ],
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.play_arrow_rounded, color: Color(0xFFEC4899)),
                              onPressed: () {
                                widget.onRemoveQueueAt(i);
                                widget.onStartSing(entry.song, entry.singerName);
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
    if (song == null) {
      return Container(
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        child: const Center(
          child: Text('Selecione uma música', style: TextStyle(color: Colors.white54)),
        ),
      );
    }

    final accent = _accentForSlug(song.slug);

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.045),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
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
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(18),
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          accent,
                          const Color(0xFF4C1D95),
                          const Color(0xFF0F172A),
                        ],
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: accent.withValues(alpha: 0.4),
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
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          height: 1.15,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Pedido por ${song.requestedBy}',
                        style: const TextStyle(
                          color: Color(0xFFEC4899),
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 14),
                      _metaRow(Icons.language_rounded, song.language.isEmpty ? 'Auto' : song.language.toUpperCase()),
                      const SizedBox(height: 6),
                      _metaRow(Icons.access_time_rounded, _formatDuration(song.durationSec)),
                      const SizedBox(height: 6),
                      _metaRow(Icons.person_pin_rounded, 'Cantor: ${widget.currentUser}'),
                      const Spacer(),
                      if (song.slug != 'demo_track')
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton.icon(
                            onPressed: () async {
                              await widget.onDeleteSong(song.slug);
                              _showSnack('Música removida do armazenamento.');
                            },
                            icon: const Icon(Icons.delete_outline_rounded, size: 16, color: Colors.white38),
                            label: const Text('Excluir', style: TextStyle(color: Colors.white38, fontSize: 12)),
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
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFFEC4899).withValues(alpha: 0.48),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: ElevatedButton.icon(
              onPressed: () => widget.onStartSing(song, widget.currentUser),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.transparent,
                shadowColor: Colors.transparent,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
              ),
              icon: const Icon(Icons.play_arrow_rounded, size: 24),
              label: const Text(
                'CANTAR AGORA',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, letterSpacing: 0.8),
              ),
            ),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: () {
              widget.onEnqueue(song, widget.currentUser);
              _showSnack('"${song.title}" adicionada à fila para ${widget.currentUser}!');
            },
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              side: BorderSide(color: Colors.white.withValues(alpha: 0.28), width: 1.4),
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
            ),
            icon: const Icon(Icons.add_rounded, size: 20),
            label: const Text(
              'ADICIONAR À FILA',
              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, letterSpacing: 0.6),
            ),
          ),
        ],
      ),
    );
  }

  Widget _metaRow(IconData icon, String text) {
    return Row(
      children: [
        Icon(icon, size: 15, color: const Color(0xFFA855F7)),
        const SizedBox(width: 8),
        Text(text, style: const TextStyle(color: Colors.white70, fontSize: 12.5)),
      ],
    );
  }
}
