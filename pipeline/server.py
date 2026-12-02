import os
import re
import sys
import json
import uuid
import shutil
import zipfile
import traceback
import subprocess
import unicodedata
from pathlib import Path
from datetime import datetime, timezone
from concurrent.futures import ThreadPoolExecutor
from typing import Optional

from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import FileResponse, JSONResponse
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel, HttpUrl

app = FastAPI(title="Karaoke Bridge API", version="2.3.0")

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


BASE_DIR = Path(__file__).resolve().parent
INPUT_DIR = BASE_DIR / "input"
OUTPUT_DIR = BASE_DIR / "output"
CACHE_DIR = BASE_DIR / ".zip_cache"
JOBS_FILE = BASE_DIR / "jobs_state.json"

for d in (INPUT_DIR, OUTPUT_DIR, CACHE_DIR):
    d.mkdir(parents=True, exist_ok=True)

executor = ThreadPoolExecutor(max_workers=1)


class YouTubeJobRequest(BaseModel):
    url: HttpUrl
    slug: Optional[str] = None
    custom_title: Optional[str] = None
    language: Optional[str] = "auto"
    requested_by: Optional[str] = "Convidado"


def slugify(text: str) -> str:
    text = unicodedata.normalize("NFKD", text).encode("ascii", "ignore").decode("ascii")
    text = re.sub(r"[^\w\s-]", "", text.lower())
    text = re.sub(r"[-\s]+", "_", text).strip("_")
    return text[:50] or f"song_{uuid.uuid4().hex[:6]}"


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


def read_or_build_meta(song_dir: Path, default_title: Optional[str] = None, requested_by: Optional[str] = None) -> dict:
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

    if requested_by and requested_by.strip():
        meta["requested_by"] = requested_by.strip()
    elif not meta.get("requested_by"):
        meta["requested_by"] = "Geral"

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


