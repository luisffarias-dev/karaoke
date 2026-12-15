import argparse
import json
from pathlib import Path
from collections import Counter
import re
from urllib.parse import urlencode
from difflib import SequenceMatcher
import genre_engine as engine
from apply_genres import scan_groups, duplicate_plan, snapshot

norm = engine._norm
ALIASES = dict(engine.TAGS)
ALIASES.update({'samba/pagode':'Pagode / Samba','infantil':'Infantil','kids':'Infantil','children':'Infantil','rap/hip hop':'Rap / Trap','musica religiosa':'Gospel','musica popular brasileira':'MPB','hard rock':'Rock','metal':'Rock','indie rock':'Rock','brazilian hip hop':'Rap / Trap','hip-hop/rap':'Rap / Trap','hip-hop':'Rap / Trap','christian & gospel':'Gospel','brazilian country':'Sertanejo','baiao':'Forró'})
# Axe/Forro is ambiguous and intentionally not mapped automatically.
engine.TAGS.update(ALIASES)
engine.VALID = set(engine.VALID) | {'Seresta'}
SEResta_ARTISTS = ('nadson o ferinha', 'unha pintada', 'silvanno salles', 'silvano salles', 'devinho novaes', 'asas livres', 'pablo do arrocha', 'tayrone', 'tayrone cigano', 'nara costa', 'toque dez', 'kaelzinho ferraz')
ALIASES.update({'seresta':'Seresta','arrocha':'Seresta','arrocha romantico':'Seresta','seresta romantica':'Seresta'})
engine.TAGS.update(ALIASES)
SPECIAL = engine.SPECIAL

def artists(row):
    name = row['title'].split(' - ',1)[0] if ' - ' in row['title'] else ''
    name = re.sub(r'^\s*\d+[.\-_)]\s*','',name)
    return [norm(a) for a in re.split(r',|\s+(?:feat\.?|ft\.?|featuring|part\.?)\s+',name,flags=re.I) if a.strip()]

def decide(row, db, cache, overrides, language=None):
    names=artists(row); primary=names[0] if names else ''
    entry=db.get(primary,{})
    rule=entry.get('category') if entry.get('verified') else None
    country=entry.get('country') if entry.get('verified') else None
    old=row['old']; raw=row.get('deezer') or {}; ev=[]
    def add(source,g,w,detail):
        if g in engine.VALID: ev.append(dict(source=source,genre=g,weight=w,detail=detail))
    def finish(g,reason,auto=False):
        same=g==old and Path(row['old_path']).parent.name==engine.folder_safe_name(g)
        return {**row,'new':g,'reason':reason,'status':'correto' if same else 'automatico' if auto and g else 'revisao' if g else 'sem classificacao','evidence':ev,'previous_evidence':row.get('evidence',[])}
    if old == 'Teste' or 'microphone_test' in row['slug'] or 'teste de microfone' in norm(row['title']):
        return {**finish(old,'faixa funcional protegida'), 'status':'correto'}
    if row['slug'] in overrides:
        return finish(overrides[row['slug']],'correcao manual',True)
    if entry.get('locked') and rule:
        add('restricao editorial',rule,10,primary)
        conflicts = {db[n]['category'] for n in names[1:] if db.get(n,{}).get('locked') and db[n]['category'] != rule}
        if conflicts and rule not in SPECIAL and rule != 'Internacional':
            return finish(rule,'colaboracao entre generos; revisar',False)
        return finish(rule,'restricao editorial por artista',True)
    if rule: add('base local',rule,4,primary)
    for n in names[1:]:
        e=db.get(n,{})
        if e.get('verified'): add('participacao',e.get('category'),1,n)
    for e in row.get('evidence',[]):
        if e['source']=='MusicBrainz origem': country=e['detail']
        if e['source'] in ('iTunes faixa','MusicBrainz faixa','MusicBrainz artista'):
            add(e['source'],e['genre'],min(e['weight'],1 if e['genre']=='Pop' else 5),e['detail'])
    info=cache.get(primary,{})
    if isinstance(info,dict) and not country: country=info.get('country')
    mapped={ALIASES.get(norm(g)) for g in raw.get('genres',[])}-{None}
    for g in sorted(mapped): add('Deezer album',g,1 if g=='Pop' else 6,', '.join(raw['genres']))
    if rule in SPECIAL: return finish(rule,'categoria especial da base local',True)
    if 'geek' in norm(raw.get('label') or ''): return finish('Anime / Geek','gravadora geek; revisar tema')
    if len(mapped & SPECIAL)==1: return finish(next(iter(mapped & SPECIAL)),'categoria especial do album',False)
    if language and language != 'pt' and (rule == 'Internacional' or (country and country != 'BR')): return finish('Internacional','idioma e origem identificados: '+language,True)
    if primary == 'yan' and old == 'Pagode / Samba': return finish(old,'Yan brasileiro de pagode',True)
    if language is None and (rule=='Internacional' or (country and country!='BR')):
        return finish('Internacional','origem anterior; idioma desconhecido',False)
    ev[:] = [e for e in ev if e['genre']!='Internacional']
    if old=='Internacional' and language is None:
        return finish(None,'idioma desconhecido; manter categoria')
    scores=Counter()
    for e in ev: scores[e['genre']]+=e['weight']
    if not scores: return finish(None,'sem evidencia suficiente')
    winner,score=scores.most_common(1)[0]
    margin=score-max((v for g,v in scores.items() if g!=winner),default=0)
    if winner=='Pop' and old!='Pop' and not rule: return finish(None,'Pop generico; manter categoria ate revisao')
    if margin<2: return finish(None,'evidencias conflitantes')
    strong={e['source'] for e in ev if e['genre']==winner and e['source']!='participacao'}
    auto=(rule==winner and len(strong)>=2 and margin>=4) or (rule==winner and all(db.get(n,{}).get('category')==winner for n in names) and len(scores)==1)
    return finish(winner,'evidencias reavaliadas: '+str(dict(scores)),auto)

