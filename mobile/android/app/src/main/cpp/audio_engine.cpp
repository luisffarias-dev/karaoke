#include <oboe/Oboe.h>
#include <cmath>
#include <vector>
#include <atomic>
#include <algorithm>
#include <array>
#include <thread>
#include <chrono>
#include <android/log.h>
#include "microphone_processor.h"

static MicrophoneProcessor g_microphoneProcessor;

using namespace oboe;

static std::atomic<int> g_input_callbacks{0};
static std::atomic<float> g_current_midi{-1.0f};
static std::atomic<float> g_current_rms{0.0f};
static std::atomic<float> g_target_midi{-1.0f};
static std::atomic<bool> g_is_running{false};
static std::atomic<bool> g_monitor_enabled{true};

// 0 = Normal, 1 = Afinado, 2 = Trapper, 3 = Vocoder, 4 = Custom
static std::atomic<int> g_autotune_mode{1};
static std::atomic<float> g_vocal_gain{1.45f};
static std::atomic<float> g_pitch_ratio{1.0f};

// Parametros do Modo Custom (4)
static std::atomic<float> g_custom_strength{0.80f}; // 0.0 .. 1.0
static std::atomic<float> g_custom_speed{0.40f};    // 0.05 .. 0.95
static std::atomic<float> g_custom_drive{0.20f};    // 0.0 .. 1.0
static std::atomic<float> g_custom_reverb{0.18f};   // 0.0 .. 0.60
static std::atomic<int> g_custom_grain{1200};       // 640 .. 2048

static constexpr int kAudioRingSize = 16384;
static float g_audio_ring[kAudioRingSize];
static std::atomic<int> g_write_idx{0};
static std::atomic<int> g_read_idx{0};

// Filtro Biquad passa-banda de 4 polos (2 estagios em cascata) para formantes bem marcados
struct BandpassBiquad {
    float b0 = 0.0f, b1 = 0.0f, b2 = 0.0f;
    float a1 = 0.0f, a2 = 0.0f;
    float z1a = 0.0f, z2a = 0.0f;
    float z1b = 0.0f, z2b = 0.0f;

    void configure(float sampleRate, float centerFreq, float q) {
        constexpr float kPi = 3.14159265358979323846f;
        float omega = 2.0f * kPi * centerFreq / sampleRate;
        float sinW = std::sin(omega);
        float cosW = std::cos(omega);
        float alpha = sinW / (2.0f * q);

        float a0 = 1.0f + alpha;
        b0 = alpha / a0;
        b1 = 0.0f;
        b2 = -alpha / a0;
        a1 = (-2.0f * cosW) / a0;
        a2 = (1.0f - alpha) / a0;
        z1a = z2a = z1b = z2b = 0.0f;
    }

    inline float process(float x) {
        // Estagio 1
        float y1 = b0 * x + z1a;
        z1a = b1 * x - a1 * y1 + z2a;
        z2a = b2 * x - a2 * y1;
        // Estagio 2
        float y2 = b0 * y1 + z1b;
        z1b = b1 * y1 - a1 * y2 + z2b;
        z2b = b2 * y1 - a2 * y2;
        return y2;
    }
};

class VocalInputCallback : public AudioStreamDataCallback {
public:
    static constexpr int kWindowSize = 1024;
    static constexpr int kSampleRate = 48000;
    std::vector<float> analysisBuffer;
    int analysisPos = 0;

    VocalInputCallback() : analysisBuffer(kWindowSize, 0.0f) {}

