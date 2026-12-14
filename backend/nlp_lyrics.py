import os
import re
import json
import unicodedata
from difflib import SequenceMatcher
from statistics import median
import requests
import spacy

try:
    nlp_pt = spacy.load("pt_core_news_sm")
except OSError:
    nlp_pt = spacy.blank("pt")

# Leve antecipação para o ataque da voz bater junto com a entrada na tela
INITIAL_ATTACK_LEAD_SEC = 0.14

WHISPER_HALLUCINATIONS = [
    r"legendas pela comunidade",
    r"obrigado por assistir",
    r"inscreva-se no canal",
    r"amara\.org",
    r"subtitles by",
    r"thank you for watching",
]

# Palavras curtas muito frequentes que não devem servir como âncora isolada a longa distância
COMMON_FILLERS = {
    "a", "as", "o", "os", "e", "ou", "de", "do", "da", "dos", "das",
    "em", "no", "na", "nos", "nas", "um", "uma", "que", "eu", "me",
    "te", "se", "ele", "ela", "pra", "pro", "por", "com", "sem", "mas",
    "ja", "so", "ai", "ei", "oh", "ah", "yeah", "yo",
    "the", "an", "to", "in", "on", "at", "of", "for", "and", "or",
    "i", "you", "he", "she", "it", "we", "they", "my", "me", "is", "am",
}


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
    cleaned = re.sub(r"^\d+[\s._-]+", "", raw_title or "")
    cleaned = re.sub(
        r"\((?:official|clipe|video|vídeo|audio|áudio|lyric|letra|ao vivo|live|hd|4k|slowed|reverb|sped up|bass boosted).*?\)",
        "",
        cleaned,
        flags=re.IGNORECASE,
    )
    cleaned = re.sub(
        r"\[(?:official|clipe|video|vídeo|audio|áudio|lyric|letra|ao vivo|live|hd|4k|slowed|reverb|sped up|bass boosted).*?\]",
        "",
        cleaned,
        flags=re.IGNORECASE,
    )
    cleaned = re.sub(r"\b(?:ft\.?|feat\.?)\s+[^-\(\[]+", "", cleaned, flags=re.IGNORECASE)
    cleaned = re.sub(r"[_]+", " ", cleaned)
    return re.sub(r"\s+", " ", cleaned).strip()


def _build_query_variants(raw_title: str) -> list[str]:
    clean_q = clean_youtube_title(raw_title)
    if not clean_q:
        return []

    variants = [clean_q]

    head = re.split(r"\s+[-|–—]\s+|\s+//\s+", clean_q)[0].strip()
    if head and head.lower() != clean_q.lower():
        variants.append(head)

    tokens = head.split()
    if len(tokens) > 4:
        short_q = " ".join(tokens[:4])
        if short_q.lower() not in {v.lower() for v in variants}:
            variants.append(short_q)

    return variants


def _extract_whisper_tokens(whisper_lines: list[dict]) -> list[dict]:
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
    return w_tokens


def _verify_lyrics_match_audio(candidate_text: str, w_tokens: list[dict], min_ratio: float = 0.25) -> bool:
    if len(w_tokens) < 6:
        return False

    clean_lines = [
        re.sub(r"\[\d{1,2}:\d{2}(?:\.\d{1,3})?\]", "", ln).strip()
        for ln in candidate_text.splitlines()
    ]
    cand_norms = [
        _normalize_token(tok)
        for ln in clean_lines
        for tok in ln.split()
        if _normalize_token(tok)
    ]
    if len(cand_norms) < 6:
        return False

    whisper_norms = [t["norm"] for t in w_tokens]
    seq_ratio = SequenceMatcher(None, cand_norms, whisper_norms, autojunk=False).ratio()

    cand_vocab = {t for t in cand_norms if len(t) >= 3}
    whisp_vocab = {t for t in whisper_norms if len(t) >= 3}
    vocab_overlap = (
        len(cand_vocab & whisp_vocab) / max(1, min(len(cand_vocab), len(whisp_vocab)))
        if cand_vocab and whisp_vocab
        else 0.0
    )

    best_score = max(seq_ratio, vocab_overlap * 0.85)
    if best_score < min_ratio:
        print(
            f"[PLN/Lyrics] Letra online descartada (não bate com o áudio: "
            f"seq={seq_ratio:.0%}, vocab={vocab_overlap:.0%})."
        )
        return False
    return True


def _fuzzy_word_match(norm_a: str, norm_b: str) -> bool:
    if not norm_a or not norm_b:
        return False
    if norm_a == norm_b:
        return True
    if len(norm_a) >= 4 and len(norm_b) >= 4:
        if norm_a[:4] == norm_b[:4]:
            return True
        if SequenceMatcher(None, norm_a, norm_b).ratio() >= 0.72:
            return True
    return False


