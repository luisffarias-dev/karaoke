import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time
import unicodedata
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent
if str(BASE_DIR) not in sys.path:
    sys.path.insert(0, str(BASE_DIR))

_cuda_dll_handles = []


def _configure_cuda_dlls() -> None:
    if sys.platform != "win32":
        return

    nvidia_root = Path(sys.prefix) / "Lib" / "site-packages" / "nvidia"
    if not nvidia_root.is_dir():
        return

    dll_dirs = sorted({dll.parent for dll in nvidia_root.rglob("*.dll")})
    registered = []
    for dll_dir in dll_dirs:
        try:
            _cuda_dll_handles.append(os.add_dll_directory(str(dll_dir)))
            registered.append(str(dll_dir))
        except OSError as exc:
            print(f"[CUDA] Não foi possível registrar {dll_dir}: {exc}", flush=True)

    if registered:
        os.environ["PATH"] = os.pathsep.join(registered + [os.environ.get("PATH", "")])
        print(f"[CUDA] {len(registered)} diretórios de DLLs NVIDIA registrados.", flush=True)


_configure_cuda_dlls()

from scripts.separate import separate_audio, mix_adlibs_into_instrumental
from scripts.extract_pitch import extract_melody
from scripts.align_lyrics import transcribe_lyrics
from nlp_lyrics import postprocess_lyrics

PLAYLISTS_DIR = BASE_DIR.parent / "songs"
ACERVO_DIR = BASE_DIR / "acervo_original"
SONGS_DIR = ACERVO_DIR / "songs"
TEMP_DIR = ACERVO_DIR / "_batch_temp"
STATE_FILE = BASE_DIR / "batch_state.json"
MANIFEST_FILE = ACERVO_DIR / "catalog.json"
PROGRESS_FILE = ACERVO_DIR / "progress.json"
METADATA_CACHE_FILE = ACERVO_DIR / "metadata_cache.json"
METADATA_CACHE_VERSION = 2

DEFAULT_REQUESTED_BY = "KaraoGo"
AUDIO_EXTENSIONS = {".mp3", ".m4a", ".wav", ".flac", ".ogg", ".opus", ".aac"}

EXPLICIT_FOLDER_GENRES: dict[str, str] = {
    "seresta": "Seresta",
    "arrocha": "Seresta",
    "sertanejo": "Sertanejo",
    "forro": "Forró",
    "pagode": "Pagode / Samba",
    "samba": "Pagode / Samba",
    "mpb": "MPB",
    "rock": "Rock",
    "funk": "Funk",
    "rap": "Rap / Trap",
    "trap": "Rap / Trap",
    "pop": "Pop",
    "internacional": "Internacional",
    "gospel": "Gospel",
    "anime": "Anime / Geek",
    "geek": "Anime / Geek",
    "infantil": "Infantil",
}