    DataCallbackResult onAudioReady(AudioStream *stream, void *audioData, int32_t numFrames) override {
        g_input_callbacks.fetch_add(1, std::memory_order_relaxed);
        const float *input = static_cast<const float *>(audioData);

        float sumSq = 0.0f;
        int wIdx = g_write_idx.load(std::memory_order_relaxed);

        for (int i = 0; i < numFrames; ++i) {
            float sample = g_microphoneProcessor.applyInputGain(input[i]);
            sumSq += sample * sample;

            g_audio_ring[wIdx] = g_microphoneProcessor.processInput(sample);
            wIdx = (wIdx + 1) % kAudioRingSize;

            analysisBuffer[analysisPos] = sample;
            analysisPos = (analysisPos + 1) % kWindowSize;
        }
        g_write_idx.store(wIdx, std::memory_order_release);

        float rms = std::sqrt(sumSq / std::max(1, numFrames));
        g_current_rms.store(rms, std::memory_order_relaxed);

        int mode = g_autotune_mode.load(std::memory_order_relaxed);

        if (rms < g_microphoneProcessor.getDetectionThreshold()) {
            g_current_midi.store(-1.0f, std::memory_order_relaxed);
            float cur = g_pitch_ratio.load(std::memory_order_relaxed);
            float decay = (mode == 2) ? 0.94f : 0.85f;
            g_pitch_ratio.store(cur * decay + (1.0f - decay), std::memory_order_relaxed);
            return DataCallbackResult::Continue;
        }

        std::vector<float> frame(kWindowSize);
        for (int i = 0; i < kWindowSize; ++i) {
            frame[i] = analysisBuffer[(analysisPos + i) % kWindowSize];
        }

        float freq = detectPitchYIN(frame.data(), kWindowSize, kSampleRate);

        if (freq > 70.0f && freq < 1100.0f) {
            float midi = 69.0f + 12.0f * std::log2(freq / 440.0f);
            g_current_midi.store(midi, std::memory_order_relaxed);

            // Modo 3 = Vocoder: afinacao vem da portadora sintetizada, mantem pitch_ratio neutro
            if (mode == 3) {
                g_pitch_ratio.store(1.0f, std::memory_order_relaxed);
                return DataCallbackResult::Continue;
            }

            float target = g_target_midi.load(std::memory_order_relaxed);

            // No modo Trapper (2) ou Custom com forca alta, quantiza para o semitom mais proximo mesmo sem alvo da melodia
            if (target <= 0.0f && (mode == 2 || (mode == 4 && g_custom_strength.load(std::memory_order_relaxed) > 0.70f))) {
                target = std::round(midi);
            }

            if (target > 0.0f && mode > 0) {
                float semitoneDiff = target - midi;
                while (semitoneDiff > 6.0f) semitoneDiff -= 12.0f;
                while (semitoneDiff < -6.0f) semitoneDiff += 12.0f;

                float maxRange = 4.5f;
                float strength = 0.85f;
                float snapAlpha = 0.45f;

                if (mode == 2) {
                    // Modo Trapper: Hard-Tune exagerado e instantaneo
                    maxRange = 7.0f;
                    strength = 1.00f;
                    snapAlpha = 0.92f;
                } else if (mode == 4) {
                    // Modo Custom
                    maxRange = 6.0f;
                    strength = g_custom_strength.load(std::memory_order_relaxed);
                    snapAlpha = g_custom_speed.load(std::memory_order_relaxed);
                }

                if (std::abs(semitoneDiff) <= maxRange) {
                    float targetRatio = std::pow(2.0f, (semitoneDiff * strength) / 12.0f);
                    float currentRatio = g_pitch_ratio.load(std::memory_order_relaxed);
                    g_pitch_ratio.store(currentRatio * (1.0f - snapAlpha) + targetRatio * snapAlpha, std::memory_order_relaxed);
                } else {
                    g_pitch_ratio.store(1.0f, std::memory_order_relaxed);
                }
            } else {
                g_pitch_ratio.store(1.0f, std::memory_order_relaxed);
            }
        } else {
            g_current_midi.store(-1.0f, std::memory_order_relaxed);
            if (mode == 0 || mode == 3) {
                g_pitch_ratio.store(1.0f, std::memory_order_relaxed);
            }
        }

        return DataCallbackResult::Continue;
    }

private:
    float detectPitchYIN(const float *buffer, int size, int sampleRate) {
        int halfSize = size / 2;
        std::vector<float> yinBuffer(halfSize, 0.0f);

        for (int tau = 1; tau < halfSize; ++tau) {
            float sum = 0.0f;
            for (int i = 0; i < halfSize; ++i) {
                float delta = buffer[i] - buffer[i + tau];
                sum += delta * delta;
            }
            yinBuffer[tau] = sum;
        }

        yinBuffer[0] = 1.0f;
        float runningSum = 0.0f;
        for (int tau = 1; tau < halfSize; ++tau) {
            runningSum += yinBuffer[tau];
            yinBuffer[tau] *= static_cast<float>(tau) / std::max(runningSum, 1e-6f);
        }

        const float threshold = 0.15f;
        int tauEstimate = -1;
        int minTau = sampleRate / 1100;
        int maxTau = std::min(halfSize - 1, sampleRate / 70);

        for (int tau = minTau; tau < maxTau; ++tau) {
            if (yinBuffer[tau] < threshold) {
                while (tau + 1 < maxTau && yinBuffer[tau + 1] < yinBuffer[tau]) {
                    ++tau;
                }
                tauEstimate = tau;
                break;
            }
        }

        if (tauEstimate == -1) return -1.0f;

        float betterTau = static_cast<float>(tauEstimate);
        if (tauEstimate > 0 && tauEstimate < halfSize - 1) {
            float s0 = yinBuffer[tauEstimate - 1];
            float s1 = yinBuffer[tauEstimate];
            float s2 = yinBuffer[tauEstimate + 1];
            float denom = 2.0f * (2.0f * s1 - s2 - s0);
            if (std::abs(denom) > 1e-6f) {
                betterTau += (s2 - s0) / denom;
            }
        }

        return static_cast<float>(sampleRate) / betterTau;
    }
};

