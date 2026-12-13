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
  runApp(const KaraokeApp());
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
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0F111A),
        focusColor: const Color(0xFF38BDF8).withValues(alpha: 0.32),
      ),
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
  int _stageSession = 0;
  SongMetadata? _activeStageSong;

  Future<void> _startRemote() async {
    if (kIsWeb || !mounted) return;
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
              'song': {'slug': q.song.slug, 'title': q.song.title},
              'singer': q.singerName,
            },
          )
          .toList(),
      submit: _remoteSubmit,
    );
    _remoteServer = server;
    try {
      await server.start();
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
    _enqueueSong(song, singer);
    return {
      'success': true,
      'action': 'queued',
      'position': _queue.length,
      'message': 'Música adicionada à fila!',
    };
  }

  @override
  void dispose() {
    final server = _remoteServer;
    if (server != null) unawaited(server.close());
    super.dispose();
  }

  String _activeStageSinger = 'Luis';
  bool _isBootstrapping = true;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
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

    await _refreshCatalog();
    if (mounted) {
      setState(() => _isBootstrapping = false);
      unawaited(_startRemote());
    }
  }

  Future<void> _refreshCatalog({String? selectSlug}) async {
    final list = await _repository.listLocalSongsMeta();
    if (mounted) {
      setState(() => _catalog = list);
    }
  }

  void _startSinging(SongMetadata song, String singer) {
    setState(() {
      _stageSession++;
      _activeStageSong = song;
      _activeStageSinger = singer;
    });
  }

  void _enqueueSong(SongMetadata song, String singer) {
    setState(() {
      _queue.add(QueueEntry(song: song, singerName: singer));
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 2),
        content: Text('Adicionada à fila: ${song.title} (Cantor: $singer)'),
      ),
    );
  }

  void _playNextInQueue() {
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
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    if (_activeStageSong != null) {
      return KaraokeStageScreen(
        key: ValueKey(_stageSession),
        repository: _repository,
        songMeta: _activeStageSong!,
        singerName: _activeStageSinger,
        serverUrl: _serverUrl,
        nextInQueue: _queue.isNotEmpty ? _queue.first : null,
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
        onBackToMenu: () => setState(() => _activeStageSong = null),
      );
    }

    return SongSelectScreen(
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
