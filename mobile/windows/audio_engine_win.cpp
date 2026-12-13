#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <mmsystem.h>
#include <cmath>
#include <vector>
#include <atomic>
#include <algorithm>
#include <cstring>
#include "microphone_processor.h"

static MicrophoneProcessor g_microphoneProcessor;

#pragma comment(lib, "winmm.lib")

static std::atomic<float> g_current_midi{-1.0f};
static std::atomic<float> g_current_rms{0.0f};
static std::atomic<float> g_target_midi{-1.0f};
static std::atomic<bool> g_is_running{false};
static std::atomic<bool> g_monitor_enabled{true};

static std::atomic<int> g_autotune_mode{1};
static std::atomic<float> g_vocal_gain{1.45f};
static std::atomic<float> g_pitch_ratio{1.0f};

static std::atomic<float> g_custom_strength{0.80f};
static std::atomic<float> g_custom_speed{0.40f};
static std::atomic<float> g_custom_drive{0.20f};
static std::atomic<float> g_custom_reverb{0.18f};
static std::atomic<int> g_custom_grain{1200};

static constexpr int kSampleRate = 48000;
static constexpr int kWindowSize = 1024;
static constexpr int kBufferFrames = 512;
static constexpr int kNumBuffers = 4;
static constexpr int kAudioRingSize = 16384;

static float g_audio_ring[kAudioRingSize];
static std::atomic<int> g_write_idx{0};
static std::atomic<int> g_read_idx{0};

static HWAVEIN g_hWaveIn = nullptr;
static HWAVEOUT g_hWaveOut = nullptr;
static WAVEHDR g_inHdrs[kNumBuffers];
static WAVEHDR g_outHdrs[kNumBuffers];
static short g_inBuffers[kNumBuffers][kBufferFrames];
static short g_outBuffers[kNumBuffers][kBufferFrames];

static std::vector<float> g_analysisBuffer(kWindowSize, 0.0f);
static int g_analysisPos = 0;

static constexpr int kDelay1 = 4080;
static constexpr int kDelay2 = 6000;
static constexpr int kMaxGrainSize = 2048;
static std::vector<float> g_delayBuf1(kDelay1, 0.0f);
static std::vector<float> g_delayBuf2(kDelay2, 0.0f);
static std::vector<float> g_grainBuf(kMaxGrainSize, 0.0f);
static int g_dPos1 = 0;
static int g_dPos2 = 0;
static float g_lpState1 = 0.0f;
static float g_lpState2 = 0.0f;
static float g_lastSample = 0.0f;
static int g_grainWrite = 0;
static float g_phase1 = 0.0f;
static float g_phase2 = 768.0f;

