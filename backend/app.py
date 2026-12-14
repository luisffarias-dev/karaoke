import os
import re
import sys
import json
import uuid
import site
import shutil
import asyncio
import zipfile
import traceback
import subprocess
import unicodedata
from pathlib import Path
from datetime import datetime, timezone, timedelta
from concurrent.futures import ThreadPoolExecutor
from contextlib import asynccontextmanager
from typing import Optional

import spaces
import gradio as gr
import requests
from fastapi import FastAPI, HTTPException, Request, UploadFile, File, Form, Query
from fastapi.responses import FileResponse, JSONResponse, RedirectResponse
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel, HttpUrl

BASE_DIR = Path(__file__).resolve().parent

for _candidate in (BASE_DIR / ".env", BASE_DIR / ".env.txt"):
    if _candidate.exists():
        for _line in _candidate.read_text(encoding="utf-8-sig").splitlines():
            _line = _line.strip()
            if _line and not _line.startswith("#") and "=" in _line:
                _k, _v = _line.split("=", 1)
                os.environ[_k.strip().lstrip("$env:")] = _v.strip().strip('"').strip("'")
        break

INPUT_DIR = BASE_DIR / "input"
TEMP_SONGS_DIR = Path(os.getenv("TEMP_SONGS_DIR", str(BASE_DIR / "temp_songs")))
LEGACY_OUTPUT_DIR = BASE_DIR / "output"
CACHE_DIR = BASE_DIR / ".zip_cache"
JOBS_FILE = BASE_DIR / "jobs_state.json"
LOCAL_INITIAL_MANIFEST = BASE_DIR / "initial_catalog.json"

MAX_TEMP_SONGS = int(os.getenv("MAX_TEMP_SONGS", "40"))
MAX_TEMP_MB = float(os.getenv("MAX_TEMP_MB", "750"))
TEMP_TTL_HOURS = float(os.getenv("TEMP_TTL_HOURS", "24"))

SUPABASE_URL = os.getenv("SUPABASE_URL", "").strip().rstrip("/")
SUPABASE_SERVICE_KEY = os.getenv("SUPABASE_SERVICE_ROLE_KEY", "").strip()
SUPABASE_BUCKET = os.getenv("SUPABASE_BUCKET", "karaoke-songs").strip()
SUPABASE_INITIAL_PREFIX = os.getenv("SUPABASE_INITIAL_PREFIX", "initial").strip().strip("/")
SUPABASE_TEMP_PREFIX = os.getenv("SUPABASE_TEMP_PREFIX", "temp").strip().strip("/")
YOUTUBE_PROXY_URL = os.getenv("YOUTUBE_PROXY_URL", "").strip()

for d in (INPUT_DIR, TEMP_SONGS_DIR, LEGACY_OUTPUT_DIR, CACHE_DIR):
    d.mkdir(parents=True, exist_ok=True)

executor = ThreadPoolExecutor(max_workers=1)


# ==============================================================================
# CLIENTE SUPABASE (POSTGRES REST + STORAGE)
# ==============================================================================

def supabase_enabled() -> bool:
    return bool(SUPABASE_URL and SUPABASE_SERVICE_KEY)


def _sb_headers(content_type: str = "application/json", prefer: Optional[str] = None) -> dict:
    h = {
        "apikey": SUPABASE_SERVICE_KEY,
        "Authorization": f"Bearer {SUPABASE_SERVICE_KEY}",
        "Content-Type": content_type,
    }
    if prefer:
        h["Prefer"] = prefer
    return h


def sb_public_url(remote_path: str) -> str:
    return f"{SUPABASE_URL}/storage/v1/object/public/{SUPABASE_BUCKET}/{remote_path.lstrip('/')}"


def sb_upsert_job(job_data: dict) -> None:
    if not supabase_enabled():
        return
    try:
        payload = {
            "job_id": job_data["job_id"],
            "url": job_data.get("url"),
            "slug": job_data.get("slug"),
            "title": job_data.get("title"),
            "requested_by": job_data.get("requested_by", "KaraoGO!"),
            "genre": job_data.get("genre", "Outros"),
            "status": job_data.get("status", "queued"),
            "progress": int(job_data.get("progress", 0)),
            "message": job_data.get("message", ""),
            "error": job_data.get("error"),
            "updated_at": datetime.now(timezone.utc).isoformat(),
        }
        requests.post(
            f"{SUPABASE_URL}/rest/v1/karaoke_jobs?on_conflict=job_id",
            headers=_sb_headers(prefer="resolution=merge-duplicates,return=minimal"),
            json=payload,
            timeout=10,
        )
    except Exception as exc:
        print(f"[SUPABASE WARN] Falha ao sincronizar job: {exc}", flush=True)


def sb_get_job(job_id: str) -> Optional[dict]:
    if not supabase_enabled():
        return None
    try:
        res = requests.get(
            f"{SUPABASE_URL}/rest/v1/karaoke_jobs?job_id=eq.{job_id}&select=*",
            headers=_sb_headers(),
            timeout=10,
        )
        if res.ok and res.json():
            return res.json()[0]
    except Exception as exc:
        print(f"[SUPABASE WARN] Falha ao ler job: {exc}", flush=True)
    return None


def sb_upload_file(local_path: Path, remote_path: str, mime_type: str) -> Optional[str]:
    if not supabase_enabled() or not local_path.exists():
        return None
    try:
        with open(local_path, "rb") as f:
            data = f.read()
        url = f"{SUPABASE_URL}/storage/v1/object/{SUPABASE_BUCKET}/{remote_path}"
        res = requests.post(
            url,
            headers={
                "apikey": SUPABASE_SERVICE_KEY,
                "Authorization": f"Bearer {SUPABASE_SERVICE_KEY}",
                "Content-Type": mime_type,
                "x-upsert": "true",
            },
            data=data,
            timeout=60,
        )
        if not res.ok:
            print(f"[SUPABASE STORAGE ERR] {remote_path}: {res.status_code} {res.text}", flush=True)
            return None
        return sb_public_url(remote_path)
    except Exception as exc:
        print(f"[SUPABASE STORAGE EXC] {remote_path}: {exc}", flush=True)
        return None


def sb_upsert_song(song_row: dict) -> None:
    if not supabase_enabled():
        return
    try:
        requests.post(
            f"{SUPABASE_URL}/rest/v1/karaoke_songs?on_conflict=slug",
            headers=_sb_headers(prefer="resolution=merge-duplicates,return=minimal"),
            json=song_row,
            timeout=10,
        )
    except Exception as exc:
        print(f"[SUPABASE WARN] Falha ao salvar música no DB: {exc}", flush=True)


