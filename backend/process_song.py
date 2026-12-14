import time
import sys
import json
import shutil
import argparse
from pathlib import Path

from scripts.separate import (
    separate_audio,
    mix_adlibs_into_instrumental,
)
from scripts.extract_pitch import extract_melody
from scripts.align_lyrics import transcribe_lyrics
from nlp_lyrics import postprocess_lyrics


def sync_to_flutter(
    song_slug: str,
    song_output_dir: Path,
):
    flutter_songs_root = Path(
        "../mobile/assets/songs"
    ).resolve()

    if not flutter_songs_root.exists():
        return

    target_dir = flutter_songs_root / song_slug
    target_dir.mkdir(parents=True, exist_ok=True)

    for filename in [
        "instrumental.wav",
        "lyrics.json",
        "melody.json",
    ]:
        src = song_output_dir / filename

        if src.exists():
            shutil.copy2(
                src,
                target_dir / filename,
            )

    songs = sorted([
        d.name
        for d in flutter_songs_root.iterdir()
        if d.is_dir()
        and (d / "instrumental.wav").exists()
    ])

    catalog_path = flutter_songs_root / "catalog.json"

    with open(
        catalog_path,
        "w",
        encoding="utf-8",
    ) as f:
        json.dump(
            songs,
            f,
            ensure_ascii=False,
            indent=2,
        )

    pubspec_path = Path(
        "../mobile/pubspec.yaml"
    ).resolve()

    if pubspec_path.exists():
        content = pubspec_path.read_text(
            encoding="utf-8"
        )

        asset_entry = f"    - assets/songs/{song_slug}/"
        catalog_entry = "    - assets/songs/catalog.json"

        if (
            catalog_entry not in content
            and "assets:" in content
        ):
            content = content.replace(
                "  assets:\n",
                f"  assets:\n{catalog_entry}\n",
            )

        if (
            asset_entry not in content
            and "assets:" in content
        ):
            content = content.replace(
                "  assets:\n",
                f"  assets:\n{asset_entry}\n",
            )

        pubspec_path.write_text(
            content,
            encoding="utf-8",
        )

    print(
        f" -> Sincronizado com Flutter em: "
        f"{target_dir}"
    )


def process_song(
    audio_file: str,
    lang: str = "auto",
    title: str = "",
    genre: str = "Outros",
    chorus_immersion: bool = True,
    chorus_mult: float = 1.0,
    sync_assets: bool = True,
):
    input_path = Path(audio_file).resolve()

    if not input_path.exists():
        raise FileNotFoundError(
            f"Arquivo não encontrado: {input_path}"
        )

    song_slug = input_path.stem
    song_output_dir = Path("output") / song_slug

    song_output_dir.mkdir(
        parents=True,
        exist_ok=True,
    )

    track_start = time.perf_counter()
    stage_start = time.perf_counter()

    print(
        f"[1/5] Separando vocal e instrumental "
        f"de '{input_path.name}'..."
    )

    vocals_path, inst_path = separate_audio(
        input_path,
        song_output_dir,
    )

    print(
        f"[PERFORMANCE] Demucs: "
        f"{time.perf_counter() - stage_start:.2f}s"
    )

    stage_start = time.perf_counter()

    print("[2/5] Extraindo melodia (gabarito MIDI)...")

    melody_path = extract_melody(
        vocals_path,
        song_output_dir,
    )

    print(
        f"[PERFORMANCE] Pitch: "
        f"{time.perf_counter() - stage_start:.2f}s"
    )

    stage_start = time.perf_counter()

    print("[3/5] Gerando letra sincronizada (Whisper)...")

    lyrics_path, detected_lang = transcribe_lyrics(
        vocals_path,
        song_output_dir,
        language=lang,
    )

    print(
        f"[PERFORMANCE] Whisper: "
        f"{time.perf_counter() - stage_start:.2f}s"
    )

    stage_start = time.perf_counter()

    print(
        "[4/5] Refinando letra com PLN / "
        "Busca Online (LRCLIB + spaCy)..."
    )

    lyrics_file = Path(lyrics_path)

    raw_payload = json.loads(
        lyrics_file.read_text(encoding="utf-8")
    )

    if isinstance(raw_payload, list):
        raw_payload = {
            "language": detected_lang,
            "lines": raw_payload,
        }

    search_query = (
        title.strip()
        if title.strip()
        else song_slug.replace("_", " ")
    )

    refined_payload = postprocess_lyrics(
        raw_payload,
        song_query=search_query,
    )

    lyrics_file.write_text(
        json.dumps(
            refined_payload,
            ensure_ascii=False,
            indent=2,
        ),
        encoding="utf-8",
    )

    print(
        f"[PERFORMANCE] PLN: "
        f"{time.perf_counter() - stage_start:.2f}s"
    )

    stage_start = time.perf_counter()

    chorus_status = (
        f"Ativo ({chorus_mult:.2f}x)"
        if chorus_immersion
        else "Desativado"
    )

    print(
        f"[5/5] Mixando adlibs e backing vocals "
        f"no beat (Perfil: {genre} | "
        f"Refrão cantado: {chorus_status})..."
    )

    mix_adlibs_into_instrumental(
        vocals_path,
        inst_path,
        lyrics_file,
        genre=genre,
        chorus_immersion=chorus_immersion,
        chorus_mult=chorus_mult,
    )

    print(
        f"[PERFORMANCE] Mixagem: "
        f"{time.perf_counter() - stage_start:.2f}s"
    )

    if sync_assets:
        sync_to_flutter(
            song_slug,
            song_output_dir,
        )

    print(
        f"[PERFORMANCE] Total: "
        f"{time.perf_counter() - track_start:.2f}s"
    )

    print("\nConcluído!")
    print(f" - Música:        {song_slug}")
    print(f" - Gênero:        {genre}")
    print(f" - Refrão Guia:   {chorus_status}")
    print(f" - Idioma:        {detected_lang}")
    print(
        f" - Fonte Letra:   "
        f"{refined_payload.get('source', 'whisper')}"
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(
        description="Pipeline de processamento de karaokê"
    )

    parser.add_argument(
        "audio_file",
        help="Caminho para o arquivo de áudio",
    )

    parser.add_argument(
        "lang",
        nargs="?",
        default="auto",
        help="Idioma (ex: pt, en, auto)",
    )

    parser.add_argument(
        "--title",
        default="",
        help="Título original da música para busca online de letra",
    )

    parser.add_argument(
        "--genre",
        default="Outros",
        help="Gênero musical para calibração de adlibs",
    )

    parser.add_argument(
        "--chorus-immersion",
        action=argparse.BooleanOptionalAction,
        default=True,
        help="Ativa ou desativa a voz de apoio nos refrões",
    )

    parser.add_argument(
        "--chorus-mult",
        type=float,
        default=1.0,
        help="Intensidade da voz no refrão",
    )

    parser.add_argument(
        "--no-sync-assets",
        action="store_true",
        help="Não copia arquivos para mobile/assets",
    )

    args = parser.parse_args()

    process_song(
        args.audio_file,
        lang=args.lang,
        title=args.title,
        genre=args.genre,
        chorus_immersion=args.chorus_immersion,
        chorus_mult=args.chorus_mult,
        sync_assets=not args.no_sync_assets,
    )