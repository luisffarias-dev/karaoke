import os
import re
import json
import unicodedata
from difflib import SequenceMatcher
import requests
import spacy

try:
    nlp_pt = spacy.load("pt_core_news_sm")
except OSError:
    nlp_pt = spacy.blank("pt")

WHISPER_HALLUCINATIONS = [
    r"legendas pela comunidade",
    r"obrigado por assistir",
    r"inscreva-se no canal",
    r"amara\.org",
    r"subtitles by",
    r"thank you for watching",
]


def _normalize_token(word: str) -> str:
    w = unicodedata.normalize("NFKD", word).encode("ascii", "ignore").decode("ascii")
    return re.sub(r"[^\w]", "", w.lower())


def is_hallucination(text: str) -> bool:
    lower = text.strip().lower()
    if not lower:
        return True
    return any(re.search(pattern, lower) for pattern in WHISPER_HALLUCINATIONS)


def clean_with_spacy(text: str) -> str:
    doc = nlp_pt(text.strip())
    tokens = [t.text for t in doc if not t.is_space]
    cleaned = " ".join(tokens)
    cleaned = re.sub(r"\s+([,.!?;:])", r"\1", cleaned)
    if cleaned:
        cleaned = cleaned[0].upper() + cleaned[1:]
    return cleaned


def clean_youtube_title(raw_title: str) -> str:
    cleaned = re.sub(
        r"\((?:official|clipe|video|vídeo|audio|áudio|lyric|letra|ao vivo|live|hd|4k).*?\)",
        "",
        raw_title,
        flags=re.IGNORECASE,
    )
    cleaned = re.sub(
        r"\[(?:official|clipe|video|vídeo|audio|áudio|lyric|letra|ao vivo|live|hd|4k).*?\]",
        "",
        cleaned,
        flags=re.IGNORECASE,
    )
    return re.sub(r"\s+", " ", cleaned).strip()


def parse_lrc_to_lines(synced_lrc: str, total_duration: float = 0.0) -> list[dict]:
    pattern = re.compile(r"\[(\d{1,2}):(\d{2}(?:\.\d{1,3})?)\](.*)")
    entries = []
    for raw in synced_lrc.splitlines():
        m = pattern.match(raw.strip())
        if not m:
            continue
        mins = int(m.group(1))
        secs = float(m.group(2))
        text = m.group(3).strip()
        if not text:
            continue
        entries.append((round(mins * 60.0 + secs, 3), text))

    if len(entries) < 4:
        return []

    lines = []
    for idx, (start_t, text) in enumerate(entries):
        if idx + 1 < len(entries):
            next_t = entries[idx + 1][0]
            end_t = round(min(next_t - 0.05, start_t + 8.0), 3)
        else:
            fallback_end = total_duration if total_duration > start_t else start_t + 4.0
            end_t = round(min(fallback_end, start_t + 6.0), 3)
        if end_t <= start_t:
            end_t = round(start_t + 0.5, 3)

        words_raw = text.split()
        span = max(0.2, end_t - start_t)
        step = span / max(1, len(words_raw))
        words_list = [
            {
                "word": w,
                "start": round(start_t + i * step, 3),
                "end": round(start_t + (i + 1) * step, 3),
            }
            for i, w in enumerate(words_raw)
        ]
        lines.append({
            "start": start_t,
            "end": end_t,
            "text": text,
            "words": words_list,
        })
    return lines


def fetch_online_lyrics(query: str, target_duration: float = 0.0) -> dict | None:
    clean_q = clean_youtube_title(query)
    if not clean_q:
        return None

    try:
        resp = requests.get(
            "https://lrclib.net/api/search",
            params={"q": clean_q},
            headers={"User-Agent": "KaraokePipeline/2.0"},
            timeout=10,
        )
        resp.raise_for_status()
        results = resp.json()
        if not isinstance(results, list) or not results:
            return None

        best_item = None
        for item in results:
            dur = float(item.get("duration") or 0.0)
            if target_duration > 0 and dur > 0 and abs(dur - target_duration) <= 6.0 and item.get("syncedLyrics"):
                best_item = item
                break
        if best_item is None:
            for item in results:
                if (item.get("plainLyrics") or "").strip():
                    best_item = item
                    break

        if best_item:
            print(f"[PLN/Lyrics] Letra oficial encontrada: {best_item.get('artistName')} - {best_item.get('trackName')}")
            return {
                "syncedLyrics": (best_item.get("syncedLyrics") or "").strip(),
                "plainLyrics": (best_item.get("plainLyrics") or "").strip(),
                "trackName": best_item.get("trackName", ""),
                "artistName": best_item.get("artistName", ""),
            }
    except Exception as exc:
        print(f"[PLN/Lyrics] Aviso ao consultar LRCLIB ({exc})")

    return None