def _is_expired_iso(iso_str: Optional[str]) -> bool:
    if not iso_str:
        return False
    try:
        dt = datetime.fromisoformat(iso_str.replace("Z", "+00:00"))
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return (datetime.now(timezone.utc) - dt) > timedelta(hours=TEMP_TTL_HOURS)
    except Exception:
        return False


def sb_list_temp_songs(include_expired: bool = False) -> list[dict]:
    if not supabase_enabled():
        return []
    try:
        res = requests.get(
            f"{SUPABASE_URL}/rest/v1/karaoke_songs?source=eq.temp&select=*&order=created_at.desc",
            headers=_sb_headers(),
            timeout=10,
        )
        if res.ok:
            rows = res.json()
            if include_expired:
                return rows
            return [r for r in rows if not _is_expired_iso(r.get("created_at"))]
    except Exception as exc:
        print(f"[SUPABASE WARN] Falha ao listar músicas temp: {exc}", flush=True)
    return []


def load_static_initial_catalog() -> list[dict]:
    raw_list: list[dict] = []

    if supabase_enabled():
        try:
            res = requests.get(
                sb_public_url(f"{SUPABASE_INITIAL_PREFIX}/catalog.json"),
                timeout=8,
            )
            if res.ok:
                decoded = res.json()
                raw_list = decoded.get("songs", decoded) if isinstance(decoded, dict) else decoded
        except Exception as exc:
            print(f"[INITIAL CATALOG WARN] Falha ao ler catalog.json do Supabase: {exc}", flush=True)

    if not raw_list and LOCAL_INITIAL_MANIFEST.exists():
        try:
            decoded = json.loads(LOCAL_INITIAL_MANIFEST.read_text(encoding="utf-8"))
            raw_list = decoded.get("songs", decoded) if isinstance(decoded, dict) else decoded
        except Exception:
            raw_list = []

    normalized = []
    for item in raw_list:
        slug = (item.get("slug") or "").strip()
        if not slug:
            continue
        bundle_url = item.get("bundle_url") or (
            sb_public_url(f"{SUPABASE_INITIAL_PREFIX}/{slug}/bundle.zip") if supabase_enabled() else ""
        )
        cover_url = item.get("cover_url") or (
            sb_public_url(f"{SUPABASE_INITIAL_PREFIX}/{slug}/cover.jpg") if supabase_enabled() else ""
        )
        normalized.append({
            "slug": slug,
            "title": item.get("title") or slug.replace("_", " ").title(),
            "requested_by": item.get("requested_by") or "Sistema",
            "genre": item.get("genre") or "Pop",
            "language": item.get("language", ""),
            "duration_sec": float(item.get("duration_sec", 0)),
            "size_mb": float(item.get("size_mb", 3.5)),
            "source": "initial",
            "has_cover": bool(item.get("has_cover", True)),
            "bundle_url": bundle_url,
            "cover_url": cover_url,
        })
    return normalized


def find_static_initial_song(slug: str) -> Optional[dict]:
    for s in load_static_initial_catalog():
        if s["slug"] == slug:
            return s
    return None


def sb_get_temp_song(slug: str) -> Optional[dict]:
    if not supabase_enabled():
        return None
    try:
        res = requests.get(
            f"{SUPABASE_URL}/rest/v1/karaoke_songs?slug=eq.{slug}&select=*",
            headers=_sb_headers(),
            timeout=10,
        )
        if res.ok and res.json():
            row = res.json()[0]
            if not _is_expired_iso(row.get("created_at")):
                return row
    except Exception:
        pass
    return None


def sb_delete_temp_song(slug: str) -> None:
    if not supabase_enabled():
        return
    try:
        requests.delete(
            f"{SUPABASE_URL}/rest/v1/karaoke_songs?slug=eq.{slug}",
            headers=_sb_headers(),
            timeout=10,
        )
        requests.delete(
            f"{SUPABASE_URL}/rest/v1/karaoke_jobs?slug=eq.{slug}",
            headers=_sb_headers(),
            timeout=10,
        )
        prefix = f"{SUPABASE_TEMP_PREFIX}/{slug}"
        files = [
            f"{prefix}/bundle.zip",
            f"{prefix}/cover.jpg",
            f"{prefix}/instrumental.ogg",
            f"{prefix}/lyrics.json",
            f"{prefix}/melody.json",
            f"{prefix}/meta.json",
        ]
        requests.delete(
            f"{SUPABASE_URL}/storage/v1/object/{SUPABASE_BUCKET}",
            headers=_sb_headers(),
            json={"prefixes": files},
            timeout=15,
        )
    except Exception as exc:
        print(f"[SUPABASE WARN] Falha ao excluir temp do Supabase: {exc}", flush=True)


def cleanup_expired_temp_songs() -> list[str]:
    removed: list[str] = []

    for row in sb_list_temp_songs(include_expired=True):
        slug = row.get("slug")
        if slug and _is_expired_iso(row.get("created_at")):
            print(f"[TTL CLEANUP] Removendo música expirada (> {TEMP_TTL_HOURS}h): {slug}", flush=True)
            sb_delete_temp_song(slug)
            local_dir = TEMP_SONGS_DIR / slug
            if local_dir.exists():
                shutil.rmtree(local_dir, ignore_errors=True)
            zip_cache = CACHE_DIR / f"{slug}.zip"
            if zip_cache.exists():
                zip_cache.unlink()
            removed.append(slug)

    if TEMP_SONGS_DIR.exists():
        cutoff = datetime.now(timezone.utc) - timedelta(hours=TEMP_TTL_HOURS)
        for d in TEMP_SONGS_DIR.iterdir():
            if not d.is_dir():
                continue
            mtime = datetime.fromtimestamp(d.stat().st_mtime, tz=timezone.utc)
            if mtime < cutoff:
                shutil.rmtree(d, ignore_errors=True)
                zip_cache = CACHE_DIR / f"{d.name}.zip"
                if zip_cache.exists():
                    zip_cache.unlink()
                if d.name not in removed:
                    removed.append(d.name)

    return removed


# ==============================================================================
# FASTAPI LIFESPAN & MIDDLEWARES
# ==============================================================================

@asynccontextmanager
async def lifespan(app: FastAPI):
    cleanup_expired_temp_songs()

    async def _periodic_ttl_worker():
        while True:
            await asyncio.sleep(3600)
            try:
                cleanup_expired_temp_songs()
            except Exception as exc:
                print(f"[TTL WORKER WARN] {exc}", flush=True)

    task = asyncio.create_task(_periodic_ttl_worker())
    yield
    task.cancel()