class VocalOutputCallback : public AudioStreamDataCallback {
public:
    static constexpr float kSampleRate = 48000.0f;
    static constexpr int kDelay1 = 4080;
    static constexpr int kDelay2 = 6000;
    std::vector<float> delayBuf1;
    std::vector<float> delayBuf2;
    int dPos1 = 0;
    int dPos2 = 0;
    float lpState1 = 0.0f;
    float lpState2 = 0.0f;
    float lastSample = 0.0f;

    // Granular pitch shifter (Modos 1, 2 e 4)
    static constexpr int kMaxGrainSize = 2048;
    std::vector<float> grainBuf;
    int grainWrite = 0;
    float phase1 = 0.0f;
    float phase2 = 768.0f;

    // Chorus Dual-Voice encorpado (Modos 2 e 3)
    static constexpr int kChorusSize = 4096;
    std::array<float, kChorusSize> chorusBuf{};
    int chorusWrite = 0;
    float chorusLfo1 = 0.0f;
    float chorusLfo2 = 1.5707963f;

    // Vocoder de 16 bandas / 4 polos (Modo 3)
    static constexpr int kVocoderBands = 16;
    std::array<BandpassBiquad, kVocoderBands> modFilters{};
    std::array<BandpassBiquad, kVocoderBands> carFilters{};
    std::array<float, kVocoderBands> bandEnvelopes{};
    float sawPhaseMain = 0.0f;
    float sawPhaseDetune = 0.0f;
    float sawPhaseSub = 0.0f;
    float smoothedCarrierFreq = 196.0f;
    float lastValidMidi = 55.0f;
    float prevModSample = 0.0f;
    

    VocalOutputCallback()
        : delayBuf1(kDelay1, 0.0f),
          delayBuf2(kDelay2, 0.0f),
          grainBuf(kMaxGrainSize, 0.0f) {
        initVocoderBank();
    }

    void initVocoderBank() {
        const float minFreq = 100.0f;
        const float maxFreq = 7200.0f;
        for (int b = 0; b < kVocoderBands; ++b) {
            float t = static_cast<float>(b) / static_cast<float>(kVocoderBands - 1);
            float center = minFreq * std::pow(maxFreq / minFreq, t);
            modFilters[b].configure(kSampleRate, center, 9.0f);
            carFilters[b].configure(kSampleRate, center, 9.0f);
            bandEnvelopes[b] = 0.0f;
        }
    }

