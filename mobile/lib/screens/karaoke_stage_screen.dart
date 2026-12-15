import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import '../models/song_models.dart';
import '../services/native_audio_service.dart';
import '../services/song_repository.dart';
import '../widgets/karaogo_background.dart';
import '../widgets/karaogo_scale.dart';
import '../widgets/remote_qr_card.dart';
import 'song_select_screen.dart';

class KaraokeStageScreen extends StatefulWidget {
  final SongRepository repository;
  final SongMetadata songMeta;
  final String singerName;
  final String serverUrl;
  final String? remoteUrl;
  final QueueEntry? nextInQueue;
  final QueueEntry? Function() liveNextInQueue;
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
  })
  onMixerChanged;
  final VoidCallback onNextQueue;
  final VoidCallback onBackToMenu;

  const KaraokeStageScreen({
    super.key,
    required this.repository,
    required this.songMeta,
    required this.singerName,
    required this.serverUrl,
    this.remoteUrl,
    required this.nextInQueue,
    required this.liveNextInQueue,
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
  static int _instrumentalOutput = -1;
  final NativeAudioService _audioEngine = NativeAudioService();
  final FocusNode _stageFocusNode = FocusNode();

  late final AnimationController _eqController;

  List<LyricLine> _lyrics = [];
  List<MelodyNote> _melody = [];
  bool _isLoading = true;

  // Navegação D-Pad nos botões superiores:
  // 0: Voltar à seleção | 1: Reiniciar | 2: Pausar/Play | 3: Próxima (se fila) | 4: Mixer | 5: Retorno | 6..10: Modos
  int _topFocusIndex = 0;

  Timer? _pitchTimer;
  Timer? _resultTimer;
  bool get _lowPower => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  late final Stream<Duration> _visualPosition = _lowPower
      ? _player.createPositionStream(minPeriod: const Duration(milliseconds: 50), maxPeriod: const Duration(milliseconds: 50))
      : _player.positionStream;
  int _visualTick = 0;
  StreamSubscription<PlayerState>? _playerStateSub;
  double _userMidi = -1.0;
  bool _isPitchMatch = false;
  int _score = 0;
  int _activeNoteTicks = 0;
  int _matchedTicks = 0;
  bool _resultShown = false;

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

  static const List<String> _modeLabels = [
    'Normal',
    'Afinado',
    'Trapper',
    'Vocoder',
    'Custom',
  ];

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
    );
    if (!_lowPower) _eqController.repeat();

    _playerStateSub = _player.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed && !_resultShown) {
        _resultShown = true;
        unawaited(_finishPlayback());
      }
    });
    _loadAndAutoStart();
  }

  List<int> get _availableControlIds {
    return [
      0, // Voltar à seleção
      1, // Reiniciar
      2, // Pausar / Continuar
      if (widget.nextInQueue != null) 3, // Próxima da fila
      4, // Mixer
      if (!kIsWeb) ...[5, 6, 7, 8, 9, 10], // Retorno + 5 modos
    ];
  }

  void _moveTopFocus(int delta) {
    final ids = _availableControlIds;
    final currentPos = ids.indexOf(_topFocusIndex);
    final safePos = currentPos < 0 ? 0 : currentPos;
    final nextPos = (safePos + delta).clamp(0, ids.length - 1);
    setState(() => _topFocusIndex = ids[nextPos]);
  }

  Future<void> _activateFocusedControl() async {
    switch (_topFocusIndex) {
      case 0:
        await _pausePlayback();
        widget.onBackToMenu();
        break;
      case 1:
        await _restartSong();
        break;
      case 2:
        if (_player.playing) {
          await _pausePlayback();
        } else {
          await _startPlayback();
        }
        break;
      case 3:
        if (widget.nextInQueue != null) {
          await _pausePlayback();
          widget.onNextQueue();
        }
        break;
      case 4:
        _openMixerModal();
        break;
      case 5:
        final next = !_monitorEnabled;
        setState(() => _monitorEnabled = next);
        _audioEngine.setMonitorEnabled(next);
        break;
      case 6:
      case 7:
      case 8:
      case 9:
      case 10:
        _selectAutotuneMode(_topFocusIndex - 6);
        break;
    }
  }

  Future<void> _restartSong() async {
    await _player.seek(Duration.zero);
    setState(() {
      _score = 0;
      _activeNoteTicks = 0;
      _matchedTicks = 0;
      _resultShown = false;
    });
    if (!_player.playing) {
      await _startPlayback();
    }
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

  List<MelodyNote> _filterAndAlignMelody(
    List<LyricLine> parsedLyrics,
    List<MelodyNote> rawMelody,
  ) {
    final vocalWindows = <(double, double)>[];
    for (final line in parsedLyrics) {
      if (line.words.isEmpty) {
        if (line.end > line.start && line.text.trim().isNotEmpty) {
          vocalWindows.add((line.start - 0.15, line.end + 0.15));
        }
      } else {
        for (final w in line.words) {
          if (w.end > w.start && w.word.trim().isNotEmpty) {
            vocalWindows.add((w.start - 0.15, w.end + 0.15));
          }
        }
      }
    }

    if (vocalWindows.isEmpty) {
      return [];
    }

    final filtered = <MelodyNote>[];
    for (final n in rawMelody) {
      if (n.midi <= 0 || n.duration <= 0.04) continue;
      final noteStart = n.time;
      final noteEnd = n.time + n.duration;
      final overlapsVoice = vocalWindows.any(
        (win) => noteEnd >= win.$1 && noteStart <= win.$2,
      );
      if (overlapsVoice) {
        filtered.add(n);
      }
    }

    const contour = [60, 62, 64, 65, 64, 62, 60, 59];
    int step = 0;
    for (final line in parsedLyrics) {
      if (line.words.isEmpty) {
        if (line.end > line.start && line.text.trim().isNotEmpty) {
          final hasNote = filtered.any(
            (n) =>
                (n.time + n.duration) >= line.start - 0.15 &&
                n.time <= line.end + 0.15,
          );
          if (!hasNote) {
            filtered.add(
              MelodyNote(
                time: line.start,
                duration: (line.end - line.start).clamp(0.25, 4.0),
                midi: contour[step++ % contour.length],
                note: 'C4',
              ),
            );
          }
        }
      } else {
        for (final w in line.words) {
          if (w.end <= w.start || w.word.trim().isEmpty) continue;
          final hasNote = filtered.any(
            (n) =>
                (n.time + n.duration) >= w.start - 0.10 &&
                n.time <= w.end + 0.10,
          );
          if (!hasNote) {
            filtered.add(
              MelodyNote(
                time: w.start,
                duration: (w.end - w.start).clamp(0.18, 2.5),
                midi: contour[step++ % contour.length],
                note: 'C4',
              ),
            );
          }
        }
      }
    }

    filtered.sort((a, b) => a.time.compareTo(b.time));
    return filtered;
  }

  Future<void> _loadAndAutoStart() async {
    try {
      final bundle = await widget.repository.loadSongData(
        widget.songMeta.slug,
        widget.serverUrl,
      );
      final lyricsDecoded = jsonDecode(bundle.lyricsRaw);
      final List<dynamic> linesJson = lyricsDecoded is Map<String, dynamic>
          ? (lyricsDecoded['lines'] as List<dynamic>)
          : (lyricsDecoded as List<dynamic>);

      final List<dynamic> melodyJson =
          jsonDecode(bundle.melodyRaw) as List<dynamic>;

      await _player.stop();
      if (!kIsWeb && Platform.isAndroid && _instrumentalOutput >= 0) {
        final devices = await _audioEngine.audioDevices();
        if (!devices.any(
          (d) => d['output'] == true && d['id'] == _instrumentalOutput,
        )) {
          _instrumentalOutput = -1;
        }
        await _player.setPreferredOutputDevice(_instrumentalOutput);
      }
      if (bundle.isAsset) {
        await _player.setAsset(bundle.audioUri);
      } else if (bundle.audioBytes != null) {
        final dataUri = Uri.dataFromBytes(
          bundle.audioBytes!,
          mimeType: 'audio/ogg',
        );
        await _player.setAudioSource(AudioSource.uri(dataUri));
      } else {
        await _player.setFilePath(bundle.audioUri);
      }
      await _player.setVolume(_musicVolume);

      if (!mounted) return;
      final parsedLyrics = linesJson
          .map((e) => LyricLine.fromJson(e as Map<String, dynamic>))
          .toList();
      final rawMelody = melodyJson
          .map((e) => MelodyNote.fromJson(e as Map<String, dynamic>))
          .toList();
      final cleanMelody = _filterAndAlignMelody(parsedLyrics, rawMelody);

      setState(() {
        _lyrics = parsedLyrics;
        _melody = cleanMelody;
        _isLoading = false;
      });

      await _startPlayback();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 4),
          backgroundColor: const Color(0xFFBE123C),
          content: Text(
            'Não foi possível abrir "${widget.songMeta.title}": $e',
          ),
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

    unawaited(_player.play());
    _pitchTimer?.cancel();
    _pitchTimer = Timer.periodic(const Duration(milliseconds: 25), (_) {
      if (!mounted) return;
      final midi = _audioEngine.getCurrentMidi();
      final currentSec =
          (_player.position.inMilliseconds - _latencyOffsetMs) / 1000.0;

      final target = _findTargetMidi(currentSec);
      _audioEngine.setTargetMidi(target);

      final match = _evaluatePitchMatch(midi, target);

      void updatePitch() {
        _userMidi = midi;
        _isPitchMatch = match;
        if (_player.playing && target > 0) {
          _activeNoteTicks++;
          if (match) {
            _matchedTicks++;
            _score += 10;
          }
        }
      }
      if (!_lowPower || ++_visualTick % 4 == 0) {
        setState(updatePitch);
      } else {
        updatePitch();
      }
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
      if (currentSec >= note.time - 0.18 &&
          currentSec <= note.time + note.duration + 0.18) {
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

  void _selectAutotuneMode(int mode) {
    setState(() => _autotuneMode = mode);
    _syncNativeEngineParams();
    _notifyMixerChanged();
    if (mode == 4) {
      _openMixerModal();
    }
  }

  _ScoreFeedbackTier _resolveFeedbackTier(int accuracy, int score) {
    // Limiar baseado na precisao (%):
    // >= 75% (Nota Alta) | 30% a 74% (Nota Media) | < 30% (Nota Baixa)
    if (accuracy >= 75) {
      return const _ScoreFeedbackTier(
        headline: 'Mandou Bem!',
        subheadline: 'Sua voz fez a festa!',
        precisionLabel: 'Incrível!',
        badgeTitle: 'Você arrasou!',
        badgeMessage: 'Até o microfone ficou impressionado!',
        assetPath: 'assets/images/feedback_high.webp',
        accentColor: Color(0xFF38BDF8),
        fallbackIcon: Icons.star_rounded,
      );
    } else if (accuracy >= 30) {
      return const _ScoreFeedbackTier(
        headline: 'Show de Palco!',
        subheadline: 'A galera cantou junto com você!',
        precisionLabel: 'Muito bom!',
        badgeTitle: 'Mandou muito bem!',
        badgeMessage: 'Mais um ensaio e você gabarita essa faixa!',
        assetPath: 'assets/images/feedback_mid.webp',
        accentColor: Color(0xFFA855F7),
        fallbackIcon: Icons.music_note_rounded,
      );
    } else {
      return const _ScoreFeedbackTier(
        headline: 'Aquecendo a Voz!',
        subheadline: 'O importante é soltar o gogó!',
        precisionLabel: 'Na trave!',
        badgeTitle: 'Valeu a energia!',
        badgeMessage: 'Que tal uma revanche para subir esse placar?',
        assetPath: 'assets/images/feedback_low.webp',
        accentColor: Color(0xFFEC4899),
        fallbackIcon: Icons.mic_rounded,
      );
    }
  }

  Future<void> _finishPlayback() async {
    await _pausePlayback();
    if (mounted) _showEndScoreDialog();
  }

  void _showEndScoreDialog() {
    final accuracy = _activeNoteTicks > 0
        ? ((_matchedTicks / _activeNoteTicks) * 100).clamp(0, 100).round()
        : 0;
    final tier = _resolveFeedbackTier(accuracy, _score);

    // 0 = Fechar (X), 1 = Biblioteca, 2 = Cantar de Novo / Proxima da Fila
    int dialogFocus = widget.liveNextInQueue() != null ? 3 : 2;
    QueueEntry? next = widget.liveNextInQueue();
    final countdown = Stopwatch();
    if (next != null) countdown.start();
    int remaining = 20;
    bool leaving = false;
    _resultTimer?.cancel();
    _resultTimer = null;
    final modalScopeNode = FocusScopeNode();
    final modalKeyNode = FocusNode();

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.72),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final size = MediaQuery.sizeOf(ctx);
          final isCompact = size.width < 640;
          final dialogWidth = (size.width * 0.90).clamp(310.0, 800.0);

          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (ctx.mounted && !modalKeyNode.hasFocus) {
              modalScopeNode.requestFocus(modalKeyNode);
            }
          });

          void finish(VoidCallback action) {
            if (leaving || !mounted || !ctx.mounted || ModalRoute.of(ctx)?.isCurrent != true) return;
            leaving = true;
            _resultTimer?.cancel();
            Navigator.of(ctx).pop();
            action();
          }

          void goLibrary() => finish(widget.onBackToMenu);
          void goPrimaryAction() => finish(() => unawaited(_restartSong()));
          void goNext() {
            if (widget.liveNextInQueue() != null) finish(widget.onNextQueue);
          }

          _resultTimer ??= Timer.periodic(const Duration(milliseconds: 200), (_) {
            if (!mounted || !ctx.mounted || leaving) return;
            final latest = widget.liveNextInQueue();
            if (latest?.id != next?.id) {
              countdown.reset();
              if (latest == null) { countdown.stop(); } else { countdown.start(); }
            }
            final seconds = (20 - countdown.elapsed.inSeconds).clamp(0, 20).toInt();
            if (latest?.id != next?.id || seconds != remaining) {
              setModalState(() {
                next = latest;
                remaining = seconds;
                if (next == null && dialogFocus == 3) dialogFocus = 2;
              });
            }
            if (next != null && remaining == 0) goNext();
          });

          return FocusScope(
            node: modalScopeNode,
            autofocus: true,
            child: Focus(
              focusNode: modalKeyNode,
              autofocus: true,
              onKeyEvent: (node, event) {
                if (event is! KeyDownEvent) return KeyEventResult.handled;
                final key = event.logicalKey;

                if (key == LogicalKeyboardKey.escape ||
                    key == LogicalKeyboardKey.goBack) {
                  goLibrary();
                  return KeyEventResult.handled;
                }
                if (key == LogicalKeyboardKey.arrowLeft) {
                  setModalState(() {
                    dialogFocus = (dialogFocus - 1).clamp(0, 3).toInt();
                  });
                  return KeyEventResult.handled;
                }
                if (key == LogicalKeyboardKey.arrowRight) {
                  setModalState(() {
                    dialogFocus = (dialogFocus + 1).clamp(0, next == null ? 2 : 3).toInt();
                  });
                  return KeyEventResult.handled;
                }
                if (key == LogicalKeyboardKey.arrowUp) {
                  setModalState(() => dialogFocus = 0);
                  return KeyEventResult.handled;
                }
                if (key == LogicalKeyboardKey.arrowDown) {
                  setModalState(() {
                    dialogFocus = next == null ? 2 : 3;
                  });
                  return KeyEventResult.handled;
                }
                if (key == LogicalKeyboardKey.enter ||
                    key == LogicalKeyboardKey.select ||
                    key == LogicalKeyboardKey.numpadEnter ||
                    key == LogicalKeyboardKey.gameButtonA ||
                    key == LogicalKeyboardKey.space) {
                  if (dialogFocus == 0 || dialogFocus == 1) {
                    goLibrary();
                  } else if (dialogFocus == 3) {
                    goNext();
                  } else {
                    goPrimaryAction();
                  }
                  return KeyEventResult.handled;
                }
                return KeyEventResult.handled;
              },
              child: Dialog(
                backgroundColor: Colors.transparent,
                insetPadding: EdgeInsets.symmetric(
                  horizontal: isCompact ? 14 : 28,
                  vertical: isCompact ? 14 : 24,
                ),
                child: SizedBox(
                  width: dialogWidth,
                  child: Stack(
                    clipBehavior: Clip.none,
                    alignment: Alignment.topCenter,
                    children: [
                      Container(
                        margin: const EdgeInsets.only(top: 34),
                        padding: EdgeInsets.fromLTRB(
                          isCompact ? 16 : 28,
                          isCompact ? 42 : 48,
                          isCompact ? 16 : 28,
                          isCompact ? 18 : 24,
                        ),
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              Color(0xFF231147),
                              Color(0xFF141136),
                              Color(0xFF101942),
                            ],
                          ),
                          borderRadius: BorderRadius.circular(28),
                          border: Border.all(
                            color: const Color(
                              0xFFEC4899,
                            ).withValues(alpha: 0.72),
                            width: 1.8,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: const Color(
                                0xFFEC4899,
                              ).withValues(alpha: 0.28),
                              blurRadius: 32,
                              offset: const Offset(-8, 4),
                            ),
                            BoxShadow(
                              color: const Color(
                                0xFF38BDF8,
                              ).withValues(alpha: 0.25),
                              blurRadius: 32,
                              offset: const Offset(8, 4),
                            ),
                          ],
                        ),
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              ShaderMask(
                                shaderCallback: (bounds) =>
                                    const LinearGradient(
                                      colors: [
                                        Color(0xFFFF4DA6),
                                        Color(0xFFEC4899),
                                        Color(0xFFC084FC),
                                      ],
                                    ).createShader(bounds),
                                child: Text(
                                  tier.headline,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: isCompact ? 28 : 38,
                                    fontWeight: FontWeight.w900,
                                    fontStyle: FontStyle.italic,
                                    letterSpacing: 0.4,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 6),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Container(
                                    width: isCompact ? 34 : 64,
                                    height: 1.5,
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        colors: [
                                          Colors.transparent,
                                          const Color(
                                            0xFFEC4899,
                                          ).withValues(alpha: 0.8),
                                        ],
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Flexible(
                                    child: Text(
                                      tier.subheadline,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: Colors.white.withValues(
                                          alpha: 0.9,
                                        ),
                                        fontSize: isCompact ? 13.5 : 16,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Container(
                                    width: isCompact ? 34 : 64,
                                    height: 1.5,
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        colors: [
                                          const Color(
                                            0xFF38BDF8,
                                          ).withValues(alpha: 0.8),
                                          Colors.transparent,
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              SizedBox(height: isCompact ? 14 : 20),
                              LayoutBuilder(
                                builder: (context, box) {
                                  final stackCards = box.maxWidth < 430;
                                  final scoreCard = _buildScoreMetricCard(
                                    isCompact: isCompact,
                                    score: _score,
                                  );
                                  final precisionCard =
                                      _buildPrecisionMetricCard(
                                        isCompact: isCompact,
                                        accuracy: accuracy,
                                        label: tier.precisionLabel,
                                        accentColor: tier.accentColor,
                                      );

                                  if (stackCards) {
                                    return Column(
                                      children: [
                                        scoreCard,
                                        const SizedBox(height: 10),
                                        precisionCard,
                                      ],
                                    );
                                  }
                                  return Row(
                                    children: [
                                      Expanded(child: scoreCard),
                                      const SizedBox(width: 14),
                                      Expanded(child: precisionCard),
                                    ],
                                  );
                                },
                              ),
                              SizedBox(height: isCompact ? 12 : 14),
                              Container(
                                padding: EdgeInsets.symmetric(
                                  horizontal: isCompact ? 14 : 18,
                                  vertical: isCompact ? 10 : 12,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(
                                    0xFF0E0B29,
                                  ).withValues(alpha: 0.72),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.14),
                                    width: 1.2,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    SizedBox(
                                      width: isCompact ? 110 : 166,
                                      height: isCompact ? 110 : 166,
                                      child: Image.asset(
                                        tier.assetPath,
                                        fit: BoxFit.contain,
                                        filterQuality: FilterQuality.high,
                                        errorBuilder: (_, __, ___) => Container(
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            gradient: const LinearGradient(
                                              colors: [
                                                Color(0xFFFACC15),
                                                Color(0xFFF59E0B),
                                              ],
                                            ),
                                            boxShadow: [
                                              BoxShadow(
                                                color: const Color(
                                                  0xFFFACC15,
                                                ).withValues(alpha: 0.45),
                                                blurRadius: 12,
                                              ),
                                            ],
                                          ),
                                          child: Icon(
                                            tier.fallbackIcon,
                                            color: const Color(0xFF1E1B4B),
                                            size: isCompact ? 30 : 36,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 14),
                                    Container(
                                      width: 1.2,
                                      height: isCompact ? 80 : 120,
                                      color: Colors.white.withValues(
                                        alpha: 0.14,
                                      ),
                                    ),
                                    const SizedBox(width: 14),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            tier.badgeTitle,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: const Color(0xFFFDE047),
                                              fontSize: isCompact ? 19 : 24,
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            tier.badgeMessage,
                                            maxLines: 4,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: Colors.white.withValues(
                                                alpha: 0.85,
                                              ),
                                              fontSize: isCompact ? 16 : 20,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (next != null) ...[
                                const SizedBox(height: 10),
                                Text(
                                  'A seguir: ${next!.song.title} • ${next!.singerName} • ${remaining}s',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Color(0xFF38BDF8),
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                              if (next != null) ...[
                                const SizedBox(height: 8),
                                LinearProgressIndicator(value: remaining / 20),
                                const SizedBox(height: 8),
                                ExcludeFocus(child: SizedBox(width: double.infinity, child: FilledButton.icon(
                                  onPressed: goNext,
                                  style: FilledButton.styleFrom(side: BorderSide(color: dialogFocus == 3 ? Colors.white : Colors.transparent, width: 2)),
                                  icon: const Icon(Icons.skip_next_rounded),
                                  label: Text('Próxima música ($remaining s)'),
                                ))),
                              ],
                              SizedBox(height: isCompact ? 16 : 20),
                              Row(
                                children: [
                                  Expanded(
                                    child: ExcludeFocus(
                                      child: OutlinedButton.icon(
                                        onPressed: goLibrary,
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor: Colors.white,
                                          backgroundColor: dialogFocus == 1
                                              ? const Color(
                                                  0xFF38BDF8,
                                                ).withValues(alpha: 0.22)
                                              : const Color(
                                                  0xFF0E0B29,
                                                ).withValues(alpha: 0.65),
                                          side: BorderSide(
                                            color: dialogFocus == 1
                                                ? const Color(0xFF38BDF8)
                                                : const Color(
                                                    0xFFA855F7,
                                                  ).withValues(alpha: 0.65),
                                            width: dialogFocus == 1 ? 2.2 : 1.5,
                                          ),
                                          padding: EdgeInsets.symmetric(
                                            vertical: isCompact ? 13 : 16,
                                          ),
                                          shape: RoundedRectangleBorder(
                                            borderRadius: BorderRadius.circular(
                                              30,
                                            ),
                                          ),
                                        ),
                                        icon: const Icon(
                                          Icons.menu_book_rounded,
                                          size: 20,
                                        ),
                                        label: Text(
                                          'Biblioteca',
                                          style: TextStyle(
                                            fontSize: isCompact ? 14 : 16,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: ExcludeFocus(
                                      child: Container(
                                        decoration: BoxDecoration(
                                          gradient: const LinearGradient(
                                            colors: [
                                              Color(0xFFEC4899),
                                              Color(0xFF38BDF8),
                                            ],
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            30,
                                          ),
                                          border: dialogFocus == 2
                                              ? Border.all(
                                                  color: Colors.white,
                                                  width: 2.2,
                                                )
                                              : null,
                                          boxShadow: [
                                            BoxShadow(
                                              color: const Color(
                                                0xFFEC4899,
                                              ).withValues(alpha: 0.45),
                                              blurRadius: 16,
                                              offset: const Offset(0, 4),
                                            ),
                                          ],
                                        ),
                                        child: ElevatedButton.icon(
                                          onPressed: goPrimaryAction,
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor: Colors.transparent,
                                            shadowColor: Colors.transparent,
                                            foregroundColor: Colors.white,
                                            padding: EdgeInsets.symmetric(
                                              vertical: isCompact ? 13 : 16,
                                            ),
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(30),
                                            ),
                                          ),
                                          icon: Icon(
                                            Icons.replay_rounded,
                                            size: 22,
                                          ),
                                          label: Text(
                                            'Cantar de Novo',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: isCompact ? 14 : 16,
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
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
                      Positioned(
                        top: 46,
                        right: 14,
                        child: ExcludeFocus(
                          child: InkWell(
                            onTap: goLibrary,
                            borderRadius: BorderRadius.circular(20),
                            child: Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: dialogFocus == 0
                                    ? const Color(
                                        0xFF38BDF8,
                                      ).withValues(alpha: 0.30)
                                    : Colors.white.withValues(alpha: 0.08),
                                border: Border.all(
                                  color: dialogFocus == 0
                                      ? const Color(0xFF38BDF8)
                                      : Colors.white.withValues(alpha: 0.22),
                                  width: dialogFocus == 0 ? 2.0 : 1.0,
                                ),
                              ),
                              child: const Icon(
                                Icons.close_rounded,
                                color: Colors.white,
                                size: 19,
                              ),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        top: 0,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _buildHeaderEqualizerWave(isLeft: true),
                            const SizedBox(width: 12),
                            Container(
                              width: 68,
                              height: 68,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: const LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    Color(0xFF3B1A6E),
                                    Color(0xFF1A103C),
                                  ],
                                ),
                                border: Border.all(
                                  color: const Color(0xFFEC4899),
                                  width: 2.2,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: const Color(
                                      0xFFEC4899,
                                    ).withValues(alpha: 0.55),
                                    blurRadius: 20,
                                  ),
                                ],
                              ),
                              child: const Icon(
                                Icons.mic_rounded,
                                color: Color(0xFFF9A8D4),
                                size: 34,
                              ),
                            ),
                            const SizedBox(width: 12),
                            _buildHeaderEqualizerWave(isLeft: false),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    ).whenComplete(() {
      leaving = true;
      _resultTimer?.cancel();
      _resultTimer = null;
      modalKeyNode.dispose();
      modalScopeNode.dispose();
    });
  }

  Widget _buildHeaderEqualizerWave({required bool isLeft}) {
    final heights = isLeft
        ? [8.0, 16.0, 11.0, 24.0, 32.0, 18.0, 26.0, 14.0]
        : [14.0, 26.0, 18.0, 32.0, 24.0, 11.0, 16.0, 8.0];
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(heights.length, (i) {
        final color = isLeft
            ? const Color(0xFFC084FC).withValues(alpha: 0.85)
            : const Color(0xFF38BDF8).withValues(alpha: 0.85);
        return Container(
          width: 3,
          height: heights[i],
          margin: const EdgeInsets.symmetric(horizontal: 1.8),
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(3),
          ),
        );
      }),
    );
  }

  Widget _buildScoreMetricCard({required bool isCompact, required int score}) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: isCompact ? 10 : 14,
        vertical: isCompact ? 4 : 6,
      ),
      decoration: BoxDecoration(
        color: const Color(0xFF0E0B29).withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: const Color(0xFFA855F7).withValues(alpha: 0.35),
          width: 1.2,
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.star_rounded,
            color: const Color(0xFFEC4899),
            size: isCompact ? 34 : 40,
            shadows: [
              Shadow(
                color: const Color(0xFFEC4899).withValues(alpha: 0.7),
                blurRadius: 14,
              ),
            ],
          ),
          const SizedBox(width: 14),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Pontuação',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: isCompact ? 12.5 : 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '$score pts',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: isCompact ? 24 : 30,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPrecisionMetricCard({
    required bool isCompact,
    required int accuracy,
    required String label,
    required Color accentColor,
  }) {
    final ringSize = isCompact ? 56.0 : 66.0;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: isCompact ? 14 : 18,
        vertical: isCompact ? 10 : 13,
      ),
      decoration: BoxDecoration(
        color: const Color(0xFF0E0B29).withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: const Color(0xFF38BDF8).withValues(alpha: 0.35),
          width: 1.2,
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox(
            width: ringSize,
            height: ringSize,
            child: CustomPaint(
              painter: _AccuracyRingPainter(progress: accuracy / 100.0),
              child: Center(
                child: Text(
                  '$accuracy%',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: isCompact ? 14 : 16.5,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 14),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Precisão',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: isCompact ? 12.5 : 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: accentColor,
                    fontSize: isCompact ? 15 : 17.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Painel flutuante no canto inferior direito para ajustar ao vivo sem tampar a letra
  Future<void> _openAudioDevices() async {
    if (kIsWeb) return;
    try {
      var devices = await _audioEngine.audioDevices();
      if (!mounted) return;
      var input = NativeAudioService.inputDevice;
      var output = NativeAudioService.outputDevice;
      var instrumental = _instrumentalOutput;
      var busy = false;
      var preset = NativeAudioService.capturePreset;
      var captureOnly = NativeAudioService.captureOnly;
      String? error;
      final applied = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, update) {
            List<DropdownMenuItem<int>> options(String kind) => [
              const DropdownMenuItem(
                value: -1,
                child: Text('Padrão do sistema'),
              ),
              for (final d in devices.where((d) => d[kind] == true))
                DropdownMenuItem(
                  value: d['id'] as int,
                  child: Text(
                    d['name'].toString(),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ];
            final inputs = options('input');
            final outputs = options('output');
            if (!inputs.any((d) => d.value == input)) input = -1;
            if (!outputs.any((d) => d.value == output)) output = -1;
            if (!outputs.any((d) => d.value == instrumental)) instrumental = -1;
            return PopScope(
              canPop: !busy,
              child: AlertDialog(
                backgroundColor: const Color(0xFF141132),
                title: const Text(
                  'Dispositivos de áudio',
                  style: TextStyle(color: Colors.white),
                ),
                content: SizedBox(
                  width: 420,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'Entrada — Microfone',
                          style: TextStyle(color: Colors.white70),
                        ),
                        DropdownButton<int>(
                          autofocus: true,
                          isExpanded: true,
                          dropdownColor: const Color(0xFF231147),
                          style: const TextStyle(color: Colors.white),
                          value: input,
                          items: inputs,
                          onChanged: busy
                              ? null
                              : (v) => update(() => input = v ?? -1),
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'Saída — Retorno vocal',
                          style: TextStyle(color: Colors.white70),
                        ),
                        DropdownButton<int>(
                          isExpanded: true,
                          dropdownColor: const Color(0xFF231147),
                          style: const TextStyle(color: Colors.white),
                          value: output,
                          items: outputs,
                          onChanged: busy
                              ? null
                              : (v) => update(() => output = v ?? -1),
                        ),
                        if (!kIsWeb && Platform.isAndroid) ...[
                          const Text(
                            'Saída — Instrumental',
                            style: TextStyle(color: Colors.white70),
                          ),
                          DropdownButton<int>(
                            isExpanded: true,
                            dropdownColor: const Color(0xFF231147),
                            style: const TextStyle(color: Colors.white),
                            value: instrumental,
                            items: outputs,
                            onChanged: busy
                                ? null
                                : (v) => update(() => instrumental = v ?? -1),
                          ),
                          TextButton(
                            onPressed: busy
                                ? null
                                : () async {
                                    update(() {
                                      busy = true;
                                      error = null;
                                    });
                                    try {
                                      await _player.setPreferredOutputDevice(
                                        instrumental,
                                      );
                                      _instrumentalOutput = instrumental;
                                      if (ctx.mounted)
                                        update(() {
                                          busy = false;
                                          error =
                                              'Preferência enviada ao player. Confira o som na TV.';
                                        });
                                    } catch (e) {
                                      if (ctx.mounted)
                                        update(() {
                                          busy = false;
                                          error = 'Falha no instrumental: $e';
                                        });
                                    }
                                  },
                            child: const Text('Aplicar somente instrumental'),
                          ),
                        ] else
                          const Text(
                            'Instrumental: saída padrão do sistema.',
                            style: TextStyle(color: Colors.white70),
                          ),
                        if (_audioEngine.supportsCaptureDiagnostics) ...[
                          const Text(
                            'Modo de captura',
                            style: TextStyle(color: Colors.white70),
                          ),
                          DropdownButton<int>(
                            isExpanded: true,
                            value: preset,
                            items: const [
                              DropdownMenuItem(
                                value: 0,
                                child: Text('Sem processamento'),
                              ),
                              DropdownMenuItem(
                                value: 1,
                                child: Text('Microfone padrão (Generic)'),
                              ),
                              DropdownMenuItem(
                                value: 2,
                                child: Text('Reconhecimento de voz'),
                              ),
                            ],
                            onChanged: busy
                                ? null
                                : (v) => update(() => preset = v ?? 0),
                          ),
                          SwitchListTile(
                            title: const Text(
                              'Testar somente entrada',
                              style: TextStyle(color: Colors.white),
                            ),
                            value: captureOnly,
                            onChanged: busy
                                ? null
                                : (v) => update(() => captureOnly = v),
                          ),
                          TextButton(
                            onPressed: busy
                                ? null
                                : () async {
                                    update(() {
                                      busy = true;
                                      error = null;
                                    });
                                    try {
                                      _audioEngine.stop();
                                      NativeAudioService.capturePreset = preset;
                                      NativeAudioService.captureOnly =
                                          captureOnly;
                                      await _audioEngine.selectDevices(
                                        input,
                                        output,
                                      );
                                      final ok = await _audioEngine.start();
                                      if (!ctx.mounted || !mounted) return;
                                      _syncNativeEngineParams();
                                      update(() {
                                        busy = false;
                                        if (!ok)
                                          error =
                                              'Falha na captura: ${_audioEngine.startStatus}';
                                      });
                                    } catch (e) {
                                      if (ctx.mounted)
                                        update(() {
                                          busy = false;
                                          error = e.toString();
                                        });
                                    }
                                  },
                            child: const Text('Testar dispositivos sem fechar'),
                          ),
                        ],
                        StreamBuilder<int>(
                          stream: Stream.periodic(
                            const Duration(milliseconds: 150),
                            (i) => i,
                          ),
                          builder: (_, snapshot) {
                            final rms = _audioEngine.getCurrentRms();
                            final midi = _audioEngine.getCurrentMidi();
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                LinearProgressIndicator(
                                  value: (rms * 5).clamp(0.0, 1.0).toDouble(),
                                ),
                                Text(
                                  'RMS: ${rms.toStringAsFixed(5)} | Hz: ${midi > 0 ? (440 * math.pow(2, (midi - 69) / 12)).toStringAsFixed(1) : "--"}',
                                  style: const TextStyle(color: Colors.white),
                                ),
                                if (_audioEngine.supportsCaptureDiagnostics)
                                  Text(
                                    'Entrada: ${_audioEngine.diagnostic("get_input_device_actual")} | Saída: ${_audioEngine.diagnostic("get_output_device_actual")}\nCallbacks: ${_audioEngine.diagnostic("get_input_callbacks")} | Status saída: ${_audioEngine.diagnostic("get_output_status")}',
                                    style: const TextStyle(
                                      color: Colors.white70,
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
                        TextButton.icon(
                          onPressed: busy
                              ? null
                              : () async {
                                  try {
                                    final next = await _audioEngine
                                        .audioDevices();
                                    if (ctx.mounted)
                                      update(() => devices = next);
                                  } catch (e) {
                                    if (ctx.mounted)
                                      update(() => error = e.toString());
                                  }
                                },
                          icon: const Icon(Icons.refresh),
                          label: const Text('Atualizar dispositivos'),
                        ),
                        if (error != null)
                          Text(
                            error!,
                            style: const TextStyle(color: Colors.redAccent),
                          ),
                      ],
                    ),
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: busy ? null : () => Navigator.of(ctx).pop(),
                    child: const Text('Fechar'),
                  ),
                  FilledButton(
                    onPressed: busy
                        ? null
                        : () async {
                            if (busy) return;
                            update(() {
                              busy = true;
                              error = null;
                            });
                            try {
                              if (!kIsWeb && Platform.isAndroid) {
                                await _player.setPreferredOutputDevice(
                                  instrumental,
                                );
                                _instrumentalOutput = instrumental;
                              }
                              NativeAudioService.capturePreset = preset;
                              NativeAudioService.captureOnly = captureOnly;
                              final ok = await _audioEngine.selectDevices(
                                input,
                                output,
                              );
                              if (!mounted || !ctx.mounted) return;
                              _syncNativeEngineParams();
                              if (ok) {
                                Navigator.of(ctx).pop(true);
                              } else {
                                update(() {
                                  busy = false;
                                  error =
                                      'Falha ao abrir dispositivo. Seleção anterior restaurada.';
                                });
                              }
                            } catch (e) {
                              if (ctx.mounted) {
                                update(() {
                                  busy = false;
                                  error = 'Erro ao aplicar dispositivos: $e';
                                });
                              }
                            }
                          },
                    child: Text(busy ? 'Aplicando...' : 'Aplicar'),
                  ),
                ],
              ),
            );
          },
        ),
      );
      if (applied == true && mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('Dispositivos de áudio atualizados!'),
              backgroundColor: Color(0xFF15803D),
              behavior: SnackBarBehavior.floating,
              duration: Duration(seconds: 3),
            ),
          );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erro ao listar dispositivos: $e')),
      );
    }
  }

  void _openMixerModal() {
    int mixerCursor = 1;
    final mixerScrollCtrl = ScrollController();

    List<String> getMixerRows() {
      return [
        'close',
        'presets',
        if (_autotuneMode == 4) ...[
          'strength',
          'speed',
          'drive',
          'reverb',
          'grain',
        ],
        if (!kIsWeb) 'devices',
        'music_vol',
        if (!kIsWeb) 'vocal_gain',
        'latency',
      ];
    }

    void ensureMixerVisible(int idx, int total) {
      if (!mixerScrollCtrl.hasClients || total <= 1) return;
      final maxScroll = mixerScrollCtrl.position.maxScrollExtent;
      final ratio = idx / (total - 1);
      mixerScrollCtrl.animateTo(
        (ratio * maxScroll).clamp(0.0, maxScroll),
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOutCubic,
      );
    }

    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Fechar Mixer',
      barrierColor: Colors.transparent, // Mantem a letra 100% nitida no palco
      transitionDuration: const Duration(milliseconds: 180),
      transitionBuilder: (ctx, anim, secondaryAnim, child) {
        final curved = CurvedAnimation(
          parent: anim,
          curve: Curves.easeOutCubic,
        );
        return FadeTransition(
          opacity: curved,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0.06, 0.08),
              end: Offset.zero,
            ).animate(curved),
            child: child,
          ),
        );
      },
      pageBuilder: (ctx, anim, secondaryAnim) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final rows = getMixerRows();
          final safeCursor = mixerCursor.clamp(0, rows.length - 1);
          final activeRow = rows[safeCursor];
          final screenSize = MediaQuery.sizeOf(ctx);
          final isCompact = screenSize.width < 640;
          final panelWidth = isCompact
              ? (screenSize.width - 24).clamp(280.0, 400.0)
              : 390.0;
          final panelMaxHeight = (screenSize.height * 0.72).clamp(260.0, 560.0);

          void adjustActiveRow(int dir) {
            switch (activeRow) {
              case 'presets':
                final nextMode = (_autotuneMode + dir).clamp(
                  0,
                  _modeLabels.length - 1,
                );
                setModalState(() => _autotuneMode = nextMode);
                setState(() => _autotuneMode = nextMode);
                _syncNativeEngineParams();
                _notifyMixerChanged();
                break;
              case 'strength':
                final v = (_customStrength + dir * 0.05).clamp(0.0, 1.0);
                setModalState(() => _customStrength = v);
                setState(() => _customStrength = v);
                _syncNativeEngineParams();
                _notifyMixerChanged();
                break;
              case 'speed':
                final v = (_customSpeed + dir * 0.05).clamp(0.05, 0.95);
                setModalState(() => _customSpeed = v);
                setState(() => _customSpeed = v);
                _syncNativeEngineParams();
                _notifyMixerChanged();
                break;
              case 'drive':
                final v = (_customDrive + dir * 0.05).clamp(0.0, 1.0);
                setModalState(() => _customDrive = v);
                setState(() => _customDrive = v);
                _syncNativeEngineParams();
                _notifyMixerChanged();
                break;
              case 'reverb':
                final v = (_customReverb + dir * 0.03).clamp(0.0, 0.60);
                setModalState(() => _customReverb = v);
                setState(() => _customReverb = v);
                _syncNativeEngineParams();
                _notifyMixerChanged();
                break;
              case 'grain':
                final g = (_customGrain + dir * 64).clamp(640, 2048);
                setModalState(() => _customGrain = g);
                setState(() => _customGrain = g);
                _syncNativeEngineParams();
                _notifyMixerChanged();
                break;
              case 'devices':
                _openAudioDevices();
                break;
              case 'music_vol':
                final v = (_musicVolume + dir * 0.05).clamp(0.0, 1.0);
                setModalState(() => _musicVolume = v);
                setState(() => _musicVolume = v);
                _player.setVolume(v);
                _notifyMixerChanged();
                break;
              case 'vocal_gain':
                final v = (_vocalGain + dir * 0.10).clamp(0.0, 2.5);
                setModalState(() => _vocalGain = v);
                setState(() => _vocalGain = v);
                _syncNativeEngineParams();
                _notifyMixerChanged();
                break;
              case 'latency':
                final v = (_latencyOffsetMs + dir * 10.0).clamp(-300.0, 300.0);
                setModalState(() => _latencyOffsetMs = v);
                setState(() => _latencyOffsetMs = v);
                _notifyMixerChanged();
                break;
            }
          }

          Widget focusWrap(String rowId, Widget child) {
            final focused = activeRow == rowId;
            return Container(
              margin: const EdgeInsets.only(bottom: 4),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: focused
                    ? const Color(0xFF38BDF8).withValues(alpha: 0.14)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: focused ? const Color(0xFF38BDF8) : Colors.transparent,
                  width: 1.5,
                ),
              ),
              child: child,
            );
          }

          return SafeArea(
            child: Align(
              alignment: Alignment.bottomRight,
              child: Padding(
                padding: EdgeInsets.only(
                  right: isCompact ? 12 : 18,
                  bottom: isCompact ? 12 : 18,
                ),
                child: Material(
                  color: Colors.transparent,
                  child: Focus(
                    autofocus: true,
                    onKeyEvent: (node, event) {
                      if (event is! KeyDownEvent) return KeyEventResult.ignored;
                      final key = event.logicalKey;

                      if (key == LogicalKeyboardKey.escape ||
                          key == LogicalKeyboardKey.goBack) {
                        Navigator.of(ctx).pop();
                        return KeyEventResult.handled;
                      }
                      if (key == LogicalKeyboardKey.arrowDown) {
                        final currentRows = getMixerRows();
                        final next = (safeCursor + 1).clamp(
                          0,
                          currentRows.length - 1,
                        );
                        setModalState(() => mixerCursor = next);
                        ensureMixerVisible(next, currentRows.length);
                        return KeyEventResult.handled;
                      }
                      if (key == LogicalKeyboardKey.arrowUp) {
                        final currentRows = getMixerRows();
                        final prev = (safeCursor - 1).clamp(
                          0,
                          currentRows.length - 1,
                        );
                        setModalState(() => mixerCursor = prev);
                        ensureMixerVisible(prev, currentRows.length);
                        return KeyEventResult.handled;
                      }
                      if (key == LogicalKeyboardKey.arrowLeft) {
                        adjustActiveRow(-1);
                        return KeyEventResult.handled;
                      }
                      if (key == LogicalKeyboardKey.arrowRight) {
                        adjustActiveRow(1);
                        return KeyEventResult.handled;
                      }
                      if (key == LogicalKeyboardKey.enter ||
                          key == LogicalKeyboardKey.select ||
                          key == LogicalKeyboardKey.numpadEnter ||
                          key == LogicalKeyboardKey.gameButtonA) {
                        if (activeRow == 'close') {
                          Navigator.of(ctx).pop();
                        } else if (activeRow == 'devices') {
                          _openAudioDevices();
                        } else if (activeRow == 'presets') {
                          final nextMode =
                              (_autotuneMode + 1) % _modeLabels.length;
                          setModalState(() => _autotuneMode = nextMode);
                          setState(() => _autotuneMode = nextMode);
                          _syncNativeEngineParams();
                          _notifyMixerChanged();
                        }
                        return KeyEventResult.handled;
                      }
                      return KeyEventResult.ignored;
                    },
                    child: Container(
                      width: panelWidth,
                      constraints: BoxConstraints(maxHeight: panelMaxHeight),
                      decoration: BoxDecoration(
                        color: const Color(0xFF141132).withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: const Color(0xFF9333EA),
                          width: 1.5,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.55),
                            blurRadius: 24,
                            offset: const Offset(0, 8),
                          ),
                          BoxShadow(
                            color: const Color(
                              0xFFEC4899,
                            ).withValues(alpha: 0.22),
                            blurRadius: 18,
                          ),
                        ],
                      ),
                      child: SingleChildScrollView(
                        controller: mixerScrollCtrl,
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                const Icon(
                                  Icons.tune_rounded,
                                  color: Color(0xFFEC4899),
                                  size: 19,
                                ),
                                const SizedBox(width: 8),
                                const Expanded(
                                  child: Text(
                                    'Mixer & Filtro',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 15.5,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                Container(
                                  width: 32,
                                  height: 32,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: activeRow == 'close'
                                        ? const Color(
                                            0xFF38BDF8,
                                          ).withValues(alpha: 0.25)
                                        : Colors.white.withValues(alpha: 0.08),
                                    border: Border.all(
                                      color: activeRow == 'close'
                                          ? const Color(0xFF38BDF8)
                                          : Colors.transparent,
                                      width: 1.6,
                                    ),
                                  ),
                                  child: IconButton(
                                    padding: EdgeInsets.zero,
                                    icon: const Icon(
                                      Icons.close_rounded,
                                      color: Colors.white,
                                      size: 18,
                                    ),
                                    onPressed: () => Navigator.of(ctx).pop(),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            focusWrap(
                              'presets',
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'Preset (Setas Esq/Dir)',
                                    style: TextStyle(
                                      color: Colors.white70,
                                      fontSize: 11.5,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: List.generate(
                                      _modeLabels.length,
                                      (idx) {
                                        final selected = _autotuneMode == idx;
                                        return ChoiceChip(
                                          materialTapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                          visualDensity: VisualDensity.compact,
                                          label: Text(
                                            _modeLabels[idx],
                                            style: const TextStyle(
                                              fontSize: 11.5,
                                            ),
                                          ),
                                          selected: selected,
                                          selectedColor: const Color(
                                            0xFFEC4899,
                                          ),
                                          backgroundColor: Colors.white10,
                                          labelStyle: TextStyle(
                                            color: Colors.white,
                                            fontWeight: selected
                                                ? FontWeight.w800
                                                : FontWeight.w500,
                                          ),
                                          onSelected: (_) {
                                            setModalState(() {
                                              mixerCursor = 1;
                                              _autotuneMode = idx;
                                            });
                                            setState(() => _autotuneMode = idx);
                                            _syncNativeEngineParams();
                                            _notifyMixerChanged();
                                          },
                                        );
                                      },
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (_autotuneMode == 4) ...[
                              const SizedBox(height: 6),
                              Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.04),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: const Color(
                                      0xFFEC4899,
                                    ).withValues(alpha: 0.45),
                                  ),
                                ),
                                child: SliderTheme(
                                  data: SliderTheme.of(ctx).copyWith(
                                    trackHeight: 3.0,
                                    thumbShape: const RoundSliderThumbShape(
                                      enabledThumbRadius: 7,
                                    ),
                                    overlayShape: const RoundSliderOverlayShape(
                                      overlayRadius: 12,
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const Text(
                                        'Ajuste Fino (Modo Custom)',
                                        style: TextStyle(
                                          color: Color(0xFFEC4899),
                                          fontWeight: FontWeight.bold,
                                          fontSize: 12,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      focusWrap(
                                        'strength',
                                        Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'Força da Afinação: ${(_customStrength * 100).round()}%',
                                              style: const TextStyle(
                                                color: Colors.white70,
                                                fontSize: 11.5,
                                              ),
                                            ),
                                            Slider(
                                              value: _customStrength,
                                              min: 0.0,
                                              max: 1.0,
                                              activeColor: const Color(
                                                0xFFEC4899,
                                              ),
                                              onChanged: (v) {
                                                setModalState(
                                                  () => _customStrength = v,
                                                );
                                                setState(
                                                  () => _customStrength = v,
                                                );
                                                _syncNativeEngineParams();
                                                _notifyMixerChanged();
                                              },
                                            ),
                                          ],
                                        ),
                                      ),
                                      focusWrap(
                                        'speed',
                                        Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'Velocidade do Tune (Snap): ${(_customSpeed * 100).round()}%',
                                              style: const TextStyle(
                                                color: Colors.white70,
                                                fontSize: 11.5,
                                              ),
                                            ),
                                            Slider(
                                              value: _customSpeed,
                                              min: 0.05,
                                              max: 0.95,
                                              activeColor: const Color(
                                                0xFFA855F7,
                                              ),
                                              onChanged: (v) {
                                                setModalState(
                                                  () => _customSpeed = v,
                                                );
                                                setState(
                                                  () => _customSpeed = v,
                                                );
                                                _syncNativeEngineParams();
                                                _notifyMixerChanged();
                                              },
                                            ),
                                          ],
                                        ),
                                      ),
                                      focusWrap(
                                        'drive',
                                        Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'Distorção / Brilho: ${(_customDrive * 100).round()}%',
                                              style: const TextStyle(
                                                color: Colors.white70,
                                                fontSize: 11.5,
                                              ),
                                            ),
                                            Slider(
                                              value: _customDrive,
                                              min: 0.0,
                                              max: 1.0,
                                              activeColor: const Color(
                                                0xFFF59E0B,
                                              ),
                                              onChanged: (v) {
                                                setModalState(
                                                  () => _customDrive = v,
                                                );
                                                setState(
                                                  () => _customDrive = v,
                                                );
                                                _syncNativeEngineParams();
                                                _notifyMixerChanged();
                                              },
                                            ),
                                          ],
                                        ),
                                      ),
                                      focusWrap(
                                        'reverb',
                                        Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'Reverb / Ambiência: ${((_customReverb / 0.60) * 100).round()}%',
                                              style: const TextStyle(
                                                color: Colors.white70,
                                                fontSize: 11.5,
                                              ),
                                            ),
                                            Slider(
                                              value: _customReverb,
                                              min: 0.0,
                                              max: 0.60,
                                              activeColor: const Color(
                                                0xFF38BDF8,
                                              ),
                                              onChanged: (v) {
                                                setModalState(
                                                  () => _customReverb = v,
                                                );
                                                setState(
                                                  () => _customReverb = v,
                                                );
                                                _syncNativeEngineParams();
                                                _notifyMixerChanged();
                                              },
                                            ),
                                          ],
                                        ),
                                      ),
                                      focusWrap(
                                        'grain',
                                        Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'Formante / Grão: $_customGrain samples',
                                              style: const TextStyle(
                                                color: Colors.white70,
                                                fontSize: 11.5,
                                              ),
                                            ),
                                            Slider(
                                              value: _customGrain.toDouble(),
                                              min: 640,
                                              max: 2048,
                                              activeColor: const Color(
                                                0xFF10B981,
                                              ),
                                              onChanged: (v) {
                                                final g = v.round();
                                                setModalState(
                                                  () => _customGrain = g,
                                                );
                                                setState(
                                                  () => _customGrain = g,
                                                );
                                                _syncNativeEngineParams();
                                                _notifyMixerChanged();
                                              },
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                            if (!kIsWeb)
                              focusWrap(
                                'devices',
                                OutlinedButton.icon(
                                  onPressed: _openAudioDevices,
                                  icon: const Icon(Icons.headset_mic),
                                  label: const Text('Dispositivos de áudio'),
                                ),
                              ),
                            const SizedBox(height: 6),
                            SliderTheme(
                              data: SliderTheme.of(ctx).copyWith(
                                trackHeight: 3.0,
                                thumbShape: const RoundSliderThumbShape(
                                  enabledThumbRadius: 7,
                                ),
                                overlayShape: const RoundSliderOverlayShape(
                                  overlayRadius: 12,
                                ),
                              ),
                              child: Column(
                                children: [
                                  focusWrap(
                                    'music_vol',
                                    Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'Volume Instrumental: ${(_musicVolume * 100).round()}%',
                                          style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 12,
                                          ),
                                        ),
                                        Slider(
                                          value: _musicVolume,
                                          min: 0.0,
                                          max: 1.0,
                                          activeColor: const Color(0xFFEC4899),
                                          onChanged: (v) {
                                            setModalState(
                                              () => _musicVolume = v,
                                            );
                                            setState(() => _musicVolume = v);
                                            _player.setVolume(v);
                                            _notifyMixerChanged();
                                          },
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (!kIsWeb)
                                    focusWrap(
                                      'vocal_gain',
                                      Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            'Volume Retorno Vocal: ${(_vocalGain * 100).round()}%',
                                            style: const TextStyle(
                                              color: Colors.white70,
                                              fontSize: 12,
                                            ),
                                          ),
                                          Slider(
                                            value: _vocalGain,
                                            min: 0.0,
                                            max: 2.5,
                                            activeColor: const Color(
                                              0xFFA855F7,
                                            ),
                                            onChanged: (v) {
                                              setModalState(
                                                () => _vocalGain = v,
                                              );
                                              setState(() => _vocalGain = v);
                                              _syncNativeEngineParams();
                                              _notifyMixerChanged();
                                            },
                                          ),
                                        ],
                                      ),
                                    ),
                                  focusWrap(
                                    'latency',
                                    Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'Latência HDMI/TV: ${_latencyOffsetMs.round()} ms',
                                          style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 12,
                                          ),
                                        ),
                                        Slider(
                                          value: _latencyOffsetMs,
                                          min: -300.0,
                                          max: 300.0,
                                          divisions: 60,
                                          activeColor: const Color(0xFF38BDF8),
                                          onChanged: (v) {
                                            setModalState(
                                              () => _latencyOffsetMs = v,
                                            );
                                            setState(
                                              () => _latencyOffsetMs = v,
                                            );
                                            _notifyMixerChanged();
                                          },
                                        ),
                                      ],
                                    ),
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
              ),
            ),
          );
        },
      ),
    ).whenComplete(() => mixerScrollCtrl.dispose());
  }

  @override
  void dispose() {
    _resultTimer?.cancel();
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

  /// Capa real da musica (coverPath) com fallback para default_cover.png
  Widget _buildSongCoverArt({required double size, double radius = 12}) {
    final cover = widget.songMeta.coverPath;
    Widget fallback() {
      return Image.asset(
        'assets/images/default_cover.png',
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => Container(
          width: size,
          height: size,
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0xFF9333EA), Color(0xFFEC4899)],
            ),
          ),
          child: Icon(
            Icons.music_note_rounded,
            color: Colors.white,
            size: size * 0.52,
          ),
        ),
      );
    }

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: const Color(0xFFEC4899).withValues(alpha: 0.65),
          width: 1.4,
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF9333EA).withValues(alpha: 0.45),
            blurRadius: 10,
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius - 1.4),
        child: (!kIsWeb && cover != null && cover.isNotEmpty)
            ? Image.file(
                File(cover),
                width: size,
                height: size,
                cacheWidth: 180,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => fallback(),
              )
            : fallback(),
      ),
    );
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
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.escape ||
              key == LogicalKeyboardKey.goBack) {
            await _pausePlayback();
            widget.onBackToMenu();
          } else if (key == LogicalKeyboardKey.arrowLeft) {
            _moveTopFocus(-1);
          } else if (key == LogicalKeyboardKey.arrowRight) {
            _moveTopFocus(1);
          } else if (key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.select ||
              key == LogicalKeyboardKey.numpadEnter ||
              key == LogicalKeyboardKey.gameButtonA) {
            await _activateFocusedControl();
          } else if (key == LogicalKeyboardKey.space) {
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
            animate: kIsWeb || defaultTargetPlatform != TargetPlatform.android,
            scrimOpacity: 0.30,
            child: SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final w = constraints.maxWidth;
                  final h = constraints.maxHeight;
                  // Mesmas 3 faixas de largura da tela de seleção:
                  // 1) Phone portrait (< 640px)
                  // 2) Tablet / Landscape (640..1023px)
                  // 3) Desktop / TV 52" (>= 1024px)
                  final isPhonePortrait = w < 640;
                  final isLargeStage = w >= 1024;
                  final isShortHeight = h < 520;

                  if (_isLoading) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _buildSongCoverArt(size: 88, radius: 18),
                            const SizedBox(height: 16),
                            const CircularProgressIndicator(
                              color: Color(0xFFEC4899),
                            ),
                            const SizedBox(height: 14),
                            Text(
                              'Carregando "${widget.songMeta.title}"...',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: scale.sp(16),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 16),
                            OutlinedButton.icon(
                              onPressed: () {
                                _pausePlayback();
                                widget.onBackToMenu();
                              },
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                side: const BorderSide(
                                  color: Color(0xFF38BDF8),
                                  width: 1.4,
                                ),
                              ),
                              icon: const Icon(
                                Icons.arrow_back_rounded,
                                size: 18,
                              ),
                              label: const Text('Cancelar'),
                            ),
                          ],
                        ),
                      ),
                    );
                  }

                  final pitchHeight = isPhonePortrait
                      ? 92.0
                      : (isShortHeight ? 98.0 : (isLargeStage ? 136.0 : 114.0));
                  final horizMargin = isPhonePortrait
                      ? 10.0
                      : (isLargeStage ? 22.0 : 16.0);
                  final showRemote = !kIsWeb && isLargeStage && h >= 520;
                  final remoteWidth = (w * 0.16).clamp(164.0, 250.0).toDouble();
                  const remoteMargin = 8.0;
                  final eqHeight = isShortHeight ? 42.0 : 62.0;

                  return StreamBuilder<Duration>(
                    stream: _visualPosition,
                    builder: (context, snapshot) {
                      final position = snapshot.data ?? Duration.zero;
                      final currentSec =
                          (position.inMilliseconds - _latencyOffsetMs) / 1000.0;
                      final lineIdx = _findCurrentLineIndex(currentSec);

                      return Column(
                        children: [
                          _buildTopPlayerBar(
                            isPhonePortrait: isPhonePortrait,
                            isLargeStage: isLargeStage,
                          ),
                          SizedBox(height: isShortHeight ? 6 : 10),
                          Container(
                            height: pitchHeight,
                            margin: EdgeInsets.symmetric(
                              horizontal: horizMargin,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(
                                0xFF0C0922,
                              ).withValues(alpha: 0.55),
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                color: _isPitchMatch
                                    ? const Color(0xFFEC4899)
                                    : const Color(
                                        0xFFA855F7,
                                      ).withValues(alpha: 0.28),
                                width: _isPitchMatch ? 2.0 : 1.2,
                              ),
                              boxShadow: _isPitchMatch
                                  ? [
                                      BoxShadow(
                                        color: const Color(
                                          0xFFEC4899,
                                        ).withValues(alpha: 0.32),
                                        blurRadius: 18,
                                      ),
                                    ]
                                  : null,
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(18),
                              child: RepaintBoundary(child: CustomPaint(
                                size: Size.infinite,
                                painter: PitchTrackPainter(
                                  notes: _melody,
                                  currentTime: currentSec,
                                  userMidi: _userMidi,
                                  isMatch: _isPitchMatch,
                                ),
                              )),
                            ),
                          ),
                          Expanded(
                            child: Row(
                              children: [
                                if (showRemote)
                                  Padding(
                                    padding: const EdgeInsets.only(
                                      left: remoteMargin,
                                    ),
                                    child: SizedBox(
                                      width: remoteWidth,
                                      child: Center(
                                        child: FittedBox(
                                          fit: BoxFit.scaleDown,
                                          child: SizedBox(
                                            width: remoteWidth,
                                            child: RemoteQrCard(
                                              serverUrl: widget.remoteUrl,
                                              vertical: true,
                                              qrSize: (remoteWidth - 24)
                                                  .clamp(100.0, 226.0)
                                                  .toDouble(),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                Expanded(
                                  child: Center(
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: SizedBox(
                                        width: showRemote
                                            ? w -
                                                  2 *
                                                      (remoteWidth +
                                                          remoteMargin)
                                            : w,
                                        child: Padding(
                                          padding: EdgeInsets.symmetric(
                                            horizontal: isPhonePortrait
                                                ? 14
                                                : (isLargeStage ? 40 : 24),
                                          ),
                                          child:
                                              lineIdx >= 0 &&
                                                  lineIdx < _lyrics.length
                                              ? Column(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    _buildHighlightedLine(
                                                      _lyrics[lineIdx],
                                                      currentSec,
                                                      isPhonePortrait:
                                                          isPhonePortrait,
                                                    ),
                                                    SizedBox(
                                                      height: isShortHeight
                                                          ? 8
                                                          : 14,
                                                    ),
                                                    if (lineIdx + 1 <
                                                        _lyrics.length)
                                                      Text(
                                                        _lyrics[lineIdx + 1]
                                                            .text,
                                                        textAlign:
                                                            TextAlign.center,
                                                        maxLines: 2,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          fontSize:
                                                              isPhonePortrait
                                                              ? 18
                                                              : scale.sp(23),
                                                          fontWeight:
                                                              FontWeight.w600,
                                                          color: Colors.white70,
                                                        ),
                                                      ),
                                                    const SizedBox(height: 6),
                                                    if (lineIdx + 2 <
                                                        _lyrics.length)
                                                      Text(
                                                        _lyrics[lineIdx + 2]
                                                            .text,
                                                        textAlign:
                                                            TextAlign.center,
                                                        maxLines: 2,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          fontSize:
                                                              isPhonePortrait
                                                              ? 15.5
                                                              : scale.sp(19.5),
                                                          fontWeight:
                                                              FontWeight.w500,
                                                          color: Colors.white38,
                                                        ),
                                                      ),
                                                  ],
                                                )
                                              : Text(
                                                  '♪ Instrumental ♪',
                                                  style: TextStyle(
                                                    fontSize: isPhonePortrait
                                                        ? 24
                                                        : scale.sp(30),
                                                    fontWeight: FontWeight.w800,
                                                    color: Colors.white60,
                                                    letterSpacing: 1.4,
                                                  ),
                                                ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                if (showRemote)
                                  SizedBox(width: remoteWidth + remoteMargin),
                              ],
                            ),
                          ),
                          _buildBottomEqualizer(height: eqHeight),
                        ],
                      );
                    },
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAutotunePills({bool compact = false}) {
    final scale = KaraogoScale.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(_modeLabels.length, (idx) {
        final active = _autotuneMode == idx;
        final dpadFocused = _topFocusIndex == (6 + idx);
        return Padding(
          padding: EdgeInsets.only(right: compact ? 5 : 6),
          child: InkWell(
            onTap: () {
              setState(() => _topFocusIndex = 6 + idx);
              _selectAutotuneMode(idx);
            },
            borderRadius: BorderRadius.circular(12),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 10 : 12,
                vertical: compact ? 5 : 7,
              ),
              decoration: BoxDecoration(
                gradient: active
                    ? const LinearGradient(
                        colors: [Color(0xFF9333EA), Color(0xFFEC4899)],
                      )
                    : null,
                color: active ? null : Colors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: dpadFocused
                      ? const Color(0xFF38BDF8)
                      : (active
                            ? Colors.white.withValues(alpha: 0.85)
                            : Colors.white.withValues(alpha: 0.22)),
                  width: dpadFocused ? 2.0 : (active ? 1.4 : 1.0),
                ),
                boxShadow: active
                    ? [
                        BoxShadow(
                          color: const Color(
                            0xFFEC4899,
                          ).withValues(alpha: 0.42),
                          blurRadius: 10,
                        ),
                      ]
                    : null,
              ),
              child: Text(
                _modeLabels[idx],
                style: TextStyle(
                  color: Colors.white,
                  fontSize: compact ? 11.5 : scale.sp(12.5),
                  fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                ),
              ),
            ),
          ),
        );
      }),
    );
  }

  Widget _buildMonitorPill({bool compact = false}) {
    final scale = KaraogoScale.of(context);
    final dpadFocused = _topFocusIndex == 5;
    return InkWell(
      onTap: () {
        final next = !_monitorEnabled;
        setState(() {
          _topFocusIndex = 5;
          _monitorEnabled = next;
        });
        _audioEngine.setMonitorEnabled(next);
      },
      borderRadius: BorderRadius.circular(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 10 : 12,
          vertical: compact ? 5 : 7,
        ),
        decoration: BoxDecoration(
          color: _monitorEnabled
              ? const Color(0xFFEC4899).withValues(alpha: 0.28)
              : Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: dpadFocused
                ? const Color(0xFF38BDF8)
                : (_monitorEnabled
                      ? const Color(0xFFEC4899)
                      : Colors.white.withValues(alpha: 0.22)),
            width: dpadFocused ? 2.0 : 1.2,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _monitorEnabled ? Icons.mic_rounded : Icons.mic_off_rounded,
              size: compact ? 15 : 17,
              color: _monitorEnabled ? const Color(0xFFF9A8D4) : Colors.white70,
            ),
            const SizedBox(width: 5),
            Text(
              _monitorEnabled ? 'Retorno' : 'Mudo',
              style: TextStyle(
                color: Colors.white,
                fontSize: compact ? 11.5 : scale.sp(12.5),
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildScoreBadge({bool compact = false}) {
    final scale = KaraogoScale.of(context);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 10 : 14,
        vertical: compact ? 5 : 8,
      ),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF9333EA), Color(0xFFEC4899)],
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.35),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFFEC4899).withValues(alpha: 0.42),
            blurRadius: 12,
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.stars_rounded,
            color: Colors.white,
            size: compact ? 14 : 17,
          ),
          const SizedBox(width: 5),
          Text(
            '$_score pts',
            style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w900,
              fontSize: compact ? 12 : scale.sp(14.5),
              letterSpacing: 0.3,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopPlayerBar({
    required bool isPhonePortrait,
    required bool isLargeStage,
  }) {
    final scale = KaraogoScale.of(context);
    final subtitleText = widget.songMeta.requestedBy == 'Sistema'
        ? 'Catálogo Sistema • ${widget.songMeta.genre}'
        : 'Pedido por ${widget.songMeta.requestedBy} • ${widget.songMeta.genre}';

    if (isPhonePortrait) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 2),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: const Color(0xFF0C0922).withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: const Color(0xFFA855F7).withValues(alpha: 0.35),
              width: 1.2,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  _circleCtrlBtn(
                    icon: Icons.arrow_back_rounded,
                    size: 36,
                    dpadFocused: _topFocusIndex == 0,
                    onTap: () async {
                      setState(() => _topFocusIndex = 0);
                      await _pausePlayback();
                      widget.onBackToMenu();
                    },
                  ),
                  const SizedBox(width: 8),
                  _buildSongCoverArt(size: 42, radius: 10),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.songMeta.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            fontSize: 15,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitleText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFFD8B4FE),
                            fontWeight: FontWeight.w600,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  _buildScoreBadge(compact: true),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  _circleCtrlBtn(
                    icon: Icons.replay_rounded,
                    size: 36,
                    dpadFocused: _topFocusIndex == 1,
                    onTap: () {
                      setState(() => _topFocusIndex = 1);
                      _restartSong();
                    },
                  ),
                  const SizedBox(width: 6),
                  _circleCtrlBtn(
                    icon: _player.playing
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    size: 38,
                    highlight: true,
                    dpadFocused: _topFocusIndex == 2,
                    onTap: () {
                      setState(() => _topFocusIndex = 2);
                      _player.playing ? _pausePlayback() : _startPlayback();
                    },
                  ),
                  if (widget.nextInQueue != null) ...[
                    const SizedBox(width: 6),
                    _circleCtrlBtn(
                      icon: Icons.skip_next_rounded,
                      size: 36,
                      dpadFocused: _topFocusIndex == 3,
                      onTap: () async {
                        setState(() => _topFocusIndex = 3);
                        await _pausePlayback();
                        widget.onNextQueue();
                      },
                    ),
                  ],
                  const SizedBox(width: 6),
                  _circleCtrlBtn(
                    icon: Icons.tune_rounded,
                    size: 36,
                    dpadFocused: _topFocusIndex == 4,
                    onTap: () {
                      setState(() => _topFocusIndex = 4);
                      _openMixerModal();
                    },
                  ),
                  if (!kIsWeb) ...[
                    const SizedBox(width: 8),
                    _buildMonitorPill(compact: true),
                    const SizedBox(width: 6),
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: _buildAutotunePills(compact: true),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      );
    }

    final btnSize = isLargeStage ? 42.0 : 36.0;
    final coverSize = isLargeStage ? 52.0 : 44.0;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        isLargeStage ? 22 : 14,
        12,
        isLargeStage ? 22 : 14,
        4,
      ),
      child: Row(
        children: [
          InkWell(
            onTap: () async {
              setState(() => _topFocusIndex = 0);
              await _pausePlayback();
              widget.onBackToMenu();
            },
            borderRadius: BorderRadius.circular(16),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              padding: EdgeInsets.symmetric(
                horizontal: isLargeStage ? 16 : 12,
                vertical: isLargeStage ? 12 : 10,
              ),
              decoration: BoxDecoration(
                color: _topFocusIndex == 0
                    ? const Color(0xFF38BDF8).withValues(alpha: 0.26)
                    : const Color(0xFF0C0922).withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: _topFocusIndex == 0
                      ? const Color(0xFF38BDF8)
                      : const Color(0xFFA855F7).withValues(alpha: 0.45),
                  width: _topFocusIndex == 0 ? 2.0 : 1.3,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.35),
                    blurRadius: 10,
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.arrow_back_rounded,
                    color: Colors.white,
                    size: isLargeStage ? 20 : 18,
                  ),
                  if (isLargeStage) ...[
                    const SizedBox(width: 8),
                    Text(
                      'Voltar à seleção',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: scale.sp(14),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          SizedBox(width: isLargeStage ? 14 : 10),
          Expanded(
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: isLargeStage ? 16 : 12,
                vertical: isLargeStage ? 9 : 7,
              ),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    const Color(0xFF151034).withValues(alpha: 0.82),
                    const Color(0xFF0C0922).withValues(alpha: 0.78),
                  ],
                ),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: const Color(0xFFA855F7).withValues(alpha: 0.35),
                  width: 1.3,
                ),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF9333EA).withValues(alpha: 0.2),
                    blurRadius: 16,
                  ),
                ],
              ),
              child: Row(
                children: [
                  _buildSongCoverArt(size: coverSize, radius: 12),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          widget.songMeta.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            fontSize: scale.sp(isLargeStage ? 17.5 : 15),
                            shadows: [
                              Shadow(
                                color: Colors.black.withValues(alpha: 0.6),
                                blurRadius: 6,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitleText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: const Color(0xFFD8B4FE),
                            fontWeight: FontWeight.w600,
                            fontSize: scale.sp(isLargeStage ? 13 : 11.5),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  _circleCtrlBtn(
                    icon: Icons.replay_rounded,
                    size: btnSize,
                    dpadFocused: _topFocusIndex == 1,
                    onTap: () {
                      setState(() => _topFocusIndex = 1);
                      _restartSong();
                    },
                  ),
                  const SizedBox(width: 7),
                  _circleCtrlBtn(
                    icon: _player.playing
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    size: btnSize + 2,
                    highlight: true,
                    dpadFocused: _topFocusIndex == 2,
                    onTap: () {
                      setState(() => _topFocusIndex = 2);
                      _player.playing ? _pausePlayback() : _startPlayback();
                    },
                  ),
                  if (widget.nextInQueue != null) ...[
                    const SizedBox(width: 7),
                    _circleCtrlBtn(
                      icon: Icons.skip_next_rounded,
                      size: btnSize,
                      dpadFocused: _topFocusIndex == 3,
                      onTap: () async {
                        setState(() => _topFocusIndex = 3);
                        await _pausePlayback();
                        widget.onNextQueue();
                      },
                    ),
                  ],
                  const SizedBox(width: 7),
                  _circleCtrlBtn(
                    icon: Icons.tune_rounded,
                    size: btnSize,
                    dpadFocused: _topFocusIndex == 4,
                    onTap: () {
                      setState(() => _topFocusIndex = 4);
                      _openMixerModal();
                    },
                  ),
                  if (!kIsWeb) ...[
                    const SizedBox(width: 10),
                    _buildMonitorPill(compact: !isLargeStage),
                    const SizedBox(width: 8),
                    Flexible(
                      flex: 0,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: _buildAutotunePills(compact: !isLargeStage),
                      ),
                    ),
                  ],
                  const SizedBox(width: 10),
                  _buildScoreBadge(compact: !isLargeStage),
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
    double size = 38,
    bool highlight = false,
    bool dpadFocused = false,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(size / 2),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: highlight
              ? const LinearGradient(
                  colors: [Color(0xFF9333EA), Color(0xFFEC4899)],
                )
              : null,
          color: highlight
              ? null
              : (dpadFocused
                    ? const Color(0xFF38BDF8).withValues(alpha: 0.28)
                    : Colors.white.withValues(alpha: 0.10)),
          border: Border.all(
            color: dpadFocused
                ? const Color(0xFF38BDF8)
                : (highlight
                      ? Colors.white.withValues(alpha: 0.7)
                      : Colors.white.withValues(alpha: 0.28)),
            width: dpadFocused ? 2.2 : 1.2,
          ),
          boxShadow: highlight
              ? [
                  BoxShadow(
                    color: const Color(0xFFEC4899).withValues(alpha: 0.45),
                    blurRadius: 12,
                  ),
                ]
              : null,
        ),
        child: Icon(icon, color: Colors.white, size: size * 0.54),
      ),
    );
  }

  Widget _buildBottomEqualizer({double height = 62}) {
    return AnimatedBuilder(
      animation: _eqController,
      builder: (_, __) {
        return SizedBox(
          height: height,
          width: double.infinity,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: CustomPaint(
              painter: _EqualizerPainter(
                phase: _lowPower ? 0.0 : _eqController.value * 2 * math.pi,
                playing: _player.playing,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildHighlightedLine(
    LyricLine line,
    double currentSec, {
    bool isPhonePortrait = false,
  }) {
    final scale = KaraogoScale.of(context);
    final lyricFontSize = isPhonePortrait ? 24.0 : scale.sp(34);

    if (line.words.isEmpty) {
      return Text(
        line.text,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: lyricFontSize,
          fontWeight: FontWeight.w800,
          color: const Color(0xFFEC4899),
          shadows: const [Shadow(color: Color(0xFFEC4899), blurRadius: 16)],
        ),
      );
    }

    return Wrap(
      alignment: WrapAlignment.center,
      spacing: isPhonePortrait ? 6 : 9,
      runSpacing: 6,
      children: line.words.map((w) {
        final isActive = currentSec >= w.start && currentSec <= w.end;
        final isPassed = currentSec > w.end;

        return Text(
          w.word,
          style: TextStyle(
            fontSize: lyricFontSize,
            fontWeight: FontWeight.w800,
            color: (isActive || isPassed)
                ? const Color(0xFFEC4899)
                : Colors.white,
            shadows: (isActive || isPassed)
                ? [
                    Shadow(
                      color: const Color(0xFFEC4899).withValues(alpha: 0.8),
                      blurRadius: _lowPower ? 4 : 18,
                    ),
                  ]
                : [
                    Shadow(
                      color: Colors.black.withValues(alpha: 0.65),
                      blurRadius: 8,
                    ),
                  ],
          ),
        );
      }).toList(),
    );
  }
}

class _ScoreFeedbackTier {
  final String headline;
  final String subheadline;
  final String precisionLabel;
  final String badgeTitle;
  final String badgeMessage;
  final String assetPath;
  final Color accentColor;
  final IconData fallbackIcon;

  const _ScoreFeedbackTier({
    required this.headline,
    required this.subheadline,
    required this.precisionLabel,
    required this.badgeTitle,
    required this.badgeMessage,
    required this.assetPath,
    required this.accentColor,
    required this.fallbackIcon,
  });
}

class PitchTrackPainter extends CustomPainter {
  static final Expando<List<double>> _ranges = Expando<List<double>>();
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
    double maxDuration = 0.0;
    final cached = _ranges[notes];
    if (cached != null) {
      minMidi = cached[0];
      maxMidi = cached[1];
      maxDuration = cached[2];
    } else if (notes.isNotEmpty) {
      double lo = 127.0;
      double hi = 0.0;
      for (final n in notes) {
        if (n.duration > maxDuration) maxDuration = n.duration.toDouble();
        if (n.midi > 0) {
          if (n.midi < lo) lo = n.midi.toDouble();
          if (n.midi > hi) hi = n.midi.toDouble();
        }
      }
      if (hi >= lo) {
        minMidi = (lo - 4.0).clamp(24.0, 96.0);
        maxMidi = (hi + 4.0).clamp(minMidi + 12.0, 108.0);
      }
      _ranges[notes] = [minMidi, maxMidi, maxDuration];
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

    int lo = 0, hi = notes.length;
    final earliest = currentTime - pastWindow - maxDuration;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (notes[mid].time < earliest) { lo = mid + 1; } else { hi = mid; }
    }
    for (int i = lo; i < notes.length; i++) {
      final note = notes[i];
      if (note.midi <= 0) continue;
      final noteEnd = note.time + note.duration;
      if (noteEnd < currentTime - pastWindow) continue;
      if (note.time > currentTime + futureWindow) break;

      final rawStartX =
          ((note.time - (currentTime - pastWindow)) / totalWindow) * size.width;
      final rawWidth = (note.duration / totalWindow) * size.width;
      final startX = rawStartX.clamp(0.0, size.width);
      final endX = (rawStartX + rawWidth.clamp(10.0, size.width)).clamp(
        0.0,
        size.width,
      );
      final drawWidth = (endX - startX).clamp(6.0, size.width);
      final y = midiToY(note.midi.toDouble());

      final isNow =
          currentTime >= note.time - 0.08 && currentTime <= noteEnd + 0.08;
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
    canvas.drawLine(
      Offset(playheadX, 0),
      Offset(playheadX, size.height),
      playheadGlow,
    );
    canvas.drawLine(
      Offset(playheadX, 0),
      Offset(playheadX, size.height),
      playheadPaint,
    );

    if (userMidi > 0) {
      final userY = midiToY(userMidi);
      final glowPaint = Paint()
        ..color = (isMatch ? const Color(0xFFEC4899) : const Color(0xFF38BDF8))
            .withValues(alpha: 0.45)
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
      final barHeight = (8.0 + wave * (size.height - 10.0) * envelope).clamp(
        6.0,
        size.height,
      );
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

class _AccuracyRingPainter extends CustomPainter {
  final double progress;

  _AccuracyRingPainter({required this.progress});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (math.min(size.width, size.height) / 2) - 4.0;
    const strokeWidth = 5.5;

    final trackPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.14)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    canvas.drawCircle(center, radius, trackPaint);

    final clamped = progress.clamp(0.0, 1.0);
    if (clamped <= 0) return;

    final rect = Rect.fromCircle(center: center, radius: radius);
    final sweepAngle = 2 * math.pi * clamped;

    final arcPaint = Paint()
      ..shader = const SweepGradient(
        startAngle: -math.pi / 2,
        endAngle: 1.5 * math.pi,
        colors: [
          Color(0xFFEC4899),
          Color(0xFFA855F7),
          Color(0xFF38BDF8),
          Color(0xFFEC4899),
        ],
      ).createShader(rect)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    canvas.drawArc(rect, -math.pi / 2, sweepAngle, false, arcPaint);
  }

  @override
  bool shouldRepaint(covariant _AccuracyRingPainter oldDelegate) {
    return oldDelegate.progress != progress;
  }
}