def load(p,default):
    return json.loads(p.read_text(encoding='utf-8-sig')) if p.exists() else default

def read_language(root, row):
    folder=(root/row['old_path']).resolve()
    if not folder.is_relative_to((root/'songs').resolve()):
        return None, 'caminho invalido'
    for filename in ('meta.json','lyrics.json'):
        try:
            data=load(folder/filename,{})
            value=str(data.get('language') or '').strip().lower().replace('_','-')
            if value in ('portuguese','portugues','português'): value='pt'
            code=value.split('-')[0]
            if re.fullmatch(r'[a-z]{2}',code) and code not in ('xx','zz'):
                return code, filename
        except (OSError,ValueError,AttributeError):
            continue
    return None, 'ausente ou desconhecido'

def enforce_language(result, language):
    if result['old']=='Teste' or result['reason']=='faixa funcional protegida':
        return result
    if language=='pt' and result['new']=='Internacional' and result['reason'] not in ('restricao editorial por artista','correcao manual'):
        return {**result,'new':None,'status':'revisao','reason':result['reason']+'; idioma divergente; revisar' }
    if language and language!='pt' and result['new'] == 'Internacional' and result['reason'] not in ('restricao editorial por artista','correcao manual'):
        same=result['old']=='Internacional' and Path(result['old_path']).parent.name=='Internacional'
        return {**result,'new':'Internacional','status':'correto' if same else 'automatico','reason':'idioma identificado: '+language}
    return result


