import json
import warnings
from pathlib import Path

import librosa
import numpy as np
from numpy.lib.stride_tricks import sliding_window_view


def _median_filter_1d(arr: np.ndarray, kernel: int = 5) -> np.ndarray:
    pad = kernel // 2
    padded = np.pad(arr, pad, mode="edge")
    windows = sliding_window_view(padded, kernel)[:len(arr)]

    with warnings.catch_warnings():
        warnings.filterwarnings(
            "ignore",
            message="All-NaN slice encountered",
            category=RuntimeWarning,
        )
        return np.nanmedian(windows, axis=1).astype(
            arr.dtype, copy=False
        )


def extract_melody(vocals_path: Path, output_dir: Path) -> Path:
    y, sr = librosa.load(
        str(vocals_path),
        sr=22050,
        mono=True,
    )

    hop_length = 512

    f0, voiced_flag, voiced_probs = librosa.pyin(
        y,
        fmin=librosa.note_to_hz("C2"),
        fmax=librosa.note_to_hz("C6"),
        sr=sr,
        hop_length=hop_length,
    )

    times = librosa.times_like(
        f0,
        sr=sr,
        hop_length=hop_length,
    )

    midi_raw = np.where(
        (voiced_flag) & (~np.isnan(f0)) & (voiced_probs > 0.25),
        librosa.hz_to_midi(f0),
        np.nan,
    )

    midi_smooth = _median_filter_1d(midi_raw, kernel=5)

    notes = []
    current_note = None
    frame_dur = round(hop_length / sr, 3)

    for t, m_val in zip(times, midi_smooth):
        if not np.isnan(m_val):
            midi_int = int(round(float(m_val)))

            if (
                current_note
                and abs(current_note["midi"] - midi_int) <= 1
                and (
                    float(t)
                    - (
                        current_note["time"]
                        + current_note["duration"]
                    )
                ) <= 0.12
            ):
                current_note["duration"] = round(
                    float(t)
                    - current_note["time"]
                    + frame_dur,
                    3,
                )
            else:
                if (
                    current_note
                    and current_note["duration"] >= 0.09
                ):
                    notes.append(current_note)

                current_note = {
                    "time": round(float(t), 3),
                    "duration": frame_dur,
                    "midi": midi_int,
                    "note": librosa.midi_to_note(midi_int),
                }
        else:
            if (
                current_note
                and current_note["duration"] >= 0.09
            ):
                notes.append(current_note)

            current_note = None

    if current_note and current_note["duration"] >= 0.09:
        notes.append(current_note)

    melody_path = output_dir / "melody.json"

    with open(melody_path, "w", encoding="utf-8") as f:
        json.dump(
            notes,
            f,
            ensure_ascii=False,
            indent=2,
        )

    return melody_path