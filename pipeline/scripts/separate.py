import sys
import json
import subprocess
import shutil
from pathlib import Path
import numpy as np
import soundfile as sf


def separate_audio(input_path: Path, output_dir: Path) -> tuple[Path, Path]:
    temp_dir = output_dir / "_demucs_temp"
    temp_dir.mkdir(parents=True, exist_ok=True)

    cmd = [
        sys.executable,
        "-m", "demucs",
        "--two-stems=vocals",
        "-n", "htdemucs",
        "-o", str(temp_dir),
        str(input_path)
    ]
    subprocess.run(cmd, check=True)

    track_dir = temp_dir / "htdemucs" / input_path.stem
    vocals_dest = output_dir / "vocals.wav"
    inst_dest = output_dir / "instrumental.wav"

    shutil.move(str(track_dir / "vocals.wav"), str(vocals_dest))
    shutil.move(str(track_dir / "no_vocals.wav"), str(inst_dest))
    shutil.rmtree(temp_dir, ignore_errors=True)

    return vocals_dest, inst_dest


def mix_adlibs_into_instrumental(
    vocals_path: Path,
    inst_path: Path,
    lyrics_path: Path,
    adlib_pause_gain: float = 0.58,
    side_backing_gain: float = 0.24,
) -> Path:
    inst, sr = sf.read(str(inst_path), dtype="float32", always_2d=True)
    vocals, v_sr = sf.read(str(vocals_path), dtype="float32", always_2d=True)

    # Garante mesmo tamanho de amostras e canais
    min_len = min(len(inst), len(vocals))
    inst = inst[:min_len]
    vocals = vocals[:min_len]

    if inst.shape[1] == 1:
        inst = np.repeat(inst, 2, axis=1)
    if vocals.shape[1] == 1:
        vocals = np.repeat(vocals, 2, axis=1)

    # Guarda backup do instrumental 100% puro antes da mixagem
    pure_backup = inst_path.with_name("instrumental_pure.wav")
    if not pure_backup.exists():
        shutil.copy2(inst_path, pure_backup)

    # Extrai componente Side (L - R): isola adlibs estéreo, dobras e reverbs fora do centro
    side_mono = (vocals[:, 0] - vocals[:, 1]) * 0.5
    side_stereo = np.stack([side_mono, -side_mono], axis=1)

    # Constrói máscara de atividade da voz principal a partir do lyrics.json
    payload = json.loads(lyrics_path.read_text(encoding="utf-8"))
    lines = payload.get("lines", []) if isinstance(payload, dict) else payload

    lead_mask = np.zeros(min_len, dtype=np.float32)
    pad_samples = int(0.08 * sr)  # margem de 80 ms antes/depois de cada palavra principal

    for line in lines:
        words = line.get("words", [])
        if words:
            for w in words:
                s = max(0, int(float(w["start"]) * sr) - pad_samples)
                e = min(min_len, int(float(w["end"]) * sr) + pad_samples)
                if e > s:
                    lead_mask[s:e] = 1.0
        else:
            s = max(0, int(float(line["start"]) * sr) - pad_samples)
            e = min(min_len, int(float(line["end"]) * sr) + pad_samples)
            if e > s:
                lead_mask[s:e] = 1.0

    # Suaviza transições da máscara (janela de ~65 ms) para evitar cliques ou cortes secos
    smooth_win = max(1, int(0.065 * sr))
    kernel = np.ones(smooth_win, dtype=np.float32) / smooth_win
    lead_env = np.convolve(lead_mask, kernel, mode="same")[:, None]

    # Nas pausas da letra principal (lead_env -> 0), traz o vocal de adlib + side;
    # Durante a letra principal (lead_env -> 1), mantém só a ambiência/dobra lateral bem sutil.
    pause_bed = (vocals * 0.65 + side_stereo * 0.65) * adlib_pause_gain
    singing_bed = side_stereo * side_backing_gain

    adlib_layer = (1.0 - lead_env) * pause_bed + lead_env * singing_bed
    mixed = inst + adlib_layer

    # Soft limiter para evitar qualquer clip acima de 0 dBFS
    peak = float(np.max(np.abs(mixed)))
    if peak > 0.98:
        mixed = mixed * (0.98 / peak)

    sf.write(str(inst_path), mixed, sr, subtype="PCM_16")
    return inst_path