def resolve_online(row, result, db, cache, overrides, language, online_cache, root):
    names=artists(row)
    if not names or ' - ' not in row['title']:
        return result
    primary=names[0]
    track=row['title'].split(' - ',1)[1]
    def clean(t):
        return norm(re.sub(r'\s+-\s+(?:ao vivo|live|remaster|acoustic|acustico).*$', '', t, flags=re.I))
    duration=0
    try:
        folder=(root/row['old_path']).resolve()
        if folder.is_relative_to((root/'songs').resolve()):
            duration=float(load(folder/'meta.json',{}).get('duration_sec') or 0)
    except (OSError,ValueError,TypeError):
        pass
    def request(provider,url,params):
        key=provider+':'+url+'?'+urlencode(params)
        if key in online_cache: return online_cache[key]
        data=engine.fetch_json(provider,url+'?'+urlencode(params))
        if isinstance(data,dict): online_cache[key]=data
        return data or {}
    def match(a,t,d):
        return norm(a)==primary and clean(t)==clean(track) and not (duration and d and abs(duration-d)>max(15,duration*.10))
    def genres(raw):
        return {ALIASES.get(norm(t)) for t in raw}-{None,'Internacional'}
    evidence=list(result['evidence'])
    def add(source,raw,weight):
        gs=genres(raw)
        for g in sorted(gs):
            e=dict(source=source,genre=g,weight=1 if g=='Pop' else weight/max(1,len(gs)),detail=', '.join(raw))
            if not any(x['source']==source and x['genre']==g for x in evidence): evidence.append(e)
    def evaluate():
        scores=Counter()
        for e in evidence:
            if e['genre']!='Internacional': scores[e['genre']]+=e['weight']
        if not scores: return None
        g,w=scores.most_common(1)[0]
        margin=w-max((v for k,v in scores.items() if k!=g),default=0)
        if g=='Pop' and row['old']!='Pop' and not any(e['genre']==g and e['source']=='base local' for e in evidence): return None
        if w<5 or margin<3: return None
        sources={e['source'] for e in evidence if e['genre']==g and e['source']!='participacao'}
        same=g==row['old'] and Path(row['old_path']).parent.name==engine.folder_safe_name(g)
        return {**result,'new':g,'evidence':evidence,'reason':'fallback online: '+str(dict(scores)),'status':'correto' if same else 'automatico' if len(sources)>=2 and margin>=4 else 'revisao'}
    # Existing album evidence is reused; only search again if it is missing or generic.
    raw=row.get('deezer') or {}
    if not (genres(raw.get('genres',[]))-{'Pop'}):
        data=request('Deezer','https://api.deezer.com/search',{'q':primary+' '+track,'limit':15})
        matches=[x for x in data.get('data',[]) if match(x.get('artist',{}).get('name',''),x.get('title',''),x.get('duration') or 0)]
        matches.sort(key=lambda x:abs(duration-(x.get('duration') or 0)) if duration else 0)
        if matches and matches[0].get('album',{}).get('id'):
            album=request('Deezer','https://api.deezer.com/album/'+str(matches[0]['album']['id']),{})
            add('Deezer album',[g['name'] for g in album.get('genres',{}).get('data',[]) if g.get('name')],6)
    candidate=evaluate()
    if candidate and candidate['status']!='revisao': return candidate
    if not any(e['source']=='iTunes faixa' and e['genre']!='Pop' for e in evidence):
        data=request('iTunes','https://itunes.apple.com/search',{'term':primary+' '+track,'entity':'song','country':'BR','limit':15})
        matches=[x for x in data.get('results',[]) if match(x.get('artistName',''),x.get('trackName',''),(x.get('trackTimeMillis') or 0)/1000)]
        if matches: add('iTunes faixa',[matches[0].get('primaryGenreName','')],5)
    candidate=evaluate()
    if candidate and candidate['status']!='revisao': return candidate
    q=lambda t: re.sub(r'["\\]','',t)
    data=request('MusicBrainz','https://musicbrainz.org/ws/2/recording/',{'query':f'recording:"{q(track)}" AND artist:"{q(primary)}"','fmt':'json','limit':10})
    for x in data.get('recordings',[]):
        if x.get('id') and any(match(c.get('name',''),x.get('title',''),(x.get('length') or 0)/1000) for c in x.get('artist-credit',[]) if isinstance(c,dict)):
            detail=request('MusicBrainz','https://musicbrainz.org/ws/2/recording/'+x['id'],{'inc':'genres+tags','fmt':'json'})
            add('MusicBrainz faixa',[t['name'] for t in detail.get('genres',[])+detail.get('tags',[]) if t.get('name') and t.get('count',1)>0],7)
            break
    return evaluate() or {**result,'evidence':evidence}