static float detectPitchYIN(const float *buffer, int size, int sampleRate) {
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

static void processInputBlock(const short *pcm, int numFrames) {
    float sumSq = 0.0f;
    int wIdx = g_write_idx.load(std::memory_order_relaxed);

    for (int i = 0; i < numFrames; ++i) {
        float sample = g_microphoneProcessor.applyInputGain(static_cast<float>(pcm[i]) / 32768.0f);
        sumSq += sample * sample;

        g_audio_ring[wIdx] = g_microphoneProcessor.processInput(sample);
        wIdx = (wIdx + 1) % kAudioRingSize;

        g_analysisBuffer[g_analysisPos] = sample;
        g_analysisPos = (g_analysisPos + 1) % kWindowSize;
    }
    g_write_idx.store(wIdx, std::memory_order_release);

    float rms = std::sqrt(sumSq / std::max(1, numFrames));
    g_current_rms.store(rms, std::memory_order_relaxed);

    if (rms < g_microphoneProcessor.getDetectionThreshold()) {
        g_current_midi.store(-1.0f, std::memory_order_relaxed);
        float cur = g_pitch_ratio.load(std::memory_order_relaxed);
        g_pitch_ratio.store(cur * 0.85f + 0.15f, std::memory_order_relaxed);
        return;
    }

    std::vector<float> frame(kWindowSize);
    for (int i = 0; i < kWindowSize; ++i) {
        frame[i] = g_analysisBuffer[(g_analysisPos + i) % kWindowSize];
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
}

static inline float readInterpolated(float index) {
    int i0 = static_cast<int>(index) % kMaxGrainSize;
    int i1 = (i0 + 1) % kMaxGrainSize;
    float frac = index - std::floor(index);
    return g_grainBuf[i0] * (1.0f - frac) + g_grainBuf[i1] * frac;
}

static void renderOutputBlock(short *pcmOut, int numFrames) {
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
        float rawSample = g_lastSample;
        if (rIdx != wIdx) {
            rawSample = g_audio_ring[rIdx];
            rIdx = (rIdx + 1) % kAudioRingSize;
            g_lastSample = rawSample;
        } else {
            g_lastSample *= 0.95f;
            rawSample = g_lastSample;
        }

        if (!monitor) {
            pcmOut[i] = 0;
            continue;
        }

        g_grainBuf[g_grainWrite] = rawSample;
        g_grainWrite = (g_grainWrite + 1) % kMaxGrainSize;

        float pitched = rawSample;
        if (mode > 0 && std::abs(ratio - 1.0f) > 0.005f) {
            float idx1 = std::fmod(static_cast<float>(g_grainWrite) - g_phase1 + kMaxGrainSize * 2, static_cast<float>(kMaxGrainSize));
            float idx2 = std::fmod(static_cast<float>(g_grainWrite) - g_phase2 + kMaxGrainSize * 2, static_cast<float>(kMaxGrainSize));

            float s1 = readInterpolated(idx1);
            float s2 = readInterpolated(idx2);

            float norm1 = std::fmod(g_phase1, static_cast<float>(activeGrain)) / static_cast<float>(activeGrain);
            float norm2 = std::fmod(g_phase2, static_cast<float>(activeGrain)) / static_cast<float>(activeGrain);
            float w1 = 1.0f - std::abs(2.0f * norm1 - 1.0f);
            float w2 = 1.0f - std::abs(2.0f * norm2 - 1.0f);

            pitched = (s1 * w1 + s2 * w2) / std::max(0.001f, w1 + w2);

            float step = 1.0f - ratio;
            g_phase1 = std::fmod(g_phase1 + step + activeGrain, static_cast<float>(activeGrain));
            g_phase2 = std::fmod(g_phase2 + step + activeGrain, static_cast<float>(activeGrain));
        }

        if (drive > 0.01f) {
            float gainDrive = 1.0f + drive * 2.2f;
            pitched = std::tanh(pitched * gainDrive) / std::tanh(gainDrive);
        }

        g_lpState1 = g_lpState1 * 0.55f + g_delayBuf1[g_dPos1] * 0.45f;
        g_lpState2 = g_lpState2 * 0.55f + g_delayBuf2[g_dPos2] * 0.45f;

        g_delayBuf1[g_dPos1] = pitched + g_lpState1 * 0.28f;
        g_delayBuf2[g_dPos2] = pitched + g_lpState2 * 0.24f;
        g_dPos1 = (g_dPos1 + 1) % kDelay1;
        g_dPos2 = (g_dPos2 + 1) % kDelay2;

        float wet = (g_lpState1 + g_lpState2) * 0.5f;
        float finalSample = g_microphoneProcessor.processCompressor(pitched * (1.0f - revMix) + wet * revMix) * g_vocal_gain.load(std::memory_order_relaxed);
        finalSample = g_microphoneProcessor.processLimiter(finalSample);
        pcmOut[i] = static_cast<short>(finalSample * 32767.0f);
    }

    g_read_idx.store(rIdx, std::memory_order_release);
}

static void CALLBACK waveInProc(HWAVEIN hwi, UINT uMsg, DWORD_PTR, DWORD_PTR dwParam1, DWORD_PTR) {
    if (uMsg == WIM_DATA && g_is_running.load(std::memory_order_acquire)) {
        WAVEHDR *hdr = reinterpret_cast<WAVEHDR *>(dwParam1);
        int frames = static_cast<int>(hdr->dwBytesRecorded / sizeof(short));
        if (frames > 0) {
            processInputBlock(reinterpret_cast<const short *>(hdr->lpData), frames);
        }
        if (g_is_running.load(std::memory_order_acquire)) {
            waveInAddBuffer(hwi, hdr, sizeof(WAVEHDR));
        }
    }
}

static void CALLBACK waveOutProc(HWAVEOUT hwo, UINT uMsg, DWORD_PTR, DWORD_PTR dwParam1, DWORD_PTR) {
    if (uMsg == WOM_DONE && g_is_running.load(std::memory_order_acquire)) {
        WAVEHDR *hdr = reinterpret_cast<WAVEHDR *>(dwParam1);
        renderOutputBlock(reinterpret_cast<short *>(hdr->lpData), kBufferFrames);
        hdr->dwBufferLength = kBufferFrames * sizeof(short);
        if (g_is_running.load(std::memory_order_acquire)) {
            waveOutWrite(hwo, hdr, sizeof(WAVEHDR));
        }
    }
}

static int g_inputDevice = -1, g_outputDevice = -1;
extern "C" {
__declspec(dllexport) void set_audio_devices(int input, int output) { g_inputDevice = input; g_outputDevice = output; }
__declspec(dllexport) int audio_device_count(int input) { return input ? waveInGetNumDevs() : waveOutGetNumDevs(); }
__declspec(dllexport) const char* audio_device_name(int input, int id) {
    static char name[256];
    name[0] = 0;
    if (input) {
        WAVEINCAPSW caps{};
        if (waveInGetDevCapsW(id, &caps, sizeof(caps)) == MMSYSERR_NOERROR)
            WideCharToMultiByte(CP_UTF8, 0, caps.szPname, -1, name, sizeof(name), nullptr, nullptr);
    } else {
        WAVEOUTCAPSW caps{};
        if (waveOutGetDevCapsW(id, &caps, sizeof(caps)) == MMSYSERR_NOERROR)
            WideCharToMultiByte(CP_UTF8, 0, caps.szPname, -1, name, sizeof(name), nullptr, nullptr);
    }
    return name;
}


__declspec(dllexport) int start_audio_engine() {
    if (g_is_running.load()) return 0;

    g_microphoneProcessor.initialize();

    g_write_idx.store(0);
    g_read_idx.store(0);
    std::fill(g_analysisBuffer.begin(), g_analysisBuffer.end(), 0.0f);
    std::fill(g_delayBuf1.begin(), g_delayBuf1.end(), 0.0f);
    std::fill(g_delayBuf2.begin(), g_delayBuf2.end(), 0.0f);
    std::fill(g_grainBuf.begin(), g_grainBuf.end(), 0.0f);

    WAVEFORMATEX wfx{};
    wfx.wFormatTag = WAVE_FORMAT_PCM;
    wfx.nChannels = 1;
    wfx.nSamplesPerSec = kSampleRate;
    wfx.wBitsPerSample = 16;
    wfx.nBlockAlign = (wfx.nChannels * wfx.wBitsPerSample) / 8;
    wfx.nAvgBytesPerSec = wfx.nSamplesPerSec * wfx.nBlockAlign;

    if (waveInOpen(&g_hWaveIn, g_inputDevice < 0 ? WAVE_MAPPER : static_cast<UINT>(g_inputDevice), &wfx, reinterpret_cast<DWORD_PTR>(waveInProc), 0, CALLBACK_FUNCTION) != MMSYSERR_NOERROR) {
        return -1;
    }

    if (waveOutOpen(&g_hWaveOut, g_outputDevice < 0 ? WAVE_MAPPER : static_cast<UINT>(g_outputDevice), &wfx, reinterpret_cast<DWORD_PTR>(waveOutProc), 0, CALLBACK_FUNCTION) != MMSYSERR_NOERROR) {
        waveInClose(g_hWaveIn);
        g_hWaveIn = nullptr;
        return -2;
    }

    g_is_running.store(true);

    for (int i = 0; i < kNumBuffers; ++i) {
        std::memset(&g_inHdrs[i], 0, sizeof(WAVEHDR));
        g_inHdrs[i].lpData = reinterpret_cast<LPSTR>(g_inBuffers[i]);
        g_inHdrs[i].dwBufferLength = kBufferFrames * sizeof(short);
        waveInPrepareHeader(g_hWaveIn, &g_inHdrs[i], sizeof(WAVEHDR));
        waveInAddBuffer(g_hWaveIn, &g_inHdrs[i], sizeof(WAVEHDR));

        std::memset(&g_outHdrs[i], 0, sizeof(WAVEHDR));
        std::memset(g_outBuffers[i], 0, sizeof(g_outBuffers[i]));
        g_outHdrs[i].lpData = reinterpret_cast<LPSTR>(g_outBuffers[i]);
        g_outHdrs[i].dwBufferLength = kBufferFrames * sizeof(short);
        waveOutPrepareHeader(g_hWaveOut, &g_outHdrs[i], sizeof(WAVEHDR));
        waveOutWrite(g_hWaveOut, &g_outHdrs[i], sizeof(WAVEHDR));
    }

    waveInStart(g_hWaveIn);
    return 0;
}

__declspec(dllexport) void stop_audio_engine() {
    if (!g_is_running.load()) return;
    g_is_running.store(false);

    if (g_hWaveIn) {
        waveInStop(g_hWaveIn);
        waveInReset(g_hWaveIn);
        for (int i = 0; i < kNumBuffers; ++i) {
            waveInUnprepareHeader(g_hWaveIn, &g_inHdrs[i], sizeof(WAVEHDR));
        }
        waveInClose(g_hWaveIn);
        g_hWaveIn = nullptr;
    }

    if (g_hWaveOut) {
        waveOutReset(g_hWaveOut);
        for (int i = 0; i < kNumBuffers; ++i) {
            waveOutUnprepareHeader(g_hWaveOut, &g_outHdrs[i], sizeof(WAVEHDR));
        }
        waveOutClose(g_hWaveOut);
        g_hWaveOut = nullptr;
    }

    g_current_midi.store(-1.0f);
    g_current_rms.store(0.0f);
}

__declspec(dllexport) void set_noise_suppression_enabled(bool enabled) {
    g_microphoneProcessor.setNoiseSuppressionEnabled(enabled);
}

__declspec(dllexport) void set_noise_suppression_strength(float strength) {
    g_microphoneProcessor.setNoiseSuppressionStrength(strength);
}

__declspec(dllexport) void set_input_gain(float gain) {
    g_microphoneProcessor.setInputGain(gain);
}

__declspec(dllexport) void set_mic_sensitivity(float sensitivity) {
    g_microphoneProcessor.setMicSensitivity(sensitivity);
}

__declspec(dllexport) void set_noise_gate_enabled(bool enabled) {
    g_microphoneProcessor.setNoiseGateEnabled(enabled);
}

__declspec(dllexport) void set_noise_gate_threshold(float threshold) {
    g_microphoneProcessor.setNoiseGateThreshold(threshold);
}

__declspec(dllexport) void set_compressor_enabled(bool enabled) {
    g_microphoneProcessor.setCompressorEnabled(enabled);
}

__declspec(dllexport) void set_compressor_strength(float strength) {
    g_microphoneProcessor.setCompressorStrength(strength);
}

__declspec(dllexport) void set_limiter_enabled(bool enabled) {
    g_microphoneProcessor.setLimiterEnabled(enabled);
}

__declspec(dllexport) float get_current_midi() {
    return g_current_midi.load(std::memory_order_relaxed);
}

__declspec(dllexport) float get_current_rms() {
    return g_current_rms.load(std::memory_order_relaxed);
}

__declspec(dllexport) void set_target_midi(float midi) {
    g_target_midi.store(midi, std::memory_order_relaxed);
}

__declspec(dllexport) void set_monitor_enabled(bool enabled) {
    g_monitor_enabled.store(enabled, std::memory_order_relaxed);
}

__declspec(dllexport) void set_autotune_enabled(bool enabled) {
    g_autotune_mode.store(enabled ? 1 : 0, std::memory_order_relaxed);
}

__declspec(dllexport) void set_autotune_mode(int mode) {
    g_autotune_mode.store(std::clamp(mode, 0, 3), std::memory_order_relaxed);
}

__declspec(dllexport) void set_custom_autotune_params(float strength, float speed, float drive, float reverb, int grainSize) {
    g_custom_strength.store(std::clamp(strength, 0.0f, 1.0f), std::memory_order_relaxed);
    g_custom_speed.store(std::clamp(speed, 0.05f, 0.95f), std::memory_order_relaxed);
    g_custom_drive.store(std::clamp(drive, 0.0f, 1.0f), std::memory_order_relaxed);
    g_custom_reverb.store(std::clamp(reverb, 0.0f, 0.60f), std::memory_order_relaxed);
    g_custom_grain.store(std::clamp(grainSize, 640, 2048), std::memory_order_relaxed);
}

__declspec(dllexport) void set_vocal_gain(float gain) {
    g_vocal_gain.store(std::clamp(gain, 0.0f, 3.0f), std::memory_order_relaxed);
}

}