    static inline float polyBlep(float t, float dt) {
        if (t < dt) {
            t /= dt;
            return t + t - t * t - 1.0f;
        } else if (t > 1.0f - dt) {
            t = (t - 1.0f) / dt;
            return t * t + t + t + 1.0f;
        }
        return 0.0f;
    }

    inline float nextPolyBlepSaw(float &phase, float dt) {
        float value = 2.0f * phase - 1.0f;
        value -= polyBlep(phase, dt);
        phase += dt;
        if (phase >= 1.0f) phase -= 1.0f;
        return value;
    }

    inline float processVocoderSample(float voiceIn, float targetMidi) {
        // Sempre mantem a ultima nota valida para o robo nunca "desligar" no meio da frase
        if (targetMidi > 0.0f) {
            lastValidMidi = targetMidi;
        }

        float targetFreq = 440.0f * std::pow(2.0f, (lastValidMidi - 69.0f) / 12.0f);
        smoothedCarrierFreq += (targetFreq - smoothedCarrierFreq) * 0.0040f;

        float dtMain = smoothedCarrierFreq / kSampleRate;
        float dtDetune = (smoothedCarrierFreq * 1.0055f) / kSampleRate;
        float dtSub = (smoothedCarrierFreq * 0.5f) / kSampleRate;

        float sawMain = nextPolyBlepSaw(sawPhaseMain, dtMain);
        float sawDetune = nextPolyBlepSaw(sawPhaseDetune, dtDetune);
        float sawSub = nextPolyBlepSaw(sawPhaseSub, dtSub);

        // Onda pulso sintetizada gera harmonicos metalicos estilo Daft Punk
        float pulseBuzz = (sawPhaseMain < 0.25f) ? 0.65f : -0.65f;
        float carrier = 0.45f * sawMain + 0.35f * sawDetune + 0.30f * sawSub + 0.35f * pulseBuzz;

        // Pre-enfase na voz para excitar fortemente as bandas medias e agudas
        float preEmphVoice = voiceIn - 0.72f * prevModSample;
        prevModSample = voiceIn;

        // Envelope rapido para articulacao robotica bem definida
        constexpr float envAttack = 0.0045f;
        constexpr float envRelease = 0.0022f;

        float vocodedSum = 0.0f;
        for (int b = 0; b < kVocoderBands; ++b) {
            float modBand = modFilters[b].process(preEmphVoice);
            float rect = std::abs(modBand);
            float alpha = (rect > bandEnvelopes[b]) ? envAttack : envRelease;
            bandEnvelopes[b] += alpha * (rect - bandEnvelopes[b]);

            float carBand = carFilters[b].process(carrier);
            vocodedSum += carBand * bandEnvelopes[b];
        }

        // 96% sintetizador robotico + apenas 4% de agudo seco para consoantes ("s", "t", "p")
        float highConsonant = preEmphVoice * 0.04f;
        return std::tanh(vocodedSum * 18.0f) * 0.96f + highConsonant;
    }

    inline float readChorusTap(float delaySamples) const {
        float readPos = static_cast<float>(chorusWrite) - delaySamples;
        while (readPos < 0.0f) readPos += static_cast<float>(kChorusSize);
        int i0 = static_cast<int>(readPos) % kChorusSize;
        int i1 = (i0 + 1) % kChorusSize;
        float frac = readPos - std::floor(readPos);
        return chorusBuf[i0] * (1.0f - frac) + chorusBuf[i1] * frac;
    }

    inline float applyRichChorus(float inSample, float mix) {
        chorusBuf[chorusWrite] = inSample;
        constexpr float kTwoPi = 6.28318530717958647692f;
        chorusLfo1 += kTwoPi * 1.85f / kSampleRate;
        chorusLfo2 += kTwoPi * 2.45f / kSampleRate;
        if (chorusLfo1 >= kTwoPi) chorusLfo1 -= kTwoPi;
        if (chorusLfo2 >= kTwoPi) chorusLfo2 -= kTwoPi;

        float tap1 = readChorusTap(680.0f + 240.0f * std::sin(chorusLfo1));
        float tap2 = readChorusTap(1150.0f + 290.0f * std::cos(chorusLfo2));
        float chorusSum = (tap1 + tap2) * 0.65f;

        chorusWrite = (chorusWrite + 1) % kChorusSize;
        return inSample * (1.0f - mix * 0.35f) + chorusSum * mix;
    }

