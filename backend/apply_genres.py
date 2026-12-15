import argparse
import hashlib
import shutil
from collections import defaultdict
import json
from pathlib import Path
from collections import Counter
from datetime import datetime, timezone


def load(path):
    return json.loads(path.read_text(encoding='utf-8-sig'))


def save(path, data):
    tmp = path.with_name(path.name + '.tmp')
    tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding='utf-8')
    tmp.replace(path)


REQUIRED = ('instrumental.ogg', 'lyrics.json', 'melody.json', 'meta.json')


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as f:
        for block in iter(lambda: f.read(1024 * 1024), b''):
            h.update(block)
    return h.hexdigest()


def snapshot(folder):
    if folder.is_symlink() or any(p.is_symlink() for p in folder.rglob('*')):
        raise ValueError(f'Link nao permitido: {folder}')
    for name in REQUIRED:
        if not (folder / name).is_file() or not (folder / name).stat().st_size:
            raise ValueError(f'Arquivo incompleto: {folder / name}')
    return {p.relative_to(folder).as_posix(): digest(p) for p in sorted(folder.rglob('*')) if p.is_file()}


def scan_groups(root):
    songs = root / 'songs'
    if not songs.is_dir():
        raise ValueError(f'Pasta ausente: {songs}')
    groups = defaultdict(list)
    for p in sorted(songs.rglob('meta.json')):
        m = load(p)
        slug = m.get('slug') or p.parent.name
        if p.parent.name != slug or not p.parent.resolve().is_relative_to(songs.resolve()):
            raise ValueError(f'Slug/caminho invalido: {p}')
        groups[slug].append((p.parent, m))
    return groups


def duplicate_plan(root, copies, preferred=None):
    if len(copies) == 1:
        return copies[0], [], False
    def rank(item):
        p, m = item
        return (m.get('genre') == preferred, (p/'cover.jpg').is_file(), p.parent.name == str(m.get('genre','')).replace(' / ', ' - '))
    keep = max(copies, key=rank)
    hashes = {p: snapshot(p) for p, m in copies}
    base = hashes[keep[0]]
    records = []
    conflict = False
    for p, m in copies:
        if p == keep[0]: continue
        other = hashes[p]
        same = all(base.get(k) == other.get(k) for k in REQUIRED if k != 'meta.json')
        same = same and all(base.get(k) == v for k,v in other.items() if k != 'meta.json')
        same = same and m.get('title') == keep[1].get('title') and m.get('genre') != 'Teste' and keep[1].get('genre') != 'Teste'
        conflict |= not same
        records.append({'path':p.relative_to(root).as_posix(), 'hashes':other, 'safe':same})
    return keep, records, conflict


