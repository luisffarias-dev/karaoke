import sys
import os
from functools import lru_cache
from scipy.signal import oaconvolve
import re
import json
import subprocess
import shutil
import unicodedata
from difflib import SequenceMatcher
from pathlib import Path
import numpy as np
import soundfile as sf
import librosa

# Valores padrão caso o script seja chamado sem parâmetros explícitos
DEFAULT_CHORUS_IMMERSION = True
DEFAULT_CHORUS_VOCAL_MULT = 1.0
CHORUS_FADE_MS = 700.0

# Configurações dos ad-libs (mantidas intactas)
MIN_PAUSE_MS = 650.0
FADE_MS = 280.0

GENRE_PROFILES: dict[str, dict[str, float]] = {
    "sertanejo": {
        "pause_gain": 0.76,
        "backing_gain": 0.60,
        "lead_guide": 0.04,
        "chorus_gain": 0.30,
        "post_pad_ms": 260.0,
    },
    "forro": {
        "pause_gain": 0.76,
        "backing_gain": 0.58,
        "lead_guide": 0.04,
        "chorus_gain": 0.28,
        "post_pad_ms": 250.0,
    },
    "pagode / samba": {
        "pause_gain": 0.84,
        "backing_gain": 0.74,
        "lead_guide": 0.04,
        "chorus_gain": 0.32,
        "post_pad_ms": 230.0,
    },
    "mpb": {
        "pause_gain": 0.66,
        "backing_gain": 0.42,
        "lead_guide": 0.03,
        "chorus_gain": 0.22,
        "post_pad_ms": 280.0,
    },
    "rock": {
        "pause_gain": 0.70,
        "backing_gain": 0.48,
        "lead_guide": 0.04,
        "chorus_gain": 0.26,
        "post_pad_ms": 260.0,
    },
    "funk": {
        "pause_gain": 0.85,
        "backing_gain": 0.58,
        "lead_guide": 0.04,
        "chorus_gain": 0.26,
        "post_pad_ms": 200.0,
    },
    "rap / trap": {
        "pause_gain": 0.85,
        "backing_gain": 0.58,
        "lead_guide": 0.04,
        "chorus_gain": 0.25,
        "post_pad_ms": 200.0,
    },
    "pop": {
        "pause_gain": 0.80,
        "backing_gain": 0.66,
        "lead_guide": 0.04,
        "chorus_gain": 0.30,
        "post_pad_ms": 240.0,
    },
    "internacional": {
        "pause_gain": 0.82,
        "backing_gain": 0.68,
        "lead_guide": 0.04,
        "chorus_gain": 0.29,
        "post_pad_ms": 240.0,
    },
    "anime / geek": {
        "pause_gain": 0.80,
        "backing_gain": 0.68,
        "lead_guide": 0.04,
        "chorus_gain": 0.31,
        "post_pad_ms": 240.0,
    },
    "infantil": {
        "pause_gain": 0.80,
        "backing_gain": 0.66,
        "lead_guide": 0.09,
        "chorus_gain": 0.34,
        "post_pad_ms": 240.0,
    },
    "gospel": {
        "pause_gain": 0.82,
        "backing_gain": 0.70,
        "lead_guide": 0.04,
        "chorus_gain": 0.33,
        "post_pad_ms": 250.0,
    },
    "outros": {
        "pause_gain": 0.76,
        "backing_gain": 0.55,
        "lead_guide": 0.04,
        "chorus_gain": 0.27,
        "post_pad_ms": 250.0,
    },
}


def _resolve_genre_profile(genre: str) -> dict[str, float]:
    norm = unicodedata.normalize("NFKD", (genre or "outros")).encode("ascii", "ignore").decode("ascii")
    key = " ".join(norm.lower().strip().split())
    if key in GENRE_PROFILES:
        return GENRE_PROFILES[key]
    for alias, target in (
        ("pagode", "pagode / samba"),
        ("samba", "pagode / samba"),
        ("rap", "rap / trap"),
        ("trap", "rap / trap"),
        ("anime", "anime / geek"),
        ("geek", "anime / geek"),
    ):
        if alias in key:
            return GENRE_PROFILES[target]
    return GENRE_PROFILES["outros"]