    DataCallbackResult onAudioReady(AudioStream *stream, void *audioData, int32_t numFrames) override {
        float *output = static_cast<float *>(audioData);
        bool monitor = g_monitor_enabled.load(std::memory_order_relaxed);
        int mode = g_autotune_mode.load(std::memory_order_relaxed);
        bool usesPitchShifter = (mode == 1 || mode == 2 || mode == 4);
        float ratio = usesPitchShifter ? g_pitch_ratio.load(std::memory_order_relaxed) : 1.0f;
        float targetMidi = g_target_midi.load(std::memory_order_relaxed);
        

        
        
        

        float revMix = 0.08f;
        int activeGrain = 1408;
        float drive = 0.0f;
        float chorusMix = 0.0f;

        if (mode == 1) {
            // Afinado (correcao limpa, sem chorus)
            revMix = 0.14f;
            activeGrain = 1408;
            chorusMix = 0.0f;
        } else if (mode == 2) {
            // Trapper (Hard-Tune exagerado + Chorus forte + Drive + Reverb espacial)
            revMix = 0.26f;
            activeGrain = 768;
            drive = 0.35f;
            chorusMix = 0.58f;
        } else if (mode == 3) {
            // Vocoder robotico pesado + toque leve de chorus
            revMix = 0.16f;
            chorusMix = 0.22f;
        } else if (mode == 4) {
            // Custom
            revMix = g_custom_reverb.load(std::memory_order_relaxed);
            activeGrain = std::clamp(g_custom_grain.load(std::memory_order_relaxed), 640, kMaxGrainSize);
            drive = g_custom_drive.load(std::memory_order_relaxed);
        }

        int wIdx = g_write_idx.load(std::memory_order_acquire);
        int rIdx = g_read_idx.load(std::memory_order_relaxed);

        int available = (wIdx - rIdx + kAudioRingSize) % kAudioRingSize;
        if (available < numFrames || available > 3072) {
            rIdx = (wIdx - 1024 + kAudioRingSize) % kAudioRingSize;
        }

        for (int i = 0; i < numFrames; ++i) {
            float rawSample = lastSample;
            if (rIdx != wIdx) {
                rawSample = g_audio_ring[rIdx];
                rIdx = (rIdx + 1) % kAudioRingSize;
                lastSample = rawSample;
            } else {
                lastSample *= 0.95f;
                rawSample = lastSample;
            }

            if (!monitor && stream != nullptr) {
                output[i] = 0.0f;
                continue;
            }

            
            
            float gatedSample = rawSample;

            grainBuf[grainWrite] = gatedSample;
            grainWrite = (grainWrite + 1) % kMaxGrainSize;

            float processed = gatedSample;

            if (mode == 3) {
                processed = processVocoderSample(gatedSample, targetMidi);
            } else if (usesPitchShifter && std::abs(ratio - 1.0f) > 0.003f) {
                float idx1 = std::fmod(static_cast<float>(grainWrite) - phase1 + kMaxGrainSize * 2, static_cast<float>(kMaxGrainSize));
                float idx2 = std::fmod(static_cast<float>(grainWrite) - phase2 + kMaxGrainSize * 2, static_cast<float>(kMaxGrainSize));

                float s1 = readInterpolated(idx1);
                float s2 = readInterpolated(idx2);

                float norm1 = std::fmod(phase1, static_cast<float>(activeGrain)) / static_cast<float>(activeGrain);
                float norm2 = std::fmod(phase2, static_cast<float>(activeGrain)) / static_cast<float>(activeGrain);
                float w1 = 1.0f - std::abs(2.0f * norm1 - 1.0f);
                float w2 = 1.0f - std::abs(2.0f * norm2 - 1.0f);

                processed = (s1 * w1 + s2 * w2) / std::max(0.001f, w1 + w2);

                float step = 1.0f - ratio;
                phase1 = std::fmod(phase1 + step + activeGrain, static_cast<float>(activeGrain));
                phase2 = std::fmod(phase2 + step + activeGrain, static_cast<float>(activeGrain));
            }

            if (chorusMix > 0.01f) {
                processed = applyRichChorus(processed, chorusMix);
            }

            if (drive > 0.01f) {
                float gainDrive = 1.0f + drive * 2.2f;
                processed = std::tanh(processed * gainDrive) / std::tanh(gainDrive);
            }

            lpState1 = lpState1 * 0.55f + delayBuf1[dPos1] * 0.45f;
            lpState2 = lpState2 * 0.55f + delayBuf2[dPos2] * 0.45f;

            delayBuf1[dPos1] = processed + lpState1 * 0.28f;
            delayBuf2[dPos2] = processed + lpState2 * 0.24f;
            dPos1 = (dPos1 + 1) % kDelay1;
            dPos2 = (dPos2 + 1) % kDelay2;

            float wet = (lpState1 + lpState2) * 0.5f;
            float finalSample = g_microphoneProcessor.processCompressor(processed * (1.0f - revMix) + wet * revMix) * g_vocal_gain.load(std::memory_order_relaxed);
            output[i] = g_microphoneProcessor.processLimiter(finalSample);
        }

        g_read_idx.store(rIdx, std::memory_order_release);
        return DataCallbackResult::Continue;
    }

private:
    float readInterpolated(float index) const {
        int i0 = static_cast<int>(index) % kMaxGrainSize;
        int i1 = (i0 + 1) % kMaxGrainSize;
        float frac = index - std::floor(index);
        return grainBuf[i0] * (1.0f - frac) + grainBuf[i1] * frac;
    }
};

