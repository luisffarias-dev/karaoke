import 'dart:async';
import 'dart:math' as math;
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'models/song_models.dart';
import 'screens/song_select_screen.dart';
import 'services/native_audio_service.dart';
import 'services/song_repository.dart';
import 'widgets/karaogo_background.dart';
import 'widgets/karaogo_scale.dart';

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
        LogicalKeySet(LogicalKeyboardKey.arrowUp): const DirectionalFocusIntent(TraversalDirection.up),
        LogicalKeySet(LogicalKeyboardKey.arrowDown): const DirectionalFocusIntent(TraversalDirection.down),
        LogicalKeySet(LogicalKeyboardKey.arrowLeft): const DirectionalFocusIntent(TraversalDirection.left),
        LogicalKeySet(LogicalKeyboardKey.arrowRight): const DirectionalFocusIntent(TraversalDirection.right),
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
  String _serverUrl = kIsWeb ? 'http://127.0.0.1:3000' : 'http://192.168.1.8:3000';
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

  SongMetadata? _activeStageSong;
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
    if (cfg['server_url'] is String && (cfg['server_url'] as String).isNotEmpty) {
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
        key: ValueKey('${_activeStageSong!.slug}_${DateTime.now().millisecondsSinceEpoch}'),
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
        onMixerChanged: ({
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
          final cfg = await _repository.loadAppConfig();
          cfg['autotune_mode'] = mode;
          cfg['custom_strength'] = strength;
          cfg['custom_speed'] = speed;
          cfg['custom_drive'] = drive;
          cfg['custom_reverb'] = reverb;
          cfg['custom_grain'] = grain;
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
        _serverUrl = url;
        _sdCardPath = sd;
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

class KaraokeStageScreen extends StatefulWidget {
  final SongRepository repository;
  final SongMetadata songMeta;
  final String singerName;
  final String serverUrl;
  final QueueEntry? nextInQueue;
  final double initialMusicVolume;
  final double initialVocalGain;
  final double initialLatencyMs;
  final int initialAutotuneMode;
  final double initialCustomStrength;
  final double initialCustomSpeed;
  final double initialCustomDrive;
  final double initialCustomReverb;
  final int initialCustomGrain;
  final void Function({
    required double vol,
    required double gain,
    required double lat,
    required int mode,
    required double strength,
    required double speed,
    required double drive,
    required double reverb,
    required int grain,
  }) onMixerChanged;
  final VoidCallback onNextQueue;
  final VoidCallback onBackToMenu;

  const KaraokeStageScreen({
    super.key,
    required this.repository,
    required this.songMeta,
    required this.singerName,
    required this.serverUrl,
    required this.nextInQueue,
    required this.initialMusicVolume,
    required this.initialVocalGain,
    required this.initialLatencyMs,
    required this.initialAutotuneMode,
    required this.initialCustomStrength,
    required this.initialCustomSpeed,
    required this.initialCustomDrive,
    required this.initialCustomReverb,
    required this.initialCustomGrain,
    required this.onMixerChanged,
    required this.onNextQueue,
    required this.onBackToMenu,
  });

  @override
  State<KaraokeStageScreen> createState() => _KaraokeStageScreenState();
}

class _KaraokeStageScreenState extends State<KaraokeStageScreen>
    with SingleTickerProviderStateMixin {
  final AudioPlayer _player = AudioPlayer();
  final NativeAudioService _audioEngine = NativeAudioService();
  final FocusNode _stageFocusNode = FocusNode();

  late final AnimationController _eqController;

  List<LyricLine> _lyrics = [];
  List<MelodyNote> _melody = [];
  bool _isLoading = true;

  Timer? _pitchTimer;
  StreamSubscription<PlayerState>? _playerStateSub;
  double _userMidi = -1.0;
  bool _isPitchMatch = false;
  int _score = 0;
  int _activeNoteTicks = 0;
  int _matchedTicks = 0;
  bool _resultShown = false;

  // Retorno vocal ativo junto com o beat por padrao
  bool _monitorEnabled = true;
  late int _autotuneMode;
  late double _customStrength;
  late double _customSpeed;
  late double _customDrive;
  late double _customReverb;
  late int _customGrain;

  late double _musicVolume;
  late double _vocalGain;
  late double _latencyOffsetMs;

  static const List<String> _modeLabels = ['Normal', 'Mediano', 'Alto', 'Custom'];

  @override
  void initState() {
    super.initState();
    _musicVolume = widget.initialMusicVolume;
    _vocalGain = widget.initialVocalGain;
    _latencyOffsetMs = widget.initialLatencyMs;
    _autotuneMode = widget.initialAutotuneMode;
    _customStrength = widget.initialCustomStrength;
    _customSpeed = widget.initialCustomSpeed;
    _customDrive = widget.initialCustomDrive;
    _customReverb = widget.initialCustomReverb;
    _customGrain = widget.initialCustomGrain;

    _eqController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat();

    _playerStateSub = _player.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed && !_resultShown) {
        _resultShown = true;
        _pausePlayback();
        _showEndScoreDialog();
      }
    });
    _loadAndAutoStart();
  }

  void _syncNativeEngineParams() {
    if (kIsWeb) return;
    _audioEngine.setMonitorEnabled(_monitorEnabled);
    _audioEngine.setAutotuneMode(_autotuneMode);
    _audioEngine.setCustomAutotuneParams(
      strength: _customStrength,
      speed: _customSpeed,
      drive: _customDrive,
      reverb: _customReverb,
      grainSize: _customGrain,
    );
    _audioEngine.setVocalGain(_vocalGain);
  }

  void _notifyMixerChanged() {
    widget.onMixerChanged(
      vol: _musicVolume,
      gain: _vocalGain,
      lat: _latencyOffsetMs,
      mode: _autotuneMode,
      strength: _customStrength,
      speed: _customSpeed,
      drive: _customDrive,
      reverb: _customReverb,
      grain: _customGrain,
    );
  }

  Future<void> _loadAndAutoStart() async {
    try {
      final bundle = await widget.repository.loadSongData(widget.songMeta.slug, widget.serverUrl);
      final lyricsDecoded = jsonDecode(bundle.lyricsRaw);
      final List<dynamic> linesJson = lyricsDecoded is Map<String, dynamic>
          ? (lyricsDecoded['lines'] as List<dynamic>)
          : (lyricsDecoded as List<dynamic>);

      final List<dynamic> melodyJson = jsonDecode(bundle.melodyRaw) as List<dynamic>;

      await _player.stop();
      if (bundle.isAsset) {
        await _player.setAsset(bundle.audioUri);
      } else if (bundle.audioBytes != null) {
        final dataUri = Uri.dataFromBytes(bundle.audioBytes!, mimeType: 'audio/ogg');
        await _player.setAudioSource(AudioSource.uri(dataUri));
      } else {
        await _player.setFilePath(bundle.audioUri);
      }
      await _player.setVolume(_musicVolume);

      if (!mounted) return;
      final parsedLyrics = linesJson.map((e) => LyricLine.fromJson(e as Map<String, dynamic>)).toList();
      final rawMelody = melodyJson.map((e) => MelodyNote.fromJson(e as Map<String, dynamic>)).toList();

      final mergedMelody = List<MelodyNote>.from(rawMelody);
      const contour = [60, 62, 64, 65, 64, 62, 60, 59];
      int step = 0;

      for (final line in parsedLyrics) {
        if (line.words.isEmpty) {
          final hasNote = rawMelody.any((n) => n.time >= line.start - 0.2 && n.time <= line.end + 0.2);
          if (!hasNote && line.end > line.start) {
            final midi = contour[step % contour.length];
            step++;
            mergedMelody.add(MelodyNote(
              time: line.start,
              duration: (line.end - line.start).clamp(0.25, 4.0),
              midi: midi,
              note: 'C4',
            ));
          }
        } else {
          for (final w in line.words) {
            final wDur = (w.end - w.start).clamp(0.18, 2.5);
            final hasNote = rawMelody.any((n) => (n.time + n.duration) >= w.start && n.time <= w.end);
            if (!hasNote) {
              final midi = contour[step % contour.length];
              step++;
              mergedMelody.add(MelodyNote(
                time: w.start,
                duration: wDur,
                midi: midi,
                note: 'C4',
              ));
            }
          }
        }
      }
      mergedMelody.sort((a, b) => a.time.compareTo(b.time));

      setState(() {
        _lyrics = parsedLyrics;
        _melody = mergedMelody;
        _isLoading = false;
      });

      await _startPlayback();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 4),
          backgroundColor: const Color(0xFFBE123C),
          content: Text('Não foi possível abrir "${widget.songMeta.title}": $e'),
        ),
      );
      widget.onBackToMenu();
    }
  }

  Future<void> _startPlayback() async {
    if (_player.processingState == ProcessingState.completed) {
      await _player.seek(Duration.zero);
      setState(() {
        _score = 0;
        _activeNoteTicks = 0;
        _matchedTicks = 0;
        _resultShown = false;
      });
    }

    if (!kIsWeb) {
      await _audioEngine.start();
      _syncNativeEngineParams();
    }

    await _player.play();
    _pitchTimer?.cancel();
    _pitchTimer = Timer.periodic(const Duration(milliseconds: 25), (_) {
      if (!mounted) return;
      final midi = _audioEngine.getCurrentMidi();
      final currentSec = (_player.position.inMilliseconds - _latencyOffsetMs) / 1000.0;

      final target = _findTargetMidi(currentSec);
      _audioEngine.setTargetMidi(target);

      final match = _evaluatePitchMatch(midi, target);

      setState(() {
        _userMidi = midi;
        _isPitchMatch = match;
        if (_player.playing && target > 0) {
          _activeNoteTicks++;
          if (match) {
            _matchedTicks++;
            _score += 10;
          }
        }
      });
    });
    setState(() {});
  }

  Future<void> _pausePlayback() async {
    _pitchTimer?.cancel();
    _audioEngine.stop();
    await _player.pause();
    if (mounted) {
      setState(() {
        _userMidi = -1.0;
        _isPitchMatch = false;
      });
    }
  }

  double _findTargetMidi(double currentSec) {
    for (final note in _melody) {
      if (currentSec >= note.time - 0.18 && currentSec <= note.time + note.duration + 0.18) {
        return note.midi.toDouble();
      }
    }
    return -1.0;
  }

  bool _evaluatePitchMatch(double userMidi, double targetMidi) {
    if (userMidi <= 0 || targetMidi <= 0) return false;
    final userPitchClass = userMidi % 12.0;
    final targetPitchClass = targetMidi % 12.0;
    double diff = (userPitchClass - targetPitchClass).abs();
    if (diff > 6.0) diff = 12.0 - diff;
    return diff <= 1.5;
  }

  String _fmtTime(Duration d) {
    final total = d.inSeconds.clamp(0, 35999);
    final m = (total ~/ 60).toString().padLeft(2, '0');
    final s = (total % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  void _selectAutotuneMode(int mode) {
    setState(() => _autotuneMode = mode);
    _syncNativeEngineParams();
    _notifyMixerChanged();
    if (mode == 3) {
      _openMixerModal();
    }
  }

  void _showEndScoreDialog() {
    final accuracy = _activeNoteTicks > 0
        ? ((_matchedTicks / _activeNoteTicks) * 100).clamp(0, 100).round()
        : 0;

    final String rankTitle = accuracy >= 75
        ? 'Estrela do Palco'
        : (accuracy >= 45 ? 'Mandou Bem!' : 'Aquecendo a Voz');
    final Color rankColor = accuracy >= 75
        ? const Color(0xFFEC4899)
        : (accuracy >= 45 ? const Color(0xFFA855F7) : const Color(0xFF38BDF8));

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF141132),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: rankColor, width: 1.6),
        ),
        title: Text(
          rankTitle,
          textAlign: TextAlign.center,
          style: TextStyle(color: rankColor, fontWeight: FontWeight.w800, fontSize: 24),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Cantor: ${widget.singerName}', style: const TextStyle(color: Color(0xFF38BDF8))),
            const SizedBox(height: 4),
            Text(widget.songMeta.title, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
            const SizedBox(height: 16),
            Text('$_score pts', style: const TextStyle(color: Colors.white, fontSize: 36, fontWeight: FontWeight.w900)),
            const SizedBox(height: 6),
            Text('Precisão: $accuracy%', style: TextStyle(fontSize: 16, color: rankColor, fontWeight: FontWeight.w700)),
            if (widget.nextInQueue != null) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFF9333EA).withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFEC4899).withValues(alpha: 0.4)),
                ),
                child: Text(
                  'A seguir na fila: ${widget.nextInQueue!.song.title} (${widget.nextInQueue!.singerName})',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
            ],
          ],
        ),
        actionsAlignment: MainAxisAlignment.spaceEvenly,
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              widget.onBackToMenu();
            },
            child: const Text('Biblioteca', style: TextStyle(color: Colors.white70)),
          ),
          if (widget.nextInQueue != null)
            ElevatedButton.icon(
              autofocus: true,
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFEC4899)),
              icon: const Icon(Icons.skip_next_rounded, color: Colors.white),
              label: const Text('Próxima da Fila', style: TextStyle(color: Colors.white)),
              onPressed: () {
                Navigator.pop(ctx);
                widget.onNextQueue();
              },
            )
          else
            ElevatedButton.icon(
              autofocus: true,
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF9333EA)),
              icon: const Icon(Icons.replay_rounded, color: Colors.white),
              label: const Text('Cantar de Novo', style: TextStyle(color: Colors.white)),
              onPressed: () async {
                Navigator.pop(ctx);
                await _player.seek(Duration.zero);
                setState(() {
                  _score = 0;
                  _activeNoteTicks = 0;
                  _matchedTicks = 0;
                  _resultShown = false;
                });
                await _startPlayback();
              },
            ),
        ],
      ),
    );
  }

  void _openMixerModal() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF141132),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        side: BorderSide(color: Color(0xFF9333EA), width: 1.4),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 18, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.tune_rounded, color: Color(0xFFEC4899)),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'Mixer & Filtro Auto-Tune',
                        style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                    ),
                    IconButton(
                      autofocus: true,
                      icon: const Icon(Icons.close_rounded, color: Colors.white),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const Text('Preset de Auto-Tune', style: TextStyle(color: Colors.white70, fontSize: 13)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: List.generate(_modeLabels.length, (idx) {
                    final selected = _autotuneMode == idx;
                    return ChoiceChip(
                      label: Text(_modeLabels[idx]),
                      selected: selected,
                      selectedColor: const Color(0xFFEC4899),
                      backgroundColor: Colors.white10,
                      labelStyle: TextStyle(
                        color: Colors.white,
                        fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                      ),
                      onSelected: (_) {
                        setModalState(() => _autotuneMode = idx);
                        setState(() => _autotuneMode = idx);
                        _syncNativeEngineParams();
                        _notifyMixerChanged();
                      },
                    );
                  }),
                ),
                if (_autotuneMode == 3) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFFEC4899).withValues(alpha: 0.45)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Ajuste Fino (Modo Custom)',
                          style: TextStyle(color: Color(0xFFEC4899), fontWeight: FontWeight.bold, fontSize: 13),
                        ),
                        const SizedBox(height: 8),
                        Text('Força da Afinação: ${(_customStrength * 100).round()}%', style: const TextStyle(color: Colors.white70, fontSize: 12)),
                        Slider(
                          value: _customStrength,
                          min: 0.0,
                          max: 1.0,
                          activeColor: const Color(0xFFEC4899),
                          onChanged: (v) {
                            setModalState(() => _customStrength = v);
                            setState(() => _customStrength = v);
                            _syncNativeEngineParams();
                            _notifyMixerChanged();
                          },
                        ),
                        Text('Velocidade do Tune (Snap): ${(_customSpeed * 100).round()}%', style: const TextStyle(color: Colors.white70, fontSize: 12)),
                        Slider(
                          value: _customSpeed,
                          min: 0.05,
                          max: 0.95,
                          activeColor: const Color(0xFFA855F7),
                          onChanged: (v) {
                            setModalState(() => _customSpeed = v);
                            setState(() => _customSpeed = v);
                            _syncNativeEngineParams();
                            _notifyMixerChanged();
                          },
                        ),
                        Text('Distorção / Brilho Vocal: ${(_customDrive * 100).round()}%', style: const TextStyle(color: Colors.white70, fontSize: 12)),
                        Slider(
                          value: _customDrive,
                          min: 0.0,
                          max: 1.0,
                          activeColor: const Color(0xFFF59E0B),
                          onChanged: (v) {
                            setModalState(() => _customDrive = v);
                            setState(() => _customDrive = v);
                            _syncNativeEngineParams();
                            _notifyMixerChanged();
                          },
                        ),
                        Text('Reverb / Ambiência: ${((_customReverb / 0.60) * 100).round()}%', style: const TextStyle(color: Colors.white70, fontSize: 12)),
                        Slider(
                          value: _customReverb,
                          min: 0.0,
                          max: 0.60,
                          activeColor: const Color(0xFF38BDF8),
                          onChanged: (v) {
                            setModalState(() => _customReverb = v);
                            setState(() => _customReverb = v);
                            _syncNativeEngineParams();
                            _notifyMixerChanged();
                          },
                        ),
                        Text('Formante / Grão: $_customGrain samples', style: const TextStyle(color: Colors.white70, fontSize: 12)),
                        Slider(
                          value: _customGrain.toDouble(),
                          min: 640,
                          max: 2048,
                          activeColor: const Color(0xFF10B981),
                          onChanged: (v) {
                            final g = v.round();
                            setModalState(() => _customGrain = g);
                            setState(() => _customGrain = g);
                            _syncNativeEngineParams();
                            _notifyMixerChanged();
                          },
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                Text('Volume Instrumental (Beat): ${(_musicVolume * 100).round()}%', style: const TextStyle(color: Colors.white70)),
                Slider(
                  value: _musicVolume,
                  min: 0.0,
                  max: 1.0,
                  activeColor: const Color(0xFFEC4899),
                  onChanged: (v) {
                    setModalState(() => _musicVolume = v);
                    setState(() => _musicVolume = v);
                    _player.setVolume(v);
                    _notifyMixerChanged();
                  },
                ),
                if (!kIsWeb) ...[
                  Text('Volume do Retorno Vocal: ${(_vocalGain * 100).round()}%', style: const TextStyle(color: Colors.white70)),
                  Slider(
                    value: _vocalGain,
                    min: 0.0,
                    max: 2.5,
                    activeColor: const Color(0xFFA855F7),
                    onChanged: (v) {
                      setModalState(() => _vocalGain = v);
                      setState(() => _vocalGain = v);
                      _syncNativeEngineParams();
                      _notifyMixerChanged();
                    },
                  ),
                ],
                Text('Compensação de Latência HDMI/TV: ${_latencyOffsetMs.round()} ms', style: const TextStyle(color: Colors.white70)),
                Slider(
                  value: _latencyOffsetMs,
                  min: -300.0,
                  max: 300.0,
                  divisions: 60,
                  activeColor: const Color(0xFF38BDF8),
                  onChanged: (v) {
                    setModalState(() => _latencyOffsetMs = v);
                    setState(() => _latencyOffsetMs = v);
                    _notifyMixerChanged();
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _eqController.dispose();
    _stageFocusNode.dispose();
    _playerStateSub?.cancel();
    _pitchTimer?.cancel();
    _audioEngine.stop();
    _player.dispose();
    super.dispose();
  }

  int _findCurrentLineIndex(double currentSec) {
    if (_lyrics.isEmpty) return -1;
    for (int i = 0; i < _lyrics.length; i++) {
      final line = _lyrics[i];
      if (currentSec <= line.end + 0.35) {
        return i;
      }
    }
    return _lyrics.length - 1;
  }

  @override
  Widget build(BuildContext context) {
    final scale = KaraogoScale.of(context);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        await _pausePlayback();
        widget.onBackToMenu();
      },
      child: KeyboardListener(
        focusNode: _stageFocusNode,
        autofocus: true,
        onKeyEvent: (event) async {
          if (event is! KeyDownEvent) return;
          if (event.logicalKey == LogicalKeyboardKey.escape ||
              event.logicalKey == LogicalKeyboardKey.goBack) {
            await _pausePlayback();
            widget.onBackToMenu();
          } else if (event.logicalKey == LogicalKeyboardKey.space ||
              event.logicalKey == LogicalKeyboardKey.enter ||
              event.logicalKey == LogicalKeyboardKey.select) {
            if (_player.playing) {
              await _pausePlayback();
            } else {
              await _startPlayback();
            }
          }
        },
        child: Scaffold(
          backgroundColor: const Color(0xFF090A18),
          body: KaraogoBackground(
            variant: KaraogoBgVariant.stage,
            scrimOpacity: 0.30,
            child: SafeArea(
              child: _isLoading
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(color: Color(0xFFEC4899)),
                          const SizedBox(height: 16),
                          Text(
                            'Carregando "${widget.songMeta.title}"...',
                            style: const TextStyle(color: Colors.white70),
                          ),
                          const SizedBox(height: 16),
                          OutlinedButton.icon(
                            onPressed: () {
                              _pausePlayback();
                              widget.onBackToMenu();
                            },
                            icon: const Icon(Icons.arrow_back_rounded, size: 18),
                            label: const Text('Cancelar'),
                          ),
                        ],
                      ),
                    )
                  : StreamBuilder<Duration>(
                      stream: _player.positionStream,
                      builder: (context, snapshot) {
                        final position = snapshot.data ?? Duration.zero;
                        final currentSec = (position.inMilliseconds - _latencyOffsetMs) / 1000.0;
                        final duration = _player.duration ?? const Duration(seconds: 1);
                        final maxSec = (duration.inMilliseconds / 1000.0).clamp(1.0, 9999.0);
                        final curSecClamped = (position.inMilliseconds / 1000.0).clamp(0.0, maxSec);
                        final lineIdx = _findCurrentLineIndex(currentSec);

                        return Column(
                          children: [
                            _buildTopPlayerBar(position, duration, curSecClamped, maxSec),
                            const SizedBox(height: 8),
                            Container(
                              height: scale.isMobile ? 96 : 128,
                              margin: EdgeInsets.symmetric(horizontal: scale.isMobile ? 12 : 24),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.035),
                                borderRadius: BorderRadius.circular(18),
                                border: Border.all(
                                  color: _isPitchMatch
                                      ? const Color(0xFFEC4899)
                                      : Colors.white.withValues(alpha: 0.09),
                                  width: _isPitchMatch ? 1.8 : 1.0,
                                ),
                                boxShadow: _isPitchMatch
                                    ? [
                                        BoxShadow(
                                          color: const Color(0xFFEC4899).withValues(alpha: 0.25),
                                          blurRadius: 16,
                                        ),
                                      ]
                                    : null,
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(18),
                                child: CustomPaint(
                                  size: Size.infinite,
                                  painter: PitchTrackPainter(
                                    notes: _melody,
                                    currentTime: currentSec,
                                    userMidi: _userMidi,
                                    isMatch: _isPitchMatch,
                                  ),
                                ),
                              ),
                            ),
                            const Spacer(),
                            Padding(
                              padding: EdgeInsets.symmetric(horizontal: scale.isMobile ? 16 : 36),
                              child: lineIdx >= 0 && lineIdx < _lyrics.length
                                  ? Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        _buildHighlightedLine(_lyrics[lineIdx], currentSec),
                                        const SizedBox(height: 12),
                                        if (lineIdx + 1 < _lyrics.length)
                                          Text(
                                            _lyrics[lineIdx + 1].text,
                                            textAlign: TextAlign.center,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: scale.sp(22),
                                              fontWeight: FontWeight.w600,
                                              color: Colors.white70,
                                            ),
                                          ),
                                        const SizedBox(height: 6),
                                        if (lineIdx + 2 < _lyrics.length)
                                          Text(
                                            _lyrics[lineIdx + 2].text,
                                            textAlign: TextAlign.center,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: scale.sp(19),
                                              fontWeight: FontWeight.w500,
                                              color: Colors.white38,
                                            ),
                                          ),
                                      ],
                                    )
                                  : Text(
                                      '♪ Instrumental ♪',
                                      style: TextStyle(
                                        fontSize: scale.sp(28),
                                        fontWeight: FontWeight.w700,
                                        color: Colors.white54,
                                        letterSpacing: 1.2,
                                      ),
                                    ),
                            ),
                            const Spacer(),
                            _buildBottomEqualizer(),
                          ],
                        );
                      },
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAutotunePills() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(_modeLabels.length, (idx) {
        final active = _autotuneMode == idx;
        return Padding(
          padding: const EdgeInsets.only(right: 4),
          child: InkWell(
            onTap: () => _selectAutotuneMode(idx),
            borderRadius: BorderRadius.circular(10),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: active
                    ? const Color(0xFF9333EA)
                    : Colors.white.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: active ? const Color(0xFFEC4899) : Colors.white24,
                ),
              ),
              child: Text(
                _modeLabels[idx],
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 10.5,
                  fontWeight: active ? FontWeight.w800 : FontWeight.w500,
                ),
              ),
            ),
          ),
        );
      }),
    );
  }

  Widget _buildMonitorPill() {
    return InkWell(
      onTap: () {
        final next = !_monitorEnabled;
        setState(() => _monitorEnabled = next);
        _audioEngine.setMonitorEnabled(next);
      },
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: _monitorEnabled
              ? const Color(0xFFEC4899).withValues(alpha: 0.25)
              : Colors.white.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: _monitorEnabled ? const Color(0xFFEC4899) : Colors.white24,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _monitorEnabled ? Icons.mic_rounded : Icons.mic_off_rounded,
              size: 14,
              color: _monitorEnabled ? const Color(0xFFEC4899) : Colors.white60,
            ),
            const SizedBox(width: 4),
            Text(
              _monitorEnabled ? 'Retorno' : 'Mudo',
              style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopPlayerBar(Duration position, Duration duration, double curSec, double maxSec) {
    final scale = KaraogoScale.of(context);
    if (scale.isMobile) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  _circleCtrlBtn(
                    icon: Icons.arrow_back_rounded,
                    onTap: () async {
                      await _pausePlayback();
                      widget.onBackToMenu();
                    },
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.songMeta.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 14),
                        ),
                        Text(
                          'Cantor: ${widget.singerName}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white70, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(colors: [Color(0xFF9333EA), Color(0xFFEC4899)]),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text('$_score pts', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 11)),
                  ),
                  const SizedBox(width: 6),
                  _circleCtrlBtn(
                    icon: _player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    highlight: true,
                    onTap: () => _player.playing ? _pausePlayback() : _startPlayback(),
                  ),
                  const SizedBox(width: 6),
                  _circleCtrlBtn(icon: Icons.tune_rounded, onTap: _openMixerModal),
                ],
              ),
              if (!kIsWeb) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    _buildMonitorPill(),
                    const SizedBox(width: 6),
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: _buildAutotunePills(),
                      ),
                    ),
                  ],
                ),
              ],
              Row(
                children: [
                  Expanded(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 3,
                        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
                        activeTrackColor: const Color(0xFFEC4899),
                        inactiveTrackColor: Colors.white12,
                        thumbColor: Colors.white,
                      ),
                      child: Slider(
                        value: curSec,
                        max: maxSec,
                        onChanged: (val) => _player.seek(Duration(milliseconds: (val * 1000).toInt())),
                      ),
                    ),
                  ),
                  Text(
                    '${_fmtTime(position)} / ${_fmtTime(duration)}',
                    style: const TextStyle(color: Colors.white70, fontSize: 11),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 4),
      child: Row(
        children: [
          InkWell(
            focusColor: const Color(0xFF38BDF8).withValues(alpha: 0.35),
            onTap: () async {
              await _pausePlayback();
              widget.onBackToMenu();
            },
            borderRadius: BorderRadius.circular(14),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.arrow_back_rounded, color: Colors.white, size: 18),
                  SizedBox(width: 8),
                  Text('Voltar à seleção', style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
              ),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      gradient: const LinearGradient(
                        colors: [Color(0xFF9333EA), Color(0xFFEC4899)],
                      ),
                    ),
                    child: const Icon(Icons.music_note_rounded, color: Colors.white, size: 20),
                  ),
                  const SizedBox(width: 12),
                  Flexible(
                    flex: 2,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          widget.songMeta.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: scale.sp(15)),
                        ),
                        Text(
                          'Cantor: ${widget.singerName} • Pedido por ${widget.songMeta.requestedBy}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Colors.white70, fontSize: scale.sp(12)),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 3,
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 4,
                        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                        overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                        activeTrackColor: const Color(0xFFEC4899),
                        inactiveTrackColor: Colors.white12,
                        thumbColor: Colors.white,
                      ),
                      child: Slider(
                        value: curSec,
                        max: maxSec,
                        onChanged: (val) => _player.seek(Duration(milliseconds: (val * 1000).toInt())),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${_fmtTime(position)} / ${_fmtTime(duration)}',
                    style: const TextStyle(color: Colors.white70, fontSize: 12, fontFeatures: [FontFeature.tabularFigures()]),
                  ),
                  const SizedBox(width: 10),
                  _circleCtrlBtn(
                    icon: Icons.replay_rounded,
                    onTap: () => _player.seek(Duration.zero),
                  ),
                  const SizedBox(width: 6),
                  _circleCtrlBtn(
                    icon: _player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    highlight: true,
                    onTap: () => _player.playing ? _pausePlayback() : _startPlayback(),
                  ),
                  if (widget.nextInQueue != null) ...[
                    const SizedBox(width: 6),
                    _circleCtrlBtn(
                      icon: Icons.skip_next_rounded,
                      onTap: () async {
                        await _pausePlayback();
                        widget.onNextQueue();
                      },
                    ),
                  ],
                  const SizedBox(width: 6),
                  _circleCtrlBtn(
                    icon: Icons.tune_rounded,
                    onTap: _openMixerModal,
                  ),
                  if (!kIsWeb) ...[
                    const SizedBox(width: 8),
                    _buildMonitorPill(),
                    const SizedBox(width: 8),
                    _buildAutotunePills(),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [Color(0xFF9333EA), Color(0xFFEC4899)],
                        ),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Text(
                        '$_score pts',
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _circleCtrlBtn({
    required IconData icon,
    required VoidCallback onTap,
    bool highlight = false,
  }) {
    return InkWell(
      focusColor: const Color(0xFF38BDF8).withValues(alpha: 0.38),
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: highlight
              ? const LinearGradient(colors: [Color(0xFF9333EA), Color(0xFFEC4899)])
              : null,
          color: highlight ? null : Colors.white.withValues(alpha: 0.08),
          border: Border.all(color: Colors.white.withValues(alpha: 0.2)),
        ),
        child: Icon(icon, color: Colors.white, size: 19),
      ),
    );
  }

  Widget _buildBottomEqualizer() {
    return AnimatedBuilder(
      animation: _eqController,
      builder: (_, __) {
        return SizedBox(
          height: 64,
          width: double.infinity,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: CustomPaint(
              painter: _EqualizerPainter(
                phase: _eqController.value * 2 * math.pi,
                playing: _player.playing,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildHighlightedLine(LyricLine line, double currentSec) {
    final scale = KaraogoScale.of(context);
    if (line.words.isEmpty) {
      return Text(
        line.text,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: scale.sp(32),
          fontWeight: FontWeight.w800,
          color: const Color(0xFFEC4899),
          shadows: const [
            Shadow(color: Color(0xFFEC4899), blurRadius: 16),
          ],
        ),
      );
    }

    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 8,
      runSpacing: 6,
      children: line.words.map((w) {
        final isActive = currentSec >= w.start && currentSec <= w.end;
        final isPassed = currentSec > w.end;

        return Text(
          w.word,
          style: TextStyle(
            fontSize: scale.sp(32),
            fontWeight: FontWeight.w800,
            color: (isActive || isPassed)
                ? const Color(0xFFEC4899)
                : Colors.white,
            shadows: (isActive || isPassed)
                ? [
                    Shadow(
                      color: const Color(0xFFEC4899).withValues(alpha: 0.75),
                      blurRadius: 18,
                    ),
                  ]
                : null,
          ),
        );
      }).toList(),
    );
  }
}

class PitchTrackPainter extends CustomPainter {
  final List<MelodyNote> notes;
  final double currentTime;
  final double userMidi;
  final bool isMatch;

  PitchTrackPainter({
    required this.notes,
    required this.currentTime,
    required this.userMidi,
    required this.isMatch,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const double pastWindow = 1.5;
    const double futureWindow = 6.0;
    const double totalWindow = pastWindow + futureWindow;
    final double playheadX = size.width * (pastWindow / totalWindow);

    double minMidi = 48.0;
    double maxMidi = 84.0;
    if (notes.isNotEmpty) {
      double lo = 127.0;
      double hi = 0.0;
      for (final n in notes) {
        if (n.midi > 0) {
          if (n.midi < lo) lo = n.midi.toDouble();
          if (n.midi > hi) hi = n.midi.toDouble();
        }
      }
      if (hi >= lo) {
        minMidi = (lo - 4.0).clamp(24.0, 96.0);
        maxMidi = (hi + 4.0).clamp(minMidi + 12.0, 108.0);
      }
    }

    double midiToY(double midi) {
      final clamped = midi.clamp(minMidi, maxMidi);
      final norm = (clamped - minMidi) / (maxMidi - minMidi);
      return size.height - (norm * (size.height - 28.0)) - 14.0;
    }

    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.06)
      ..strokeWidth = 1.0;
    for (int g = 1; g <= 4; g++) {
      final gy = size.height * (g / 5.0);
      canvas.drawLine(Offset(0, gy), Offset(size.width, gy), gridPaint);
    }

    final notePaint = Paint()
      ..color = const Color(0xFFA855F7).withValues(alpha: 0.78)
      ..style = PaintingStyle.fill;

    final noteBorderPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.25)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    final activeNotePaint = Paint()
      ..color = const Color(0xFFEC4899)
      ..style = PaintingStyle.fill;

    final activeGlowPaint = Paint()
      ..color = const Color(0xFFEC4899).withValues(alpha: 0.45)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10);

    for (final note in notes) {
      if (note.midi <= 0) continue;
      final noteEnd = note.time + note.duration;
      if (noteEnd < currentTime - pastWindow) continue;
      if (note.time > currentTime + futureWindow) break;

      final rawStartX = ((note.time - (currentTime - pastWindow)) / totalWindow) * size.width;
      final rawWidth = (note.duration / totalWindow) * size.width;
      final startX = rawStartX.clamp(0.0, size.width);
      final endX = (rawStartX + rawWidth.clamp(10.0, size.width)).clamp(0.0, size.width);
      final drawWidth = (endX - startX).clamp(6.0, size.width);
      final y = midiToY(note.midi.toDouble());

      final isNow = currentTime >= note.time - 0.08 && currentTime <= noteEnd + 0.08;
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(startX, y - 6.0, drawWidth, 12.0),
        const Radius.circular(6.0),
      );

      if (isNow) {
        canvas.drawRRect(rect.inflate(2.5), activeGlowPaint);
        canvas.drawRRect(rect, activeNotePaint);
      } else {
        canvas.drawRRect(rect, notePaint);
        canvas.drawRRect(rect, noteBorderPaint);
      }
    }

    final playheadGlow = Paint()
      ..color = const Color(0xFFEC4899).withValues(alpha: 0.35)
      ..strokeWidth = 6.0;
    final playheadPaint = Paint()
      ..color = const Color(0xFFEC4899)
      ..strokeWidth = 2.2;
    canvas.drawLine(Offset(playheadX, 0), Offset(playheadX, size.height), playheadGlow);
    canvas.drawLine(Offset(playheadX, 0), Offset(playheadX, size.height), playheadPaint);

    if (userMidi > 0) {
      final userY = midiToY(userMidi);
      final glowPaint = Paint()
        ..color = (isMatch ? const Color(0xFFEC4899) : const Color(0xFF38BDF8)).withValues(alpha: 0.45)
        ..style = PaintingStyle.fill;
      final dotPaint = Paint()
        ..color = isMatch ? const Color(0xFFEC4899) : const Color(0xFF38BDF8)
        ..style = PaintingStyle.fill;

      canvas.drawCircle(Offset(playheadX, userY), 14.0, glowPaint);
      canvas.drawCircle(Offset(playheadX, userY), 7.0, dotPaint);
    }
  }

  @override
  bool shouldRepaint(covariant PitchTrackPainter oldDelegate) {
    return oldDelegate.currentTime != currentTime ||
        oldDelegate.userMidi != userMidi ||
        oldDelegate.isMatch != isMatch ||
        oldDelegate.notes.length != notes.length;
  }
}

