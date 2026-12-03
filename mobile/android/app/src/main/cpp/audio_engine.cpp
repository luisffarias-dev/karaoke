#include <oboe/Oboe.h>
#include <cmath>
#include <vector>
#include <atomic>
#include <algorithm>

using namespace oboe;

static std::atomic<float> g_current_midi{-1.0f};
static std::atomic<float> g_current_rms{0.0f};
static std::atomic<float> g_target_midi{-1.0f};
static std::atomic<bool> g_is_running{false};
static std::atomic<bool> g_monitor_enabled{true};

// 0 = Normal, 1 = Mediano, 2 = Alto, 3 = Custom
static std::atomic<int> g_autotune_mode{1};
static std::atomic<float> g_vocal_gain{1.45f};
static std::atomic<float> g_pitch_ratio{1.0f};

// Parametros do Modo Custom (3)
static std::atomic<float> g_custom_strength{0.80f}; // 0.0 .. 1.0
static std::atomic<float> g_custom_speed{0.40f};    // 0.05 .. 0.95
static std::atomic<float> g_custom_drive{0.20f};    // 0.0 .. 1.0
static std::atomic<float> g_custom_reverb{0.18f};   // 0.0 .. 0.60
static std::atomic<int> g_custom_grain{1200};       // 640 .. 2048

static constexpr int kAudioRingSize = 16384;
static float g_audio_ring[kAudioRingSize];
static std::atomic<int> g_write_idx{0};
static std::atomic<int> g_read_idx{0};

class VocalInputCallback : public AudioStreamDataCallback {
public:
    static constexpr int kWindowSize = 1024;
    static constexpr int kSampleRate = 48000;
    std::vector<float> analysisBuffer;
    int analysisPos = 0;

    VocalInputCallback() : analysisBuffer(kWindowSize, 0.0f) {}