GENRE_KEYWORDS: list[tuple[str, tuple[str, ...]]] = [
    ("Gospel", (
        "gospel", "louvor", "adoracao", "christian", "ccm", "worship",
        "aline barros", "gabriela rocha", "fernandinho", "anderson freire",
        "diante do trono", "isadora pompeo", "morada", "casa worship",
        "midian lima", "bruna karla", "damares", "thalles roberto", "preto no branco",
    )),
    ("Seresta", ('seresta', 'arrocha', 'nadson o ferinha', 'unha pintada', 'silvanno salles', 'silvano salles', 'devinho novaes', 'asas livres', 'pablo do arrocha', 'tayrone', 'tayrone cigano', 'nara costa', 'toque dez', 'kaelzinho ferraz')),
    ("Sertanejo", (
        "sertanejo", "modao", "feminejo", "agronejo",
        "chitaozinho", "xororo", "zeze di camargo", "bruno & marrone", "bruno e marrone",
        "jorge & mateus", "jorge e mateus", "henrique & juliano", "henrique e juliano",
        "marilia mendonca", "gusttavo lima", "luan santana", "maiara & maraisa",
        "maiara e maraisa", "simone & simaria", "simone mendes", "ana castela",
        "joao mineiro", "marciano", "leandro & leonardo", "cristiano araujo",
        "michel telo", "cesar menotti", "fabiano", "hugo & guilherme", "ze neto",
        "matheus & kauan", "victor & leo", "almir sater",
    )),
    ("Pagode / Samba", (
        "pagode", "samba", "partido alto",
        "pericles", "raca negra", "soweto", "exaltasamba", "thiaguinho",
        "sorriso maroto", "turma do pagode", "menos e mais", "ferrugem",
        "dilsinho", "belo", "alexandre pires", "so pra contrariar",
        "zeca pagodinho", "beth carvalho", "jorge aragao", "alcione",
        "fundo de quintal", "revelacao", "pixote", "jeito moleque", "ludmilla",
    )),
    ("Forró", (
        "forro", "piseiro", "xote", "baiao",
        "wesley safadao", "joao gomes", "baroes da pisadinha", "falamansa",
        "luiz gonzaga", "dominguinhos", "calcinha preta", "avioes do forro",
        "xand aviao", "nattan", "mari fernandez", "tarcisio do acordeon",
        "fagner", "elba ramalho", "alceu valenca",
    )),
    ("MPB", (
        "mpb", "bossa nova", "tropicalia",
        "elis regina", "gilberto gil", "caetano veloso", "chico buarque",
        "djavan", "milton nascimento", "gal costa", "maria bethania",
        "marisa monte", "tribalistas", "seu jorge", "tim maia",
        "cazuza", "cassia eller", "nando reis", "ana carolina",
        "os mutantes", "belchior", "zeca baleiro",
    )),
    ("Rock", (
        "rock", "metal", "punk", "grunge", "hard rock", "alt rock",
        "evanescence", "linkin park", "coldplay", "imagine dragons", "queen",
        "nirvana", "foo fighters", "red hot chili peppers", "green day",
        "bon jovi", "guns n roses", "ac/dc", "metallica", "system of a down",
        "legiao urbana", "capital inicial", "charlie brown jr", "skank",
        "los hermanos", "titas", "paralamas", "engenheiros do hawaii", "pitty",
        "cpm 22", "nx zero", "fresno", "barao vermelho", "frejat", "jota quest",
        "the beatles", "beatles", "pink floyd", "led zeppelin", "u2", "oasis",
    )),
    ("Funk", (
        "funk", "baile funk", "funk carioca", "funk paulista", "mandelao",
        "anitta", "mc kevinho", "mc hariel", "mc ryan", "mc ig", "mc paiva",
        "mc pedrinho", "mc livinho", "mc don juan", "dennis dj", "pedro sampaio",
        "claudinho & buchecha", "claudinho e buchecha", "kevin o chris",
    )),
    ("Rap / Trap", (
        "rap", "hip hop", "hip-hop", "trap", "drill",
        "matue", "teto", "wiu", "filipe ret", "l7nnon", "djonga",
        "emicida", "racionais", "sabotage", "hungria", "orochi", "poze do rodo",
        "eminem", "drake", "travis scott", "kendrick lamar", "post malone",
        "50 cent", "snoop dogg", "2pac", "kanye west", "xxxtentacion", "juice wrld",
    )),
    ("Anime / Geek", (
        "anime", "j-pop", "j-rock", "vocaloid",
        "yoasobi", "kenshi yonezu", "asian kung-fu generation",
        "kana-boon", "creepy nuts", "radwimps",
    )),
    ("Infantil", (
        "infantil", "kids", "children",
        "galinha pintadinha", "mundo bita", "patati patata", "xuxa", "palavrantos",
    )),
    ("Pop", (
        "pop br", "brega",
        "sandy e junior", "sandy & junior", "pabllo vittar", "ivete sangalo",
        "claudia leitte", "luisa sonza", "iza", "jao", "melim", "lagum",
        "gloria groove", "vitao", "anavitoria", "tiago iorc", "lulu santos",
        "roberto carlos", "rita lee", "rouge", "banda eva", "wando",
        "reginaldo rossi", "fabio jr", "sidney magal",
    )),
]

INTERNATIONAL_POP_ARTISTS = (
    "the weeknd", "bruno mars", "lady gaga", "sabrina carpenter", "taylor swift",
    "miley cyrus", "dua lipa", "adele", "ed sheeran", "justin bieber",
    "ariana grande", "rihanna", "beyonce", "katy perry", "shakira",
    "alejandro sanz", "abba", "bts", "blackpink", "rose", "benson boone",
    "gayle", "nico & vinz", "doechii", "lost frequencies", "camila cabello",
    "sia", "selena gomez", "rema", "topic", "a7s", "pitbull", "ne-yo",
    "maroon 5", "onerepublic", "sam smith", "harry styles", "billie eilish",
    "olivia rodrigo", "shawn mendes", "charlie puth", "elton john", "michael jackson",
)

_DEEZER_GENRE_CACHE: dict[str, str | None] = {}