class _EqualizerPainter extends CustomPainter {
  final double phase;
  final bool playing;

  _EqualizerPainter({required this.phase, required this.playing});

  @override
  void paint(Canvas canvas, Size size) {
    const int bars = 48;
    final double slotW = size.width / bars;
    final double barW = (slotW - 3.0).clamp(2.0, 16.0);
    final paint = Paint()..style = PaintingStyle.fill;

    for (int i = 0; i < bars; i++) {
      final centerDist = (i - 23.5).abs() / 24.0;
      final envelope = 1.0 - (centerDist * 0.55);
      final wave = playing ? math.sin(phase + (i * 0.38)).abs() : 0.12;
      final barHeight = (8.0 + wave * (size.height - 10.0) * envelope).clamp(6.0, size.height);
      final segments = (barHeight / 6.0).ceil();

      for (int s = 0; s < segments; s++) {
        final ratio = s / 11.0;
        paint.color = Color.lerp(
          const Color(0xFF6D28D9),
          const Color(0xFFEC4899),
          ratio,
        )!.withValues(alpha: playing ? 0.85 : 0.35);

        final y = size.height - ((s + 1) * 6.0) + 2.0;
        if (y < 0) break;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(i * slotW + 1.5, y, barW, 4.0),
            const Radius.circular(1.5),
          ),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _EqualizerPainter oldDelegate) {
    return oldDelegate.phase != phase || oldDelegate.playing != playing;
  }
}

