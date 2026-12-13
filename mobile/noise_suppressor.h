#ifndef KARAOGO_NOISE_SUPPRESSOR_H
#define KARAOGO_NOISE_SUPPRESSOR_H

#include <array>
#include <atomic>
#include <algorithm>
#include <cmath>
extern "C" {
#include <rnnoise.h>
}

class NoiseSuppressor {
public:
    static constexpr int FRAME_SIZE = 480;

    NoiseSuppressor() = default;

    NoiseSuppressor(const NoiseSuppressor&) = delete;
    NoiseSuppressor& operator=(const NoiseSuppressor&) = delete;

    ~NoiseSuppressor() {
        shutdown();
    }

    bool initialize() {
        shutdown();

        state_ = rnnoise_create();

        input_.fill(0.0f);
        output_.fill(0.0f);
        dryDelay_.fill(0.0f);

        position_ = 0;
        dryPosition_ = 0;

        return state_ != nullptr;
    }

    void shutdown() {
        if (state_ != nullptr) {
            rnnoise_destroy(state_);
            state_ = nullptr;
        }

        position_ = 0;
        dryPosition_ = 0;
    }

    void setEnabled(bool enabled) {
        enabled_.store(enabled, std::memory_order_relaxed);
    }

    bool isEnabled() const {
        return enabled_.load(std::memory_order_relaxed);
    }

    void setStrength(float strength) {
        strength_.store(
            std::clamp(strength, 0.0f, 1.0f),
            std::memory_order_relaxed
        );
    }

    float getStrength() const {
        return strength_.load(std::memory_order_relaxed);
    }

    float process(float sample) {
        if (state_ == nullptr) {
            return sample;
        }

        if (!std::isfinite(sample)) {
            sample = 0.0f;
        }

        sample = std::clamp(sample, -1.0f, 1.0f);

        const float dry = dryDelay_[dryPosition_];

        dryDelay_[dryPosition_] = sample;

        dryPosition_ =
            (dryPosition_ + 1) % dryDelay_.size();

        const float wet = std::clamp(
            output_[position_] / 32768.0f,
            -1.0f,
            1.0f
        );

        input_[position_] = sample * 32768.0f;

        ++position_;

        if (position_ >= FRAME_SIZE) {
            rnnoise_process_frame(
                state_,
                output_.data(),
                input_.data()
            );

            position_ = 0;
        }

        if (!isEnabled()) {
            return dry;
        }

        const float strength = getStrength();

        return std::clamp(
            dry + (wet - dry) * strength,
            -1.0f,
            1.0f
        );
    }

private:
    DenoiseState* state_ = nullptr;

    std::array<float, FRAME_SIZE> input_{};
    std::array<float, FRAME_SIZE> output_{};
    std::array<float, FRAME_SIZE * 2> dryDelay_{};

    int position_ = 0;
    int dryPosition_ = 0;

    std::atomic<bool> enabled_{true};
    std::atomic<float> strength_{0.90f};
};

#endif

