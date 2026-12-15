import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

typedef _StartEngineC = Int32 Function();
typedef _StartEngineDart = int Function();

typedef _StopEngineC = Void Function();
typedef _StopEngineDart = void Function();

typedef _GetFloatC = Float Function();
typedef _GetFloatDart = double Function();

typedef _SetFloatC = Void Function(Float);
typedef _SetFloatDart = void Function(double);

typedef _SetBoolC = Void Function(Bool);
typedef _SetBoolDart = void Function(bool);

typedef _SetIntC = Void Function(Int32);
typedef _SetIntDart = void Function(int);

typedef _SetCustomParamsC = Void Function(Float, Float, Float, Float, Int32);
typedef _SetCustomParamsDart =
    void Function(double, double, double, double, int);

class NativeAudioService {
  static const _channel = MethodChannel('karaoke/permissions');

  late final DynamicLibrary _lib;
  late final _StartEngineDart _startEngine;
  late final _StopEngineDart _stopEngine;
  late final _GetFloatDart _getCurrentMidi;
  late final _GetFloatDart _getCurrentRms;
  late final _SetFloatDart _setTargetMidi;
  late final _SetBoolDart _setMonitorEnabled;
  late final _SetBoolDart _setAutotuneEnabled;
  late final _SetIntDart _setAutotuneMode;
  late final _SetCustomParamsDart _setCustomAutotuneParams;
  late final _SetFloatDart _setVocalGain;

  static const bool benchmarkMode = bool.fromEnvironment('KARAOGO_DSP_BENCHMARK', defaultValue: true);
  static int inputDevice = -1;
  static int outputDevice = -1;
  bool _initialized = false;
  bool running = false;
  static int capturePreset = 0;
  static bool captureOnly = false;
  int startStatus = 0;
  bool get supportsCaptureDiagnostics => Platform.isAndroid;
  int diagnostic(String symbol) {
    if (!_initialized || !Platform.isAndroid) return -1;
    return _lib.lookupFunction<Int32 Function(), int Function()>(symbol)();
  }

  Future<List<Map<String, dynamic>>> audioDevices() async {
    if (Platform.isAndroid) {
      final items =
          await _channel.invokeListMethod<dynamic>('audioDevices') ?? [];
      return items.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    }
    if (!Platform.isWindows) return [];
    init();
    final count = _lib.lookupFunction<Int32 Function(Int32), int Function(int)>(
      'audio_device_count',
    );
    final name = _lib
        .lookupFunction<
          Pointer<Utf8> Function(Int32, Int32),
          Pointer<Utf8> Function(int, int)
        >('audio_device_name');
    return [
      for (final input in [true, false])
        for (int i = 0; i < count(input ? 1 : 0); i++)
          {
            'id': i,
            'name': name(input ? 1 : 0, i).toDartString(),
            'input': input,
            'output': !input,
          },
    ];
  }

  Future<bool> selectDevices(int input, int output) async {
    final oldInput = inputDevice;
    final oldOutput = outputDevice;
    final wasRunning = running;
    stop();
    inputDevice = input;
    outputDevice = output;
    if (!wasRunning || await start()) return true;
    inputDevice = oldInput;
    outputDevice = oldOutput;
    await start();
    return false;
  }

  void init() {
    if (_initialized || (!Platform.isAndroid && !Platform.isWindows)) return;

    _lib = Platform.isWindows
        ? DynamicLibrary.open(
            '${File(Platform.resolvedExecutable).parent.path}${Platform.pathSeparator}karaoke_audio_engine.dll',
          )
        : DynamicLibrary.open('libkaraoke_audio_engine.so');
    _startEngine = _lib.lookupFunction<_StartEngineC, _StartEngineDart>(
      'start_audio_engine',
    );
    _stopEngine = _lib.lookupFunction<_StopEngineC, _StopEngineDart>(
      'stop_audio_engine',
    );
    _getCurrentMidi = _lib.lookupFunction<_GetFloatC, _GetFloatDart>(
      'get_current_midi',
    );
    _getCurrentRms = _lib.lookupFunction<_GetFloatC, _GetFloatDart>(
      'get_current_rms',
    );
    _setTargetMidi = _lib.lookupFunction<_SetFloatC, _SetFloatDart>(
      'set_target_midi',
    );
    _setMonitorEnabled = _lib.lookupFunction<_SetBoolC, _SetBoolDart>(
      'set_monitor_enabled',
    );
    _setAutotuneEnabled = _lib.lookupFunction<_SetBoolC, _SetBoolDart>(
      'set_autotune_enabled',
    );
    _setAutotuneMode = _lib.lookupFunction<_SetIntC, _SetIntDart>(
      'set_autotune_mode',
    );
    _setCustomAutotuneParams = _lib
        .lookupFunction<_SetCustomParamsC, _SetCustomParamsDart>(
          'set_custom_autotune_params',
        );
    _setVocalGain = _lib.lookupFunction<_SetFloatC, _SetFloatDart>(
      'set_vocal_gain',
    );
    _initialized = true;
  }

  Future<bool> start() async {
    if (!Platform.isAndroid && !Platform.isWindows) return false;

    if (Platform.isAndroid && !benchmarkMode) {
      final bool granted =
          await _channel.invokeMethod<bool>('requestMic') ?? false;
      if (!granted) return false;
    }

    init();
    final select = _lib
        .lookupFunction<Void Function(Int32, Int32), void Function(int, int)>(
          'set_audio_devices',
        );
    select(
      Platform.isAndroid && inputDevice < 0 ? 0 : inputDevice,
      Platform.isAndroid && outputDevice < 0 ? 0 : outputDevice,
    );
    if (Platform.isAndroid) {
      _lib.lookupFunction<Void Function(Int32), void Function(int)>('set_benchmark_mode')(benchmarkMode ? 1 : 0);
      _lib.lookupFunction<Void Function(Int32, Int32), void Function(int, int)>(
        'set_capture_options',
      )(capturePreset, captureOnly ? 1 : 0);
    }
    startStatus = _startEngine();
    running = startStatus == 0;
    return running;
  }

  void stop() {
    if (!_initialized) return;
    _stopEngine();
    running = false;
  }

  double getCurrentMidi() => _initialized ? _getCurrentMidi() : -1.0;
  double getCurrentRms() => _initialized ? _getCurrentRms() : 0.0;

  void setTargetMidi(double midi) {
    if (_initialized) _setTargetMidi(midi);
  }

  void setMonitorEnabled(bool enabled) {
    if (_initialized) _setMonitorEnabled(enabled);
  }

  void setAutotuneEnabled(bool enabled) {
    if (_initialized) _setAutotuneEnabled(enabled);
  }

  void setAutotuneMode(int mode) {
    if (_initialized) _setAutotuneMode(mode);
  }

  void setCustomAutotuneParams({
    required double strength,
    required double speed,
    required double drive,
    required double reverb,
    required int grainSize,
  }) {
    if (_initialized) {
      _setCustomAutotuneParams(strength, speed, drive, reverb, grainSize);
    }
  }

  void setVocalGain(double gain) {
    if (_initialized) _setVocalGain(gain);
  }
}