def selected_genre(row):
    """Only explicitly automatic decisions may change the original genre."""
    if row['old'] == 'Teste' or row.get('status') != 'automatico':
        return row['old']
    return row.get('new') or row['old']


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--path', required=True, type=Path)
    parser.add_argument('--apply', action='store_true')
    parser.add_argument('--dry-run', action='store_true')
    args = parser.parse_args()
    if args.apply and args.dry_run:
        parser.error('Escolha --apply ou --dry-run')
    root = args.path.resolve()
    songs = (root / 'songs').resolve()
    report = load(root / 'genre_report_v43.json')
    catalog_path = root / 'catalog.json'
    catalog = load(catalog_path) if catalog_path.exists() else {}
    existing = catalog if isinstance(catalog, list) else catalog.get('songs', [])
    old_entries = {x['slug']: x for x in existing}
    allowed = {'Seresta','Internacional','Sertanejo','Pagode / Samba','Forró','Funk','Rap / Trap','Rock','Pop','MPB','Gospel','Anime / Geek','Infantil','Outros','Teste'}
    actual = {p.parent.resolve() for p in songs.rglob('meta.json')}
    plan = []
    removals = []
    groups = scan_groups(root)
    reserved = set(groups)
    versions = 0
    applied = 0
    skipped = Counter()
    seen = set()
    destinations = set()
    for row in report:
        slug = row['slug']
        src = (root / row['old_path']).resolve()
        if not src.is_relative_to(songs) or src == songs or src.name != slug or slug in seen:
            raise ValueError(f'Caminho ou slug invalido: {slug}')
        seen.add(slug)
        genre = selected_genre(row)
        if genre != row['old']:
            applied += 1
            print(f"[GENERO AUTOMATICO] {slug}: {row['old']} -> {genre}")
        elif row.get('new') and row['new'] != row['old']:
            skipped[row.get('status', 'desconhecido')] += 1
        if genre not in allowed:
            raise ValueError(f'Genero invalido: {genre}')
        lang = str(row.get('language') or '').lower().replace('_','-')
        if lang.split('-')[0] == 'pt' and genre == 'Internacional' and row['old'] != 'Internacional' and row.get('reason') not in ('restricao editorial por artista','correcao manual'):
            raise ValueError(f'Portugues em Internacional: {slug}')
        dst = src if genre == 'Teste' else (songs / genre.replace(' / ', ' - ') / slug).resolve()
        if not dst.is_relative_to(songs) or str(dst).casefold() in destinations:
            raise ValueError(f'Destino invalido ou duplicado: {dst}')
        destinations.add(str(dst).casefold())
        duplicates = row.get('duplicates', [])
        copies = groups.get(slug, [])
        expected = {src} | {(root / d['path']).resolve() for d in duplicates}
        if expected != {p.resolve() for p,m in copies}:
            raise ValueError(f'Duplicatas alteradas desde a analise: {slug}')
        if duplicates:
            base = snapshot(src)
            if base != row.get('keep_hashes'):
                raise ValueError(f'Original alterado: {src}')
            for d in duplicates:
                other = (root / d['path']).resolve()
                hashes = snapshot(other)
                if hashes != d['hashes']:
                    raise ValueError(f'Arquivo alterado desde a analise: {other}')
                other_meta = load(other / 'meta.json')
                identical = all(base.get(k)==v for k,v in hashes.items() if k!='meta.json') and all(base.get(k)==hashes.get(k) for k in REQUIRED if k!='meta.json') and other_meta.get('title') == load(src/'meta.json').get('title') and other_meta.get('genre') != 'Teste' and row['old'] != 'Teste'
                if d['safe'] and identical:
                    removals.append(other)
                    continue
                n = 2
                while True:
                    suffix = f'_v{n}'
                    version_slug = slug[:64-len(suffix)] + suffix
                    if version_slug not in reserved:
                        break
                    n += 1
                reserved.add(version_slug)
                version_genre = other_meta.get('genre', 'Outros')
                if version_genre not in allowed:
                    raise ValueError(f'Genero invalido: {other}')
                version_dst = (songs / version_genre.replace(' / ', ' - ') / version_slug).resolve()
                if version_dst.exists() or str(version_dst).casefold() in destinations:
                    raise FileExistsError(version_dst)
                destinations.add(str(version_dst).casefold())
                other_meta['original_slug'] = slug
                other_meta['slug'] = version_slug
                plan.append((other, version_dst, other_meta, version_genre, version_slug))
                versions += 1
                print(f'[VERSAO PRESERVADA] {other} -> {version_dst}')
        if src != dst and dst.exists() and dst not in expected - {src}:
            raise FileExistsError(dst)
        meta = load(src / 'meta.json')
        if meta.get('slug', slug) != slug:
            raise ValueError(f'Slug divergente: {src}')
        for name in ('lyrics.json','melody.json','instrumental.ogg'):
            if not (src / name).is_file():
                raise FileNotFoundError(src / name)
        if meta.get('genre', row['old']) != row['old']:
            raise ValueError(f'Genero original divergente: {src}')
        plan.append((src,dst,meta,genre,slug))
    if actual != {x[0] for x in plan} | set(removals):
        raise ValueError('Relatorio e pastas reais divergem. Nenhuma alteracao realizada.')
    print(f'Correcoes automaticas: {applied} | Sugestoes ignoradas: {sum(skipped.values())} {dict(skipped)}')
    print(f'Faixas: {len(plan)} | Pastas a mover: {sum(s!=d for s,d,*_ in plan)}')
    print(dict(Counter(x[3] for x in plan)))
    print(f'Duplicatas a retirar: {len(removals)} | Versoes diferentes preservadas: {versions}')
    for path in removals: print(f'  [DUPLICATA] {path}', flush=True)
    if not args.apply:
        print('Simulacao concluida. Nenhuma alteracao.')
        return
    backup = root / '_genre_backup' / datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%S%fZ')
    backup.mkdir(parents=True, exist_ok=False)
    if catalog_path.exists(): shutil.copy2(catalog_path, backup / 'catalog.json')
    save(backup / 'plan.json', report)
    save(backup / 'effective_plan.json', [{'source': s.relative_to(root).as_posix(), 'destination': d.relative_to(root).as_posix(), 'genre': g, 'slug': k} for s,d,m,g,k in plan])
    for src, dst, meta, genre, slug in plan:
        target = backup / 'metadata' / src.relative_to(root) / 'meta.json'
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src / 'meta.json', target)
    for path in removals:
        target = backup / 'duplicates' / path.relative_to(root)
        target.parent.mkdir(parents=True, exist_ok=True)
        path.rename(target)
        print(f'[DUPLICATA RETIRADA] {path}', flush=True)
    print(f'Backup: {backup}', flush=True)
    entries = []
    # Move alternate versions first, freeing any occupied canonical destination.
    plan.sort(key=lambda x: not bool(x[2].get("original_slug")))
    for src,dst,meta,genre,slug in plan:
        if src != dst:
            dst.parent.mkdir(parents=True, exist_ok=True)
            src.rename(dst)
            print(f'{slug}: {genre}')
        if meta.get('genre') != genre or meta.get('original_slug') or load(dst / 'meta.json').get('slug') != slug:
            meta['genre'] = genre
            meta['slug'] = slug
            save(dst / 'meta.json', meta)
        entry = dict(old_entries.get(slug, {}))
        entry.pop('zip_path', None)
        entry.update(slug=slug,title=meta.get('title',slug),genre=genre,
                     requested_by=meta.get('requested_by',entry.get('requested_by','KaraoGo')),
                     language=meta.get('language',entry.get('language','')),
                     duration_sec=meta.get('duration_sec',0),
                     size_mb=round(sum(p.stat().st_size for p in dst.rglob('*') if p.is_file())/1048576,2),
                     has_cover=(dst/'cover.jpg').exists(),song_path=dst.relative_to(root).as_posix())
        entries.append(entry)
    if {p.parent.resolve() for p in songs.rglob('meta.json')} != {x[1] for x in plan}:
        raise RuntimeError('Validacao final falhou')
    entries.sort(key=lambda x:x['title'].casefold())
    output = dict(catalog) if isinstance(catalog,dict) else {}
    output.update(updated_at=datetime.now(timezone.utc).isoformat(),total_songs=len(entries),songs=entries)
    save(catalog_path,output)
    print(f'Concluido: {len(entries)} faixas no catalogo.')


if __name__ == '__main__':
    main()
