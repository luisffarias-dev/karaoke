#ifndef KARAOGO_MICROPHONE_PROCESSOR_H
#define KARAOGO_MICROPHONE_PROCESSOR_H

#include <algorithm>
#include <atomic>
#include <cmath>
#include "noise_suppressor.h"

class MicrophoneProcessor {
public:
    static constexpr float SAMPLE_RATE = 48000.0f;

    bool initialize() {
        gateEnvelope_ = 0.0f;
        gateGain_ = 1.0f;
        compressorEnvelope_ = 0.0f;
        compressorGain_ = 1.0f;
        limiterGain_ = 1.0f;

        return noiseSuppressor_.initialize();
    }

    void setInputGain(float value) {
        inputGain_.store(
            std::clamp(value, 0.0f, 3.0f)
        );
    }

    void setMicSensitivity(float value) {
        sensitivity_.store(
            std::clamp(value, 0.0f, 1.0f)
        );
    }

    float getDetectionThreshold() const {
        return 0.04f * std::pow(
            0.0625f,
            sensitivity_.load()
        );
    }

    void setNoiseSuppressionEnabled(bool enabled) {
        noiseSuppressor_.setEnabled(enabled);
    }

    void setNoiseSuppressionStrength(float value) {
        noiseSuppressor_.setStrength(value);
    }

    void setNoiseGateEnabled(bool enabled) {
        gateEnabled_.store(enabled);
    }

    void setNoiseGateThreshold(float value) {
        gateThreshold_.store(
            std::clamp(value, 0.001f, 0.05f)
        );
    }

    void setCompressorEnabled(bool enabled) {
        compressorEnabled_.store(enabled);
    }

    void setCompressorStrength(float value) {
        compressorStrength_.store(
            std::clamp(value, 0.0f, 1.0f)
        );
    }

    void setLimiterEnabled(bool enabled) {
        limiterEnabled_.store(enabled);
    }

    float applyInputGain(float sample) const {
        if (!std::isfinite(sample)) {
            return 0.0f;
        }

        return std::clamp(
            sample * inputGain_.load(),
            -1.0f,
            1.0f
        );
    }

    float processInput(float sample) {
        sample = noiseSuppressor_.process(sample);

        const float level = std::abs(sample);

        gateEnvelope_ = smooth(
            gateEnvelope_,
            level,
            level > gateEnvelope_
                ? gateAttack_
                : gateRelease_
        );

        float targetGain = 1.0f;

        if (gateEnabled_.load()) {
            const float threshold = gateThreshold_.load();

            const float normalized = std::clamp(
                gateEnvelope_ / threshold,
                0.0f,
                1.0f
            );

            targetGain = 0.08f +
                0.92f * normalized * normalized;
        }

        gateGain_ = smooth(
            gateGain_,
            targetGain,
            targetGain > gateGain_
                ? gateAttack_
                : gateRelease_
        );

        return sample * gateGain_;
    }

    float processCompressor(float sample) {
        if (!std::isfinite(sample)) {
            return 0.0f;
        }

        const float level = std::abs(sample);

        compressorEnvelope_ = smooth(
            compressorEnvelope_,
            level,
            level > compressorEnvelope_
                ? compressorAttack_
                : compressorRelease_
        );

        float targetGain = 1.0f;

        if (compressorEnabled_.load()) {
            const float strength =
                compressorStrength_.load();

            const float threshold =
                0.2511886f - 0.1252961f * strength;

            const float ratio =
                1.0f + 4.0f * strength;

            if (compressorEnvelope_ > threshold) {
                const float over =
                    compressorEnvelope_ / threshold;

                targetGain = std::pow(
                    over,
                    (1.0f / ratio) - 1.0f
                );
            }
        }

        compressorGain_ = smooth(
            compressorGain_,
            targetGain,
            targetGain < compressorGain_
                ? compressorAttack_
                : compressorRelease_
        );

        return sample * compressorGain_;
    }

    float processLimiter(float sample) {
        if (!std::isfinite(sample)) {
            return 0.0f;
        }

        if (!limiterEnabled_.load()) {
            limiterGain_ = 1.0f;

            return std::clamp(
                sample,
                -0.95f,
                0.95f
            );
        }

        constexpr float ceiling = 0.8912509f;

        const float peak = std::abs(sample);

        const float targetGain =
            peak > ceiling
                ? ceiling / peak
                : 1.0f;

        if (targetGain < limiterGain_) {
            limiterGain_ = targetGain;
        } else {
            limiterGain_ = smooth(
                limiterGain_,
                targetGain,
                limiterRelease_
            );
        }

        return std::clamp(
            sample * limiterGain_,
            -ceiling,
            ceiling
        );
    }

private:
    static float coefficient(float milliseconds) {
        return std::exp(
            -1.0f /
            (SAMPLE_RATE * milliseconds * 0.001f)
        );
    }

    static float smooth(
        float current,
        float target,
        float coefficient
    ) {
        return coefficient * current +
            (1.0f - coefficient) * target;
    }

    NoiseSuppressor noiseSuppressor_;

    std::atomic<float> inputGain_{1.0f};
    std::atomic<float> sensitivity_{0.5f};

    std::atomic<bool> gateEnabled_{true};
    std::atomic<float> gateThreshold_{0.008f};

    std::atomic<bool> compressorEnabled_{true};
    std::atomic<float> compressorStrength_{0.5f};

    std::atomic<bool> limiterEnabled_{true};

    float gateEnvelope_ = 0.0f;
    float gateGain_ = 1.0f;

    float compressorEnvelope_ = 0.0f;
    float compressorGain_ = 1.0f;

    float limiterGain_ = 1.0f;

    const float gateAttack_ = coefficient(3.0f);
    const float gateRelease_ = coefficient(180.0f);

    const float compressorAttack_ = coefficient(15.0f);
    const float compressorRelease_ = coefficient(150.0f);

    const float limiterRelease_ = coefficient(80.0f);
};

#endif