app = FastAPI(title="KaraoGO! Bridge API", version="6.1.0", lifespan=lifespan)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)


@app.middleware("http")
async def log_requests(request: Request, call_next):
    client_host = request.client.host if request.client else "unknown"
    print(f"[HTTP REQ] {request.method} {request.url.path} <- {client_host}", flush=True)
    try:
        return await call_next(request)
    except Exception as exc:
        traceback.print_exc()
        return JSONResponse(status_code=500, content={"detail": str(exc)})


# ==============================================================================
# MODELOS E UTILITÁRIOS
# ==============================================================================

class AudioJobRequest(BaseModel):
    url: HttpUrl
    slug: Optional[str] = None
    custom_title: Optional[str] = None
    cover_url: Optional[str] = None
    language: Optional[str] = "auto"
    requested_by: Optional[str] = "KaraoGO!"
    genre: Optional[str] = "Outros"
    chorus_immersion: Optional[bool] = True
    chorus_mult: Optional[float] = 1.0  # 1.0 = Baixo, 1.25 = Médio, 1.35 = Alto


def _sanitize_chorus_mult(val: Optional[float]) -> float:
    if val is None:
        return 1.0
    try:
        v = float(val)
    except (TypeError, ValueError):
        return 1.0
    return max(0.0, min(2.0, round(v, 2)))


def slugify(text: str) -> str:
    text = unicodedata.normalize("NFKD", text).encode("ascii", "ignore").decode("ascii")
    text = re.sub(r"[^\w\s-]", "", text.lower())
    text = re.sub(r"[-\s]+", "_", text).strip("_")
    return text[:50] or f"song_{uuid.uuid4().hex[:6]}"


def _dir_size_bytes(folder: Path) -> int:
    total = 0
    for f in folder.rglob("*"):
        if f.is_file():
            total += f.stat().st_size
    return total


def enforce_temp_storage_limit(protected_slug: Optional[str] = None) -> list[str]:
    removed = []
    if not TEMP_SONGS_DIR.exists():
        return removed

    entries = [d for d in TEMP_SONGS_DIR.iterdir() if d.is_dir()]
    entries.sort(key=lambda d: d.stat().st_mtime)

    def total_temp_mb() -> float:
        return sum(_dir_size_bytes(d) for d in entries) / (1024 * 1024)

    while entries and (len(entries) > MAX_TEMP_SONGS or total_temp_mb() > MAX_TEMP_MB):
        oldest = entries[0]
        if protected_slug and oldest.name == protected_slug:
            if len(entries) == 1:
                break
            oldest = entries[1]
        entries.remove(oldest)
        shutil.rmtree(oldest, ignore_errors=True)
        zip_cache = CACHE_DIR / f"{oldest.name}.zip"
        if zip_cache.exists():
            zip_cache.unlink()
        removed.append(oldest.name)

    return removed


def load_jobs() -> dict:
    if not JOBS_FILE.exists():
        return {}
    try:
        return json.loads(JOBS_FILE.read_text(encoding="utf-8"))
    except Exception:
        return {}


def save_jobs(jobs: dict) -> None:
    JOBS_FILE.write_text(json.dumps(jobs, ensure_ascii=False, indent=2), encoding="utf-8")


def update_job(job_id: str, **fields) -> None:
    jobs = load_jobs()
    if job_id in jobs:
        jobs[job_id].update(fields)
        jobs[job_id]["updated_at"] = datetime.now(timezone.utc).isoformat()
        save_jobs(jobs)
        sb_upsert_job(jobs[job_id])


