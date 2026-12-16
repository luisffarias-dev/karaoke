import 'widgets/karaogo_dialogs.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'models/song_models.dart';
import 'screens/karaoke_stage_screen.dart';
import 'screens/song_select_screen.dart';
import 'services/song_repository.dart';
import 'services/remote_server.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    PaintingBinding.instance.imageCache.maximumSize = 100;
    PaintingBinding.instance.imageCache.maximumSizeBytes = 24 * 1024 * 1024;
  }
  runApp(const KaraokeApp());
}

// Shared focus styling for Material buttons, including dialog actions.
ThemeData _karaogoTheme() {
  final base = ThemeData.dark();
  ButtonStyle focusStyle(Color normalBackground, Color normalForeground) {
    return ButtonStyle(
      backgroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) return const Color(0xFF25213A);
        if (states.contains(WidgetState.focused)) return const Color(0xFF24435D);
        return normalBackground;
      }),
      foregroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) return Colors.white38;
        if (states.contains(WidgetState.focused)) return Colors.white;
        return normalForeground;
      }),
      side: WidgetStateProperty.resolveWith((states) => BorderSide(
        color: states.contains(WidgetState.focused) && !states.contains(WidgetState.disabled)
            ? const Color(0xFF65EAFF) : Colors.transparent,
        width: 3,
      )),
      overlayColor: WidgetStateProperty.resolveWith((states) =>
        states.contains(WidgetState.focused) ? const Color(0x2265EAFF) : null),
      elevation: WidgetStateProperty.resolveWith((states) =>
        states.contains(WidgetState.focused) ? 5.0 : 0.0),
      shadowColor: const WidgetStatePropertyAll(Color(0xAA65EAFF)),
      shape: WidgetStatePropertyAll(RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
      )),
      textStyle: const WidgetStatePropertyAll(TextStyle(fontWeight: FontWeight.w700)),
    );
  }
  return base.copyWith(
    scaffoldBackgroundColor: const Color(0xFF0F111A),
    focusColor: const Color(0xFF67E8F9).withValues(alpha: 0.55),
    textButtonTheme: TextButtonThemeData(style: focusStyle(const Color(0xFF302343), Colors.white)),
    filledButtonTheme: FilledButtonThemeData(style: focusStyle(const Color(0xFF7544B5), Colors.white)),
    elevatedButtonTheme: ElevatedButtonThemeData(style: focusStyle(const Color(0xFF7544B5), Colors.white)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: focusStyle(const Color(0xFF302343), Colors.white).copyWith(
      side: WidgetStateProperty.resolveWith((states) => BorderSide(
        color: states.contains(WidgetState.focused) && !states.contains(WidgetState.disabled)
            ? const Color(0xFF65EAFF) : Colors.white38,
        width: 3,
      )),
    )),
    iconButtonTheme: IconButtonThemeData(style: focusStyle(Colors.transparent, Colors.white)),
  );
}

class KaraokeApp extends StatelessWidget {
  const KaraokeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Karaoke Beat',
      debugShowCheckedModeBanner: false,
      shortcuts: <ShortcutActivator, Intent>{
        ...WidgetsApp.defaultShortcuts,
        LogicalKeySet(LogicalKeyboardKey.select): const ActivateIntent(),
        LogicalKeySet(LogicalKeyboardKey.gameButtonA): const ActivateIntent(),
        LogicalKeySet(LogicalKeyboardKey.arrowUp): const DirectionalFocusIntent(
          TraversalDirection.up,
        ),
        LogicalKeySet(LogicalKeyboardKey.arrowDown):
            const DirectionalFocusIntent(TraversalDirection.down),
        LogicalKeySet(LogicalKeyboardKey.arrowLeft):
            const DirectionalFocusIntent(TraversalDirection.left),
        LogicalKeySet(LogicalKeyboardKey.arrowRight):
            const DirectionalFocusIntent(TraversalDirection.right),
      },
      theme: _karaogoTheme(),
      home: const KaraokeHomeController(),
    );
  }
}

class KaraokeHomeController extends StatefulWidget {
  const KaraokeHomeController({super.key});

  @override
  State<KaraokeHomeController> createState() => _KaraokeHomeControllerState();
}

class _KaraokeHomeControllerState extends State<KaraokeHomeController> {
  final SongRepository _repository = SongRepository();

  List<SongMetadata> _catalog = [];
  final List<QueueEntry> _queue = [];

  String _currentUser = 'Luis';
  String _serverUrl = kIsWeb
      ? 'http://127.0.0.1:3000'
      : 'http://localhost:3000';
  String _sdCardPath = '';

  double _musicVolume = 0.85;
  double _vocalGain = 1.45;
  double _latencyOffsetMs = 0.0;

  // 0 = Normal, 1 = Mediano, 2 = Alto, 3 = Custom
  int _autotuneMode = 1;
  double _customStrength = 0.80;
  double _customSpeed = 0.40;
  double _customDrive = 0.20;
  double _customReverb = 0.18;
  int _customGrain = 1200;

  RemoteServer? _remoteServer;
  String? _remoteUrl;
  Timer? _remoteAddressTimer;
  bool _checkingRemoteAddress = false;