def _norm(text: str) -> str:
    clean = unicodedata.normalize("NFKD", text or "").encode("ascii", "ignore").decode("ascii")
    return " ".join(clean.lower().strip().split())


def _canonical_title(text: str) -> str:
    t = re.sub(r"_spotdown\.org$", "", text or "", flags=re.IGNORECASE)
    t = re.sub(
        r"\s*[-–—(\[]\s*(?:\d{4}\s+)?(?:remaster(?:ed)?|live|ao vivo|radio edit|album version|explicit|clean|mono|stereo)\b[^\)\]]*[\)\]]?",
        "",
        t,
        flags=re.IGNORECASE,
    )
    return " ".join(t.split()).strip()


def slugify(text: str) -> str:
    clean = _norm(_canonical_title(text))
    clean = re.sub(r"[^\w\s-]", "", clean)
    clean = re.sub(r"[-\s]+", "_", clean).strip("_")
    return clean[:64] or "untitled"


def folder_safe_name(genre: str) -> str:
    return re.sub(r'[<>:"/\\|?*]+', "-", genre).strip() or "Outros"


def format_duration_hms(seconds: float) -> str:
    sec = max(0, int(seconds))
    h, rem = divmod(sec, 3600)
    m, s = divmod(rem, 60)
    return f"{h:02d}h{m:02d}m{s:02d}s" if h > 0 else f"{m:02d}m{s:02d}s"


def _match_genre_from_text(blob: str) -> str | None:
    norm_blob = _norm(blob)
    if not norm_blob:
        return None
    for intl_artist in INTERNATIONAL_POP_ARTISTS:
        if re.search(rf"\b{re.escape(intl_artist)}\b", norm_blob):
            return "Internacional"
    for genre_label, keywords in GENRE_KEYWORDS:
        for kw in keywords:
            if re.search(rf"\b{re.escape(kw)}\b", norm_blob):
                return genre_label
    return None


def _lookup_deezer_genre(artist: str, title: str) -> str | None:
    query = f"{artist} {title}".strip() if artist else title.strip()
    cache_key = _norm(query)
    if not cache_key:
        return None
    if cache_key in _DEEZER_GENRE_CACHE:
        return _DEEZER_GENRE_CACHE[cache_key]

    try:
        q_enc = urllib.parse.quote(query)
        url = f"https://api.deezer.com/search?q={q_enc}&limit=1"
        req = urllib.request.Request(url, headers={"User-Agent": "KaraoGO-Batch/1.0"})
        with urllib.request.urlopen(req, timeout=8) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        items = data.get("data") or []
        if not items:
            _DEEZER_GENRE_CACHE[cache_key] = None
            return None

        album_id = (items[0].get("album") or {}).get("id")
        if not album_id:
            _DEEZER_GENRE_CACHE[cache_key] = None
            return None

        album_url = f"https://api.deezer.com/album/{album_id}"
        req_album = urllib.request.Request(album_url, headers={"User-Agent": "KaraoGO-Batch/1.0"})
        with urllib.request.urlopen(req_album, timeout=8) as resp_a:
            album_data = json.loads(resp_a.read().decode("utf-8"))

        genres_list = ((album_data.get("genres") or {}).get("data")) or []
        genre_names = " ".join(str(g.get("name", "")) for g in genres_list)
        mapped = _match_genre_from_text(genre_names)
        if not mapped and genre_names.strip():
            g_low = _norm(genre_names)
            if "pop" in g_low or "dance" in g_low or "r&b" in g_low or "soul" in g_low:
                mapped = "Internacional"
        _DEEZER_GENRE_CACHE[cache_key] = mapped
        return mapped
    except Exception:
        _DEEZER_GENRE_CACHE[cache_key] = None
        return None


