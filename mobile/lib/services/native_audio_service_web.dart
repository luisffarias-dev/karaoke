class NativeAudioService {
  void init() {}
  Future<bool> start() async => false;
  void stop() {}
  double getCurrentMidi() => -1.0;
  double getCurrentRms() => 0.0;
  void setTargetMidi(double midi) {}
  void setMonitorEnabled(bool enabled) {}
  void setAutotuneEnabled(bool enabled) {}
  void setVocalGain(double gain) {}
}