  Future<void> _refreshRemoteAddress() async {
    if (_checkingRemoteAddress || !mounted) return;
    _checkingRemoteAddress = true;
    String? url;
    try {
      url = await _remoteServer?.localUrl();
    } catch (_) {
      url = null;
    } finally {
      _checkingRemoteAddress = false;
    }
    if (mounted && url != _remoteUrl) {
      setState(() => _remoteUrl = url);
    }
  }

  int _stageSession = 0;
  SongMetadata? _activeStageSong;

  Future<void> _startRemote() async {
    if (kIsWeb || !mounted || _remoteServer != null) return;
    final server = RemoteServer(
      catalog: () => _catalog,
      status: () => {
        'active': _activeStageSong != null,
        'title': _activeStageSong?.title,
        'singer': _activeStageSong == null ? null : _activeStageSinger,
      },
      queue: () => _queue
          .map(
            (q) => <String, dynamic>{
              'id': q.id,
              'song': {'slug': q.song.slug, 'title': q.song.title},
              'singer': q.singerName,
            },
          )
          .toList(),
      submit: _remoteSubmit,
      remove: (id) {
        if (!mounted) return false;
        final index = _queue.indexWhere((q) => q.id == id);
        if (index < 0) return false;
        setState(() => _queue.removeAt(index));
        return true;
      },
    );
    _remoteServer = server;
    try {
      await server.start();
      if (!mounted) return;
      await _refreshRemoteAddress();
      if (!mounted) return;
      _remoteAddressTimer?.cancel();
      _remoteAddressTimer = Timer.periodic(
        const Duration(seconds: 10),
        (_) => unawaited(_refreshRemoteAddress()),
      );
      debugPrint('KaraoGo Remote: porta 8080');
    } catch (e) {
      debugPrint('KaraoGo Remote: $e');
    }
  }

  Map<String, dynamic> _remoteSubmit(String slug, String singer, bool play) {
    if (!mounted || _isBootstrapping)
      return {'success': false, 'message': 'KaraoGo indisponível.'};
    final matches = _catalog.where((s) => s.slug == slug);
    if (matches.isEmpty)
      return {'success': false, 'message': 'Música não encontrada.'};
    final song = matches.first;
    if (play && _activeStageSong == null && _queue.isEmpty) {
      _startSinging(song, singer);
      return {
        'success': true,
        'action': 'playing',
        'message': 'Música selecionada para cantar!',
      };
    }
    if (_queue.length >= 200)
      return {'success': false, 'message': 'Fila cheia.'};
    if (!_enqueueSong(song, singer)) {
      return {'success': false, 'message': 'Esta música já está na fila para este cantor.'};
    }
    return {
      'success': true,
      'action': 'queued',
      'position': _queue.length,
      'message': 'Música adicionada à fila!',
    };
  }

  @override
  void dispose() {
    _remoteAddressTimer?.cancel();
    final server = _remoteServer;
    if (server != null) unawaited(server.close());
    super.dispose();
  }