def ensure_compressed_audio(song_dir: Path) -> Path:
    ogg_path = song_dir / "instrumental.ogg"
    wav_path = song_dir / "instrumental.wav"

    if ogg_path.exists():
        return ogg_path

    if wav_path.exists():
        subprocess.run(
            [
                "ffmpeg", "-y", "-i", str(wav_path),
                "-c:a", "libvorbis", "-q:a", "5",
                str(ogg_path),
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        return ogg_path

    raise FileNotFoundError("Áudio instrumental não encontrado.")


def generate_compact_cover(raw_thumb: Optional[Path], dest_cover: Path) -> bool:
    if not raw_thumb or not raw_thumb.exists():
        return False
    try:
        subprocess.run(
            [
                "ffmpeg", "-y", "-i", str(raw_thumb),
                "-vf", "scale=300:300:force_original_aspect_ratio=increase,crop=300:300",
                "-q:v", "4",
                str(dest_cover),
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        return dest_cover.exists()
    except Exception:
        return False

def fetch_deezer_cover(title: str, dest_path: Path) -> bool:
    """Busca a capa oficial do álbum na Deezer pelo título e salva em dest_path."""
    clean_q = re.sub(r"\.(mp3|wav|ogg|m4a|flac)$", "", title or "", flags=re.IGNORECASE).strip()
    if len(clean_q) < 2:
        return False
    try:
        res = requests.get(
            "https://api.deezer.com/search",
            params={"q": clean_q, "limit": 1},
            timeout=5,
        )
        data = res.json().get("data", []) if res.ok else []
        if data:
            album = data[0].get("album") or {}
            cover_url = album.get("cover_big") or album.get("cover_medium")
            if cover_url:
                img = requests.get(cover_url, timeout=8)
                if img.ok and "image" in img.headers.get("content-type", ""):
                    dest_path.write_bytes(img.content)
                    return True
    except Exception:
        pass
    return False

def prune_phantom_melody_notes(song_dir: Path) -> None:
    lyrics_file = song_dir / "lyrics.json"
    melody_file = song_dir / "melody.json"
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
    except Exception as exc:
        print(f"[PRUNE WARN] Falha ao limpar notas fantasmas: {exc}", flush=True)


def build_song_zip(song_dir: Path, slug: str) -> Path:
    audio_path = ensure_compressed_audio(song_dir)
    zip_path = CACHE_DIR / f"{slug}.zip"
    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.write(song_dir / "lyrics.json", arcname="lyrics.json")
        zf.write(song_dir / "melody.json", arcname="melody.json")
        zf.write(song_dir / "meta.json", arcname="meta.json")
        zf.write(audio_path, arcname="instrumental.ogg")
        if (song_dir / "cover.jpg").exists():
            zf.write(song_dir / "cover.jpg", arcname="cover.jpg")
    return zip_path


def read_or_build_meta(
    song_dir: Path,
    default_title: Optional[str] = None,
    requested_by: Optional[str] = None,
    genre: Optional[str] = None,
    source: str = "temp",
    chorus_immersion: Optional[bool] = None,
    chorus_mult: Optional[float] = None,
) -> dict:
    meta_file = song_dir / "meta.json"
    meta = {}
    if meta_file.exists():
        try:
            meta = json.loads(meta_file.read_text(encoding="utf-8"))
        except Exception:
            meta = {}

    if default_title and default_title.strip():
        meta["title"] = default_title.strip()
    elif not meta.get("title"):
        meta["title"] = song_dir.name.replace("_", " ").title()

    meta["slug"] = song_dir.name
    meta["source"] = source
    meta["has_cover"] = (song_dir / "cover.jpg").exists()

    if requested_by and requested_by.strip():
        meta["requested_by"] = requested_by.strip()
    elif not meta.get("requested_by"):
        meta["requested_by"] = "Sistema" if source == "initial" else "KaraoGO!"

    if genre and genre.strip():
        meta["genre"] = genre.strip()
    elif not meta.get("genre"):
        meta["genre"] = "Outros"

    if chorus_immersion is not None:
        meta["chorus_immersion"] = bool(chorus_immersion)
    elif "chorus_immersion" not in meta:
        meta["chorus_immersion"] = True

    if chorus_mult is not None:
        meta["chorus_mult"] = _sanitize_chorus_mult(chorus_mult)
    elif "chorus_mult" not in meta:
        meta["chorus_mult"] = 1.0

    if not meta.get("language") and (song_dir / "lyrics.json").exists():
        try:
            ldata = json.loads((song_dir / "lyrics.json").read_text(encoding="utf-8"))
            if isinstance(ldata, dict):
                meta["language"] = ldata.get("language", "")
        except Exception:
            pass

    if not meta.get("duration_sec") and (song_dir / "melody.json").exists():
        try:
            mdata = json.loads((song_dir / "melody.json").read_text(encoding="utf-8"))
            if isinstance(mdata, list) and mdata:
                last = mdata[-1]
                meta["duration_sec"] = round(float(last.get("time", 0)) + float(last.get("duration", 0)), 1)
        except Exception:
            pass

    if not meta.get("created_at"):
        meta["created_at"] = datetime.now(timezone.utc).isoformat()

    meta_file.write_text(json.dumps(meta, ensure_ascii=False, indent=2), encoding="utf-8")
    return meta


def finalize_and_publish_song(
    job_id: str,
    slug: str,
    title: str,
    duration: float,
    requested_by: str,
    genre: str = "Outros",
    raw_jpg: Optional[Path] = None,
    chorus_immersion: bool = True,
    chorus_mult: float = 1.0,
) -> None:
    update_job(job_id, status="compressing", progress=84, message="Limpando melodia, comprimindo áudio e gerando pacote...")

    produced_dir = LEGACY_OUTPUT_DIR / slug
    temp_song_dir = TEMP_SONGS_DIR / slug
    if temp_song_dir.exists():
        shutil.rmtree(temp_song_dir, ignore_errors=True)
    if produced_dir.exists():
        shutil.move(str(produced_dir), str(temp_song_dir))
    else:
        temp_song_dir.mkdir(parents=True, exist_ok=True)

    prune_phantom_melody_notes(temp_song_dir)
    ogg_path = ensure_compressed_audio(temp_song_dir)
    generate_compact_cover(raw_jpg, temp_song_dir / "cover.jpg")

    meta = read_or_build_meta(
        temp_song_dir,
        default_title=title,
        requested_by=requested_by,
        genre=genre,
        source="temp",
        chorus_immersion=chorus_immersion,
        chorus_mult=chorus_mult,
    )
    if duration > 0:
        meta["duration_sec"] = round(duration, 1)
        (temp_song_dir / "meta.json").write_text(json.dumps(meta, ensure_ascii=False, indent=2), encoding="utf-8")

    for tmp_in in INPUT_DIR.glob(f"{slug}.*"):
        tmp_in.unlink(missing_ok=True)
    for heavy_file in ["vocals.wav", "instrumental.wav"]:
        hf = temp_song_dir / heavy_file
        if hf.exists() and ogg_path.exists():
            hf.unlink()

    zip_path = build_song_zip(temp_song_dir, slug)
    size_mb = round(zip_path.stat().st_size / (1024 * 1024), 2)

    bundle_url = None
    cover_url = None

    if supabase_enabled():
        update_job(job_id, status="uploading_cloud", progress=93, message="Enviando bundle.zip e capa para Supabase Storage...")
        prefix = f"{SUPABASE_TEMP_PREFIX}/{slug}"
        bundle_url = sb_upload_file(zip_path, f"{prefix}/bundle.zip", "application/zip")
        if (temp_song_dir / "cover.jpg").exists():
            cover_url = sb_upload_file(temp_song_dir / "cover.jpg", f"{prefix}/cover.jpg", "image/jpeg")

        now_iso = datetime.now(timezone.utc).isoformat()
        sb_upsert_song({
            "slug": slug,
            "title": meta["title"],
            "requested_by": meta["requested_by"],
            "genre": meta["genre"],
            "language": meta.get("language", ""),
            "duration_sec": meta.get("duration_sec", 0),
            "size_mb": size_mb,
            "source": "temp",
            "has_cover": (temp_song_dir / "cover.jpg").exists(),
            "bundle_url": bundle_url,
            "audio_url": None,
            "cover_url": cover_url,
            "created_at": now_iso,
        })

    enforce_temp_storage_limit(protected_slug=slug)

    update_job(
        job_id,
        status="completed",
        progress=100,
        slug=slug,
        title=meta["title"],
        requested_by=meta["requested_by"],
        genre=meta["genre"],
        message="Pronta! Já aparece na TV Box para baixar e cantar.",
    )


# ==============================================================================
# BUSCA MULTI-FONTE (AUDIOMACK + SOUNDCLOUD + BILIBILI + INTERNET ARCHIVE)
# ==============================================================================

def _search_ytdlp_prefix(
    prefix: str,
    query: str,
    limit: int,
    source_tag: str,
    extra_args: Optional[list[str]] = None,
) -> list[dict]:
    cmd = [
        sys.executable,
        "-m",
        "yt_dlp",
        *(extra_args or []),
        "--dump-json",
        "--no-playlist",
        f"{prefix}{limit}:{query}",
    ]
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=22)
    except Exception:
        return []

    items = []
    for line in proc.stdout.splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            data = json.loads(line)
        except Exception:
            continue

        track_url = data.get("webpage_url") or data.get("url")
        if not track_url:
            continue

        if source_tag == "youtube" and not track_url.startswith("http"):
            track_url = f"https://www.youtube.com/watch?v={track_url}"

        if data.get("has_drm") is True:
            continue
        formats = data.get("formats") or []
        if formats and all(f.get("has_drm") is True for f in formats):
            continue

        duration = float(data.get("duration") or 0)
        if 0 < duration < 45 or duration > 900:
            continue

        thumb = data.get("thumbnail") or ""
        if not thumb and data.get("thumbnails"):
            thumb = data["thumbnails"][-1].get("url", "")
        if source_tag == "soundcloud" and thumb:
            thumb = thumb.replace("-large.", "-t300x300.")

        items.append({
            "id": f"{source_tag}_{data.get('id') or uuid.uuid4().hex[:8]}",
            "title": (data.get("title") or "").strip(),
            "artist": (
                data.get("uploader")
                or data.get("channel")
                or data.get("artist")
                or source_tag.title()
            ).strip(),
            "duration": round(duration),
            "thumbnail": thumb,
            "url": track_url,
            "source": source_tag,
        })
    return items


def _search_internet_archive(query: str, limit: int = 5) -> list[dict]:
    try:
        res = requests.get(
            "https://archive.org/advancedsearch.php",
            params={
                "q": f'mediatype:(audio) AND title:("{query}")',
                "fl[]": ["identifier", "title", "creator"],
                "rows": limit,
                "page": 1,
                "output": "json",
            },
            timeout=10,
        )
        if not res.ok:
            return []
        docs = res.json().get("response", {}).get("docs", [])
        results = []
        for doc in docs:
            ident = doc.get("identifier")
            if not ident:
                continue
            creator = doc.get("creator")
            if isinstance(creator, list):
                creator = ", ".join(str(c) for c in creator)
            results.append({
                "id": f"archive_{ident}",
                "title": str(doc.get("title") or ident).strip(),
                "artist": str(creator or "Internet Archive").strip(),
                "duration": 0,
                "thumbnail": f"https://archive.org/services/img/{ident}",
                "url": f"https://archive.org/details/{ident}",
                "source": "archive.org",
            })
        return results
    except Exception:
        return []


def _search_audiomack(query: str, limit: int = 5) -> list[dict]:
    try:
        res = requests.get(
            "https://api.audiomack.com/v1/music/search",
            params={"q": query, "show": "songs", "limit": limit, "page": 1},
            headers={"User-Agent": "Mozilla/5.0"},
            timeout=10,
        )
        if not res.ok:
            return []
        rows = res.json().get("results", [])
        results = []
        for item in rows:
            slug = item.get("url_slug")
            artist_slug = (item.get("uploader") or {}).get("url_slug")
            if not slug or not artist_slug:
                continue
            duration = float(item.get("duration") or 0)
            if 0 < duration < 45:
                continue
            results.append({
                "id": f"audiomack_{item.get('id') or uuid.uuid4().hex[:8]}",
                "title": (item.get("title") or "").strip(),
                "artist": (item.get("artist") or "Audiomack").strip(),
                "duration": round(duration),
                "thumbnail": item.get("image") or "",
                "url": f"https://audiomack.com/{artist_slug}/song/{slug}",
                "source": "audiomack",
            })
        return results
    except Exception:
        return []


def search_multi_source_tracks(query: str) -> list[dict]:
    clean_q = query.strip()
    if not clean_q:
        return []

    tasks = []
    with ThreadPoolExecutor(max_workers=5) as pool:
        if YOUTUBE_PROXY_URL:
            tasks.append(
                pool.submit(
                    _search_ytdlp_prefix,
                    "ytsearch",
                    clean_q,
                    5,
                    "youtube",
                    ["--proxy", YOUTUBE_PROXY_URL],
                )
            )
        tasks.append(pool.submit(_search_audiomack, clean_q, 5))
        tasks.append(pool.submit(_search_ytdlp_prefix, "scsearch", clean_q, 6, "soundcloud"))
        tasks.append(pool.submit(_search_ytdlp_prefix, "bilisearch", clean_q, 5, "bilibili"))
        tasks.append(pool.submit(_search_internet_archive, clean_q, 4))

        combined: list[dict] = []
        for future in tasks:
            try:
                combined.extend(future.result())
            except Exception:
                pass

    return combined


# ==============================================================================
# PIPELINE DE SEPARAÇÃO NA ZEROGPU COM STREAMING DE PROGRESSO EM TEMPO REAL
# ==============================================================================
@spaces.GPU(duration=240)
def run_ai_separation_on_gpu(
    job_id: str,
    raw_wav_str: str,
    language: str,
    title: str,
    genre: str = "Outros",
    chorus_immersion: bool = True,
    chorus_mult: float = 1.0,
) -> tuple[int, str]:
    env = os.environ.copy()
    env["PYTHONUNBUFFERED"] = "1"

    nvidia_lib_dirs = []
    for sp in site.getsitepackages():
        for sub in ("nvidia/cublas/lib", "nvidia/cudnn/lib"):
            candidate = Path(sp) / sub
            if candidate.exists():
                nvidia_lib_dirs.append(str(candidate))

    if nvidia_lib_dirs:
        existing_ld = env.get("LD_LIBRARY_PATH", "")
        env["LD_LIBRARY_PATH"] = ":".join(
            nvidia_lib_dirs + ([existing_ld] if existing_ld else [])
        )

    safe_mult = _sanitize_chorus_mult(chorus_mult)
    process_script = BASE_DIR / "process_song.py"
    cmd = [
        sys.executable,
        "-u",
        str(process_script),
        raw_wav_str,
        language or "auto",
        "--title",
        title,
        "--genre",
        genre or "Outros",
        "--chorus-immersion" if chorus_immersion else "--no-chorus-immersion",
        "--chorus-mult",
        str(safe_mult),
        "--no-sync-assets",
    ]

    proc = subprocess.Popen(
        cmd,
        cwd=str(BASE_DIR),
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        bufsize=1,
    )

    recent_lines: list[str] = []
    current_progress = 45

    assert proc.stdout is not None
    for raw_line in proc.stdout:
        line = raw_line.strip()
        if not line:
            continue
        print(f"[AI GPU {job_id}] {line}", flush=True)
        recent_lines.append(line)
        if len(recent_lines) > 25:
            recent_lines.pop(0)

        low = line.lower()
        if "demucs" in low or "separat" in low or "vocal" in low:
            current_progress = max(current_progress, 54)
        elif "whisper" in low or "transcri" in low or "align" in low or "letra" in low:
            current_progress = max(current_progress, 68)
        elif "melod" in low or "pitch" in low or "crepe" in low or "pyin" in low:
            current_progress = max(current_progress, 78)

        update_job(
            job_id,
            status="processing_ai",
            progress=current_progress,
            message=line[:140],
        )

    returncode = proc.wait()
    return returncode, "\n".join(recent_lines)


def run_audio_url_pipeline(
    job_id: str,
    url: str,
    custom_slug: Optional[str],
    custom_title: Optional[str],
    cover_url: Optional[str],
    language: str,
    requested_by: str,
    genre: str,
    chorus_immersion: bool = True,
    chorus_mult: float = 1.0,
) -> None:
    try:
        update_job(job_id, status="downloading", progress=12, message="Baixando áudio e capa da faixa selecionada...")

        proxy_args = (
            ["--proxy", YOUTUBE_PROXY_URL]
            if (YOUTUBE_PROXY_URL and ("youtube.com" in url or "youtu.be" in url))
            else []
        )

        info_proc = subprocess.run(
            [
                sys.executable,
                "-m",
                "yt_dlp",
                *proxy_args,
                "--dump-json",
                "--playlist-items",
                "1",
                url,
            ],
            capture_output=True,
            text=True,
            check=True,
        )
        video_info = json.loads(info_proc.stdout.splitlines()[0])

        title = (
            (custom_title or "").strip()
            or (video_info.get("title") or "").strip()
            or "Musica Selecionada"
        )
        duration = float(video_info.get("duration") or 0)
        slug = slugify(custom_slug) if custom_slug else slugify(title)
        update_job(
            job_id,
            slug=slug,
            title=title,
            progress=24,
            message="Convertendo áudio para WAV 44.1kHz...",
        )

        for old_f in INPUT_DIR.glob(f"{slug}*"):
            old_f.unlink(missing_ok=True)

        raw_wav = INPUT_DIR / f"{slug}.wav"
        raw_jpg = INPUT_DIR / f"{slug}.jpg"
        deezer_jpg = INPUT_DIR / f"{slug}_deezer.jpg"

        subprocess.run(
            [
                sys.executable,
                "-m",
                "yt_dlp",
                *proxy_args,
                "-f",
                "bestaudio/best",
                "--playlist-items",
                "1",
                "--write-thumbnail",
                "--convert-thumbnails",
                "jpg",
                "-x",
                "--audio-format",
                "wav",
                "--postprocessor-args",
                "ffmpeg:-ar 44100 -ac 2",
                "-o",
                str(INPUT_DIR / f"{slug}.%(ext)s"),
                url,
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
        )

        if fetch_deezer_cover(title, deezer_jpg):
            raw_jpg = deezer_jpg
        elif not raw_jpg.exists():
            thumb_candidate = (cover_url or "").strip() or (video_info.get("thumbnail") or "").strip()
            if thumb_candidate:
                try:
                    t_res = requests.get(thumb_candidate.replace("-large.", "-t300x300."), timeout=10)
                    if t_res.ok and "image" in t_res.headers.get("content-type", ""):
                        raw_jpg.write_bytes(t_res.content)
                except Exception:
                    pass

        if not raw_wav.exists():
            raise RuntimeError("Nenhum arquivo WAV foi gerado após o download.")

        update_job(
            job_id,
            status="processing_ai",
            progress=45,
            message="Iniciando separação de vocais na ZeroGPU...",
        )

        returncode, stderr_out = run_ai_separation_on_gpu(
            job_id,
            str(raw_wav),
            language or "auto",
            title,
            genre,
            chorus_immersion,
            chorus_mult,
        )
        if returncode != 0:
            raise RuntimeError(f"Erro no process_song.py: {stderr_out[-500:]}")

        finalize_and_publish_song(
            job_id=job_id,
            slug=slug,
            title=title,
            duration=duration,
            requested_by=requested_by,
            genre=genre,
            raw_jpg=raw_jpg,
            chorus_immersion=chorus_immersion,
            chorus_mult=chorus_mult,
        )
        deezer_jpg.unlink(missing_ok=True)

    except subprocess.CalledProcessError as exc:
        err = exc.stderr[-400:] if exc.stderr else str(exc)
        update_job(job_id, status="failed", error=f"Falha no download/conversão: {err}")
    except Exception as exc:
        traceback.print_exc()
        update_job(job_id, status="failed", error=str(exc))


def run_upload_pipeline(
    job_id: str,
    uploaded_path: Path,
    title: str,
    slug: str,
    language: str,
    requested_by: str,
    genre: str,
    chorus_immersion: bool = True,
    chorus_mult: float = 1.0,
) -> None:
    try:
        update_job(job_id, status="converting", progress=20, message="Convertendo arquivo enviado para WAV 44.1kHz...")
        raw_wav = INPUT_DIR / f"{slug}.wav"
        subprocess.run(
            ["ffmpeg", "-y", "-i", str(uploaded_path), "-ar", "44100", "-ac", "2", str(raw_wav)],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        uploaded_path.unlink(missing_ok=True)

        update_job(
            job_id,
            status="processing_ai",
            progress=45,
            message="Iniciando separação de vocais na ZeroGPU...",
        )

        returncode, stderr_out = run_ai_separation_on_gpu(
            job_id,
            str(raw_wav),
            language or "auto",
            title,
            genre,
            chorus_immersion,
            chorus_mult,
        )
        if returncode != 0:
            raise RuntimeError(f"Erro no process_song.py: {stderr_out[-500:]}")

        deezer_jpg = INPUT_DIR / f"{slug}_deezer.jpg"
        raw_jpg = deezer_jpg if fetch_deezer_cover(title, deezer_jpg) else None

        finalize_and_publish_song(
            job_id=job_id,
            slug=slug,
            title=title,
            duration=0.0,
            requested_by=requested_by,
            genre=genre,
            raw_jpg=raw_jpg,
            chorus_immersion=chorus_immersion,
            chorus_mult=chorus_mult,
        )
        deezer_jpg.unlink(missing_ok=True)

    except Exception as exc:
        traceback.print_exc()
        update_job(job_id, status="failed", error=str(exc))


def _scan_repo_dir(root: Path, source_label: str) -> list[dict]:
    if not root.exists():
        return []
    items = []
    for item in sorted(root.iterdir(), key=lambda p: p.stat().st_mtime if p.exists() else 0, reverse=True):
        if not item.is_dir():
            continue
        has_lyrics = (item / "lyrics.json").exists()
        has_melody = (item / "melody.json").exists()
        has_audio = (item / "instrumental.ogg").exists() or (item / "instrumental.wav").exists()
        if has_lyrics and has_melody and has_audio:
            meta = read_or_build_meta(item, source=source_label)
            if source_label == "temp" and _is_expired_iso(meta.get("created_at")):
                continue
            audio_file = (item / "instrumental.ogg") if (item / "instrumental.ogg").exists() else (item / "instrumental.wav")
            size_mb = round(audio_file.stat().st_size / (1024 * 1024), 2)
            items.append({
                "slug": item.name,
                "title": meta.get("title", item.name),
                "requested_by": meta.get("requested_by", "KaraoGO!"),
                "genre": meta.get("genre", "Outros"),
                "language": meta.get("language", ""),
                "duration_sec": meta.get("duration_sec", 0),
                "size_mb": size_mb,
                "source": source_label,
                "has_cover": (item / "cover.jpg").exists(),
                "created_at": meta.get("created_at"),
            })
    return items


# ==============================================================================
# ROTAS HTTP
# ==============================================================================

@app.get("/health")
@app.get("/api/health")
def health_check():
    return {
        "status": "ok",
        "service": "karaogo-bridge-api",
        "supabase_connected": supabase_enabled(),
        "initial_prefix": SUPABASE_INITIAL_PREFIX,
        "temp_prefix": SUPABASE_TEMP_PREFIX,
        "ttl_hours": TEMP_TTL_HOURS,
    }


@app.get("/api/search")
def search_tracks(q: str = Query(..., min_length=2)):
    try:
        tracks = search_multi_source_tracks(q)
        return {"results": tracks}
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Erro na busca: {exc}")


@app.post("/jobs/youtube", status_code=202)
@app.post("/api/process-youtube", status_code=200)
@app.post("/api/process-track", status_code=200)
def create_audio_job(payload: AudioJobRequest):
    signer = (payload.requested_by or "KaraoGO!").strip() or "KaraoGO!"
    genre = (payload.genre or "Outros").strip() or "Outros"
    chorus_immersion = True if payload.chorus_immersion is None else bool(payload.chorus_immersion)
    chorus_mult = _sanitize_chorus_mult(payload.chorus_mult)
    custom_title = (payload.custom_title or "").strip() or None
    slug_hint = payload.slug or custom_title
    guessed_slug = slugify(slug_hint) if slug_hint else None

    if guessed_slug:
        existing_sb = sb_get_temp_song(guessed_slug)
        existing_initial = find_static_initial_song(guessed_slug)
        local_exists = any((r / guessed_slug).exists() for r in (TEMP_SONGS_DIR, LEGACY_OUTPUT_DIR))
        if existing_sb or existing_initial or local_exists:
            job_id = uuid.uuid4().hex[:12]
            done_job = {
                "job_id": job_id,
                "url": str(payload.url),
                "slug": guessed_slug,
                "title": (existing_sb or existing_initial or {}).get("title") or custom_title or guessed_slug,
                "requested_by": signer,
                "genre": genre,
                "chorus_immersion": chorus_immersion,
                "chorus_mult": chorus_mult,
                "status": "completed",
                "progress": 100,
                "message": "Música já estava pronta no catálogo!",
                "error": None,
                "created_at": datetime.now(timezone.utc).isoformat(),
                "updated_at": datetime.now(timezone.utc).isoformat(),
            }
            jobs = load_jobs()
            jobs[job_id] = done_job
            save_jobs(jobs)
            sb_upsert_job(done_job)
            return done_job

    job_id = uuid.uuid4().hex[:12]
    jobs = load_jobs()
    jobs[job_id] = {
        "job_id": job_id,
        "url": str(payload.url),
        "slug": guessed_slug,
        "title": custom_title,
        "requested_by": signer,
        "genre": genre,
        "chorus_immersion": chorus_immersion,
        "chorus_mult": chorus_mult,
        "status": "queued",
        "progress": 0,
        "message": "Na fila de processamento...",
        "error": None,
        "created_at": datetime.now(timezone.utc).isoformat(),
        "updated_at": datetime.now(timezone.utc).isoformat(),
    }
    save_jobs(jobs)
    sb_upsert_job(jobs[job_id])

    executor.submit(
        run_audio_url_pipeline,
        job_id,
        str(payload.url),
        slug_hint,
        custom_title,
        payload.cover_url,
        payload.language or "auto",
        signer,
        genre,
        chorus_immersion,
        chorus_mult,
    )
    return jobs[job_id]


@app.post("/api/process-upload", status_code=200)
async def create_upload_job(
    file: UploadFile = File(...),
    custom_title: str = Form(""),
    language: str = Form("auto"),
    requested_by: str = Form("KaraoGO!"),
    genre: str = Form("Outros"),
    chorus_immersion: bool = Form(True),
    chorus_mult: float = Form(1.0),
):
    signer = requested_by.strip() or "KaraoGO!"
    clean_genre = genre.strip() or "Outros"
    clean_chorus_immersion = bool(chorus_immersion)
    clean_chorus_mult = _sanitize_chorus_mult(chorus_mult)
    raw_name = Path(file.filename or "audio_upload.mp3").stem
    title = custom_title.strip() or raw_name.replace("_", " ").strip() or "Musica Enviada"
    slug = slugify(title)
    job_id = uuid.uuid4().hex[:12]

    ext = Path(file.filename or ".mp3").suffix or ".mp3"
    saved_upload = INPUT_DIR / f"upload_{job_id}{ext}"
    with open(saved_upload, "wb") as out:
        shutil.copyfileobj(file.file, out)

    jobs = load_jobs()
    jobs[job_id] = {
        "job_id": job_id,
        "url": None,
        "slug": slug,
        "title": title,
        "requested_by": signer,
        "genre": clean_genre,
        "chorus_immersion": clean_chorus_immersion,
        "chorus_mult": clean_chorus_mult,
        "status": "queued",
        "progress": 5,
        "message": "Arquivo recebido, aguardando processamento...",
        "error": None,
        "created_at": datetime.now(timezone.utc).isoformat(),
        "updated_at": datetime.now(timezone.utc).isoformat(),
    }
    save_jobs(jobs)
    sb_upsert_job(jobs[job_id])

    executor.submit(
        run_upload_pipeline,
        job_id,
        saved_upload,
        title,
        slug,
        language or "auto",
        signer,
        clean_genre,
        clean_chorus_immersion,
        clean_chorus_mult,
    )
    return jobs[job_id]


@app.get("/jobs/{job_id}")
@app.get("/api/jobs/{job_id}")
def get_job_status(job_id: str):
    jobs = load_jobs()
    if job_id in jobs:
        return jobs[job_id]
    sb_job = sb_get_job(job_id)
    if sb_job:
        return sb_job
    raise HTTPException(status_code=404, detail="Job não encontrado.")


@app.get("/api/catalog/initial")
def list_initial_cloud_songs():
    return {"songs": load_static_initial_catalog()}


@app.get("/api/catalog/temp")
def list_temp_songs():
    cleanup_expired_temp_songs()
    seen = set()
    items = []
    for s in sb_list_temp_songs():
        slug = s.get("slug")
        if slug and slug not in seen:
            items.append({
                "slug": slug,
                "title": s.get("title", slug),
                "requested_by": s.get("requested_by", "KaraoGO!"),
                "genre": s.get("genre", "Outros"),
                "language": s.get("language", ""),
                "duration_sec": s.get("duration_sec", 0),
                "size_mb": s.get("size_mb", 0),
                "source": "temp",
                "has_cover": bool(s.get("has_cover", False)),
                "created_at": s.get("created_at"),
            })
            seen.add(slug)
    for s in _scan_repo_dir(TEMP_SONGS_DIR, "temp"):
        if s["slug"] not in seen:
            items.append(s)
            seen.add(s["slug"])
    return {"songs": items}


@app.get("/songs")
@app.get("/api/songs")
def list_all_songs():
    cleanup_expired_temp_songs()
    seen = set()
    combined = []

    for s in sb_list_temp_songs():
        slug = s.get("slug")
        if slug and slug not in seen:
            combined.append({
                "slug": slug,
                "title": s.get("title", slug),
                "requested_by": s.get("requested_by", "KaraoGO!"),
                "genre": s.get("genre", "Outros"),
                "language": s.get("language", ""),
                "duration_sec": s.get("duration_sec", 0),
                "size_mb": s.get("size_mb", 0),
                "source": "temp",
                "has_cover": bool(s.get("has_cover", False)),
                "created_at": s.get("created_at"),
            })
            seen.add(slug)

    for s in load_static_initial_catalog():
        if s["slug"] not in seen:
            combined.append(s)
            seen.add(s["slug"])

    for root, label in [
        (TEMP_SONGS_DIR, "temp"),
        (LEGACY_OUTPUT_DIR, "initial"),
    ]:
        for s in _scan_repo_dir(root, label):
            if s["slug"] not in seen:
                combined.append(s)
                seen.add(s["slug"])

    return {"songs": combined}


def _find_local_song_dir(slug: str) -> Optional[tuple[Path, str]]:
    for root, src in [
        (TEMP_SONGS_DIR, "temp"),
        (LEGACY_OUTPUT_DIR, "initial"),
    ]:
        candidate = root / slug
        if candidate.exists() and candidate.is_dir():
            return candidate, src
    return None


@app.get("/songs/{slug}/meta")
@app.get("/api/songs/{slug}/meta")
def get_song_meta(slug: str):
    local = _find_local_song_dir(slug)
    if local:
        return read_or_build_meta(local[0], source=local[1])
    sb_temp = sb_get_temp_song(slug)
    if sb_temp:
        return sb_temp
    initial_item = find_static_initial_song(slug)
    if initial_item:
        return initial_item
    raise HTTPException(status_code=404, detail="Música não encontrada.")


@app.get("/songs/{slug}/cover")
@app.get("/api/songs/{slug}/cover")
def get_song_cover(slug: str):
    local = _find_local_song_dir(slug)
    if local and (local[0] / "cover.jpg").exists():
        return FileResponse(path=local[0] / "cover.jpg", media_type="image/jpeg")
    sb_temp = sb_get_temp_song(slug)
    if sb_temp and sb_temp.get("cover_url"):
        return RedirectResponse(url=sb_temp["cover_url"])
    initial_item = find_static_initial_song(slug)
    if initial_item and initial_item.get("cover_url"):
        return RedirectResponse(url=initial_item["cover_url"])
    raise HTTPException(status_code=404, detail="cover.jpg não encontrado.")


@app.get("/songs/{slug}/download")
@app.get("/api/songs/{slug}/download")
def download_song_bundle(slug: str):
    cached_zip = CACHE_DIR / f"{slug}.zip"
    if cached_zip.exists():
        return FileResponse(path=cached_zip, media_type="application/zip", filename=f"{slug}.zip")

    local = _find_local_song_dir(slug)
    if local:
        song_dir, src = local
        read_or_build_meta(song_dir, source=src)
        zip_path = build_song_zip(song_dir, slug)
        return FileResponse(path=zip_path, media_type="application/zip", filename=f"{slug}.zip")

    sb_temp = sb_get_temp_song(slug)
    if sb_temp and sb_temp.get("bundle_url"):
        return RedirectResponse(url=sb_temp["bundle_url"])

    initial_item = find_static_initial_song(slug)
    if initial_item and initial_item.get("bundle_url"):
        return RedirectResponse(url=initial_item["bundle_url"])

    raise HTTPException(status_code=404, detail="Pacote da música não encontrado.")


@app.delete("/songs/{slug}")
@app.delete("/api/songs/{slug}")
def delete_remote_song(slug: str):
    for root in (TEMP_SONGS_DIR, LEGACY_OUTPUT_DIR):
        song_dir = root / slug
        if song_dir.exists() and song_dir.is_dir():
            shutil.rmtree(song_dir, ignore_errors=True)
    zip_path = CACHE_DIR / f"{slug}.zip"
    if zip_path.exists():
        zip_path.unlink()
    sb_delete_temp_song(slug)
    return {"deleted": slug}


# ==============================================================================
# INICIALIZAÇÃO GRADIO + ZEROGPU + MONTAGEM DAS ROTAS FASTAPI
# ==============================================================================

fastapi_app = app

with gr.Blocks(title="KaraoGO! Bridge API") as demo:
    gr.Markdown("# KaraoGO! Bridge API\nAPI FastAPI ativa em `/api/health`, `/api/search` e `/api/songs`.")

if __name__ == "__main__":
    cleanup_expired_temp_songs()
    gradio_server, _, _ = demo.launch(
        server_name="0.0.0.0",
        server_port=7860,
        prevent_thread_lock=True,
        ssr_mode=False,
    )
    gradio_server.user_middleware = [
        mw for mw in gradio_server.user_middleware if mw.cls is not CORSMiddleware
    ]
    gradio_server.user_middleware.insert(
        0,
        type(gradio_server.user_middleware[0])(
            CORSMiddleware,
            allow_origins=["*"],
            allow_credentials=False,
            allow_methods=["*"],
            allow_headers=["*"],
        )
        if gradio_server.user_middleware
        else __import__("starlette.middleware").middleware.Middleware(
            CORSMiddleware,
            allow_origins=["*"],
            allow_credentials=False,
            allow_methods=["*"],
            allow_headers=["*"],
        ),
    )
    gradio_server.middleware_stack = gradio_server.build_middleware_stack()

    for route in reversed(fastapi_app.routes):
        if getattr(route, "path", "").startswith("/api"):
            gradio_server.router.routes.insert(0, route)
    demo.block_thread()