def inspect_audio_metadata(file_path: Path) -> dict:
    tags: dict[str, str] = {}
    duration_sec = 0.0

    try:
        cmd = [
            "ffprobe",
            "-v", "quiet",
            "-print_format", "json",
            "-show_format",
            str(file_path),
        ]
        res = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")
        if res.returncode == 0 and res.stdout.strip():
            parsed = json.loads(res.stdout)
            fmt = parsed.get("format") or {}
            duration_sec = float(fmt.get("duration") or 0.0)
            raw_tags = fmt.get("tags") or {}
            tags = {str(k).lower(): str(v).strip() for k, v in raw_tags.items() if v is not None}
    except Exception:
        pass

    stem = re.sub(r"_spotdown\.org$", "", file_path.stem, flags=re.IGNORECASE)
    tag_artist = tags.get("artist") or tags.get("album_artist") or ""
    tag_title = tags.get("title") or ""
    tag_genre = tags.get("genre") or ""

    if tag_artist and tag_title:
        display_title = f"{tag_artist} - {tag_title}"
        artist, track = tag_artist, tag_title
    elif " - " in stem:
        parts = stem.split(" - ", 1)
        artist, track = parts[0].strip(), parts[1].strip()
        display_title = stem
    else:
        artist, track = tag_artist, (tag_title or stem)
        display_title = stem

    folder_norm = _norm(file_path.parent.name)
    genre: str | None = None
    for f_key, f_genre in EXPLICIT_FOLDER_GENRES.items():
        if re.search(rf"\b{re.escape(f_key)}\b", folder_norm):
            genre = f_genre
            break

    if not genre:
        genre = _match_genre_from_text(f"{tag_genre} | {artist} | {track} | {stem}")

    if not genre:
        genre = _lookup_deezer_genre(artist, track)

    if not genre:
        genre = "Outros"

    return {
        "title": display_title,
        "artist": artist,
        "track": track,
        "genre": genre,
        "duration_sec": round(duration_sec, 1),
    }


def extract_cover_image(audio_path: Path, dest_cover: Path) -> bool:
    try:
        cmd = [
            "ffmpeg", "-y",
            "-i", str(audio_path),
            "-an",
            "-vcodec", "mjpeg",
            "-frames:v", "1",
            "-q:v", "3",
            str(dest_cover),
        ]
        res = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")
        return res.returncode == 0 and dest_cover.exists() and dest_cover.stat().st_size > 1024
    except Exception:
        return False


def compress_audio_to_ogg(wav_path: Path, ogg_path: Path, bitrate: str = "128k") -> Path:
    cmd = [
        "ffmpeg", "-y",
        "-i", str(wav_path),
        "-c:a", "libvorbis",
        "-b:a", bitrate,
        str(ogg_path),
    ]
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return ogg_path


def prune_phantom_melody_notes(lyrics_file: Path, melody_file: Path) -> None:
    if not lyrics_file.exists() or not melody_file.exists():
        return
    try:
        lyrics_raw = json.loads(lyrics_file.read_text(encoding="utf-8"))
        lines = lyrics_raw.get("lines", []) if isinstance(lyrics_raw, dict) else lyrics_raw
        melody = json.loads(melody_file.read_text(encoding="utf-8"))
        if not isinstance(lines, list) or not isinstance(melody, list):
            return

        windows: list[tuple[float, float]] = []
        for line in lines:
            words = line.get("words") or []
            if words:
                for w in words:
                    if w.get("word", "").strip():
                        windows.append((float(w["start"]) - 0.15, float(w["end"]) + 0.15))
            elif line.get("text", "").strip():
                windows.append((float(line["start"]) - 0.15, float(line["end"]) + 0.15))

        if not windows:
            return

        cleaned = []
        for n in melody:
            t0 = float(n.get("time", 0))
            dur = float(n.get("duration", 0))
            if dur <= 0.04 or int(n.get("midi", 0)) <= 0:
                continue
            t1 = t0 + dur
            if any(t1 >= w0 and t0 <= w1 for (w0, w1) in windows):
                cleaned.append(n)

        melody_file.write_text(json.dumps(cleaned, ensure_ascii=False, indent=2), encoding="utf-8")
    except Exception:
        pass


def load_batch_state() -> dict:
    if STATE_FILE.exists():
        try:
            return json.loads(STATE_FILE.read_text(encoding="utf-8"))
        except Exception:
            pass
    return {"completed_slugs": [], "failed_files": {}}


def save_batch_state(state: dict) -> None:
    STATE_FILE.write_text(json.dumps(state, ensure_ascii=False, indent=2), encoding="utf-8")


REQUIRED_SONG_FILES = ("instrumental.ogg", "lyrics.json", "melody.json", "meta.json")


def is_complete_song(song_dir: Path) -> bool:
    return all((song_dir / name).is_file() and (song_dir / name).stat().st_size > 0
               for name in REQUIRED_SONG_FILES)


def song_size_mb(song_dir: Path) -> float:
    return round(sum(p.stat().st_size for p in song_dir.iterdir() if p.is_file()) / (1024 * 1024), 2)


