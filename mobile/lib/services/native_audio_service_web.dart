class NativeAudioService {
  static int capturePreset = 0;
  static bool captureOnly = false;
  int startStatus = 0;
  bool running = false;
  bool get supportsCaptureDiagnostics => false;
  int diagnostic(String symbol) => -1;
  static int inputDevice = -1;
  static int outputDevice = -1;
  Future<List<Map<String, dynamic>>> audioDevices() async => [];
  Future<bool> selectDevices(int input, int output) async => false;
  void init() {}
  Future<bool> start() async => false;
  void stop() {}
  double getCurrentMidi() => -1.0;
  double getCurrentRms() => 0.0;
  void setTargetMidi(double midi) {}
  void setMonitorEnabled(bool enabled) {}
  void setAutotuneEnabled(bool enabled) {}
  void setAutotuneMode(int mode) {}
  void setCustomAutotuneParams({
    required double strength,
    required double speed,
    required double drive,
    required double reverb,
    required int grainSize,
  }) {}
  void setVocalGain(double gain) {}
}