def align_official_lyrics_with_whisper(official_plain: str, whisper_lines: list[dict]) -> list[dict] | None:
    w_tokens = []
    for line in whisper_lines:
        if is_hallucination(line.get("text", "")):
            continue
        words = line.get("words", [])
        if words:
            for w in words:
                norm = _normalize_token(w.get("word", ""))
                if norm:
                    w_tokens.append({
                        "norm": norm,
                        "start": float(w["start"]),
                        "end": float(w["end"]),
                    })
        else:
            raw_ws = line.get("text", "").split()
            if raw_ws:
                step = (float(line["end"]) - float(line["start"])) / len(raw_ws)
                for idx, rw in enumerate(raw_ws):
                    norm = _normalize_token(rw)
                    if norm:
                        w_tokens.append({
                            "norm": norm,
                            "start": float(line["start"]) + idx * step,
                            "end": float(line["start"]) + (idx + 1) * step,
                        })

    if len(w_tokens) < 5:
        return None

    official_verses = []
    flat_official = []
    for raw_line in official_plain.splitlines():
        line_clean = re.sub(r"^\[.*?\]$", "", raw_line).strip()
        if not line_clean:
            continue
        words_in_line = line_clean.split()
        verse_idx = len(official_verses)
        official_verses.append(words_in_line)
        for word_idx, w in enumerate(words_in_line):
            flat_official.append({
                "word": w,
                "norm": _normalize_token(w),
                "verse_idx": verse_idx,
                "word_idx": word_idx,
                "start": None,
                "end": None,
            })

    if not flat_official:
        return None

    seq_a = [item["norm"] for item in flat_official]
    seq_b = [item["norm"] for item in w_tokens]
    matcher = SequenceMatcher(None, seq_a, seq_b, autojunk=False)

    matched_count = 0
    for tag, i1, i2, j1, j2 in matcher.get_opcodes():
        if tag == "equal":
            for offset in range(i2 - i1):
                flat_official[i1 + offset]["start"] = w_tokens[j1 + offset]["start"]
                flat_official[i1 + offset]["end"] = w_tokens[j1 + offset]["end"]
                matched_count += 1
        elif tag == "replace" and (i2 - i1) > 0 and (j2 - j1) > 0:
            block_start = w_tokens[j1]["start"]
            block_end = min(w_tokens[j2 - 1]["end"], block_start + (i2 - i1) * 0.85)
            span = max(0.08, block_end - block_start)
            count = i2 - i1
            for offset in range(count):
                flat_official[i1 + offset]["start"] = round(block_start + (span * offset / count), 3)
                flat_official[i1 + offset]["end"] = round(block_start + (span * (offset + 1) / count), 3)
                matched_count += 1

    if matched_count / len(flat_official) < 0.45:
        print("[PLN/Lyrics] Baixa aderência entre letra online e áudio; usando transcrição ajustada.")
        return None

    n = len(flat_official)
    for idx in range(n):
        if flat_official[idx]["start"] is None:
            prev_end = 0.0
            for p in range(idx - 1, -1, -1):
                if flat_official[p]["end"] is not None:
                    prev_end = flat_official[p]["end"]
                    break
            next_start = prev_end + 0.35
            for nx in range(idx + 1, n):
                if flat_official[nx]["start"] is not None:
                    next_start = min(flat_official[nx]["start"], prev_end + 1.2)
                    break
            flat_official[idx]["start"] = round(prev_end, 3)
            flat_official[idx]["end"] = round(max(prev_end + 0.12, next_start), 3)

    verse_buckets: dict[int, list[dict]] = {i: [] for i in range(len(official_verses))}
    for item in flat_official:
        verse_buckets[item["verse_idx"]].append({
            "word": item["word"],
            "start": item["start"],
            "end": item["end"],
        })

    aligned_lines = []
    last_end = 0.0
    for v_idx, words_list in verse_buckets.items():
        if not words_list:
            continue
        v_start = max(words_list[0]["start"], last_end)
        v_end = max(words_list[-1]["end"], v_start + 0.25)
        if v_end - v_start > 10.0:
            v_end = round(v_start + min(10.0, len(words_list) * 0.55), 3)
        last_end = v_end
        aligned_lines.append({
            "start": round(v_start, 3),
            "end": round(v_end, 3),
            "text": " ".join(w["word"] for w in words_list),
            "words": words_list,
        })

    print(f"[PLN/Lyrics] Alinhamento concluído: {matched_count}/{len(flat_official)} palavras ancoradas.")
    return aligned_lines


def postprocess_lyrics(lyrics_payload: dict, song_query: str = "") -> dict:
    language = lyrics_payload.get("language", "pt")
    raw_lines = lyrics_payload.get("lines", [])
    total_duration = float(lyrics_payload.get("duration") or 0.0)

    if song_query:
        online_data = fetch_online_lyrics(song_query, target_duration=total_duration)
        if online_data:
            if online_data.get("syncedLyrics"):
                lrc_lines = parse_lrc_to_lines(online_data["syncedLyrics"], total_duration=total_duration)
                if lrc_lines:
                    lyrics_payload["lines"] = lrc_lines
                    lyrics_payload["source"] = "lrclib_synced_lrc"
                    lyrics_payload["matched_track"] = f"{online_data['artistName']} - {online_data['trackName']}".strip(" -")
                    return lyrics_payload

            if online_data.get("plainLyrics"):
                aligned = align_official_lyrics_with_whisper(online_data["plainLyrics"], raw_lines)
                if aligned:
                    lyrics_payload["lines"] = aligned
                    lyrics_payload["source"] = "lrclib+whisper_aligned"
                    lyrics_payload["matched_track"] = f"{online_data['artistName']} - {online_data['trackName']}".strip(" -")
                    return lyrics_payload

    filtered = []
    for line in raw_lines:
        text = line.get("text", "")
        if is_hallucination(text):
            continue

        cleaned_text = clean_with_spacy(text)
        words = line.get("words", [])
        cleaned_words = cleaned_text.split()

        if words and len(cleaned_words) == len(words):
            for w_obj, cw in zip(words, cleaned_words):
                w_obj["word"] = cw
        line["text"] = cleaned_text
        filtered.append(line)

    lyrics_payload["lines"] = filtered
    lyrics_payload["source"] = "whisper+pln"
    return lyrics_payload