def rebuild_catalog_manifest() -> list[dict]:
    entries: list[dict] = []
    if not SONGS_DIR.exists():
        return entries

    for meta_file in sorted(SONGS_DIR.rglob("meta.json")):
        try:
            meta = json.loads(meta_file.read_text(encoding="utf-8"))
            song_dir = meta_file.parent
            slug = meta.get("slug") or song_dir.name
            genre = meta.get("genre") or song_dir.parent.name
            if not is_complete_song(song_dir):
                continue
            size_mb = song_size_mb(song_dir)

            entries.append({
                "slug": slug,
                "title": meta.get("title", slug),
                "genre": genre,
                "requested_by": meta.get("requested_by", DEFAULT_REQUESTED_BY),
                "language": meta.get("language", ""),
                "duration_sec": meta.get("duration_sec", 0.0),
                "size_mb": size_mb,
                "has_cover": (song_dir / "cover.jpg").exists(),
                "song_path": song_dir.relative_to(ACERVO_DIR).as_posix(),
            })
        except Exception:
            continue

    entries.sort(key=lambda x: x["title"].lower())
    MANIFEST_FILE.write_text(
        json.dumps(
            {
                "updated_at": datetime.now(timezone.utc).isoformat(),
                "total_songs": len(entries),
                "songs": entries,
            },
            ensure_ascii=False,
            indent=2,
        ),
        encoding="utf-8",
    )
    return entries


def update_progress_report(
    total_unique_catalog: int,
    done_total: int,
    failed_total: int,
    session_done: int,
    session_elapsed: float,
) -> str:
    pct = (done_total / total_unique_catalog * 100.0) if total_unique_catalog else 100.0
    remaining = max(0, total_unique_catalog - done_total)
    avg_sec = (session_elapsed / session_done) if session_done > 0 else 0.0
    eta_sec = remaining * avg_sec

    by_genre: dict[str, int] = {}
    if MANIFEST_FILE.exists():
        try:
            songs = json.loads(MANIFEST_FILE.read_text(encoding="utf-8")).get("songs", [])
            for s in songs:
                g = s.get("genre", "Outros")
                by_genre[g] = by_genre.get(g, 0) + 1
        except Exception:
            pass

    report = {
        "updated_at": datetime.now(timezone.utc).isoformat(),
        "done": done_total,
        "total_unique": total_unique_catalog,
        "remaining": remaining,
        "percent": round(pct, 2),
        "failed": failed_total,
        "avg_sec_per_song": round(avg_sec, 1),
        "eta_formatted": format_duration_hms(eta_sec) if session_done > 0 else "calculando...",
        "by_genre": dict(sorted(by_genre.items(), key=lambda x: x[1], reverse=True)),
    }
    PROGRESS_FILE.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")

    bar_len = 24
    filled = int(bar_len * pct / 100.0)
    bar = "█" * filled + "░" * (bar_len - filled)
    return (
        f"    [GERAL] [{bar}] {done_total}/{total_unique_catalog} ({pct:.1f}%) | "
        f"Faltam: {remaining} | Média: {avg_sec:.0f}s/música | ETA: {report['eta_formatted']}"
    )


def load_metadata_cache() -> dict:
    try:
        payload = json.loads(METADATA_CACHE_FILE.read_text(encoding="utf-8"))
        if payload.get("version") == METADATA_CACHE_VERSION and isinstance(payload.get("entries"), dict):
            return payload["entries"]
    except (OSError, ValueError, AttributeError):
        pass
    return {}


def save_metadata_cache(entries: dict) -> None:
    temp = METADATA_CACHE_FILE.with_suffix(".json.tmp")
    temp.write_text(json.dumps({"version": METADATA_CACHE_VERSION, "entries": entries}, ensure_ascii=False, indent=2), encoding="utf-8")
    temp.replace(METADATA_CACHE_FILE)


def inspect_cached_metadata(file_path: Path, cache: dict) -> tuple[dict, bool]:
    key = str(file_path.absolute())
    stat = file_path.stat()
    fingerprint = [stat.st_size, stat.st_mtime_ns]
    entry = cache.get(key)
    if isinstance(entry, dict) and entry.get("fingerprint") == fingerprint:
        meta = entry.get("metadata")
        if isinstance(meta, dict) and all(k in meta for k in ("title", "artist", "track", "genre", "duration_sec")):
            return meta, True
    meta = inspect_audio_metadata(file_path)
    if meta["duration_sec"] > 0:
        cache[key] = {"fingerprint": fingerprint, "metadata": meta}
    else:
        cache.pop(key, None)
    return meta, False