def _estimate_start_offset(entries: list[tuple[float, str]], w_tokens: list[dict]) -> float:
    """Detecta o deslocamento inicial entre o .lrc e a entrada real da voz no áudio."""
    if not entries or not w_tokens:
        return 0.0

    deltas: list[float] = []
    for lrc_t, text in entries[:10]:
        content_words = [
            _normalize_token(w)
            for w in text.split()
            if len(_normalize_token(w)) >= 3 and _normalize_token(w) not in COMMON_FILLERS
        ]
        if not content_words:
            content_words = [_normalize_token(w) for w in text.split() if _normalize_token(w)]
        if not content_words:
            continue

        target = content_words[0]
        # Busca nos primeiros 35s do áudio para achar a entrada inicial da faixa
        early_matches = [
            tok["start"] - lrc_t
            for tok in w_tokens
            if tok["start"] <= 35.0 and _fuzzy_word_match(target, tok["norm"])
        ]
        if early_matches:
            best = min(early_matches, key=lambda d: abs(d))
            if abs(best) <= 12.0:
                deltas.append(best)

    if deltas:
        return round(float(median(deltas)), 3)

    # Fallback: se não casou palavra cedo, compara início da primeira linha com o primeiro token do Whisper
    first_lrc_t = entries[0][0]
    first_wh_t = w_tokens[0]["start"]
    diff = first_wh_t - first_lrc_t
    return round(diff, 3) if abs(diff) <= 8.0 else 0.0


def _distribute_words_over_tokens(
    target_items: list[dict],
    active_tokens: list[dict],
    t_min: float,
    t_max: float,
) -> None:
    count = len(target_items)
    if count == 0:
        return

    intervals: list[tuple[float, float]] = []
    for tok in active_tokens:
        s = max(t_min, float(tok["start"]))
        e = min(t_max, max(s + 0.06, float(tok["end"])))
        if e > s:
            if intervals and s - intervals[-1][1] <= 0.12:
                intervals[-1] = (intervals[-1][0], max(intervals[-1][1], e))
            else:
                intervals.append((s, e))

    total_voice = sum(e - s for s, e in intervals)
    if not intervals or total_voice <= 0.05:
        gap = max(0.08 * count, t_max - t_min)
        needed = min(gap, count * 0.28)
        if (t_max - t_min) > needed + 1.0:
            span_start = max(t_min, t_max - needed)
            span_end = t_max
        else:
            span_start = t_min
            span_end = min(t_max, t_min + needed)
        step = max(0.05, (span_end - span_start) / count)
        for idx, item in enumerate(target_items):
            ws = span_start + idx * step
            we = span_start + (idx + 1) * step
            item["start"] = round(ws, 3)
            item["end"] = round(max(ws + 0.05, we), 3)
        return

    cum = [0.0]
    for s, e in intervals:
        cum.append(cum[-1] + (e - s))

    def _voice_pos_to_time(pos: float) -> float:
        pos = max(0.0, min(total_voice, pos))
        for idx, (s, e) in enumerate(intervals):
            if pos <= cum[idx + 1] or idx == len(intervals) - 1:
                local = pos - cum[idx]
                return s + local
        return intervals[-1][1]

    for idx, item in enumerate(target_items):
        p0 = total_voice * (idx / count)
        p1 = total_voice * ((idx + 1) / count)
        ws = _voice_pos_to_time(p0)
        we = _voice_pos_to_time(p1)
        item["start"] = round(ws, 3)
        item["end"] = round(max(ws + 0.05, we), 3)