  String _activeStageSinger = 'Luis';
  bool _isBootstrapping = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_bootstrap());
    });
  }

  String? _startupError;
  String _startupStatus = 'Lendo configurações...';
  bool _loadingCatalog = false;

  Future<void> _bootstrap() async {
    try {
      await _loadStartup();
    } catch (e) {
      if (mounted) setState(() { _startupError = e.toString(); });
    }
  }

  Future<void> _loadStartup() async {
    final cfg = await _repository.loadAppConfig();
    if (cfg['user_name'] is String && (cfg['user_name'] as String).isNotEmpty) {
      _currentUser = cfg['user_name'] as String;
    }
    if (cfg['server_url'] is String &&
        (cfg['server_url'] as String).isNotEmpty) {
      _serverUrl = cfg['server_url'] as String;
    }
    if (cfg['sd_path'] is String) {
      _sdCardPath = cfg['sd_path'] as String;
    }
    if (cfg['music_volume'] is num) {
      _musicVolume = (cfg['music_volume'] as num).toDouble();
    }
    if (cfg['vocal_gain'] is num) {
      _vocalGain = (cfg['vocal_gain'] as num).toDouble();
    }
    if (cfg['latency_ms'] is num) {
      _latencyOffsetMs = (cfg['latency_ms'] as num).toDouble();
    }
    if (cfg['autotune_mode'] is int) {
      _autotuneMode = (cfg['autotune_mode'] as int).clamp(0, 3);
    }
    if (cfg['custom_strength'] is num) {
      _customStrength = (cfg['custom_strength'] as num).toDouble();
    }
    if (cfg['custom_speed'] is num) {
      _customSpeed = (cfg['custom_speed'] as num).toDouble();
    }
    if (cfg['custom_drive'] is num) {
      _customDrive = (cfg['custom_drive'] as num).toDouble();
    }
    if (cfg['custom_reverb'] is num) {
      _customReverb = (cfg['custom_reverb'] as num).toDouble();
    }
    if (cfg['custom_grain'] is int) {
      _customGrain = (cfg['custom_grain'] as int).clamp(640, 2048);
    }

    if (mounted) setState(() => _startupStatus = 'Carregando catálogo de músicas...');
    await _refreshCatalog();
    if (mounted) {
      setState(() => _isBootstrapping = false);
      unawaited(_startRemote());
    }
  }

  Future<void> _refreshCatalog({String? selectSlug}) async {
    if (_loadingCatalog) return;
    _loadingCatalog = true;
    try {
      final list = await _repository.listLocalSongsMeta();
      if (mounted) setState(() => _catalog = list);
    } finally {
      _loadingCatalog = false;
    }
  }

  void _startSinging(SongMetadata song, String singer) {
    KaraogoDialogs.closeAll();
    setState(() {
      _stageSession++;
      _activeStageSong = song;
      _activeStageSinger = singer;
    });
  }

  bool _enqueueSong(SongMetadata song, String singer) {
    if (_queue.length >= 200 || _queue.any((q) => q.song.slug == song.slug && q.singerName.trim().toLowerCase() == singer.trim().toLowerCase())) return false;
    setState(() {
      _queue.add(QueueEntry(song: song, singerName: singer));
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 2),
        content: Text('Adicionada à fila: ${song.title} (Cantor: $singer)'),
      ),
    );
    return true;
  }

  void _playNextInQueue() {
    KaraogoDialogs.closeAll();
    if (_queue.isEmpty) {
      setState(() => _activeStageSong = null);
      return;
    }
    final next = _queue.removeAt(0);
    setState(() {
      _stageSession++;
      _activeStageSong = next.song;
      _activeStageSinger = next.singerName;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_isBootstrapping) {
      return Scaffold(body: Center(child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('KaraoGo', style: TextStyle(fontSize: 36, fontWeight: FontWeight.bold)),
          const SizedBox(height: 24),
          if (_startupError == null) ...[
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(_startupStatus),
          ] else ...[
            Text('Não foi possível carregar o acervo: $_startupError', textAlign: TextAlign.center),
            const SizedBox(height: 16),
            ElevatedButton(autofocus: true, onPressed: () {
              setState(() => _startupError = null);
              unawaited(_bootstrap());
            }, child: const Text('Tentar novamente')),
            TextButton(onPressed: () {
              setState(() => _isBootstrapping = false);
              unawaited(_startRemote());
            }, child: const Text('Abrir biblioteca e configurar armazenamento')),
          ],
        ]),
      )));
    }

    if (_activeStageSong != null) {
      return KaraokeStageScreen(
        remoteUrl: _remoteUrl,
        key: ValueKey(_stageSession),
        repository: _repository,
        songMeta: _activeStageSong!,
        singerName: _activeStageSinger,
        serverUrl: _serverUrl,
        nextInQueue: _queue.isNotEmpty ? _queue.first : null,
        liveNextInQueue: () => _queue.isNotEmpty ? _queue.first : null,
        initialMusicVolume: _musicVolume,
        initialVocalGain: _vocalGain,
        initialLatencyMs: _latencyOffsetMs,
        initialAutotuneMode: _autotuneMode,
        initialCustomStrength: _customStrength,
        initialCustomSpeed: _customSpeed,
        initialCustomDrive: _customDrive,
        initialCustomReverb: _customReverb,
        initialCustomGrain: _customGrain,
        onMixerChanged:
            ({
              required double vol,
              required double gain,
              required double lat,
              required int mode,
              required double strength,
              required double speed,
              required double drive,
              required double reverb,
              required int grain,
            }) async {
              _musicVolume = vol;
              _vocalGain = gain;
              _latencyOffsetMs = lat;
              _autotuneMode = mode;
              _customStrength = strength;
              _customSpeed = speed;
              _customDrive = drive;
              _customReverb = reverb;
              _customGrain = grain;

              await _repository.saveAppConfig(
                musicVolume: vol,
                vocalGain: gain,
                latencyOffsetMs: lat,
              );
            },
        onNextQueue: _playNextInQueue,
        onBackToMenu: () {
          KaraogoDialogs.closeAll();
          setState(() => _activeStageSong = null);
        },
      );
    }

    return SongSelectScreen(
      remoteUrl: _remoteUrl,
      repository: _repository,
      catalog: _catalog,
      currentUser: _currentUser,
      serverUrl: _serverUrl,
      sdCardPath: _sdCardPath,
      queue: _queue,
      onUserChanged: (newUser) {
        setState(() => _currentUser = newUser);
        _repository.saveAppConfig(userName: newUser);
      },
      onSettingsSaved: (url, sd) async {
        setState(() {
          _serverUrl = url;
          _sdCardPath = sd;
        });
        await _repository.saveAppConfig(serverUrl: url, sdPath: sd);
        await _refreshCatalog();
      },
      onCatalogRefresh: _refreshCatalog,
      onStartSing: _startSinging,
      onEnqueue: _enqueueSong,
      onRemoveQueueAt: (idx) => setState(() => _queue.removeAt(idx)),
      onDeleteSong: (slug) async {
        await _repository.deleteLocalSong(slug);
        await _refreshCatalog();
      },
    );
  }
}