def index_existing_songs() -> dict[str, Path]:
    result = {}
    for meta_file in sorted(SONGS_DIR.rglob("meta.json")):
        try:
            song_dir = meta_file.parent
            if is_complete_song(song_dir):
                meta = json.loads(meta_file.read_text(encoding="utf-8"))
                result.setdefault(meta.get("slug") or song_dir.name, song_dir)
        except (OSError, ValueError, AttributeError, TypeError):
            continue
    return result


def collect_audio_files(root: Path, folder_filter: str | None = None) -> list[Path]:
    files: list[Path] = []
    for p in sorted(root.rglob("*")):
        if p.is_file() and p.suffix.lower() in AUDIO_EXTENSIONS:
            if folder_filter and folder_filter.lower() not in str(p.parent).lower():
                continue
            files.append(p)
    return files


def process_single_local_track(
    audio_path: Path,
    meta_info: dict,
    requested_by: str = DEFAULT_REQUESTED_BY,
    chorus_immersion: bool = True,
    chorus_mult: float = 1.0,
) -> Path:
    display_title = meta_info["title"]
    genre = meta_info["genre"]
    slug = slugify(display_title)

    genre_folder = folder_safe_name(genre)
    final_song_dir = SONGS_DIR / genre_folder / slug

    work_dir = TEMP_DIR / slug
    if work_dir.exists():
        shutil.rmtree(work_dir, ignore_errors=True)
    work_dir.mkdir(parents=True, exist_ok=True)

    try:
        track_start = stage_start = time.perf_counter()
        print(f"    [1/5] Separando voz e instrumental (Demucs)...")
        vocals_path, inst_path = separate_audio(audio_path, work_dir)

        print(f"[PERFORMANCE] Demucs: {time.perf_counter() - stage_start:.2f}s")
        stage_start = time.perf_counter()
        print(f"    [2/5] Extraindo melodia (gabarito MIDI)...")
        melody_json_path = Path(extract_melody(vocals_path, work_dir))

        print(f"[PERFORMANCE] Pitch: {time.perf_counter() - stage_start:.2f}s")
        stage_start = time.perf_counter()
        print(f"    [3/5] Gerando letra sincronizada (Whisper)...")
        lyrics_path_raw, detected_lang = transcribe_lyrics(vocals_path, work_dir, language="auto")

        print(f"[PERFORMANCE] Whisper: {time.perf_counter() - stage_start:.2f}s")
        stage_start = time.perf_counter()
        print(f"    [4/5] Refinando letra com PLN / Busca Online (LRCLIB + spaCy)...")
        lyrics_json_path = Path(lyrics_path_raw)
        raw_payload = json.loads(lyrics_json_path.read_text(encoding="utf-8"))
        if isinstance(raw_payload, list):
            raw_payload = {"language": detected_lang, "lines": raw_payload}
        refined_payload = postprocess_lyrics(raw_payload, song_query=_canonical_title(display_title))
        lyrics_json_path.write_text(json.dumps(refined_payload, ensure_ascii=False, indent=2), encoding="utf-8")

        prune_phantom_melody_notes(lyrics_json_path, melody_json_path)

        print(f"[PERFORMANCE] PLN + filtro de notas: {time.perf_counter() - stage_start:.2f}s")
        stage_start = time.perf_counter()
        print(f"    [5/5] Mixando ad-libs ({genre}) e salvando arquivos locais...")
        mix_adlibs_into_instrumental(
            vocals_path,
            inst_path,
            lyrics_json_path,
            genre=genre,
            chorus_immersion=chorus_immersion,
            chorus_mult=chorus_mult,
        )

        print(f"[PERFORMANCE] Mixagem: {time.perf_counter() - stage_start:.2f}s")
        stage_start = time.perf_counter()
        ogg_path = work_dir / "instrumental.ogg"
        compress_audio_to_ogg(inst_path, ogg_path, bitrate="128k")

        cover_path = work_dir / "cover.jpg"
        has_cover = extract_cover_image(audio_path, cover_path)

        meta_payload = {
            "slug": slug,
            "title": display_title,
            "requested_by": requested_by,
            "genre": genre,
            "language": refined_payload.get("language", detected_lang or ""),
            "duration_sec": meta_info["duration_sec"],
            "chorus_immersion": chorus_immersion,
            "chorus_mult": chorus_mult,
            "created_at": datetime.now(timezone.utc).isoformat(),
            "source_file": audio_path.name,
        }
        meta_json_path = work_dir / "meta.json"
        meta_json_path.write_text(json.dumps(meta_payload, ensure_ascii=False, indent=2), encoding="utf-8")

        final_song_dir.mkdir(parents=True, exist_ok=True)

        bundle_files = [lyrics_json_path, melody_json_path, ogg_path, meta_json_path]
        if has_cover:
            bundle_files.append(cover_path)

        for bf in bundle_files:
            shutil.copy2(bf, final_song_dir / bf.name)

        print(f"[PERFORMANCE] Exportação local: {time.perf_counter() - stage_start:.2f}s")
        stage_start = time.perf_counter()
        print(f"[PERFORMANCE] Total: {time.perf_counter() - track_start:.2f}s")
        return final_song_dir

    finally:
        shutil.rmtree(work_dir, ignore_errors=True)


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Processa playlists locais para o acervo KaraoGO! (100% offline, sem envio ao Supabase)."
    )
    parser.add_argument(
        "--run",
        action="store_true",
        help="Executa o processamento real. Sem --run, roda apenas o diagnóstico.",
    )
    parser.add_argument(
        "--limit",
        type=int,
        default=0,
        help="Limita a quantidade de músicas novas a processar nesta execução (ex: --limit 2).",
    )
    parser.add_argument(
        "--folder",
        type=str,
        default=None,
        help="Filtra por uma subpasta específica dentro de Playlists.",
    )
    parser.add_argument(
        "--requested-by",
        type=str,
        default=DEFAULT_REQUESTED_BY,
        help=f"Nome do autor gravado em meta.json (padrão: {DEFAULT_REQUESTED_BY}).",
    )
    parser.add_argument(
        "--no-chorus",
        action="store_true",
        help="Desativa a guia vocal no refrão.",
    )
    parser.add_argument(
        "--chorus-mult",
        type=float,
        default=1.0,
        help="Intensidade do refrão cantado (padrão: 1.0 = Baixo, 1.25 = Médio, 1.35 = Alto).",
    )
    parser.add_argument("--refresh-metadata", action="store_true", help="Reconstrói os metadados dos arquivos selecionados.")
    args = parser.parse_args()
    if args.limit < 0:
        parser.error("--limit deve ser maior ou igual a zero")

    if not PLAYLISTS_DIR.exists():
        print(f"[ERRO] Pasta de playlists não encontrada: {PLAYLISTS_DIR}")
        sys.exit(1)

    ACERVO_DIR.mkdir(parents=True, exist_ok=True)
    SONGS_DIR.mkdir(parents=True, exist_ok=True)
    TEMP_DIR.mkdir(parents=True, exist_ok=True)

    preparation_start = time.perf_counter()
    audio_files = collect_audio_files(PLAYLISTS_DIR, folder_filter=args.folder)
    state = load_batch_state()
    completed_slugs = set(index_existing_songs())
    state["completed_slugs"] = sorted(completed_slugs)

    print("=== KaraoGO! - Gerador Local de Acervo por Gênero ===")
    print(f"Pasta de origem:   {PLAYLISTS_DIR}")
    print(f"Saída das músicas: {SONGS_DIR}")
    print(f"Autor requisição:  {args.requested_by}")
    print(f"Arquivos achados:  {len(audio_files)}")
    print(f"Modo:              {'EXECUÇÃO REAL' if args.run else 'DIAGNÓSTICO (use --run para processar)'}\n")

    if not audio_files:
        print("Nenhum arquivo de áudio encontrado.")
        return

    genre_counts: dict[str, int] = {}
    unique_pending: list[tuple[Path, dict, str]] = []
    all_unique_slugs: set[str] = set()
    cache = load_metadata_cache()
    hits = misses = duplicates = 0
    print(f"[PREPARAÇÃO] {len(completed_slugs)} músicas locais indexadas. Analisando metadados...", flush=True)

    try:
        for idx, file_path in enumerate(audio_files, start=1):
            if args.refresh_metadata:
                cache.pop(str(file_path.absolute()), None)
            meta, hit = inspect_cached_metadata(file_path, cache)
            hits += int(hit)
            misses += int(not hit)
            if not hit and misses % 25 == 0:
                save_metadata_cache(cache)
            if idx % 100 == 0 or idx == len(audio_files):
                print(f"[PREPARAÇÃO] {idx}/{len(audio_files)} | Cache: {hits} | Novos: {misses}", flush=True)
            slug = slugify(meta["title"])
            if slug in all_unique_slugs:
                duplicates += 1
                continue
            all_unique_slugs.add(slug)
            g = meta["genre"]
            genre_counts[g] = genre_counts.get(g, 0) + 1
            if idx <= 30:
                print(f"{idx}. [{g}] {meta['title']} ({meta['duration_sec']}s)")
            if slug not in completed_slugs:
                unique_pending.append((file_path, meta, slug))
    finally:
        save_metadata_cache(cache)

    already_done = len(completed_slugs & all_unique_slugs)
    print(f"[PERFORMANCE] Preparação: {time.perf_counter() - preparation_start:.2f}s | Cache: {hits} | Novos: {misses} | Duplicatas: {duplicates}")

    total_unique_all = len(all_unique_slugs)
    est_mb = len(unique_pending) * 3.5
    print("\n=== DISTRIBUIÇÃO DETECTADA POR GÊNERO ===")
    for g_name, count in sorted(genre_counts.items(), key=lambda x: x[1], reverse=True):
        print(f"- {g_name:<15} : {count} músicas")

    print(f"\nTotal único no acervo: {total_unique_all} | Já prontos: {already_done} | Pendentes: {len(unique_pending)}")
    print(f"Espaço estimado pendente: ~{est_mb:.1f} MB (~{est_mb / 1024:.2f} GB)")

    if not args.run:
        rebuild_catalog_manifest()
        update_progress_report(
            total_unique_catalog=total_unique_all,
            done_total=len(completed_slugs & all_unique_slugs),
            failed_total=len(state.get("failed_files", {})),
            session_done=0,
            session_elapsed=0.0,
        )
        print("\nDiagnóstico concluído. Rode com '--run' para iniciar o processamento.")
        return

    processed_count = 0
    failed_count = 0
    session_start = time.perf_counter()

    for idx, (file_path, meta, slug) in enumerate(unique_pending, start=1):
        if args.limit > 0 and idx > args.limit:
            print(f"\nLimite de {args.limit} músicas atingido para esta execução.")
            break

        print(f"\n[LOTE {idx}/{len(unique_pending)}] Processando: {meta['title']}")
        print(f"    Gênero: {meta['genre']} | Slug: {slug}")

        track_start = time.perf_counter()
        try:
            song_out = process_single_local_track(
                audio_path=file_path,
                meta_info=meta,
                requested_by=args.requested_by,
                chorus_immersion=not args.no_chorus,
                chorus_mult=args.chorus_mult,
            )
            completed_slugs.add(slug)
            state["completed_slugs"] = sorted(completed_slugs)
            state.get("failed_files", {}).pop(file_path.name, None)
            save_batch_state(state)
            rebuild_catalog_manifest()

            processed_count += 1
            track_elapsed = time.perf_counter() - track_start
            session_elapsed = time.perf_counter() - session_start
            done_now = len(completed_slugs & all_unique_slugs)
            size_mb = song_size_mb(song_out)

            print(f"    [OK] Concluída em {track_elapsed:.1f}s -> {song_out.relative_to(ACERVO_DIR)} ({size_mb:.2f} MB)")
            print(
                update_progress_report(
                    total_unique_catalog=total_unique_all,
                    done_total=done_now,
                    failed_total=len(state.get("failed_files", {})),
                    session_done=processed_count,
                    session_elapsed=session_elapsed,
                )
            )
        except Exception as exc:
            failed_count += 1
            state.setdefault("failed_files", {})[file_path.name] = str(exc)
            save_batch_state(state)
            print(f"    [FALHA] {file_path.name}: {exc}")

    rebuild_catalog_manifest()
    update_progress_report(total_unique_catalog=total_unique_all, done_total=len(completed_slugs & all_unique_slugs), failed_total=len(state.get("failed_files", {})), session_done=processed_count, session_elapsed=time.perf_counter() - session_start)
    shutil.rmtree(TEMP_DIR, ignore_errors=True)
    TEMP_DIR.mkdir(parents=True, exist_ok=True)

    print("\n=== RESUMO DA EXECUÇÃO ===")
    print(f"Novas processadas nesta sessão: {processed_count}")
    print(f"Concluídas no total:            {len(completed_slugs & all_unique_slugs)}/{total_unique_all}")
    print(f"Falhas nesta sessão:            {failed_count}")
    print(f"Relatório de progresso:         {PROGRESS_FILE}")
    print(f"Catálogo local atualizado:      {MANIFEST_FILE}")


if __name__ == "__main__":
    main()