    DataCallbackResult onAudioReady(AudioStream *stream, void *audioData, int32_t numFrames) override {
        const float *input = static_cast<const float *>(audioData);

        float sumSq = 0.0f;
        int wIdx = g_write_idx.load(std::memory_order_relaxed);

        for (int i = 0; i < numFrames; ++i) {
            float sample = input[i];
            sumSq += sample * sample;

            g_audio_ring[wIdx] = sample;
            wIdx = (wIdx + 1) % kAudioRingSize;

            analysisBuffer[analysisPos] = sample;
            analysisPos = (analysisPos + 1) % kWindowSize;
        }
        g_write_idx.store(wIdx, std::memory_order_release);

        float rms = std::sqrt(sumSq / std::max(1, numFrames));
        g_current_rms.store(rms, std::memory_order_relaxed);

        if (rms < 0.010f) {
            g_current_midi.store(-1.0f, std::memory_order_relaxed);
            float cur = g_pitch_ratio.load(std::memory_order_relaxed);
            g_pitch_ratio.store(cur * 0.85f + 0.15f, std::memory_order_relaxed);
            return DataCallbackResult::Continue;
        }

        std::vector<float> frame(kWindowSize);
        for (int i = 0; i < kWindowSize; ++i) {
            frame[i] = analysisBuffer[(analysisPos + i) % kWindowSize];
        }

        float freq = detectPitchYIN(frame.data(), kWindowSize, kSampleRate);
        int mode = g_autotune_mode.load(std::memory_order_relaxed);

        if (freq > 70.0f && freq < 1100.0f) {
            float midi = 69.0f + 12.0f * std::log2(freq / 440.0f);
            g_current_midi.store(midi, std::memory_order_relaxed);

            float target = g_target_midi.load(std::memory_order_relaxed);
            if (target <= 0.0f && (mode == 2 || (mode == 3 && g_custom_strength.load(std::memory_order_relaxed) > 0.75f))) {
                target = std::round(midi);
            }

            if (target > 0.0f && mode > 0) {
                float semitoneDiff = target - midi;
                while (semitoneDiff > 6.0f) semitoneDiff -= 12.0f;
                while (semitoneDiff < -6.0f) semitoneDiff += 12.0f;

                float maxRange = 3.0f;
                float strength = 0.65f;
                float snapAlpha = 0.22f;

                if (mode == 2) {
                    maxRange = 5.0f;
                    strength = 1.00f;
                    snapAlpha = 0.65f;
                } else if (mode == 3) {
                    maxRange = 5.0f;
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
            if (mode == 0) {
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
    static constexpr int kDelay1 = 4080;
    static constexpr int kDelay2 = 6000;
    std::vector<float> delayBuf1;
    std::vector<float> delayBuf2;
    int dPos1 = 0;
    int dPos2 = 0;
    float lpState1 = 0.0f;
    float lpState2 = 0.0f;
    float lastSample = 0.0f;

    static constexpr int kMaxGrainSize = 2048;
    std::vector<float> grainBuf;
    int grainWrite = 0;
    float phase1 = 0.0f;
    float phase2 = 768.0f;

    VocalOutputCallback()
        : delayBuf1(kDelay1, 0.0f),
          delayBuf2(kDelay2, 0.0f),
          grainBuf(kMaxGrainSize, 0.0f) {}

    DataCallbackResult onAudioReady(AudioStream *stream, void *audioData, int32_t numFrames) override {
        float *output = static_cast<float *>(audioData);
        bool monitor = g_monitor_enabled.load(std::memory_order_relaxed);
        int mode = g_autotune_mode.load(std::memory_order_relaxed);
        float ratio = (mode > 0) ? g_pitch_ratio.load(std::memory_order_relaxed) : 1.0f;

        float revMix = 0.08f;
        int activeGrain = 1536;
        float drive = 0.0f;

        if (mode == 1) {
            revMix = 0.16f;
            activeGrain = 1536;
            drive = 0.0f;
        } else if (mode == 2) {
            revMix = 0.24f;
            activeGrain = 896;
            drive = 0.45f;
        } else if (mode == 3) {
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

            if (!monitor) {
                output[i] = 0.0f;
                continue;
            }

            grainBuf[grainWrite] = rawSample;
            grainWrite = (grainWrite + 1) % kMaxGrainSize;

            float pitched = rawSample;
            if (mode > 0 && std::abs(ratio - 1.0f) > 0.005f) {
                float idx1 = std::fmod(static_cast<float>(grainWrite) - phase1 + kMaxGrainSize * 2, static_cast<float>(kMaxGrainSize));
                float idx2 = std::fmod(static_cast<float>(grainWrite) - phase2 + kMaxGrainSize * 2, static_cast<float>(kMaxGrainSize));

                float s1 = readInterpolated(idx1);
                float s2 = readInterpolated(idx2);

                float norm1 = std::fmod(phase1, static_cast<float>(activeGrain)) / static_cast<float>(activeGrain);
                float norm2 = std::fmod(phase2, static_cast<float>(activeGrain)) / static_cast<float>(activeGrain);
                float w1 = 1.0f - std::abs(2.0f * norm1 - 1.0f);
                float w2 = 1.0f - std::abs(2.0f * norm2 - 1.0f);

                pitched = (s1 * w1 + s2 * w2) / std::max(0.001f, w1 + w2);

                float step = 1.0f - ratio;
                phase1 = std::fmod(phase1 + step + activeGrain, static_cast<float>(activeGrain));
                phase2 = std::fmod(phase2 + step + activeGrain, static_cast<float>(activeGrain));
            }

            // Saturacao harmonica / distorcao configuravel (Modo 2 ou Modo 3 Custom)
            if (drive > 0.01f) {
                float gainDrive = 1.0f + drive * 2.2f;
                pitched = std::tanh(pitched * gainDrive) / std::tanh(gainDrive);
            }

            lpState1 = lpState1 * 0.55f + delayBuf1[dPos1] * 0.45f;
            lpState2 = lpState2 * 0.55f + delayBuf2[dPos2] * 0.45f;

            delayBuf1[dPos1] = pitched + lpState1 * 0.28f;
            delayBuf2[dPos2] = pitched + lpState2 * 0.24f;
            dPos1 = (dPos1 + 1) % kDelay1;
            dPos2 = (dPos2 + 1) % kDelay2;

            float wet = (lpState1 + lpState2) * 0.5f;
            float finalSample = (pitched * (1.0f - revMix) + wet * revMix) * g_vocal_gain.load(std::memory_order_relaxed);
            output[i] = std::clamp(finalSample, -0.95f, 0.95f);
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

extern "C" {

__attribute__((visibility("default"))) __attribute__((used))
int start_audio_engine() {
    if (g_is_running.load()) return 0;

    g_write_idx.store(0);
    g_read_idx.store(0);

    AudioStreamBuilder inBuilder;
    inBuilder.setDirection(Direction::Input)
             ->setPerformanceMode(PerformanceMode::LowLatency)
             ->setSharingMode(SharingMode::Shared)
             ->setFormat(AudioFormat::Float)
             ->setChannelCount(ChannelCount::Mono)
             ->setSampleRate(48000)
             ->setInputPreset(InputPreset::Unprocessed)
             ->setDataCallback(&g_inCallback);

    if (inBuilder.openStream(g_inStream) != Result::OK || !g_inStream) {
        return -1;
    }

    AudioStreamBuilder outBuilder;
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
        g_inStream->close();
        g_inStream.reset();
        return -2;
    }

    if (g_inStream->requestStart() != Result::OK || g_outStream->requestStart() != Result::OK) {
        g_inStream->close();
        g_outStream->close();
        g_inStream.reset();
        g_outStream.reset();
        return -3;
    }

    g_is_running.store(true);
    return 0;
}

__attribute__((visibility("default"))) __attribute__((used))
void stop_audio_engine() {
    if (!g_is_running.load()) return;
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
    return g_current_midi.load(std::memory_order_relaxed);
}

__attribute__((visibility("default"))) __attribute__((used))
float get_current_rms() {
    return g_current_rms.load(std::memory_order_relaxed);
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
    g_autotune_mode.store(std::clamp(mode, 0, 3), std::memory_order_relaxed);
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