static std::shared_ptr<AudioStream> g_inStream;
static std::shared_ptr<AudioStream> g_outStream;
static VocalInputCallback g_inCallback;
static VocalOutputCallback g_outCallback;

static int g_inputDevice = 0, g_outputDevice = 0;
static int g_inputPreset = 0;
static int g_captureOnly = 0;
static int g_outputStatus = 0;
static bool g_benchmark = false;
static std::atomic<bool> g_benchmarkActive{false};
static std::thread g_benchmarkThread;

static void runBenchmark() {
    using Clock = std::chrono::steady_clock;
    constexpr int frames = 192;
    std::array<float, frames> input{}, output{};
    std::array<float, 4800> signal{};
    for (int i = 0; i < 4800; ++i) {
        const float phase = 6.28318530718f * 220.0f * i / 48000.0f;
        signal[i] = 0.22f * std::sin(phase) + 0.07f * std::sin(2 * phase);
    }
    int pos = 0, blocks = 0, overruns = 0;
    double sumMs = 0, maxMs = 0;
    auto deadline = Clock::now();
    while (g_benchmarkActive.load()) {
        const auto begin = Clock::now();
        for (auto &sample : input) {
            sample = signal[pos];
            pos = (pos + 1) % signal.size();
        }
        g_inCallback.onAudioReady(nullptr, input.data(), frames);
        g_outCallback.onAudioReady(nullptr, output.data(), frames);
        const double ms = std::chrono::duration<double, std::milli>(Clock::now() - begin).count();
        sumMs += ms;
        maxMs = std::max(maxMs, ms);
        if (ms > 4.0) ++overruns;
        if (++blocks == 1250) {
            __android_log_print(ANDROID_LOG_INFO, "KaraoGoDSP", "benchmark avg=%.3fms max=%.3fms overruns=%d/%d budget=4ms", sumMs / blocks, maxMs, overruns, blocks);
            blocks = overruns = 0;
            sumMs = maxMs = 0;
        }
        deadline += std::chrono::milliseconds(4);
        if (deadline < Clock::now()) deadline = Clock::now();
        std::this_thread::sleep_until(deadline);
    }
}

