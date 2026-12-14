import json
import os
from pathlib import Path

import librosa
import numpy as np
from faster_whisper import WhisperModel


_MODEL_CACHE: dict[str, WhisperModel] = {}


def _get_whisper_model(
    model_size: str = "small",
) -> WhisperModel:

    if model_size not in _MODEL_CACHE:
        cpu_threads = int(
            os.getenv(
                "KARAOGO_WHISPER_THREADS",
                os.getenv("OMP_NUM_THREADS", "4"),
            )
        )

        _MODEL_CACHE[model_size] = WhisperModel(
            model_size,
            device="auto",
            compute_type="int8",
            cpu_threads=cpu_threads,
        )

    return _MODEL_CACHE[model_size]


def _detect_vocal_language(
    model: WhisperModel,
    audio_16k: np.ndarray,
) -> tuple[str, float]:

    sr = 16000
    chunk_len = 30 * sr
    total_len = len(audio_16k)

    if total_len <= chunk_len:
        lang, prob, _ = model.detect_language(audio_16k)
        return lang, float(prob)

    windows = []
    step = 25 * sr

    for start in range(0, total_len - sr * 5, step):
        seg = audio_16k[start:start + chunk_len]
        rms = float(np.sqrt(np.mean(np.square(seg))))
        windows.append((rms, seg))

    windows.sort(
        key=lambda x: x[0],
        reverse=True,
    )

    top_windows = [w[1] for w in windows[:2]]

    scores: dict[str, list[float]] = {}

    for seg in top_windows:
        lang, prob, _ = model.detect_language(seg)
        scores.setdefault(lang, []).append(float(prob))

    best_lang = "pt"
    best_score = -1.0

    for lang, probs in scores.items():
        score = sum(probs) / len(top_windows)

        if score > best_score:
            best_score = score
            best_lang = lang

    return best_lang, max(0.0, min(1.0, best_score))


def transcribe_lyrics(
    vocals_path: Path,
    output_dir: Path,
    language: str | None = None,
) -> tuple[Path, str]:

    audio_16k, _ = librosa.load(
        str(vocals_path),
        sr=16000,
        mono=True,
    )

    total_duration = round(
        len(audio_16k) / 16000.0,
        3,
    )

    model = _get_whisper_model("small")

    raw_lang = (language or "").strip().lower()

    if raw_lang in ("", "auto"):
        detected_lang, lang_prob = _detect_vocal_language(
            model,
            audio_16k,
        )

        print(
            f"   -> Idioma detectado nos trechos vocais: "
            f"{detected_lang} "
            f"(confiança: {lang_prob:.0%})"
        )
    else:
        detected_lang = raw_lang

        print(
            f"   -> Idioma definido manualmente: "
            f"{detected_lang}"
        )

    segments, _ = model.transcribe(
        audio_16k,
        language=detected_lang,
        task="transcribe",
        beam_size=1,
        best_of=1,
        word_timestamps=True,
        vad_filter=True,
        vad_parameters={
            "min_silence_duration_ms": 600
        },
        condition_on_previous_text=False,
        no_speech_threshold=0.65,
    )

    lyrics_data = []

    for seg in segments:
        words = []

        for w in (seg.words or []):
            w_start = round(float(w.start), 3)

            w_end = round(
                min(
                    float(w.end),
                    w_start + 2.5,
                    total_duration,
                ),
                3,
            )

            if w_end <= w_start:
                w_end = round(
                    min(
                        w_start + 0.15,
                        total_duration,
                    ),
                    3,
                )

            words.append({
                "word": w.word.strip(),
                "start": w_start,
                "end": w_end,
            })

        seg_start = (
            words[0]["start"]
            if words
            else round(float(seg.start), 3)
        )

        seg_end = (
            words[-1]["end"]
            if words
            else round(
                min(
                    float(seg.end),
                    seg_start + 8.0,
                    total_duration,
                ),
                3,
            )
        )

        lyrics_data.append({
            "start": seg_start,
            "end": seg_end,
            "text": seg.text.strip(),
            "words": words,
        })

    lyrics_path = output_dir / "lyrics.json"

    output_payload = {
        "language": detected_lang,
        "duration": total_duration,
        "lines": lyrics_data,
    }

    with open(lyrics_path, "w", encoding="utf-8") as f:
        json.dump(
            output_payload,
            f,
            ensure_ascii=False,
            indent=2,
        )

    return lyrics_path, detected_lang