@lru_cache(maxsize=1)
def _get_demucs_separator():
    import torch
    from demucs.api import Separator

    jobs = max(1, int(os.getenv("KARAOGO_DEMUCS_JOBS", "2")))
    threads = max(1, int(os.getenv("KARAOGO_TORCH_THREADS", "3")))
    torch.set_num_threads(threads)
    device = "cuda" if torch.cuda.is_available() else "cpu"
    print(f"    [DEMUCS] Carregando HTDemucs: {device}, jobs={jobs}, threads={threads}")
    return Separator(model="htdemucs", device=device, shifts=1,
                     overlap=0.25, split=True, segment=7, jobs=jobs,
                     progress=True)


def separate_audio(input_path: Path, output_dir: Path) -> tuple[Path, Path]:
    input_path = Path(input_path)
    output_dir = Path(output_dir)
    if not input_path.is_file():
        raise FileNotFoundError(input_path)
    output_dir.mkdir(parents=True, exist_ok=True)
    if os.getenv("KARAOGO_DEMUCS_SUBPROCESS", "0") == "1":
        return _separate_subprocess(input_path, output_dir)

    import torch
    from demucs.api import save_audio

    if _get_demucs_separator.cache_info().currsize:
        print("    [DEMUCS] Reutilizando modelo em memória.")
    separator = _get_demucs_separator()
    with torch.inference_mode():
        original, stems = separator.separate_audio_file(input_path)
        vocals = stems.pop("vocals")
        instrumental = torch.zeros_like(vocals)
        for source in stems.values():
            instrumental += source
        vocals_path = output_dir / "vocals.wav"
        inst_path = output_dir / "instrumental.wav"
        options = dict(samplerate=separator.samplerate, clip="rescale",
                       bits_per_sample=16, as_float=False)
        save_audio(vocals, str(vocals_path), **options)
        save_audio(instrumental, str(inst_path), **options)
    return vocals_path, inst_path


def _separate_subprocess(input_path: Path, output_dir: Path) -> tuple[Path, Path]:
    temp_dir = output_dir / "_demucs_temp"
    temp_dir.mkdir(parents=True, exist_ok=True)

    cmd = [
        sys.executable,
        "-m", "demucs",
        "--two-stems=vocals",
        "-n", "htdemucs",
        "--jobs", os.getenv("KARAOGO_DEMUCS_JOBS", "2"),
        "--segment", "7",
        "-o", str(temp_dir),
        str(input_path),
    ]
    env = os.environ.copy()
    env["OMP_NUM_THREADS"] = env.get("KARAOGO_TORCH_THREADS", "3")
    env["MKL_NUM_THREADS"] = env["OMP_NUM_THREADS"]
    subprocess.run(cmd, check=True, env=env)

    track_dir = temp_dir / "htdemucs" / input_path.stem
    vocals_dest = output_dir / "vocals.wav"
    inst_dest = output_dir / "instrumental.wav"

    shutil.move(str(track_dir / "vocals.wav"), str(vocals_dest))
    shutil.move(str(track_dir / "no_vocals.wav"), str(inst_dest))
    shutil.rmtree(temp_dir, ignore_errors=True)

    return vocals_dest, inst_dest


def _highpass_presence(audio: np.ndarray, coef: float = 0.85) -> np.ndarray:
    processed = np.zeros_like(audio)
    for ch in range(audio.shape[1]):
        processed[:, ch] = librosa.effects.preemphasis(audio[:, ch], coef=coef)
    return processed


def _warm_lead_mid(mid: np.ndarray, sr: int) -> np.ndarray:
    """Remove apenas o subgrave (<150Hz) da voz central para ela somar ao beat sem embolar."""
    win = max(1, int(sr / 900.0))
    kernel = np.ones(win, dtype=np.float32) / win
    low_end = np.convolve(mid[:, 0], kernel, mode="same")[:, None]
    return (mid - low_end).astype(np.float32)