def _anchor_tokens_robustly(flat_official: list[dict], w_tokens: list[dict]) -> int:
    n_off = len(flat_official)
    n_wh = len(w_tokens)
    if n_off == 0 or n_wh == 0:
        return 0

    seq_a = [item["norm"] for item in flat_official]
    seq_b = [item["norm"] for item in w_tokens]
    matcher = SequenceMatcher(None, seq_a, seq_b, autojunk=False)

    anchor_pairs: list[tuple[int, int]] = []
    deferred_singles: list[tuple[int, int]] = []

    for tag, i1, i2, j1, j2 in matcher.get_opcodes():
        if tag != "equal":
            continue
        block_len = i2 - i1
        if block_len >= 2:
            for off in range(block_len):
                anchor_pairs.append((i1 + off, j1 + off))
        elif block_len == 1:
            tok = seq_a[i1]
            # Permite palavra única relevante mesmo no início se tiver >= 3 letras
            if (len(tok) >= 4 or (i1 < 8 and len(tok) >= 3)) and tok not in COMMON_FILLERS:
                anchor_pairs.append((i1, j1))
            else:
                deferred_singles.append((i1, j1))

    if anchor_pairs and deferred_singles:
        solid_times = [w_tokens[j]["start"] for _, j in anchor_pairs]
        for i_idx, j_idx in deferred_singles:
            t_cand = w_tokens[j_idx]["start"]
            if any(abs(t_cand - ts) <= 1.5 for ts in solid_times):
                anchor_pairs.append((i_idx, j_idx))
        anchor_pairs.sort(key=lambda p: p[0])

    bounded_anchors = [(-1, -1)] + anchor_pairs + [(n_off, n_wh)]
    rescued_pairs: list[tuple[int, int]] = []

    for b_idx in range(len(bounded_anchors) - 1):
        i_prev, j_prev = bounded_anchors[b_idx]
        i_next, j_next = bounded_anchors[b_idx + 1]
        j_cursor = j_prev + 1
        for i_cur in range(i_prev + 1, i_next):
            if j_cursor >= j_next:
                break
            norm_o = seq_a[i_cur]
            for j_scan in range(j_cursor, min(j_next, j_cursor + 5)):
                if _fuzzy_word_match(norm_o, seq_b[j_scan]):
                    rescued_pairs.append((i_cur, j_scan))
                    j_cursor = j_scan + 1
                    break

    all_anchors = sorted(set(anchor_pairs + rescued_pairs), key=lambda p: p[0])
    used_j: set[int] = set()
    for i_idx, j_idx in all_anchors:
        flat_official[i_idx]["start"] = round(w_tokens[j_idx]["start"], 3)
        flat_official[i_idx]["end"] = round(w_tokens[j_idx]["end"], 3)
        used_j.add(j_idx)

    idx = 0
    while idx < n_off:
        if flat_official[idx]["start"] is not None:
            idx += 1
            continue

        run_start = idx
        while idx < n_off and flat_official[idx]["start"] is None:
            idx += 1
        run_end = idx

        t_min = (
            flat_official[run_start - 1]["end"]
            if run_start > 0
            else max(0.0, w_tokens[0]["start"] - 0.3)
        )
        t_max = (
            flat_official[run_end]["start"]
            if run_end < n_off
            else max(t_min + 0.3 * (run_end - run_start), w_tokens[-1]["end"])
        )
        if t_max <= t_min:
            t_max = t_min + 0.08 * (run_end - run_start)

        active_between = [
            w_tokens[j]
            for j in range(n_wh)
            if j not in used_j
            and w_tokens[j]["end"] >= (t_min - 0.03)
            and w_tokens[j]["start"] <= (t_max + 0.03)
        ]
        _distribute_words_over_tokens(
            flat_official[run_start:run_end],
            active_between,
            t_min,
            t_max,
        )

    return len(all_anchors)


def parse_lrc_to_lines(
    synced_lrc: str,
    total_duration: float = 0.0,
    whisper_lines: list[dict] | None = None,
) -> list[dict]:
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

    w_tokens = _extract_whisper_tokens(whisper_lines or [])
    start_offset = _estimate_start_offset(entries, w_tokens)
    if abs(start_offset) >= 0.15:
        print(f"[PLN/Lyrics] Ajuste inicial detectado: {start_offset:+.2f}s")

    lines = []

    for idx, (raw_start_t, text) in enumerate(entries):
        adjusted_start = max(0.0, round(raw_start_t + start_offset - INITIAL_ATTACK_LEAD_SEC, 3))
        start_t = adjusted_start

        words_raw = text.split()
        natural_span = max(1.6, len(words_raw) * 0.45)
        next_raw_start = (
            max(0.0, entries[idx + 1][0] + start_offset - INITIAL_ATTACK_LEAD_SEC)
            if (idx + 1 < len(entries))
            else None
        )

        if next_raw_start is not None:
            end_t = round(min(next_raw_start - 0.06, start_t + natural_span), 3)
        else:
            fallback_end = total_duration if total_duration > start_t else start_t + natural_span
            end_t = round(min(fallback_end, start_t + natural_span), 3)
        if end_t <= start_t:
            end_t = round(start_t + 0.4, 3)

        # Janela inicial mais ampla para capturar a entrada da voz/ad-lib no começo da faixa
        early_pad = 1.6 if idx < 3 else 0.75
        win_start = max(0.0, start_t - early_pad)
        win_end = (next_raw_start + 0.40) if next_raw_start is not None else (end_t + 0.85)
        local_w = [t for t in w_tokens if win_start <= t["start"] <= win_end]

        words_list: list[dict] = []
        if local_w:
            local_items = [
                {"word": w, "norm": _normalize_token(w), "start": None, "end": None}
                for w in words_raw
            ]
            matched = _anchor_tokens_robustly(local_items, local_w)
            if matched > 0:
                words_list = [
                    {"word": it["word"], "start": it["start"], "end": it["end"]}
                    for it in local_items
                ]
                start_t = max(0.0, round(words_list[0]["start"] - INITIAL_ATTACK_LEAD_SEC, 3))
                words_list[0]["start"] = start_t
                end_t = words_list[-1]["end"]

        if not words_list:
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
            "start": round(start_t, 3),
            "end": round(end_t, 3),
            "text": text,
            "words": words_list,
        })
    return lines


