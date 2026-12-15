import os, argparse, json, re, unicodedata, time, shutil, random
from urllib.error import HTTPError
from pathlib import Path
from datetime import datetime, timezone
from urllib.request import Request, urlopen
from urllib.parse import urlencode
ACERVO_DIR = Path("acervo_original")
DEFAULT_REQUESTED_BY = "KaraoGo"

GENRE_KEYWORDS: list[tuple[str, tuple[str, ...]]] = [
    ("Gospel", (
        "gospel", "louvor", "adoracao", "christian", "ccm", "worship",
        "aline barros", "gabriela rocha", "fernandinho", "anderson freire",
        "diante do trono", "isadora pompeo", "morada", "casa worship",
        "midian lima", "bruna karla", "damares", "thalles roberto", "preto no branco",
    )),
    ("Sertanejo", (
        "sertanejo", "modao", "arrocha", "feminejo", "agronejo",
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

def _norm(text: str) -> str:
    clean = unicodedata.normalize("NFKD", text or "").encode("ascii", "ignore").decode("ascii")
    return " ".join(clean.lower().strip().split())

def folder_safe_name(genre: str) -> str:
    return re.sub(r'[<>:"/\\|?*]+', "-", genre).strip() or "Outros"

REQUIRED_SONG_FILES = ("instrumental.ogg", "lyrics.json", "melody.json", "meta.json")

def is_complete_song(song_dir: Path) -> bool:
    return all((song_dir / name).is_file() and (song_dir / name).stat().st_size > 0
               for name in REQUIRED_SONG_FILES)

def song_size_mb(song_dir: Path) -> float:
    return round(sum(p.stat().st_size for p in song_dir.iterdir() if p.is_file()) / (1024 * 1024), 2)

def rebuild_catalog_manifest(acervo_dir: Path = ACERVO_DIR) -> list[dict]:
    songs_dir = acervo_dir / "songs"
    manifest_file = acervo_dir / "catalog.json"
    entries: list[dict] = []
    seen = set()
    if not songs_dir.exists():
        return entries

    for meta_file in sorted(songs_dir.rglob("meta.json")):
        try:
            meta = json.loads(meta_file.read_text(encoding="utf-8"))
            song_dir = meta_file.parent
            slug = meta.get("slug") or song_dir.name
            genre = meta.get("genre") or song_dir.parent.name
            if not is_complete_song(song_dir):
                continue
            if slug in seen:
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
                "song_path": song_dir.relative_to(acervo_dir).as_posix(),
            })
            seen.add(slug)
        except Exception:
            continue

    entries.sort(key=lambda x: x["title"].lower())
    temp_file = manifest_file.with_suffix(".json.tmp")
    temp_file.write_text(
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
    temp_file.replace(manifest_file)
    return entries

FOREIGN = set(INTERNATIONAL_POP_ARTISTS) | set('linkin park|eminem|metallica|queen|coldplay|nirvana|evanescence|imagine dragons|foo fighters|red hot chili peppers|green day|bon jovi|guns n roses|ac/dc|system of a down|the beatles|beatles|pink floyd|led zeppelin|u2|oasis|drake|travis scott|kendrick lamar|post malone|50 cent|snoop dogg|2pac|kanye west|xxxtentacion|juice wrld|adele'.split('|'))
SPECIAL = {'Gospel','Anime / Geek','Infantil'}
RULES = { _norm(a): g for g, artists in GENRE_KEYWORDS for a in artists }
RULES.update({'mc hariel':'Funk','sidoka':'Rap / Trap','racionais mc\'s':'Rap / Trap','jorge e mateus':'Sertanejo','exaltasamba':'Pagode / Samba'})
for a in FOREIGN: RULES[_norm(a)] = 'Internacional'
TAGS = {'sertanejo':'Sertanejo','pagode':'Pagode / Samba','samba':'Pagode / Samba','forro':'Forró','piseiro':'Forró','baile funk':'Funk','funk carioca':'Funk','brazilian funk':'Funk','hip hop':'Rap / Trap','rap':'Rap / Trap','trap':'Rap / Trap','rock':'Rock','pop':'Pop','mpb':'MPB','bossa nova':'MPB','gospel':'Gospel','christian':'Gospel','anime':'Anime / Geek','children\'s music':'Infantil'}
VALID = set(RULES.values()) | {'Outros','Internacional','Seresta'}
TAGS.update({'arrocha':'Seresta','seresta':'Seresta','arrocha romantico':'Seresta'})

def save(path, data):
    tmp = path.with_suffix(path.suffix + '.tmp')
    tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding='utf-8')
    tmp.replace(path)

RULES.update({
    'eric land':'Forró', 'israel & rodolffo':'Sertanejo', 'israel e rodolffo':'Sertanejo',
    'grupo benzadeus':'Pagode / Samba', 'vitinho':'Pagode / Samba',
    'bk':'Rap / Trap', 'bk\'':'Rap / Trap', '3 palavrinhas':'Gospel',
    'cancao & louvor':'Gospel', 'cancao e louvor':'Gospel', 'julliany souza':'Gospel',
    'leo brandao':'Gospel', 'criancas diante do trono':'Gospel',
    'grupo menos e mais':'Pagode / Samba', 'grupo revelacao':'Pagode / Samba',
    'mc kevin':'Funk', 'mc cabelinho':'Rap / Trap', 'bruno e denner':'Sertanejo',
    'jorge ben jor':'MPB', 'raul seixas':'Rock', 'rbd':'Internacional',
    'backstreet boys':'Internacional', 'britney spears':'Internacional',
    'avril lavigne':'Internacional', 'paramore':'Internacional', 'akon':'Internacional',
})
# Avoid treating generic genre words as artist identities.
for key in TAGS:
    RULES.pop(key, None)
for key in ('fabiano','rose','belo','morada','topic','iza','vitinho','ferrugem'):
    RULES.pop(key, None)

BLOCKED = {}
LAST_REQUEST = {}

def fetch_json(provider, url):
    if time.monotonic() < BLOCKED.get(provider, 0):
        print(f'  [API] {provider}: pausa temporaria', flush=True)
        return None
    for attempt in range(2):
        time.sleep(max(0, (3.2 if provider == "iTunes" else 1.2) - (time.monotonic() - LAST_REQUEST.get(provider, 0))))
        LAST_REQUEST[provider] = time.monotonic()
        try:
            with urlopen(Request(url, headers={'User-Agent':'KaraoGoGenreAudit/4.0','Accept':'application/json'}), timeout=8) as r:
                data = json.load(r)
            if isinstance(data, dict) and data.get('error'):
                raise ValueError(str(data['error']))
            return data
        except Exception as exc:
            print(f'  [API] {provider}: {exc}', flush=True)
            if isinstance(exc, HTTPError) and exc.code in (401,403,404): break
            if attempt == 0: time.sleep(2)
    BLOCKED[provider] = time.monotonic() + 60
    return None

def lookup(artist, cache):
    key = _norm(artist)
    if key in cache and isinstance(cache[key],dict):
        print(f'  [CACHE] {artist}', flush=True)
        return cache[key]
    print(f'  [API] MusicBrainz: {artist}', flush=True)
    query = 'artist:"' + re.sub(r'["\\]', '', artist) + '"'
    data = fetch_json('MusicBrainz','https://musicbrainz.org/ws/2/artist/?'+urlencode({'query':query,'fmt':'json','limit':5}))
    if not data: return None
    matches = [a for a in data.get('artists',[]) if _norm(a.get('name','')) == key and int(a.get('score',0)) >= 95]
    if len(matches) != 1: return None
    a = matches[0]
    result = {'country':a.get('country',''), 'tags':[t['name'] for t in sorted(a.get('tags',[]), key=lambda t:t.get('count',0), reverse=True)]}
    if result['country'] or result['tags']: cache[key] = result
    return result

def deezer_track(artist, track, cache):
    key = 'deezer:' + _norm(artist+' - '+track)
    if key in cache: return cache[key]
    print(f'  [API] Deezer: {artist} - {track}', flush=True)
    query = 'artist:"'+artist.replace('"','')+'" track:"'+track.replace('"','')+'"'
    data = fetch_json('Deezer','https://api.deezer.com/search?'+urlencode({'q':query,'limit':10}))
    if not data: return None
    for item in data.get('data',[]):
        if _norm(item.get('artist',{}).get('name','')) != _norm(artist): continue
        if _norm(item.get('title','')) != _norm(track): continue
        aid = item.get('album',{}).get('id')
        if not aid: continue
        album = fetch_json('Deezer',f'https://api.deezer.com/album/{int(aid)}')
        if not album: return None
        tags = [TAGS[_norm(g.get('name',''))] for g in album.get('genres',{}).get('data',[]) if _norm(g.get('name','')) in TAGS]
        if len(set(tags)) == 1:
            cache[key] = tags[0]; return tags[0]
    return None

GEEK_ARTISTS = ("7 Minutoz", "7 Minutos", "MHRAP", "AniRap", "Enygma", "Player Tauz", "Tauz", "M4rkim", "Daarui", "Kaito", "WLO", "Basara", "Chrono", "NerdHits", "D.Y.A", "Okabe", "TK Raps", "Shiny", "Papyrus da Batata")
RULES.update({_norm(a): 'Anime / Geek' for a in GEEK_ARTISTS})
# Nomes ambiguos nao recebem classificacao automatica por artista.
for a in ('vitinho', 'fabiano', 'kaito', 'chrono', 'shiny', 'ludmilla', 'anitta', 'fagner', 'alceu valenca', 'elba ramalho'):
    RULES.pop(a, None)

def classify(meta, cache, offline, overrides):
    from difflib import SequenceMatcher
    import os
    slug=meta.get('slug',''); title=meta.get('title','')
    artist=meta.get('artist') or (title.split(' - ',1)[0] if ' - ' in title else '')
    artist=re.sub(r'^\s*\d+[.\-_)]\s*','',artist)
    track=title.split(' - ',1)[-1]
    def clean(t):
        t=re.sub(r'\s*[\[(](?:feat|ft|part|ao vivo|live|remaster)[^\])]*[\])]','',t,flags=re.I)
        t=re.sub(r'\s+-\s+(?:ao vivo|live|remaster|acoustic|acustico).*$', '',t,flags=re.I)
        return _norm(t)
    artists=[x.strip() for x in re.split(r',|\s+(?:feat\.?|ft\.?|featuring|part\.?)\s+',artist,flags=re.I) if x.strip()]
    evidence=[]; meta['_audit_evidence']=evidence
    def add(source, genre, weight, detail):
        if genre not in VALID: return
        evidence.append(dict(source=source,genre=genre,weight=weight,detail=detail))
        print(f'  [EVIDENCIA] {source}: {genre} ({weight}) | {detail}',flush=True)
    def tag(t):
        n=_norm(t)
        return TAGS.get(n) or {'brazilian pop':'Pop','musica popular brasileira':'MPB','brazilian hip hop':'Rap / Trap','rap/hip hop':'Rap / Trap','rap/hip-hop':'Rap / Trap','hip-hop/rap':'Rap / Trap','hip-hop':'Rap / Trap','christian & gospel':'Gospel','inspirational':'Gospel',"children's music":'Infantil','alternative':'Rock','hard rock':'Rock','metal':'Rock','piseiro':'Forró','baiao':'Forró','brazilian country':'Sertanejo'}.get(n)
    def tags(source, raw, weight):
        genres={tag(t) for t in raw}-{None}
        for g in sorted(genres): add(source,g,weight/len(genres),', '.join(raw))
    def request(provider,url,params):
        key='v3:'+provider+':'+url+'?'+urlencode(params)
        if key in cache:
            print(f'  [CACHE] {provider}',flush=True); return cache[key]
        print(f'  [API] {provider}: {artist} - {track}',flush=True)
        data=fetch_json(provider,url+'?'+urlencode(params))
        if data and any(data.get(k) for k in ('data','results','recordings','genres','tags','id')): cache[key]=data
        return data or {}
    def match(name, song, duration=0):
        if not artists or _norm(name)!=_norm(artists[0]): return False
        if SequenceMatcher(None,clean(song),clean(track)).ratio()<.94: return False
        expected=float(meta.get('duration_sec') or 0)
        return not (expected and duration and abs(expected-duration)>max(18,expected*.12))
    if slug in overrides: return overrides[slug],'manual',True
    if not artists: return None,'artista ausente',False
    for i,name in enumerate(artists):
        g=RULES.get(_norm(name)); add('regra principal' if i==0 else 'participacao',g,4 if i==0 else 1,name)
    primary=artists[0]
    primary_rule=RULES.get(_norm(primary))
    known=[RULES.get(_norm(n)) for n in artists]
    if primary_rule in SPECIAL or primary_rule=='Internacional' or (primary_rule and all(g==primary_rule for g in known)):
        return primary_rule, 'regra local de artista; sem consultas', True
    if not offline:
        q=lambda x: re.sub(r'["\\]','',x)
        def ranked(rows, name, song, duration):
            candidates=[]
            for r in rows:
                n=name(r); t=song(r); d=duration(r)
                sim=SequenceMatcher(None,clean(t),clean(track)).ratio()
                ok=match(n,t,d)
                print(f'  [CANDIDATO] {n} - {t} | similaridade={sim:.2f} | duracao={d} | {"aceito" if ok else "rejeitado"}',flush=True)
                if ok: candidates.append((sim,r))
            return [r for _,r in sorted(candidates,key=lambda x:x[0],reverse=True)]
        dm=[]
        for query in (primary+' '+track, f'artist:"{q(primary)}" track:"{q(track)}"', primary+' '+clean(track)):
            dz=request('Deezer','https://api.deezer.com/search',{'q':query,'limit':15})
            dm=ranked(dz.get('data',[]),lambda r:r.get('artist',{}).get('name',''),lambda r:r.get('title',''),lambda r:r.get('duration') or 0)
            if dm: break
            if BLOCKED.get('Deezer',0)>time.monotonic(): break
        if dm and dm[0].get('album',{}).get('id'):
            r=dm[0]
            album=request('Deezer','https://api.deezer.com/album/'+str(r['album']['id']),{})
            raw=[g.get('name','') for g in album.get('genres',{}).get('data',[])]
            label=album.get('label','') or ''
            contributors=[c.get('name','') for c in album.get('contributors',[])]
            meta['_audit_deezer']={'track_id':r.get('id'),'album_id':album.get('id'),'isrc':r.get('isrc'),'label':label,'contributors':contributors,'genres':raw}
            print(f'  [DEEZER] {raw} | gravadora={label} | artistas={contributors}',flush=True)
            tags('Deezer album',raw,6)
            if 'geek' in _norm(label):
                add('Deezer gravadora','Anime / Geek',7,label)
                return 'Anime / Geek','gravadora geek; revisar tema',False
        if not any(e['source']=='Deezer album' for e in evidence):
            it=request('iTunes','https://itunes.apple.com/search',{'term':primary+' '+track,'entity':'song','country':'BR','limit':15})
            im=ranked(it.get('results',[]),lambda r:r.get('artistName',''),lambda r:r.get('trackName',''),lambda r:(r.get('trackTimeMillis') or 0)/1000)
            if im: tags('iTunes faixa',[im[0].get('primaryGenreName','')],5)
        if not primary_rule:
            info=lookup(primary,cache)
            if info:
                country=info.get('country'); raw=info.get('tags',[])
                if country and country!='BR': add('MusicBrainz origem','Internacional',8,country)
                elif country=='BR': tags('MusicBrainz artista',raw,3)
        if not evidence:
            mb=request('MusicBrainz','https://musicbrainz.org/ws/2/recording/',{'query':f'recording:"{q(track)}" AND artist:"{q(primary)}"','fmt':'json','limit':10})
            for r in mb.get('recordings',[]):
                if any(match(c.get('name',''),r.get('title',''),(r.get('length') or 0)/1000) for c in r.get('artist-credit',[]) if isinstance(c,dict)):
                    detail=request('MusicBrainz','https://musicbrainz.org/ws/2/recording/'+r['id'],{'inc':'genres+tags+artist-credits','fmt':'json'})
                    tags('MusicBrainz faixa',[t['name'] for t in detail.get('genres',[])+detail.get('tags',[]) if t.get('count',1)>0],7)
                    break
    if not evidence: return None,'sem evidencia suficiente',False
    scores={}
    for e in evidence: scores[e['genre']]=scores.get(e['genre'],0)+e['weight']
    primary_rule=RULES.get(_norm(artists[0]))
    special=[g for g in SPECIAL if g==primary_rule or sum(e['weight'] for e in evidence if e['genre']==g and 'faixa' in e['source'])>=7]
    if len(special)==1: winner=special[0]
    elif primary_rule=='Internacional' or any(e['source']=='MusicBrainz origem' for e in evidence): winner='Internacional'
    else: winner=max(scores,key=scores.get)
    margin=scores[winner]-max((v for g,v in scores.items() if g!=winner),default=0)
    sources={e['source'] for e in evidence if e['genre']==winner and e['source'] not in ('participacao','MusicBrainz convidado')}
    conflict=any(e['genre']!=winner and ('faixa' in e['source'] or e['source']=='Deezer album') for e in evidence)
    if not primary_rule and winner not in SPECIAL and not any(e['source']=='MusicBrainz origem' or e['source']=='MusicBrainz artista' for e in evidence): conflict=True
    auto=not conflict and ((len(sources)>=2 and margin>=4) or (primary_rule==winner and all(RULES.get(_norm(n))==winner for n in artists) and len(scores)==1))
    print(f'  [PLACAR] {scores} | margem={margin:.1f}',flush=True)
    return winner, 'evidencias ponderadas; '+str(scores),auto

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--path',required=True,type=Path)
    mode=parser.add_mutually_exclusive_group(); mode.add_argument('--dry-run',action='store_true'); mode.add_argument('--apply',action='store_true')
    parser.add_argument("--limit", type=int, default=None)
    parser.add_argument("--random", action="store_true")
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument('--offline',action='store_true'); parser.add_argument('--include-review',action='store_true'); parser.add_argument('--overrides',type=Path)
    args=parser.parse_args(); root=args.path.resolve(); songs=root/'songs'
    if not songs.is_dir(): parser.error('Pasta songs nao encontrada: '+str(songs))
    cachefile=root/'genre_cache_v4.json'; previous=root/'genre_cache_v3.json'; cache=json.loads(cachefile.read_text(encoding='utf-8')) if cachefile.exists() else json.loads(previous.read_text(encoding='utf-8')) if previous.exists() else {}
    cache={k:v for k,v in cache.items() if not k.startswith('v3:') or (isinstance(v,dict) and any(v.get(x) for x in ('data','results','recordings','genres','tags','id')))}
    overrides=json.loads(args.overrides.read_text(encoding='utf-8')) if args.overrides else {}
    if any(g not in VALID for g in overrides.values()): parser.error('Genero manual invalido')
    report=[]; records=[]; seen=set()
    print(f"[SCAN] Lendo {songs}", flush=True)
    for f in sorted(songs.rglob('meta.json')):
        if not is_complete_song(f.parent): print('[INCOMPLETA]',f.parent); continue
        meta=json.loads(f.read_text(encoding='utf-8')); slug=meta.get('slug') or f.parent.name
        if slug in seen: parser.error('Slug duplicado; resolva antes de continuar: '+slug)
        seen.add(slug); records.append((f,meta))
    if args.limit is not None and args.limit < 1: parser.error('--limit deve ser positivo')
    if args.random: random.Random(args.seed).shuffle(records)
    selected = records[:args.limit]
    print(f'[SCAN] {len(records)} musicas completas. Analisando {len(selected)}. Ctrl+C para parar.', flush=True)
    started = time.monotonic()
    checked = 0
    try:
        for i,(f,meta) in enumerate(selected,1):
            old=meta.get('genre','Outros')
            print(f'[{i}/{len(selected)}] {meta.get("title", f.parent.name)} | Atual: {old}', flush=True)
            genre,reason,auto=classify(meta,cache,args.offline,overrides)
            same = genre == old and f.parent.parent.name == folder_safe_name(genre)
            status = 'correto' if same else 'automatico' if auto else 'revisao' if genre else 'sem classificacao'
            print(f'  [{status.upper()}] {old} -> {genre or "manter"} | {reason}', flush=True)
            if True:
                report.append({'slug':meta.get('slug',f.parent.name),'title':meta.get('title',''),'old':old,'new':genre,'reason':reason,'status':status,'old_path':f.parent.relative_to(root).as_posix(),'evidence':meta.get('_audit_evidence',[]),'deezer':meta.get('_audit_deezer',{})})
            checked = i
            elapsed = time.monotonic()-started
            print(f'  Progresso: {i/len(selected):.1%} | Restante estimado: {elapsed/i*(len(selected)-i):.0f}s', flush=True)
            if i % 10 == 0:
                save(cachefile,cache)
                save(root/'genre_report.json',report)
    except KeyboardInterrupt:
        save(cachefile,cache); save(root/'genre_report.json',report)
        print(f'\n[INTERROMPIDO] {checked}/{len(selected)} analisadas. Cache e relatorio parcial salvos. Nenhuma musica alterada.', flush=True)
        return
    save(cachefile,cache); save(root/'genre_report.json',report)
    if args.apply:
        stamp=datetime.now().strftime('%Y%m%d_%H%M%S_%f'); backup=root/'genre_backups'/stamp; backup.mkdir(parents=True)
        if (root/'catalog.json').exists(): shutil.copy2(root/'catalog.json',backup/'catalog.json')
        save(backup/'plan.json',report)
        changed=0
        try:
            for e in report:
                if e['status']=='correto' or not e['new'] or (e['status']!='automatico' and not args.include_review): continue
                olddir=root/e['old_path']; dest=songs/folder_safe_name(e['new'])/olddir.name
                if dest != olddir and dest.exists(): print('[CONFLITO]',dest); continue
                meta=json.loads((olddir/'meta.json').read_text(encoding='utf-8')); save(backup/(str(changed)+'.json'),{'path':e['old_path'],'new_path':dest.relative_to(root).as_posix(),'meta':meta})
                dest.parent.mkdir(parents=True,exist_ok=True)
                if dest != olddir: olddir.rename(dest)
                try:
                    meta['genre']=e['new']; save(dest/'meta.json',meta)
                except Exception:
                    if dest != olddir: dest.rename(olddir)
                    raise
                changed+=1
                print(f"[APLICADO {changed}] {e['title']}: {e['old']} -> {e['new']}", flush=True)
        finally:
            rebuild_catalog_manifest(root)
        print(f'Alteradas: {changed}. Backup: {backup}')
    print(f'Total: {len(records)} | Analisadas: {checked} | Automaticas: {sum(e["status"]=="automatico" for e in report)} | Revisao: {sum(e["status"]=="revisao" for e in report)} | Sem classificacao: {sum(e["status"]=="sem classificacao" for e in report)}')
    print('Relatorio:',root/'genre_report.json')

if __name__=='__main__': main()
