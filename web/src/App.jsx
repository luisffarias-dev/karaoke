import { useEffect, useMemo, useRef, useState } from 'react';
import {
  Mic2,
  PlayCircle,
  Upload,
  RefreshCw,
  Trash2,
  CheckCircle2,
  AlertCircle,
  Loader2,
  Settings,
  Music,
  User,
  Tag,
} from 'lucide-react';

const GENRES = [
  'Sertanejo',
  'Pagode / Samba',
  'MPB',
  'Pop',
  'Rock',
  'Funk',
  'Rap / Trap',
  'Forró',
  'Internacional',
  'Anime / Geek',
  'Infantil',
  'Outros',
];

function extractYoutubeId(url) {
  if (!url) return null;
  const match = url.match(
    /(?:youtu\.be\/|youtube\.com\/(?:watch\?v=|embed\/|shorts\/))([a-zA-Z0-9_-]{11})/
  );
  return match ? match[1] : null;
}

function getInitialApiBase() {
  const params = new URLSearchParams(window.location.search);
  const fromQuery = params.get('api');
  if (fromQuery) {
    const clean = fromQuery.replace(/\/$/, '');
    localStorage.setItem('karaogo_api_url', clean);
    return clean;
  }
  return (
    localStorage.getItem('karaogo_api_url') ||
    import.meta.env.VITE_API_URL ||
    'http://localhost:3000'
  ).replace(/\/$/, '');
}