def fetch_online_lyrics(query: str, target_duration: float = 0.0) -> list[dict]:
    queries = _build_query_variants(query)
    if not queries:
        return []

    all_candidates: list[tuple[int, float, bool, dict]] = []
    seen_ids: set = set()

    for q_variant in queries:
        try:
            resp = requests.get(
                "https://lrclib.net/api/search",
                params={"q": q_variant},
                headers={"User-Agent": "KaraokePipeline/2.4"},
                timeout=10,
            )
            resp.raise_for_status()
            results = resp.json()
            if not isinstance(results, list):
                continue

            for item in results[:8]:
                item_id = item.get("id")
                if item_id in seen_ids:
                    continue

                dur = float(item.get("duration") or 0.0)
                dur_diff = abs(dur - target_duration) if (target_duration > 0 and dur > 0) else 999.0
                has_synced = bool((item.get("syncedLyrics") or "").strip())
                has_plain = bool((item.get("plainLyrics") or "").strip())
                if not has_synced and not has_plain:
                    continue

                use_synced = has_synced and (dur_diff <= 15.0 or target_duration <= 0 or dur <= 0)
                seen_ids.add(item_id)
                all_candidates.append((0 if use_synced else 1, dur_diff, use_synced, item))

            if all_candidates:
                break
        except Exception as exc:
            print(f"[PLN/Lyrics] Aviso ao consultar LRCLIB ({exc})")

    all_candidates.sort(key=lambda x: (x[0], x[1]))
    return [
        {
            "syncedLyrics": (it.get("syncedLyrics") or "").strip() if ok_sync else "",
            "plainLyrics": (it.get("plainLyrics") or "").strip(),
            "trackName": it.get("trackName", ""),
            "artistName": it.get("artistName", ""),
        }
        for _, _, ok_sync, it in all_candidates[:4]
    ]


def align_official_lyrics_with_whisper(official_plain: str, whisper_lines: list[dict]) -> list[dict] | None:
    w_tokens = _extract_whisper_tokens(whisper_lines)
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

    matched_count = _anchor_tokens_robustly(flat_official, w_tokens)
    if matched_count / len(flat_official) < 0.40:
        print("[PLN/Lyrics] Baixa aderência entre letra online e áudio; usando transcrição ajustada.")
        return None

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
    raw_lines = lyrics_payload.get("lines", [])
    total_duration = float(lyrics_payload.get("duration") or 0.0)
    w_tokens = _extract_whisper_tokens(raw_lines)

    if song_query:
        candidates = fetch_online_lyrics(song_query, target_duration=total_duration)
        for online_data in candidates:
            track_label = f"{online_data['artistName']} - {online_data['trackName']}".strip(" -")

            if online_data.get("syncedLyrics"):
                if _verify_lyrics_match_audio(online_data["syncedLyrics"], w_tokens):
                    lrc_lines = parse_lrc_to_lines(
                        online_data["syncedLyrics"],
                        total_duration=total_duration,
                        whisper_lines=raw_lines,
                    )
                    if lrc_lines:
                        print(f"[PLN/Lyrics] Letra oficial validada (LRC + Whisper): {track_label}")
                        lyrics_payload["lines"] = lrc_lines
                        lyrics_payload["source"] = "lrclib_synced_lrc"
                        lyrics_payload["matched_track"] = track_label
                        return lyrics_payload

            if online_data.get("plainLyrics"):
                if _verify_lyrics_match_audio(online_data["plainLyrics"], w_tokens):
                    aligned = align_official_lyrics_with_whisper(online_data["plainLyrics"], raw_lines)
                    if aligned:
                        print(f"[PLN/Lyrics] Letra oficial validada (Plain + Whisper): {track_label}")
                        lyrics_payload["lines"] = aligned
                        lyrics_payload["source"] = "lrclib+whisper_aligned"
                        lyrics_payload["matched_track"] = track_label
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