def _bridge_short_gaps(mask: np.ndarray, min_gap_samples: int) -> np.ndarray:
    if min_gap_samples <= 1 or len(mask) == 0:
        return mask
    padded = np.concatenate(([1.0], mask, [1.0]))
    diffs = np.diff(padded)
    zero_starts = np.where(diffs < -0.5)[0]
    zero_ends = np.where(diffs > 0.5)[0]
    total = len(mask)
    for zs, ze in zip(zero_starts, zero_ends):
        if zs > 0 and ze < total and (ze - zs) < min_gap_samples:
            mask[zs:ze] = 1.0
    return mask


def _smooth_scurve_envelope(mask: np.ndarray, sr: int, fade_ms: float = FADE_MS) -> np.ndarray:
    max_win = max(1, len(mask) // 2)
    win = min(max(1, int((fade_ms / 1000.0) * sr)), max_win)
    box = np.ones(win, dtype=np.float32) / win
    env = oaconvolve(mask, box, mode="same")
    env = oaconvolve(env, box, mode="same")
    return np.clip(env, 0.0, 1.0)[:, None]


def _normalize_line_for_hook(text: str) -> str:
    clean = unicodedata.normalize("NFKD", text).encode("ascii", "ignore").decode("ascii").lower()
    clean = re.sub(r"[^\w\s]", "", clean)
    return " ".join(clean.split())


def _detect_chorus_envelope(
    mid: np.ndarray,
    side_stereo: np.ndarray,
    inst: np.ndarray,
    lines: list[dict],
    melody_path: Path,
    sr: int,
    total_samples: int,
) -> np.ndarray:
    hop = max(1, int(0.05 * sr))
    n_blocks = max(1, int(np.ceil(total_samples / hop)))

    def _block_rms(sig: np.ndarray) -> np.ndarray:
        data = sig[:total_samples]

        if len(data) < n_blocks * hop:
            data = np.pad(
                data,
                ((0, n_blocks * hop - len(data)), (0, 0)),
            )

        sq = np.mean(data ** 2, axis=1).reshape(n_blocks, hop)
        rms = np.sqrt(np.mean(sq, axis=1) + 1e-12)

        kernel = np.ones(20, dtype=np.float32) / 20.0
        return np.convolve(rms, kernel, mode="same")

    def _z_lift(arr: np.ndarray) -> np.ndarray:
        med = float(np.median(arr))
        mad = float(np.median(np.abs(arr - med))) * 1.4826

        scale = max(mad, float(np.std(arr)) * 0.5, 1e-6)
        z = (arr - med) / (2.2 * scale)

        return np.clip(z, 0.0, 1.0).astype(np.float32)

    def _mark_interval(
        mask: np.ndarray,
        start: float,
        end: float,
        score: float,
        pre: float = 0.20,
        post: float = 0.35,
    ) -> None:
        b0 = max(0, int((start - pre) * sr / hop))
        b1 = min(n_blocks, int((end + post) * sr / hop) + 1)

        if b1 > b0:
            mask[b0:b1] = np.maximum(mask[b0:b1], score)

    # ---------------------------------------------------------------
    # 1. ANÁLISE DE ENERGIA
    # ---------------------------------------------------------------

    inst_rms = _block_rms(inst)
    side_rms = _block_rms(side_stereo)
    mid_rms = _block_rms(mid)

    inst_lift = _z_lift(inst_rms)
    side_lift = _z_lift(side_rms)
    vocal_lift = _z_lift(mid_rms)

    # ---------------------------------------------------------------
    # 2. PLN: IDENTIFICAÇÃO DE SEQUÊNCIAS RECORRENTES
    # ---------------------------------------------------------------

    norm_entries: list[tuple[float, float, str]] = []

    for ln in lines:
        txt = _normalize_line_for_hook(str(ln.get("text", "")))

        start = float(ln.get("start", 0.0))
        end = float(ln.get("end", 0.0))

        if len(txt.split()) >= 2 and len(txt) >= 5 and end > start:
            norm_entries.append((start, end, txt))

    def _lines_similarity(a: str, b: str) -> float:
        if a == b:
            return 1.0

        return SequenceMatcher(None, a, b).ratio()

    def _sequence_similarity(
        sequence_a: list[tuple[float, float, str]],
        sequence_b: list[tuple[float, float, str]],
    ) -> float:
        if len(sequence_a) != len(sequence_b):
            return 0.0

        similarities = [
            _lines_similarity(a[2], b[2])
            for a, b in zip(sequence_a, sequence_b)
        ]

        # Uma linha muito diferente invalida a sequência.
        if min(similarities) < 0.84:
            return 0.0

        return float(np.mean(similarities))

    text_cand = np.zeros(n_blocks, dtype=np.float32)
    n_lines = len(norm_entries)

    # Sequências de 3 linhas têm prioridade sobre sequências de 2.
    for win_len in (3, 2):
        if n_lines < win_len * 2:
            continue

        for i in range(n_lines - win_len + 1):
            sequence_a = norm_entries[i:i + win_len]

            duration_a = sequence_a[-1][1] - sequence_a[0][0]

            if duration_a > 24.0:
                continue

            contiguous_a = all(
                0.0 <= sequence_a[k + 1][0] - sequence_a[k][1] <= 3.5
                for k in range(win_len - 1)
            )

            if not contiguous_a:
                continue

            for j in range(i + win_len, n_lines - win_len + 1):
                sequence_b = norm_entries[j:j + win_len]

                # Evita comparar partes próximas da mesma seção.
                if sequence_b[0][0] - sequence_a[-1][1] < 12.0:
                    continue

                duration_b = sequence_b[-1][1] - sequence_b[0][0]

                if duration_b > 24.0:
                    continue

                contiguous_b = all(
                    0.0 <= sequence_b[k + 1][0] - sequence_b[k][1] <= 3.5
                    for k in range(win_len - 1)
                )

                if not contiguous_b:
                    continue

                similarity = _sequence_similarity(sequence_a, sequence_b)

                if similarity < 0.84:
                    continue

                # Correspondência exata recebe maior confiança.
                score = float(np.clip(
                    0.82 + (similarity - 0.84) * 0.9,
                    0.82,
                    1.0,
                ))

                for sequence in (sequence_a, sequence_b):
                    _mark_interval(
                        text_cand,
                        sequence[0][0],
                        sequence[-1][1],
                        score,
                    )

    # Fallback para refrões de uma única frase-gancho.
    # Exige pelo menos 3 ocorrências separadas.
    if not np.any(text_cand > 0.0):
        for i, (start_i, end_i, txt_i) in enumerate(norm_entries):
            if len(txt_i.split()) < 3:
                continue

            occurrences = [(start_i, end_i)]
            last_start = start_i

            for j in range(i + 1, n_lines):
                start_j, end_j, txt_j = norm_entries[j]

                if start_j - last_start < 12.0:
                    continue

                if _lines_similarity(txt_i, txt_j) >= 0.88:
                    occurrences.append((start_j, end_j))
                    last_start = start_j

            if len(occurrences) >= 3:
                for start, end in occurrences:
                    _mark_interval(text_cand, start, end, 0.84)

    has_textual_candidate = bool(np.any(text_cand > 0.0))

    # ---------------------------------------------------------------
    # 3. ESTRUTURA MUSICAL: COMPARAÇÃO TEMPORAL DE CHROMA (VETORIZADA)
    # ---------------------------------------------------------------

    struct_cand = np.zeros(n_blocks, dtype=np.float32)

    try:
        mono_inst = np.mean(inst[:total_samples], axis=1)
        frame_hop = max(1, int(0.5 * sr))

        chroma = librosa.feature.chroma_stft(
            y=mono_inst,
            sr=sr,
            n_fft=4096,
            hop_length=frame_hop,
        ).astype(np.float32)

        frame_count = chroma.shape[1]

        if frame_count >= 40:
            chroma_norm = chroma / np.maximum(
                np.linalg.norm(chroma, axis=0, keepdims=True),
                1e-6,
            )

            energy = librosa.feature.rms(
                y=mono_inst,
                frame_length=4096,
                hop_length=frame_hop,
            )[0][:frame_count]
            energy = _z_lift(energy)

            window_frames = 24
            step_frames = 4
            min_distance_frames = int(18.0 / 0.5)

            starts = np.arange(0, frame_count - window_frames + 1, step_frames)
            n_win = len(starts)

            if n_win >= 2:
                # Similaridade harmônica quadro a quadro em uma única multiplicação de matrizes
                c_wins = np.stack(
                    [chroma_norm[:, st:st + window_frames].ravel() for st in starts],
                    axis=0,
                )
                chroma_sim_mat = (c_wins @ c_wins.T) / float(window_frames)

                # Correlação de Pearson vetorizada para os perfis de energia
                e_wins = np.stack(
                    [energy[st:st + window_frames] for st in starts],
                    axis=0,
                )
                e_centered = e_wins - np.mean(e_wins, axis=1, keepdims=True)
                e_norms = np.linalg.norm(e_centered, axis=1, keepdims=True)
                valid_e = e_norms[:, 0] > 1e-5
                e_normed = np.where(
                    e_norms > 1e-5,
                    e_centered / np.maximum(e_norms, 1e-6),
                    0.0,
                )
                energy_sim_mat = e_normed @ e_normed.T
                energy_sim_mat[~valid_e, :] = 0.0
                energy_sim_mat[:, ~valid_e] = 0.0

                for idx_a in range(n_win):
                    st_a = int(starts[idx_a])
                    for idx_b in range(idx_a + 1, n_win):
                        st_b = int(starts[idx_b])
                        if st_b - st_a < min_distance_frames:
                            continue

                        chroma_similarity = float(chroma_sim_mat[idx_a, idx_b])
                        if chroma_similarity < 0.90:
                            continue

                        energy_similarity = max(
                            0.0,
                            float(energy_sim_mat[idx_a, idx_b]),
                        )
                        similarity = (
                            0.78 * chroma_similarity
                            + 0.22 * energy_similarity
                        )
                        if similarity < 0.90:
                            continue

                        score = float(np.clip(
                            (similarity - 0.90) / 0.08,
                            0.0,
                            1.0,
                        ))

                        for start_frame in (st_a, st_b):
                            start_time = start_frame * frame_hop / sr
                            end_time = (
                                start_frame + window_frames
                            ) * frame_hop / sr

                            _mark_interval(
                                struct_cand,
                                start_time,
                                end_time,
                                score,
                                pre=0.0,
                                post=0.0,
                            )

    except Exception:
        # Falha estrutural não deve interromper a geração do instrumental.
        struct_cand[:] = 0.0

    # ---------------------------------------------------------------
    # 4. ANÁLISE MELÓDICA
    # ---------------------------------------------------------------

    pitch_lift = vocal_lift.copy()

    if melody_path.exists():
        try:
            m_data = json.loads(
                melody_path.read_text(encoding="utf-8")
            )

            notes = (
                m_data.get("notes", m_data)
                if isinstance(m_data, dict)
                else m_data
            )

            if isinstance(notes, list):
                pitches = []
                parsed_notes = []

                for nt in notes:
                    if not isinstance(nt, dict):
                        continue

                    val = next(
                        (
                            nt[key]
                            for key in ("midi", "pitch", "freq", "frequency")
                            if nt.get(key) is not None
                        ),
                        None,
                    )

                    st = next(
                        (
                            nt[key]
                            for key in ("start", "time")
                            if nt.get(key) is not None
                        ),
                        None,
                    )

                    en = nt.get("end")

                    if val is None or st is None:
                        continue

                    v = float(val)
                    start = float(st)

                    end = (
                        float(en)
                        if en is not None
                        else start + float(nt.get("duration", 0.25))
                    )

                    if v > 0 and end > start:
                        pitches.append(v)
                        parsed_notes.append((start, end, v))

                if len(pitches) >= 10:
                    med_p = float(np.percentile(pitches, 55))
                    high_p = max(
                        float(np.percentile(pitches, 90)),
                        med_p + 1.0,
                    )

                    p_blk = np.zeros(n_blocks, dtype=np.float32)

                    for start, end, pitch in parsed_notes:
                        if pitch <= med_p:
                            continue

                        b0 = max(0, int(start * sr / hop))
                        b1 = min(
                            n_blocks,
                            int(end * sr / hop) + 1,
                        )

                        relative_pitch = np.clip(
                            (pitch - med_p) / (high_p - med_p),
                            0.0,
                            1.0,
                        )

                        if b1 > b0:
                            p_blk[b0:b1] = np.maximum(
                                p_blk[b0:b1],
                                relative_pitch,
                            )

                    pitch_lift = np.convolve(
                        p_blk,
                        np.ones(20, dtype=np.float32) / 20.0,
                        mode="same",
                    )

        except Exception:
            pass

    # ---------------------------------------------------------------
    # 5. FUSÃO DAS EVIDÊNCIAS
    # ---------------------------------------------------------------

    acoustic_score = (
        0.42 * inst_lift
        + 0.33 * side_lift
        + 0.25 * pitch_lift
    )

    singing_active = (vocal_lift > 0.12).astype(np.float32)

    # A letra é a evidência principal quando existem sequências recorrentes.
    text_confirmed = np.where(
        text_cand > 0.0,
        (
            0.72 * text_cand
            + 0.28 * acoustic_score
        ) * np.maximum(singing_active, 0.65),
        0.0,
    )

    # A estrutura só é aceita quando existe destaque acústico e voz.
    struct_confirmed = np.where(
        (struct_cand >= 0.35)
        & (acoustic_score >= 0.54)
        & (vocal_lift > 0.12),
        0.55 * struct_cand
        + 0.45 * acoustic_score,
        0.0,
    )

    # Quando o PLN já encontrou refrões, a estrutura só complementa se tiver confiança altíssima.
    if has_textual_candidate:
        raw_score = np.maximum(
            text_confirmed,
            np.where(struct_confirmed >= 0.72, struct_confirmed * 0.85, 0.0),
        )
    else:
        raw_score = struct_confirmed

    # ---------------------------------------------------------------
    # 6. DELIMITAÇÃO E SUAVIZAÇÃO
    # ---------------------------------------------------------------

    active_blk = np.clip(
        (raw_score - 0.46) / 0.24,
        0.0,
        1.0,
    )

    centers = (np.arange(n_blocks) + 0.5) * hop

    sample_mask = np.interp(
        np.arange(total_samples),
        centers,
        active_blk,
    ).astype(np.float32)

    # Preenche somente pausas curtas dentro de uma ocorrência.
    binary_bridge = (sample_mask > 0.35).astype(np.float32)

    binary_bridge = _bridge_short_gaps(
        binary_bridge,
        int(0.9 * sr),
    )

    combined_mask = np.maximum(
        sample_mask,
        binary_bridge * 0.85,
    )

    return _smooth_scurve_envelope(
        combined_mask,
        sr,
        fade_ms=CHORUS_FADE_MS,
    )


def _level_adlib_layer(adlib_layer: np.ndarray, inst: np.ndarray, sr: int) -> np.ndarray:
    total_samples = len(adlib_layer)
    hop = max(1, int(0.02 * sr))
    n_blocks = max(1, total_samples // hop)

    mono_abs = np.mean(np.abs(adlib_layer[: n_blocks * hop]), axis=1).reshape(n_blocks, hop)
    block_rms = np.sqrt(np.mean(mono_abs ** 2, axis=1) + 1e-12)

    smooth_blocks = max(1, int(0.40 / 0.02))
    blk_kernel = np.ones(smooth_blocks, dtype=np.float32) / smooth_blocks
    env_blk = np.convolve(block_rms, blk_kernel, mode="same")

    inst_rms = float(np.sqrt(np.mean(inst ** 2) + 1e-12))
    max_adlib_rms = max(inst_rms * 0.82, 0.040)

    gain_blk = np.where(env_blk > max_adlib_rms, max_adlib_rms / np.maximum(env_blk, 1e-6), 1.0)
    gain_blk = np.clip(gain_blk, 0.50, 1.0).astype(np.float32)

    centers = (np.arange(n_blocks) + 0.5) * hop
    sample_gain = np.interp(np.arange(total_samples), centers, gain_blk)[:, None].astype(np.float32)
    return adlib_layer * sample_gain


def mix_adlibs_into_instrumental(
    vocals_path: Path,
    inst_path: Path,
    lyrics_path: Path,
    genre: str = "Outros",
    beat_gain: float = 0.91,
    chorus_immersion: bool = DEFAULT_CHORUS_IMMERSION,
    chorus_mult: float = DEFAULT_CHORUS_VOCAL_MULT,
) -> Path:
    profile = _resolve_genre_profile(genre)

    inst, sr = sf.read(str(inst_path), dtype="float32", always_2d=True)
    vocals, _ = sf.read(str(vocals_path), dtype="float32", always_2d=True)

    min_len = min(len(inst), len(vocals))
    inst = inst[:min_len]
    vocals = vocals[:min_len]

    if inst.shape[1] == 1:
        inst = np.repeat(inst, 2, axis=1)
    if vocals.shape[1] == 1:
        vocals = np.repeat(vocals, 2, axis=1)

    pure_backup = inst_path.with_name("instrumental_pure.wav")
    if not pure_backup.exists():
        shutil.copy2(inst_path, pure_backup)

    mid = ((vocals[:, 0] + vocals[:, 1]) * 0.5)[:, None]
    side_mono = (vocals[:, 0] - vocals[:, 1]) * 0.5
    side_stereo = np.stack([side_mono, -side_mono], axis=1)

    presence_mid = _highpass_presence(mid, coef=0.92)
    presence_side = _highpass_presence(side_stereo, coef=0.78)

    payload = json.loads(lyrics_path.read_text(encoding="utf-8"))
    lines = payload.get("lines", []) if isinstance(payload, dict) else payload

    lead_mask = np.zeros(min_len, dtype=np.float32)
    pre_pad = int(0.14 * sr)
    post_pad = int((profile["post_pad_ms"] / 1000.0) * sr)

    for line in lines:
        words = line.get("words") or []
        if words:
            for w in words:
                if not str(w.get("word", "")).strip():
                    continue
                s = max(0, int(float(w["start"]) * sr) - pre_pad)
                e = min(min_len, int(float(w["end"]) * sr) + post_pad)
                if e > s:
                    lead_mask[s:e] = 1.0
        else:
            s = max(0, int(float(line["start"]) * sr) - pre_pad)
            e = min(min_len, int(float(line["end"]) * sr) + post_pad)
            if e > s:
                lead_mask[s:e] = 1.0

    lead_mask = _bridge_short_gaps(lead_mask, int((MIN_PAUSE_MS / 1000.0) * sr))
    lead_env = _smooth_scurve_envelope(lead_mask, sr)

    # 1. Camada de ad-libs nas pausas (idêntica à versão aprovada)
    pause_bed = (
        mid * 0.62
        + side_stereo * 0.68
        + presence_side * 0.16
    ) * profile["pause_gain"]

    # 2. Camada base durante o canto (idêntica à versão aprovada)
    singing_bed = (
        side_stereo * 0.80
        + presence_side * 0.24
        + presence_mid * profile["lead_guide"]
    ) * profile["backing_gain"]

    # 3. Camada opcional de imersão no refrão controlada pelo usuário
    if chorus_immersion and chorus_mult > 0.0:
        safe_mult = max(0.0, min(2.0, float(chorus_mult)))
        chorus_env = _detect_chorus_envelope(
            mid=mid,
            side_stereo=side_stereo,
            inst=inst,
            lines=lines,
            melody_path=inst_path.with_name("melody.json"),
            sr=sr,
            total_samples=min_len,
        )
        warm_mid = _warm_lead_mid(mid, sr)
        chorus_level = profile["chorus_gain"] * safe_mult
        singing_bed = singing_bed + (warm_mid * chorus_level * chorus_env)

    adlib_layer = (1.0 - lead_env) * pause_bed + lead_env * singing_bed
    adlib_layer = _level_adlib_layer(adlib_layer, inst, sr)

    mixed = (inst * beat_gain) + adlib_layer

    peak = float(np.max(np.abs(mixed)))
    if peak > 0.98:
        mixed = mixed * (0.98 / peak)

    sf.write(str(inst_path), mixed, sr, subtype="PCM_16")
    return inst_path