def run_youtube_pipeline(
    job_id: str,
    url: str,
    custom_slug: Optional[str],
    custom_title: Optional[str],
    language: str,
    requested_by: str,
) -> None:
    try:
        update_job(job_id, status="downloading", progress=10, message="Obtendo metadados e baixando áudio do YouTube...")

        info_proc = subprocess.run(
            [sys.executable, "-m", "yt_dlp", "--dump-json", "--no-playlist", url],
            capture_output=True,
            text=True,
            check=True,
        )
        video_info = json.loads(info_proc.stdout.splitlines()[0])
        title = (custom_title or "").strip() or video_info.get("title", "Musica YouTube")
        duration = float(video_info.get("duration") or 0)
        slug = slugify(custom_slug) if custom_slug else slugify(title)
        update_job(job_id, slug=slug, title=title, progress=20)

        raw_wav = INPUT_DIR / f"{slug}.wav"
        if raw_wav.exists():
            raw_wav.unlink()

        subprocess.run(
            [
                sys.executable, "-m", "yt_dlp",
                "--no-playlist",
                "-x", "--audio-format", "wav",
                "--postprocessor-args", "ffmpeg:-ar 44100 -ac 2",
                "-o", str(INPUT_DIR / f"{slug}.%(ext)s"),
                url,
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
        )

        if not raw_wav.exists():
            raise RuntimeError("yt-dlp não gerou o arquivo WAV esperado.")

        update_job(job_id, status="processing_ai", progress=40, message="Separando vocais, extraindo melodia e alinhando letra...")

        process_script = BASE_DIR / "process_song.py"
        cmd = [
            sys.executable,
            str(process_script),
            str(raw_wav),
            language or "auto",
            "--title",
            title,
            "--no-sync-assets",
        ]

        proc = subprocess.run(cmd, cwd=str(BASE_DIR), capture_output=True, text=True)
        if proc.returncode != 0:
            raise RuntimeError(f"Erro no process_song.py: {proc.stderr[-500:]}")

        update_job(job_id, status="compressing", progress=85, message="Comprimindo instrumental e gravando assinatura...")
        song_dir = OUTPUT_DIR / slug
        ensure_compressed_audio(song_dir)

        meta = read_or_build_meta(song_dir, default_title=title, requested_by=requested_by)
        if duration > 0:
            meta["duration_sec"] = round(duration, 1)
            (song_dir / "meta.json").write_text(json.dumps(meta, ensure_ascii=False, indent=2), encoding="utf-8")

        if raw_wav.exists():
            raw_wav.unlink()
        for heavy_file in ["vocals.wav", "instrumental.wav"]:
            hf = song_dir / heavy_file
            if hf.exists() and (song_dir / "instrumental.ogg").exists():
                hf.unlink()

        update_job(
            job_id,
            status="completed",
            progress=100,
            slug=slug,
            title=title,
            message=f"Pronta! Assinatura: {meta['requested_by']}",
        )

    except subprocess.CalledProcessError as exc:
        err = exc.stderr[-400:] if exc.stderr else str(exc)
        update_job(job_id, status="failed", error=f"Falha no download/conversão: {err}")
    except Exception as exc:
        traceback.print_exc()
        update_job(job_id, status="failed", error=str(exc))


@app.get("/")
@app.get("/health")
@app.get("/api/health")
def health_check():
    return {"status": "ok", "service": "karaoke-bridge-api"}


@app.post("/jobs/youtube", status_code=202)
@app.post("/api/process-youtube", status_code=200)
def create_youtube_job(payload: YouTubeJobRequest):
    job_id = uuid.uuid4().hex[:12]
    signer = (payload.requested_by or "Convidado").strip() or "Convidado"
    custom_title = (payload.custom_title or "").strip() or None
    slug_hint = payload.slug or custom_title
    jobs = load_jobs()
    jobs[job_id] = {
        "job_id": job_id,
        "url": str(payload.url),
        "slug": slugify(slug_hint) if slug_hint else None,
        "title": custom_title,
        "requested_by": signer,
        "status": "queued",
        "progress": 0,
        "message": f"Na fila (pedido por {signer})...",
        "error": None,
        "created_at": datetime.now(timezone.utc).isoformat(),
        "updated_at": datetime.now(timezone.utc).isoformat(),
    }
    save_jobs(jobs)

    executor.submit(
        run_youtube_pipeline,
        job_id,
        str(payload.url),
        slug_hint,
        custom_title,
        payload.language or "auto",
        signer,
    )
    return jobs[job_id]


@app.get("/jobs/{job_id}")
@app.get("/api/jobs/{job_id}")
def get_job_status(job_id: str):
    jobs = load_jobs()
    if job_id not in jobs:
        raise HTTPException(status_code=404, detail="Job não encontrado.")
    return jobs[job_id]


@app.get("/songs")
@app.get("/api/songs")
def list_songs():
    if not OUTPUT_DIR.exists():
        return {"songs": []}

    songs = []
    for item in sorted(OUTPUT_DIR.iterdir()):
        if not item.is_dir():
            continue
        has_lyrics = (item / "lyrics.json").exists()
        has_melody = (item / "melody.json").exists()
        has_audio = (item / "instrumental.ogg").exists() or (item / "instrumental.wav").exists()

        if has_lyrics and has_melody and has_audio:
            meta = read_or_build_meta(item)
            audio_file = (item / "instrumental.ogg") if (item / "instrumental.ogg").exists() else (item / "instrumental.wav")
            size_mb = round(audio_file.stat().st_size / (1024 * 1024), 2)
            songs.append({
                "slug": item.name,
                "title": meta.get("title", item.name),
                "requested_by": meta.get("requested_by", "Geral"),
                "language": meta.get("language", ""),
                "duration_sec": meta.get("duration_sec", 0),
                "size_mb": size_mb,
            })

    return {"songs": songs}


def _get_song_dir(slug: str) -> Path:
    song_dir = OUTPUT_DIR / slug
    if not song_dir.exists() or not song_dir.is_dir():
        raise HTTPException(status_code=404, detail="Música não encontrada.")
    return song_dir


@app.get("/songs/{slug}/meta")
@app.get("/api/songs/{slug}/meta")
def get_song_meta(slug: str):
    song_dir = _get_song_dir(slug)
    return read_or_build_meta(song_dir)


@app.get("/songs/{slug}/lyrics")
@app.get("/api/songs/{slug}/lyrics")
def get_song_lyrics(slug: str):
    song_dir = _get_song_dir(slug)
    lyrics_file = song_dir / "lyrics.json"
    if not lyrics_file.exists():
        raise HTTPException(status_code=404, detail="lyrics.json não encontrado.")
    return FileResponse(path=lyrics_file, media_type="application/json")


@app.get("/songs/{slug}/melody")
@app.get("/api/songs/{slug}/melody")
def get_song_melody(slug: str):
    song_dir = _get_song_dir(slug)
    melody_file = song_dir / "melody.json"
    if not melody_file.exists():
        raise HTTPException(status_code=404, detail="melody.json não encontrado.")
    return FileResponse(path=melody_file, media_type="application/json")


@app.get("/songs/{slug}/audio")
@app.get("/api/songs/{slug}/audio")
def get_song_audio(slug: str):
    song_dir = _get_song_dir(slug)
    try:
        audio_path = ensure_compressed_audio(song_dir)
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc))
    return FileResponse(path=audio_path, media_type="audio/ogg", filename="instrumental.ogg")


@app.get("/songs/{slug}/download")
@app.get("/api/songs/{slug}/download")
def download_song_bundle(slug: str):
    song_dir = _get_song_dir(slug)
    try:
        audio_path = ensure_compressed_audio(song_dir)
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc))

    read_or_build_meta(song_dir)

    zip_path = CACHE_DIR / f"{slug}.zip"
    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.write(song_dir / "lyrics.json", arcname="lyrics.json")
        zf.write(song_dir / "melody.json", arcname="melody.json")
        zf.write(song_dir / "meta.json", arcname="meta.json")
        zf.write(audio_path, arcname="instrumental.ogg")

    return FileResponse(
        path=zip_path,
        media_type="application/zip",
        filename=f"{slug}.zip",
    )


@app.delete("/songs/{slug}")
@app.delete("/api/songs/{slug}")
def delete_remote_song(slug: str):
    song_dir = OUTPUT_DIR / slug
    if song_dir.exists() and song_dir.is_dir():
        shutil.rmtree(song_dir, ignore_errors=True)
    zip_path = CACHE_DIR / f"{slug}.zip"
    if zip_path.exists():
        zip_path.unlink()
    return {"deleted": slug}


if __name__ == "__main__":
    import uvicorn
    port = int(os.getenv("PORT", "3000"))
    uvicorn.run(app, host="0.0.0.0", port=port)