export default function App() {
  const [apiBase, setApiBase] = useState(getInitialApiBase);
  const [showConfig, setShowConfig] = useState(false);
  const [health, setHealth] = useState({ online: false, supabase: false });

  const [mode, setMode] = useState('youtube');
  const [ytUrl, setYtUrl] = useState('');
  const [customTitle, setCustomTitle] = useState('');
  const [requestedBy, setRequestedBy] = useState(
    () => localStorage.getItem('karaogo_user_name') || ''
  );
  const [genre, setGenre] = useState('Sertanejo');
  const [language, setLanguage] = useState('auto');
  const [selectedFile, setSelectedFile] = useState(null);

  const [submitting, setSubmitting] = useState(false);
  const [activeJob, setActiveJob] = useState(null);
  const [songs, setSongs] = useState([]);
  const [loadingSongs, setLoadingSongs] = useState(false);

  const fileInputRef = useRef(null);
  const videoId = useMemo(() => extractYoutubeId(ytUrl), [ytUrl]);

  function handleNameChange(val) {
    setRequestedBy(val);
    localStorage.setItem('karaogo_user_name', val);
  }

  async function checkHealthAndSongs(base = apiBase) {
    setLoadingSongs(true);
    try {
      const [hRes, sRes] = await Promise.all([
        fetch(`${base}/api/health`),
        fetch(`${base}/api/songs`),
      ]);
      if (hRes.ok) {
        const hData = await hRes.json();
        setHealth({ online: true, supabase: Boolean(hData.supabase_connected) });
      } else {
        setHealth({ online: false, supabase: false });
      }

      if (sRes.ok) {
        const sData = await sRes.json();
        setSongs(sData.songs || []);
      }
    } catch {
      setHealth({ online: false, supabase: false });
    } finally {
      setLoadingSongs(false);
    }
  }

  useEffect(() => {
    checkHealthAndSongs(apiBase);
  }, [apiBase]);

  useEffect(() => {
    if (!activeJob?.job_id) return;
    if (activeJob.status === 'completed' || activeJob.status === 'failed') return;

    const timer = setInterval(async () => {
      try {
        const res = await fetch(`${apiBase}/api/jobs/${activeJob.job_id}`);
        if (!res.ok) return;
        const updated = await res.json();
        setActiveJob(updated);

        if (updated.status === 'completed') {
          clearInterval(timer);
          checkHealthAndSongs(apiBase);
        } else if (updated.status === 'failed') {
          clearInterval(timer);
        }
      } catch {
        // ignora oscilação temporária
      }
    }, 2200);

    return () => clearInterval(timer);
  }, [activeJob?.job_id, activeJob?.status, apiBase]);

  async function handleSubmitYoutube(e) {
    e.preventDefault();
    if (!ytUrl.trim()) return;
    setSubmitting(true);
    try {
      const signer = requestedBy.trim() || 'KaraoGO!';
      const res = await fetch(`${apiBase}/api/process-youtube`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          url: ytUrl.trim(),
          custom_title: customTitle.trim() || null,
          language,
          requested_by: signer,
          genre,
        }),
      });
      const data = await res.json();
      if (!res.ok) throw new Error(data.detail || 'Falha ao iniciar processamento.');
      setActiveJob(data);
      setYtUrl('');
      setCustomTitle('');
      if (data.status === 'completed') {
        checkHealthAndSongs(apiBase);
      }
    } catch (err) {
      alert(err.message);
    } finally {
      setSubmitting(false);
    }
  }

  async function handleSubmitUpload(e) {
    e.preventDefault();
    if (!selectedFile) return;
    setSubmitting(true);
    try {
      const signer = requestedBy.trim() || 'KaraoGO!';
      const fd = new FormData();
      fd.append('file', selectedFile);
      fd.append('custom_title', customTitle.trim());
      fd.append('language', language);
      fd.append('requested_by', signer);
      fd.append('genre', genre);

      const res = await fetch(`${apiBase}/api/process-upload`, {
        method: 'POST',
        body: fd,
      });
      const data = await res.json();
      if (!res.ok) throw new Error(data.detail || 'Falha no envio do arquivo.');
      setActiveJob(data);
      setSelectedFile(null);
      setCustomTitle('');
      if (fileInputRef.current) fileInputRef.current.value = '';
    } catch (err) {
      alert(err.message);
    } finally {
      setSubmitting(false);
    }
  }

  async function handleDeleteSong(slug, title) {
    if (!window.confirm(`Remover "${title}" do servidor?`)) return;
    try {
      const res = await fetch(`${apiBase}/api/songs/${slug}`, { method: 'DELETE' });
      if (res.ok) {
        setSongs((prev) => prev.filter((s) => s.slug !== slug));
      }
    } catch {
      alert('Não foi possível remover a música.');
    }
  }

  function saveApiConfig(newUrl) {
    const clean = newUrl.trim().replace(/\/$/, '');
    if (!clean) return;
    localStorage.setItem('karaogo_api_url', clean);
    setApiBase(clean);
    setShowConfig(false);
  }

  return (
    <div className="container">
      <header className="topbar">
        <div className="brand">
          <div className="brand-icon">
            <Mic2 size={24} color="#fff" />
          </div>
          <div>
            <h1>
              Karao<span>GO!</span> Studio
            </h1>
            <p>Adicione músicas pelo link • Expira automaticamente em 24h</p>
          </div>
        </div>

        <button
          type="button"
          className="status-pill"
          onClick={() => setShowConfig((v) => !v)}
          title="Configurar URL da API"
        >
          <span
            className="dot"
            style={{ background: health.online ? '#10b981' : '#ef4444' }}
          />
          {health.online
            ? health.supabase
              ? 'API + Supabase Online'
              : 'API Local Online'
            : 'API Desconectada'}
          <Settings size={14} color="#94a3b8" />
        </button>
      </header>

      {showConfig && (
        <div className="card">
          <div className="field" style={{ marginBottom: 0 }}>
            <label>Endereço da API (Local ou Render)</label>
            <div style={{ display: 'flex', gap: 8 }}>
              <input
                type="url"
                defaultValue={apiBase}
                id="apiInput"
                placeholder="https://sua-api.onrender.com"
              />
              <button
                type="button"
                className="primary-btn"
                style={{ width: 'auto', padding: '0 18px' }}
                onClick={() => saveApiConfig(document.getElementById('apiInput').value)}
              >
                Salvar
              </button>
            </div>
          </div>
        </div>
      )}

      <section className="card">
        <div className="tabs">
          <button
            type="button"
            className={`tab-btn ${mode === 'youtube' ? 'active' : ''}`}
            onClick={() => setMode('youtube')}
          >
            <PlayCircle size={17} /> Link do YouTube
          </button>
          <button
            type="button"
            className={`tab-btn ${mode === 'upload' ? 'active' : ''}`}
            onClick={() => setMode('upload')}
          >
            <Upload size={17} /> Arquivo MP3 / WAV
          </button>
        </div>

        {/* Assinatura do cantor e gênero */}
        <div className="grid-2">
          <div className="field">
            <label style={{ display: 'flex', alignItems: 'center', gap: 5 }}>
              <User size={13} /> Seu nome (aparece na TV)
            </label>
            <input
              type="text"
              required
              value={requestedBy}
              onChange={(e) => handleNameChange(e.target.value)}
              placeholder="Ex: Luis"
            />
          </div>
          <div className="field">
            <label style={{ display: 'flex', alignItems: 'center', gap: 5 }}>
              <Tag size={13} /> Gênero
            </label>
            <select value={genre} onChange={(e) => setGenre(e.target.value)}>
              {GENRES.map((g) => (
                <option key={g} value={g}>
                  {g}
                </option>
              ))}
            </select>
          </div>
        </div>

        {mode === 'youtube' ? (
          <form onSubmit={handleSubmitYoutube}>
            <div className="field">
              <label>Cole o link da música no YouTube</label>
              <input
                type="url"
                required
                value={ytUrl}
                onChange={(e) => setYtUrl(e.target.value)}
                placeholder="https://www.youtube.com/watch?v=..."
              />
            </div>

            {videoId && (
              <div className="yt-preview">
                <img
                  src={`https://img.youtube.com/vi/${videoId}/mqdefault.jpg`}
                  alt="Preview"
                />
                <div style={{ fontSize: 12.5, color: '#cbd5e1' }}>
                  Vídeo detectado! A capa e o áudio serão extraídos automaticamente.
                </div>
              </div>
            )}

            <div className="grid-2">
              <div className="field">
                <label>Nome da música (opcional)</label>
                <input
                  type="text"
                  value={customTitle}
                  onChange={(e) => setCustomTitle(e.target.value)}
                  placeholder="Deixe vazio para usar o título do vídeo"
                />
              </div>
              <div className="field">
                <label>Idioma</label>
                <select value={language} onChange={(e) => setLanguage(e.target.value)}>
                  <option value="auto">Automático</option>
                  <option value="pt">Português</option>
                  <option value="en">Inglês</option>
                  <option value="es">Espanhol</option>
                  <option value="ja">Japonês</option>
                </select>
              </div>
            </div>

            <button type="submit" className="primary-btn" disabled={submitting}>
              {submitting ? <Loader2 size={18} /> : <PlayCircle size={18} />}
              {submitting ? 'Enviando...' : 'Gerar Karaokê Agora'}
            </button>
          </form>
        ) : (
          <form onSubmit={handleSubmitUpload}>
            <div
              className="dropzone"
              onClick={() => fileInputRef.current?.click()}
            >
              <Upload size={26} color="#38bdf8" style={{ marginBottom: 8 }} />
              <div style={{ fontWeight: 700, fontSize: 14 }}>
                {selectedFile
                  ? selectedFile.name
                  : 'Toque para escolher um áudio (.mp3, .wav, .ogg)'}
              </div>
              <div style={{ fontSize: 12, color: '#94a3b8', marginTop: 4 }}>
                Ideal quando o vídeo não estiver disponível no YouTube
              </div>
              <input
                ref={fileInputRef}
                type="file"
                accept="audio/*"
                style={{ display: 'none' }}
                onChange={(e) => setSelectedFile(e.target.files?.[0] || null)}
              />
            </div>

            <div className="grid-2">
              <div className="field">
                <label>Nome da música (opcional)</label>
                <input
                  type="text"
                  value={customTitle}
                  onChange={(e) => setCustomTitle(e.target.value)}
                  placeholder="Ex: Tempo Perdido - Legião Urbana"
                />
              </div>
              <div className="field">
                <label>Idioma</label>
                <select value={language} onChange={(e) => setLanguage(e.target.value)}>
                  <option value="auto">Automático</option>
                  <option value="pt">Português</option>
                  <option value="en">Inglês</option>
                  <option value="es">Espanhol</option>
                  <option value="ja">Japonês</option>
                </select>
              </div>
            </div>

            <button
              type="submit"
              className="primary-btn"
              disabled={submitting || !selectedFile}
            >
              {submitting ? <Loader2 size={18} /> : <Upload size={18} />}
              {submitting ? 'Enviando arquivo...' : 'Processar Arquivo'}
            </button>
          </form>
        )}

        {activeJob && (
          <div
            className={`job-card ${
              activeJob.status === 'failed'
                ? 'failed'
                : activeJob.status === 'completed'
                ? 'completed'
                : ''
            }`}
          >
            <div style={{ display: 'flex', alignItems: 'center', gap: 8, fontWeight: 800, fontSize: 14 }}>
              {activeJob.status === 'completed' ? (
                <CheckCircle2 size={18} color="#10b981" />
              ) : activeJob.status === 'failed' ? (
                <AlertCircle size={18} color="#ef4444" />
              ) : (
                <Loader2 size={18} color="#38bdf8" />
              )}
              <span>
                {activeJob.title || 'Processando música'} • {activeJob.progress || 0}%
              </span>
            </div>

            <div className="progress-track">
              <div
                className="progress-bar"
                style={{ width: `${activeJob.progress || 0}%` }}
              />
            </div>

            <div style={{ fontSize: 12.5, color: '#e2e8f0' }}>
              {activeJob.error ? `Erro: ${activeJob.error}` : activeJob.message}
            </div>
          </div>
        )}
      </section>

      <section className="card">
        <div className="catalog-header">
          <div>
            <strong style={{ fontSize: 16 }}>Músicas no Servidor ({songs.length})</strong>
            <div style={{ fontSize: 12, color: '#94a3b8' }}>
              Toque em Atualizar na TV Box para baixar as novas faixas
            </div>
          </div>
          <button
            type="button"
            className="icon-btn"
            onClick={() => checkHealthAndSongs(apiBase)}
            disabled={loadingSongs}
          >
            <RefreshCw size={14} /> Atualizar
          </button>
        </div>

        {songs.length === 0 ? (
          <div style={{ textAlign: 'center', padding: '24px 0', color: '#94a3b8', fontSize: 13 }}>
            Nenhuma música processada ainda. Envie um link acima para começar!
          </div>
        ) : (
          <div className="song-list">
            {songs.map((song) => (
              <div key={song.slug} className="song-row">
                <div className="song-left">
                  {song.has_cover ? (
                    <img
                      className="song-cover"
                      src={`${apiBase}/api/songs/${song.slug}/cover`}
                      alt={song.title}
                      onError={(e) => {
                        e.currentTarget.style.display = 'none';
                      }}
                    />
                  ) : (
                    <div className="song-cover">
                      <Music size={20} color="#f9a8d4" />
                    </div>
                  )}
                  <div style={{ minWidth: 0 }}>
                    <div className="song-title">{song.title}</div>
                    <div className="song-sub">
                      {song.genre ? `${song.genre} • ` : ''}
                      {song.requested_by ? `Pedida por ${song.requested_by} • ` : ''}
                      {song.size_mb || 0} MB
                    </div>
                  </div>
                </div>

                <div className="song-actions">
                  <span className="badge-tv">Pronta na TV</span>
                  {song.source !== 'initial' && (
                    <button
                      type="button"
                      className="del-btn"
                      title="Remover música"
                      onClick={() => handleDeleteSong(song.slug, song.title)}
                    >
                      <Trash2 size={15} />
                    </button>
                  )}
                </div>
              </div>
            ))}
          </div>
        )}
      </section>
    </div>
  );
}