def main():
    p=argparse.ArgumentParser(); p.add_argument('--path',type=Path,required=True); p.add_argument('--report',type=Path); p.add_argument('--database',type=Path); p.add_argument('--overrides',type=Path); p.add_argument('--dry-run',action='store_true'); p.add_argument('--offline',action='store_true'); p.add_argument('--online',action='store_true'); a=p.parse_args()
    root=a.path.resolve(); source=a.report or root/'genre_report.json'; rows=load(source,[])
    if not isinstance(rows,list): p.error('Relatorio V4 invalido: '+str(source))
    dbpath=a.database or Path(__file__).with_name('artists_database.json'); db=load(dbpath,{}); cache=load(root/'genre_cache_v4.json',{}); overrides=load(a.overrides,{}) if a.overrides else {}
    if any(g not in engine.VALID for g in overrides.values()): p.error('Categoria manual invalida')
    prior = load(root/'genre_report_v43.json', [])
    by_slug = {r['slug']:r for r in rows}
    prior_by_slug = {r['slug']:r for r in prior}
    preferred = {r['slug']:r.get('new') or r.get('old') for r in prior}
    groups = scan_groups(root)
    rows = []
    for i,(slug,copies) in enumerate(groups.items(),1):
        old = by_slug.get(slug,{})
        keep, duplicates, conflict = duplicate_plan(root,copies,preferred.get(slug) or old.get('new'))
        folder, meta = keep
        title = meta.get('title',slug)
        row = dict(old) if old.get('title') == title else {}
        previous = prior_by_slug.get(slug,{})
        if previous.get('title') == title:
            row.setdefault('deezer',previous.get('deezer',{}))
            row['evidence'] = previous.get('evidence',row.get('evidence',[]))
        row.update(slug=slug,title=title,old=meta.get('genre','Outros'),old_path=folder.relative_to(root).as_posix(),duplicates=duplicates,duplicate_conflict=conflict)
        if duplicates:
            row['keep_hashes']=snapshot(folder)
            print(f'[DUPLICATA {i}/{len(groups)}] {slug}: {len(copies)} copias | manter {row["old_path"]} | {"PRESERVAR VERSOES" if conflict else "IDENTICAS"}',flush=True)
        rows.append(row)
    print(f'[SCAN] {len(rows)} slugs | {sum(len(r["duplicates"]) for r in rows)} copias extras',flush=True)
    if a.online and a.offline: p.error('Escolha online ou offline')
    online_cache_path=root/'genre_cache_v43.json'
    online_cache=load(online_cache_path,{})
    queried=0
    for name, genre in {'3 palavrinhas':'Gospel','criancas diante do trono':'Gospel'}.items():
        db[name]={'category':genre,'verified':True,'source':'regra editorial V4.2'}
    out=[]
    for i,r in enumerate(rows,1):
        language, source_name=read_language(root,r)
        result=decide(r,db,cache,overrides,language)
        if not a.offline and result['status'] in ('sem classificacao','revisao') and not result['reason'].startswith('colaboracao entre generos'):
            queried+=1
            result=resolve_online(r,result,db,cache,overrides,language,online_cache,root)
            engine.save(online_cache_path,online_cache)
        result=enforce_language(result,language)
        primary = next(iter(artists(r)), '')
        if db.get(primary,{}).get('verified') is False and result['status']=='automatico' and r['slug'] not in overrides:
            result['status']='revisao'
            result['reason'] += '; artista ambiguo ou multigenero'
        result.update(language=language,language_source=source_name)
        out.append(result)
        print(f'[{i}/{len(rows)}] {result["status"]}: {r["title"]} | {r["old"]} -> {result["new"] or "manter"}')
    engine.save(root/'genre_report_v43.json',out)
    print("Duplicatas seguras:",sum(d["safe"] for r in out for d in r["duplicates"]),"| Grupos com versoes diferentes:",sum(r["duplicate_conflict"] for r in out))
    print('Faixas encaminhadas ao fallback online:',queried)
    print('Idiomas:',dict(Counter(r['language'] or 'desconhecido' for r in out))); print(dict(Counter(r['status'] for r in out))); print('Nenhuma musica alterada. Relatorio:',root/'genre_report_v43.json')
if __name__=='__main__': main()
