import { useEffect, useMemo, useRef, useState } from 'react';
import { Search, ListMusic, Star, Play, Plus, Music2, User, ArrowDownAZ, X, Trash2 } from 'lucide-react';
import './App.css';

async function api(path, body, method) {
 const response = await fetch(`/api/${path}`, method === 'DELETE' ? {method:'DELETE'} : body ? {method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)} : {cache:'no-store'});
 const data = await response.json();
 if (!response.ok) throw new Error(data.message || 'Falha na conexão');
 return data;
}
const normalize = s => s.normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase();
const duration = raw => { const s = Math.max(0, Math.floor(raw || 0)); return `${Math.floor(s/60)}:${String(s%60).padStart(2,'0')}`; };
export default function App(){
 const [songs,setSongs]=useState([]),[connected,setConnected]=useState(false),[busy,setBusy]=useState(false);
 const sending=useRef(false);
 const [query,setQuery]=useState(''),[genre,setGenre]=useState(''),[requester,setRequester]=useState(''),[favorites,setFavorites]=useState([]),[only,setOnly]=useState(false),[asc,setAsc]=useState(true),[selected,setSelected]=useState(''),[name,setName]=useState(()=>localStorage.getItem('karaogo-singer')||''),[queue,setQueue]=useState([]),[playing,setPlaying]=useState(null),[showQueue,setShowQueue]=useState(false),[notice,setNotice]=useState('');
 const filtered=useMemo(()=>songs.filter(s=>(!genre||s.genre===genre)&&(!requester||s.requested_by===requester)&&(!only||favorites.includes(s.slug))&&normalize(s.title).includes(normalize(query))).sort((a,b)=>(asc?1:-1)*a.title.localeCompare(b.title,'pt-BR')),[songs,query,genre,requester,only,favorites,asc]);
 const song=filtered.find(s=>s.slug===selected)||filtered[0];
 function toggle(slug){setFavorites(old=>old.includes(slug)?old.filter(x=>x!==slug):[...old,slug]);}
 useEffect(()=>{
  let alive=true, running=false, ticks=0;
  async function refresh(){
   if(running)return; running=true;
   try{
    const [status, q]=await Promise.all([api('status'),api('queue')]);
    if(!alive)return;
    setPlaying(status.active?status:null);setQueue(q.queue);setConnected(true);
    if(ticks++%10===0){const c=await api('catalog');if(alive)setSongs(c.songs);}
   }catch{if(alive){setConnected(false);ticks=0;}}
   finally{running=false;}
  }
  refresh();const timer=setInterval(refresh,2000);
  return()=>{alive=false;clearInterval(timer);};
 },[]);
 async function action(play){
  if(!song||sending.current||!connected)return;
  if(!name.trim()){setNotice('Informe o nome de quem vai cantar.');return;}
  sending.current=true;setBusy(true);
  try{
   localStorage.setItem('karaogo-singer',name.trim());
   const result=await api(play?'play':'queue',{slug:song.slug,singer_name:name.trim()});
   setNotice(result.action==='queued'?`${result.message} Posição ${result.position}.`:result.message);
   setQueue((await api('queue')).queue);
  }catch(e){setNotice(e.message+' Verifique a fila antes de tentar novamente.');}
  finally{sending.current=false;setBusy(false);}
 }
 async function remove(id){
  if(sending.current||!connected||!window.confirm('Remover esta música da fila?'))return;
  sending.current=true;setBusy(true);
  try{await api(`queue/${encodeURIComponent(id)}`,null,'DELETE');setQueue((await api('queue')).queue);setNotice('Música removida.');}
  catch(e){setNotice(e.message);}
  finally{sending.current=false;setBusy(false);}
 }
 return <main className="remote"><header><img className="logo" src="./images/logo-karaogo2.webp" alt="KaraoGo"/><span className="demo">{connected?'Conectado':'Desconectado'}</span><button onClick={()=>setShowQueue(true)}><ListMusic size={16}/> Fila ({queue.length})</button></header><section className="filters"><select aria-label="Gênero" value={genre} onChange={e=>setGenre(e.target.value)}><option value="">Gênero: Todos</option>{[...new Set(songs.map(s=>s.genre))].map(g=><option key={g}>{g}</option>)}</select><select aria-label="Pedido por" value={requester} onChange={e=>setRequester(e.target.value)}><option value="">Pedido: Todos</option>{[...new Set(songs.map(s=>s.requested_by))].map(g=><option key={g}>{g}</option>)}</select><button className={only?'active':''} onClick={()=>setOnly(!only)}><Star size={14}/> Favoritas</button><button onClick={()=>setAsc(!asc)}><ArrowDownAZ size={14}/>{asc?'A–Z':'Z–A'}</button></section><label className="field"><Search size={18}/><input placeholder="Pesquisar músicas..." value={query} onChange={e=>setQuery(e.target.value)}/></label><div className="count">{filtered.length} músicas {playing&&' • Cantoria em andamento'}</div><section className="songs">{filtered.map(s=><article key={s.slug} className={`song ${song?.slug===s.slug?'selected':''}`}><button className="songmain" onClick={()=>setSelected(s.slug)}><img src={s.cover_url||"./images/default_cover.png"} loading="lazy" onError={e=>{if(!e.currentTarget.src.endsWith("default_cover.png"))e.currentTarget.src="./images/default_cover.png";}} alt=""/><span><strong>{s.title}</strong><small>Pedido por {s.requested_by} • {s.genre}</small></span><small>{duration(s.duration_sec)}</small></button><button aria-label="Favoritar" className="star" onClick={()=>toggle(s.slug)}><Star size={17} fill={favorites.includes(s.slug)?'currentColor':'none'}/></button></article>)}{!filtered.length&&<p>Nenhuma música encontrada.</p>}</section><footer><div className="now"><Music2 size={17}/><strong>{song?.title||'Selecione uma música'}</strong></div>{notice&&<small role="status">{notice}</small>}<label className="field"><User size={18}/><input placeholder="Quem vai cantar?" maxLength={60} value={name} onChange={e=>setName(e.target.value)}/></label><div className="actions"><button className="play" disabled={!song||!connected||busy} onClick={()=>action(true)}><Play size={15}/> CANTAR</button><button disabled={!song||!connected||busy} onClick={()=>action(false)}><Plus size={17}/> FILA ({queue.length})</button></div></footer>{showQueue&&<div className="overlay" onClick={()=>setShowQueue(false)}><section className="panel" onClick={e=>e.stopPropagation()}><div className="now"><strong>Fila de músicas</strong><button onClick={()=>setShowQueue(false)} aria-label="Fechar"><X/></button></div>{queue.length?queue.map((q,i)=><div className="queue-row" key={q.id}><span>{i+1}. {q.song.title}<small> — {q.singer}</small></span><button aria-label="Remover música" disabled={busy||!connected} onClick={()=>remove(q.id)}><Trash2 size={17}/></button></div>):<p>Fila vazia.</p>}</section></div>}</main>;
}