extern "C" {
__attribute__((visibility("default"))) __attribute__((used))
void set_benchmark_mode(int enabled) { g_benchmark = enabled != 0; }

__attribute__((visibility("default"))) __attribute__((used))
void set_audio_devices(int input, int output) { g_inputDevice = input; g_outputDevice = output; }

__attribute__((visibility("default"))) __attribute__((used))
void set_capture_options(int preset, int captureOnly) { g_inputPreset = preset; g_captureOnly = captureOnly; }
__attribute__((visibility("default"))) __attribute__((used))
int get_input_callbacks() { return g_input_callbacks.load(); }
__attribute__((visibility("default"))) __attribute__((used))
int get_input_device_actual() { return g_inStream ? g_inStream->getDeviceId() : -1; }
__attribute__((visibility("default"))) __attribute__((used))
int get_output_device_actual() { return g_outStream ? g_outStream->getDeviceId() : -1; }
__attribute__((visibility("default"))) __attribute__((used))
int get_output_status() { return g_outputStatus; }

__attribute__((visibility("default"))) __attribute__((used))
void set_input_gain(float gain) {
    g_microphoneProcessor.setInputGain(gain);
}

__attribute__((visibility("default"))) __attribute__((used))
void set_mic_sensitivity(float sensitivity) {
    g_microphoneProcessor.setMicSensitivity(sensitivity);
}

__attribute__((visibility("default"))) __attribute__((used))
void set_noise_suppression_enabled(bool enabled) {
    g_microphoneProcessor.setNoiseSuppressionEnabled(enabled);
}

__attribute__((visibility("default"))) __attribute__((used))
void set_noise_suppression_strength(float strength) {
    g_microphoneProcessor.setNoiseSuppressionStrength(strength);
}

__attribute__((visibility("default"))) __attribute__((used))
void set_noise_gate_enabled(bool enabled) {
    g_microphoneProcessor.setNoiseGateEnabled(enabled);
}

__attribute__((visibility("default"))) __attribute__((used))
void set_noise_gate_threshold(float threshold) {
    g_microphoneProcessor.setNoiseGateThreshold(threshold);
}

__attribute__((visibility("default"))) __attribute__((used))
void set_compressor_enabled(bool enabled) {
    g_microphoneProcessor.setCompressorEnabled(enabled);
}

__attribute__((visibility("default"))) __attribute__((used))
void set_compressor_strength(float strength) {
    g_microphoneProcessor.setCompressorStrength(strength);
}

__attribute__((visibility("default"))) __attribute__((used))
void set_limiter_enabled(bool enabled) {
    g_microphoneProcessor.setLimiterEnabled(enabled);
}


__attribute__((visibility("default"))) __attribute__((used))
int start_audio_engine() {
    if (g_is_running.load()) return 0;

    g_microphoneProcessor.initialize();
    g_input_callbacks.store(0);
    g_current_rms.store(0.0f);
    g_current_midi.store(-1.0f);
    g_outputStatus = 0;

    g_write_idx.store(0);
    g_read_idx.store(0);

    if (g_benchmark) {
        std::fill_n(g_audio_ring, kAudioRingSize, 0.0f);
        g_benchmarkActive.store(true);
        g_is_running.store(true);
        try {
            g_benchmarkThread = std::thread(runBenchmark);
        } catch (...) {
            g_benchmarkActive.store(false);
            g_is_running.store(false);
            return -4;
        }
        return 0;
    }

    AudioStreamBuilder inBuilder;
    inBuilder.setDeviceId(g_inputDevice);
    inBuilder.setDirection(Direction::Input)
             ->setPerformanceMode(PerformanceMode::LowLatency)
             ->setSharingMode(SharingMode::Shared)
             ->setFormat(AudioFormat::Float)
             ->setChannelCount(ChannelCount::Mono)
             ->setSampleRate(48000)
             ->setInputPreset(g_inputPreset == 1 ? InputPreset::Generic : g_inputPreset == 2 ? InputPreset::VoiceRecognition : InputPreset::Unprocessed)
             ->setDataCallback(&g_inCallback);

    if (inBuilder.openStream(g_inStream) != Result::OK || !g_inStream) {
        return -1;
    }

    if (g_inStream->requestStart() != Result::OK) {
        g_inStream->close();
        g_inStream.reset();
        return -3;
    }
    g_is_running.store(true);
    if (g_captureOnly) return 0;

    AudioStreamBuilder outBuilder;
    outBuilder.setDeviceId(g_outputDevice);
    outBuilder.setDirection(Direction::Output)
              ->setUsage(Usage::Media)
              ->setContentType(ContentType::Music)
              ->setPerformanceMode(PerformanceMode::LowLatency)
              ->setSharingMode(SharingMode::Shared)
              ->setFormat(AudioFormat::Float)
              ->setChannelCount(ChannelCount::Mono)
              ->setSampleRate(48000)
              ->setDataCallback(&g_outCallback);

    if (outBuilder.openStream(g_outStream) != Result::OK || !g_outStream) {
        g_outStream.reset();
        g_outputStatus = -2;
        return 0;
    }
    if (g_outStream->requestStart() != Result::OK) {
        g_outStream->close();
        g_outStream.reset();
        g_outputStatus = -3;
        return 0;
    }
    g_outputStatus = 1;
    return 0;
}

__attribute__((visibility("default"))) __attribute__((used))
void stop_audio_engine() {
    if (!g_is_running.load()) return;
    g_benchmarkActive.store(false);
    if (g_benchmarkThread.joinable()) g_benchmarkThread.join();
    if (g_inStream) {
        g_inStream->stop();
        g_inStream->close();
        g_inStream.reset();
    }
    if (g_outStream) {
        g_outStream->stop();
        g_outStream->close();
        g_outStream.reset();
    }
    g_is_running.store(false);
    g_current_midi.store(-1.0f);
    g_current_rms.store(0.0f);
}

__attribute__((visibility("default"))) __attribute__((used))
float get_current_midi() {
    return g_benchmarkActive.load() ? -1.0f : g_current_midi.load(std::memory_order_relaxed);
}

__attribute__((visibility("default"))) __attribute__((used))
float get_current_rms() {
    return g_benchmarkActive.load() ? 0.0f : g_current_rms.load(std::memory_order_relaxed);
}

__attribute__((visibility("default"))) __attribute__((used))
void set_target_midi(float midi) {
    g_target_midi.store(midi, std::memory_order_relaxed);
}

__attribute__((visibility("default"))) __attribute__((used))
void set_monitor_enabled(bool enabled) {
    g_monitor_enabled.store(enabled, std::memory_order_relaxed);
}

__attribute__((visibility("default"))) __attribute__((used))
void set_autotune_enabled(bool enabled) {
    g_autotune_mode.store(enabled ? 1 : 0, std::memory_order_relaxed);
}

__attribute__((visibility("default"))) __attribute__((used))
void set_autotune_mode(int mode) {
    g_autotune_mode.store(std::clamp(mode, 0, 4), std::memory_order_relaxed);
}

__attribute__((visibility("default"))) __attribute__((used))
void set_custom_autotune_params(float strength, float speed, float drive, float reverb, int grainSize) {
    g_custom_strength.store(std::clamp(strength, 0.0f, 1.0f), std::memory_order_relaxed);
    g_custom_speed.store(std::clamp(speed, 0.05f, 0.95f), std::memory_order_relaxed);
    g_custom_drive.store(std::clamp(drive, 0.0f, 1.0f), std::memory_order_relaxed);
    g_custom_reverb.store(std::clamp(reverb, 0.0f, 0.60f), std::memory_order_relaxed);
    g_custom_grain.store(std::clamp(grainSize, 640, 2048), std::memory_order_relaxed);
}

__attribute__((visibility("default"))) __attribute__((used))
void set_vocal_gain(float gain) {
    g_vocal_gain.store(std::clamp(gain, 0.0f, 3.0f), std::memory_order_relaxed);
}

}