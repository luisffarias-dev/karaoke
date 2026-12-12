import { useEffect, useRef, useState } from 'react';
import {
  Mic2,
  Search,
  Upload,
  RefreshCw,
  Trash2,
  CheckCircle2,
  AlertCircle,
  Loader2,
  Music,
  Tag,
  PlayCircle,
  Volume2,
  X,
  Compass,
  Clock,
  Globe,
} from 'lucide-react';
import logoKaraogo from './assets/logo-karaogo.png';
import './App.css';

const DEFAULT_HF_API = 'https://hawks011-karaoke.hf.space';
const ENV_HF_TOKEN = (import.meta.env.VITE_HF_TOKEN || '').trim();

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

const CHORUS_TEMPS = [
  { value: 1.0, label: 'Baixo', badge: '1.0x', desc: 'Apoio sutil' },
  { value: 1.25, label: 'Médio', badge: '1.25x', desc: 'Equilibrado' },
  { value: 1.35, label: 'Alto', badge: '1.35x', desc: 'Bem presente' },
];

function apiFetch(url, options = {}) {
  const token = (localStorage.getItem('karaogo_hf_token') || ENV_HF_TOKEN).trim();
  const headers = new Headers(options.headers || {});
  if (token) {
    headers.set('Authorization', `Bearer ${token}`);
  }
  return fetch(url, { ...options, headers });
}

function formatDuration(sec) {
  const total = Math.max(0, Math.round(Number(sec) || 0));
  const m = Math.floor(total / 60);
  const s = total % 60;
  return `${m}:${String(s).padStart(2, '0')}`;
}

function getInitialApiBase() {
  const params = new URLSearchParams(window.location.search);
  const fromQuery = params.get('api');
  if (fromQuery) {
    const clean = fromQuery.replace(/\/api\/?$/, '').replace(/\/$/, '');
    localStorage.setItem('karaogo_api_url', clean);
    return clean;
  }

  const saved = localStorage.getItem('karaogo_api_url');
  if (saved && !saved.includes('onrender.com')) {
    return saved.replace(/\/api\/?$/, '').replace(/\/$/, '');
  }

  const fallback = (import.meta.env.VITE_API_URL || DEFAULT_HF_API)
    .replace(/\/api\/?$/, '')
    .replace(/\/$/, '');
  localStorage.setItem('karaogo_api_url', fallback);
  return fallback;
}

export default function App() {
  const [apiBase] = useState(getInitialApiBase);

  // 'explore' | 'web-search' | 'upload'
  const [activeView, setActiveView] = useState('explore');
  const [catalogFilter, setCatalogFilter] = useState('Todos');
  const [catalogQuery, setCatalogQuery] = useState('');

  // Busca na Web (painel Adicionar Música)
  const [webSearchQuery, setWebSearchQuery] = useState('');
  const [searching, setSearching] = useState(false);
  const [searchResults, setSearchResults] = useState([]);
  const [selectedTrack, setSelectedTrack] = useState(null);

  const [customTitle, setCustomTitle] = useState('');
  const [requestedBy, setRequestedBy] = useState(
    () => localStorage.getItem('karaogo_user_name') || ''
  );
  const [genre, setGenre] = useState('Sertanejo');
  const [language, setLanguage] = useState('auto');
  const [selectedFile, setSelectedFile] = useState(null);

  const [chorusImmersion, setChorusImmersion] = useState(() => {
    const saved = localStorage.getItem('karaogo_chorus_immersion');
    return saved === null ? true : saved === 'true';
  });
  const [chorusMult, setChorusMult] = useState(() => {
    const saved = parseFloat(localStorage.getItem('karaogo_chorus_mult') || '1.0');
    return [1.0, 1.25, 1.35].includes(saved) ? saved : 1.0;
  });

  const [submitting, setSubmitting] = useState(false);
  const [activeJob, setActiveJob] = useState(null);
  const [songs, setSongs] = useState([]);
  const [loadingSongs, setLoadingSongs] = useState(false);

  const fileInputRef = useRef(null);
  const studioPanelRef = useRef(null);
  const webSearchInputRef = useRef(null);

  function handleNameChange(val) {
    setRequestedBy(val);
    localStorage.setItem('karaogo_user_name', val);
  }

  function handleToggleChorus(enabled) {
    setChorusImmersion(enabled);
    localStorage.setItem('karaogo_chorus_immersion', String(enabled));
  }

  function handleSelectChorusTemp(val) {
    setChorusMult(val);
    localStorage.setItem('karaogo_chorus_mult', String(val));
  }

  async function fetchSongs(base = apiBase) {
    setLoadingSongs(true);
    const controller = new AbortController();
    const timeoutId = setTimeout(() => controller.abort(), 65000);

    try {
      const res = await apiFetch(`${base}/api/songs`, { signal: controller.signal });
      if (res.ok) {
        const data = await res.json();
        setSongs(data.songs || []);
      }
    } catch {
      // ignora falha temporária enquanto a instância acorda
    } finally {
      clearTimeout(timeoutId);
      setLoadingSongs(false);
    }
  }

  useEffect(() => {
    fetchSongs(apiBase);
  }, [apiBase]);

  useEffect(() => {
    if (!activeJob?.job_id) return;
    if (activeJob.status === 'completed' || activeJob.status === 'failed') return;

    const timer = setInterval(async () => {
      try {
        const res = await apiFetch(`${apiBase}/api/jobs/${activeJob.job_id}`);
        if (!res.ok) return;
        const updated = await res.json();
        setActiveJob(updated);

        if (updated.status === 'completed') {
          clearInterval(timer);
          fetchSongs(apiBase);
        } else if (updated.status === 'failed') {
          clearInterval(timer);
        }
      } catch {
        // ignora oscilação temporária
      }
    }, 2200);

    return () => clearInterval(timer);
  }, [activeJob?.job_id, activeJob?.status, apiBase]);

  function openWebSearchPanel() {
    setActiveView('web-search');
    setTimeout(() => {
      studioPanelRef.current?.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
      webSearchInputRef.current?.focus();
    }, 60);
  }

  function openUploadPanel() {
    setActiveView('upload');
    setSelectedTrack(null);
    setTimeout(() => {
      studioPanelRef.current?.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
    }, 60);
  }

  async function handleWebSearch(e) {
    e.preventDefault();
    const q = webSearchQuery.trim();
    if (!q) return;
    setSearching(true);
    setSelectedTrack(null);
    try {
      const res = await apiFetch(`${apiBase}/api/search?q=${encodeURIComponent(q)}`);
      const data = await res.json();
      if (!res.ok) throw new Error(data.detail || 'Falha ao buscar músicas.');
      setSearchResults(data.results || []);
      if ((data.results || []).length === 0) {
        alert('Nenhuma faixa completa encontrada para essa busca. Tente incluir o nome do artista.');
      }
    } catch (err) {
      alert(err.message);
    } finally {
      setSearching(false);
    }
  }

  function handleSelectTrack(track) {
    setSelectedTrack(track);
    setCustomTitle(track.title || '');
    setTimeout(() => {
      studioPanelRef.current?.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
    }, 60);
  }

  async function handleGenerateFromSelectedTrack() {
    if (!selectedTrack) return;
    setSubmitting(true);
    try {
      const signer = requestedBy.trim() || 'KaraoGO!';
      const res = await apiFetch(`${apiBase}/api/process-track`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          url: selectedTrack.url,
          custom_title: customTitle.trim() || selectedTrack.title || null,
          cover_url: selectedTrack.thumbnail || null,
          language,
          requested_by: signer,
          genre,
          chorus_immersion: chorusImmersion,
          chorus_mult: chorusImmersion ? chorusMult : 0,
        }),
      });
      const data = await res.json();
      if (!res.ok) throw new Error(data.detail || 'Falha ao iniciar processamento.');
      setActiveJob(data);
      setSelectedTrack(null);
      setSearchResults([]);
      setWebSearchQuery('');
      setCustomTitle('');
      setActiveView('explore');
      if (data.status === 'completed') {
        fetchSongs(apiBase);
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
      fd.append('chorus_immersion', String(chorusImmersion));
      fd.append('chorus_mult', String(chorusImmersion ? chorusMult : 0));

      const res = await apiFetch(`${apiBase}/api/process-upload`, {
        method: 'POST',
        body: fd,
      });
      const data = await res.json();
      if (!res.ok) throw new Error(data.detail || 'Falha no envio do arquivo.');
      setActiveJob(data);
      setSelectedFile(null);
      setCustomTitle('');
      setActiveView('explore');
      if (fileInputRef.current) fileInputRef.current.value = '';
    } catch (err) {
      alert(err.message);
    } finally {
      setSubmitting(false);
    }
  }

  async function handleDeleteSong(e, slug, title) {
    e.stopPropagation();
    if (!window.confirm(`Remover "${title}" do servidor?`)) return;
    try {
      const res = await apiFetch(`${apiBase}/api/songs/${slug}`, { method: 'DELETE' });
      if (res.ok) {
        setSongs((prev) => prev.filter((s) => s.slug !== slug));
      }
    } catch {
      alert('Não foi possível remover a música.');
    }
  }

  function handleSelectSidebarGenre(g) {
    setCatalogFilter(g);
    if (g !== 'Todos') {
      setGenre(g);
    }
  }

  const filteredSongs = songs.filter((s) => {
    const matchesGenre =
      catalogFilter === 'Todos' ||
      (s.genre || 'Outros').toLowerCase() === catalogFilter.toLowerCase();

    if (!matchesGenre) return false;

    const q = catalogQuery.trim().toLowerCase();
    if (!q) return true;

    return (
      (s.title || '').toLowerCase().includes(q) ||
      (s.requested_by || '').toLowerCase().includes(q) ||
      (s.genre || '').toLowerCase().includes(q)
    );
  });

  const showStudioPanel = activeView === 'web-search' || activeView === 'upload';

  return (
    <div className="kg-shell">
      {/* TOPBAR FIXA */}
      <header className="kg-topbar">
        <div className="kg-topbar-left">
          <div
            className="kg-brand"
            onClick={() => {
              setActiveView('explore');
              setCatalogFilter('Todos');
              setCatalogQuery('');
            }}
          >
            <img src={logoKaraogo} alt="KaraoGO! Studio" className="kg-brand-logo-full" />
          </div>
        </div>

        <div className="kg-pill-search">
          <Search size={17} color="#38bdf8" className="kg-pill-icon" />
          <input
            type="text"
            value={catalogQuery}
            onChange={(e) => setCatalogQuery(e.target.value)}
            placeholder="Filtrar músicas prontas no catálogo por nome, gênero ou cantor..."
          />
          {catalogQuery && (
            <button
              type="button"
              className="kg-pill-clear"
              onClick={() => setCatalogQuery('')}
              aria-label="Limpar filtro"
            >
              <X size={14} />
            </button>
          )}
        </div>

        <div className="kg-topbar-spacer" />
      </header>

      {/* CORPO COM SIDEBAR SEMPRE VISÍVEL + CONTEÚDO PRINCIPAL */}
      <div className="kg-body">
        <aside className="kg-sidebar">
          <div className="kg-nav-group">
            <div className="kg-nav-heading">NAVEGAR</div>

            <button
              type="button"
              className={`kg-nav-item ${activeView === 'explore' ? 'active' : ''}`}
              onClick={() => {
                setActiveView('explore');
                setSelectedTrack(null);
              }}
            >
              <Compass size={17} />
              <span>Explorar Catálogo</span>
              <span className="kg-nav-count">{songs.length}</span>
            </button>

            <button
              type="button"
              className={`kg-nav-item ${activeView === 'web-search' ? 'active' : ''}`}
              onClick={openWebSearchPanel}
            >
              <Globe size={17} />
              <span>Adicionar Música</span>
            </button>

            <button
              type="button"
              className={`kg-nav-item ${activeView === 'upload' ? 'active' : ''}`}
              onClick={openUploadPanel}
            >
              <Upload size={17} />
              <span>Enviar MP3 / WAV</span>
            </button>
          </div>

          <div className="kg-nav-group">
            <div className="kg-nav-heading">GÊNEROS</div>
            <button
              type="button"
              className={`kg-nav-item ${catalogFilter === 'Todos' ? 'active' : ''}`}
              onClick={() => handleSelectSidebarGenre('Todos')}
            >
              <Music size={16} />
              <span>Todos os estilos</span>
            </button>
            {GENRES.map((g) => (
              <button
                key={g}
                type="button"
                className={`kg-nav-item ${catalogFilter === g ? 'active' : ''}`}
                onClick={() => handleSelectSidebarGenre(g)}
              >
                <Tag size={15} />
                <span>{g}</span>
              </button>
            ))}
          </div>
        </aside>

        {/* ÁREA PRINCIPAL */}
        <main className="kg-main">
          {/* PROGRESSO DE PROCESSAMENTO EM TEMPO REAL */}
          {activeJob && (
            <div
              className={`kg-job-banner ${
                activeJob.status === 'failed'
                  ? 'failed'
                  : activeJob.status === 'completed'
                  ? 'completed'
                  : ''
              }`}
            >
              <div className="kg-job-top">
                {activeJob.status === 'completed' ? (
                  <CheckCircle2 size={18} color="#10b981" />
                ) : activeJob.status === 'failed' ? (
                  <AlertCircle size={18} color="#ef4444" />
                ) : (
                  <Loader2 size={18} color="#38bdf8" className="kg-spin" />
                )}
                <strong>
                  {activeJob.title || 'Processando faixa'} • {activeJob.progress || 0}%
                </strong>
              </div>
              <div className="kg-progress-track">
                <div
                  className="kg-progress-fill"
                  style={{ width: `${activeJob.progress || 0}%` }}
                />
              </div>
              <div className="kg-job-msg">
                {activeJob.error ? `Erro: ${activeJob.error}` : activeJob.message}
              </div>
            </div>
          )}

          {/* PAINEL DE ADICIONAR MÚSICA (BUSCA WEB EM 2 ETAPAS OU UPLOAD) */}
          {showStudioPanel && (
            <section
              ref={studioPanelRef}
              className={`kg-panel kg-studio-box ${
                activeView === 'web-search' && !selectedTrack ? 'kg-hero-search' : ''
              }`}
            >
              <button
                type="button"
                className="kg-icon-ghost kg-hero-close"
                onClick={() => {
                  setActiveView('explore');
                  setSelectedTrack(null);
                }}
                title="Fechar painel"
              >
                <X size={16} />
              </button>

              {activeView === 'web-search' ? (
                !selectedTrack ? (
                  <>
                    {/* ETAPA 1: HERO DE BUSCA + GRADE DE RESULTADOS */}
                    <div className="kg-hero-inner">
                      <div className="kg-hero-decor" aria-hidden="true">
                        <Music className="kg-float-icon i1" size={34} />
                        <Mic2 className="kg-float-icon i2" size={30} />
                        <Volume2 className="kg-float-icon i3" size={28} />
                        <Music className="kg-float-icon i4" size={24} />
                        <Compass className="kg-float-icon i5" size={26} />
                      </div>

                      <span className="kg-eyebrow">ADICIONAR NOVA MÚSICA AO CATÁLOGO</span>
                      <h2 className="kg-hero-title">Buscar música online</h2>

                      <form className="kg-hero-form" onSubmit={handleWebSearch}>
                        <div className="kg-hero-input-box">
                          <Search size={19} color="#0284c7" />
                          <input
                            ref={webSearchInputRef}
                            type="text"
                            required
                            value={webSearchQuery}
                            onChange={(e) => setWebSearchQuery(e.target.value)}
                            placeholder="Digite o nome da música e o artista (ex: UFA Djonga)..."
                          />
                          {webSearchQuery && (
                            <button
                              type="button"
                              className="kg-hero-clear"
                              onClick={() => {
                                setWebSearchQuery('');
                                setSearchResults([]);
                                setSelectedTrack(null);
                              }}
                              aria-label="Limpar busca"
                            >
                              <X size={15} />
                            </button>
                          )}
                          <button
                            type="submit"
                            className="kg-btn-primary kg-hero-submit"
                            disabled={searching}
                          >
                            {searching ? (
                              <Loader2 size={16} className="kg-spin" />
                            ) : (
                              'Buscar'
                            )}
                          </button>
                        </div>
                      </form>

                      <div className="kg-hero-links">
                        <button
                          type="button"
                          className="kg-hero-link-btn"
                          onClick={openUploadPanel}
                        >
                          ou envie um arquivo MP3 / WAV do seu dispositivo
                        </button>
                      </div>

                      <p className="kg-hero-desc">
                        Pesquise qualquer música pelo nome e artista para separar o instrumental, sincronizar a letra automaticamente e cantar na tela.
                      </p>
                    </div>

                    {searchResults.length > 0 && (
                      <div className="kg-web-results-wrap">
                        <div className="kg-web-results-label">
                          Clique em uma música abaixo para abrir os detalhes e gerar o karaokê:
                        </div>
                        <div className="kg-cover-grid">
                          {searchResults.map((track) => (
                            <article
                              key={track.id}
                              className="kg-cover-card"
                              onClick={() => handleSelectTrack(track)}
                            >
                              <div className="kg-artwork">
                                {track.thumbnail ? (
                                  <img
                                    src={track.thumbnail}
                                    alt={track.title}
                                    onError={(e) => {
                                      e.currentTarget.style.display = 'none';
                                    }}
                                  />
                                ) : (
                                  <div className="kg-artwork-fallback">
                                    <Music size={34} color="#38bdf8" />
                                  </div>
                                )}
                                <span className="kg-art-tag source">{track.source}</span>
                                {track.duration > 0 && (
                                  <span className="kg-art-tag duration">
                                    {formatDuration(track.duration)}
                                  </span>
                                )}
                                <div className="kg-art-hover">
                                  <PlayCircle size={34} color="#fff" />
                                </div>
                              </div>

                              <div className="kg-card-meta">
                                <div className="kg-card-sub">{track.artist}</div>
                                <div className="kg-card-title" title={track.title}>
                                  {track.title}
                                </div>
                              </div>
                            </article>
                          ))}
                        </div>
                      </div>
                    )}
                  </>
                ) : (
                  /* ETAPA 2: MÚSICA SELECIONADA EM DESTAQUE + BOTÃO VOLTAR */
                  <div className="kg-selected-stage">
                    <div className="kg-stage-topbar">
                      <button
                        type="button"
                        className="kg-back-btn"
                        onClick={() => setSelectedTrack(null)}
                      >
                        ← Voltar aos resultados ({searchResults.length})
                      </button>
                    </div>

                    <div className="kg-featured-track">
                      <div className="kg-featured-cover">
                        {selectedTrack.thumbnail ? (
                          <img
                            src={selectedTrack.thumbnail}
                            alt={selectedTrack.title}
                            onError={(e) => {
                              e.currentTarget.style.display = 'none';
                            }}
                          />
                        ) : (
                          <div className="kg-artwork-fallback">
                            <Music size={42} color="#38bdf8" />
                          </div>
                        )}
                      </div>

                      <div className="kg-featured-info">
                        <span className="kg-eyebrow">FAIXA SELECIONADA PARA GERAR KARAOKÊ</span>
                        <h3>{selectedTrack.title}</h3>
                        <div className="kg-featured-meta">
                          <span>{selectedTrack.artist || 'Artista desconhecido'}</span>
                          {selectedTrack.duration > 0 && (
                            <>
                              <span>•</span>
                              <span>{formatDuration(selectedTrack.duration)}</span>
                            </>
                          )}
                          <span>•</span>
                          <span className="kg-source-badge">{selectedTrack.source}</span>
                        </div>
                        <p>
                          Confira o nome da música abaixo antes de gerar — quanto mais fiel ao título original, mais precisa fica a letra sincronizada.
                        </p>
                      </div>
                    </div>
                  </div>
                )
              ) : (
                <>
                  <div className="kg-studio-header">
                    <div>
                      <span className="kg-eyebrow">ENVIO DE ARQUIVO LOCAL</span>
                      <h3>Processar MP3 / WAV próprio</h3>
                    </div>
                  </div>

                  <div
                    className="kg-dropzone"
                    onClick={() => fileInputRef.current?.click()}
                  >
                    <Upload size={24} color="#38bdf8" />
                    <div>
                      <strong>
                        {selectedFile
                          ? selectedFile.name
                          : 'Clique para selecionar um arquivo (.mp3, .wav, .ogg)'}
                      </strong>
                      <span>O arquivo será separado na GPU e adicionado ao catálogo</span>
                    </div>
                    <input
                      ref={fileInputRef}
                      type="file"
                      accept="audio/*"
                      style={{ display: 'none' }}
                      onChange={(e) => setSelectedFile(e.target.files?.[0] || null)}
                    />
                  </div>
                </>
              )}

              {/* FORMULÁRIO (APARECE NO UPLOAD OU COM A MÚSICA EM DESTAQUE) */}
              {(activeView === 'upload' || Boolean(selectedTrack)) && (
                <div className="kg-studio-form-block">
                  <div className="kg-form-grid">
                    <div className="kg-field">
                      <label>Nome que aparecerá na Tela</label>
                      <input
                        type="text"
                        value={customTitle}
                        onChange={(e) => setCustomTitle(e.target.value)}
                        placeholder="Ex: UFA - Djonga"
                      />
                      <small className="kg-field-hint">
                        Dica: quanto mais fiel ao nome original (ex: Música - Artista), maior a chance da letra ficar 100% certa.
                      </small>
                    </div>

                    <div className="kg-field">
                      <label>Seu nome (aparece na Tela)</label>
                      <input
                        type="text"
                        value={requestedBy}
                        onChange={(e) => handleNameChange(e.target.value)}
                        placeholder="Ex: Luis"
                      />
                    </div>

                    <div className="kg-field">
                      <label>Gênero (calibra ad-libs e refrão)</label>
                      <select value={genre} onChange={(e) => setGenre(e.target.value)}>
                        {GENRES.map((g) => (
                          <option key={g} value={g}>
                            {g}
                          </option>
                        ))}
                      </select>
                    </div>

                    <div className="kg-field">
                      <label>Idioma da letra</label>
                      <select value={language} onChange={(e) => setLanguage(e.target.value)}>
                        <option value="auto">Automático</option>
                        <option value="pt">Português</option>
                        <option value="en">Inglês</option>
                        <option value="es">Espanhol</option>
                        <option value="ja">Japonês</option>
                      </select>
                    </div>
                  </div>

                  {/* CONTROLE DE REFRÃO CANTADO DENTRO DO FORMULÁRIO */}
                  <div className="kg-vocal-inline">
                    <div className="kg-vocal-bar-left">
                      <Volume2 size={16} color={chorusImmersion ? '#38bdf8' : '#64748b'} />
                      <div>
                        <strong>Refrão cantado</strong>
                        <span>
                          {chorusImmersion
                            ? 'Voz guia suave nos refrões para cantar junto'
                            : 'Apenas instrumental + ad-libs nas pausas'}
                        </span>
                      </div>
                      <button
                        type="button"
                        role="switch"
                        aria-checked={chorusImmersion}
                        className={`kg-switch-pill ${chorusImmersion ? 'on' : ''}`}
                        onClick={() => handleToggleChorus(!chorusImmersion)}
                      >
                        {chorusImmersion ? 'Ativado' : 'Desativado'}
                      </button>
                    </div>

                    {chorusImmersion && (
                      <div className="kg-temp-pills">
                        <span className="kg-temp-caption">Temperatura:</span>
                        {CHORUS_TEMPS.map((opt) => {
                          const active = chorusMult === opt.value;
                          return (
                            <button
                              key={opt.value}
                              type="button"
                              className={`kg-temp-btn ${active ? 'active' : ''}`}
                              onClick={() => handleSelectChorusTemp(opt.value)}
                              title={opt.desc}
                            >
                              {opt.label} <small>{opt.badge}</small>
                            </button>
                          );
                        })}
                      </div>
                    )}
                  </div>

                  <div className="kg-studio-actions">
                    {activeView === 'web-search' ? (
                      <button
                        type="button"
                        className="kg-btn-primary"
                        disabled={submitting}
                        onClick={handleGenerateFromSelectedTrack}
                      >
                        {submitting ? (
                          <Loader2 size={17} className="kg-spin" />
                        ) : (
                          <PlayCircle size={17} />
                        )}
                        {submitting ? 'Iniciando processamento...' : 'Gerar Karaokê Agora'}
                      </button>
                    ) : (
                      <button
                        type="button"
                        className="kg-btn-primary"
                        disabled={submitting || !selectedFile}
                        onClick={handleSubmitUpload}
                      >
                        {submitting ? (
                          <Loader2 size={17} className="kg-spin" />
                        ) : (
                          <Upload size={17} />
                        )}
                        {submitting ? 'Enviando arquivo...' : 'Processar Arquivo Agora'}
                      </button>
                    )}
                  </div>
                </div>
              )}
            </section>
          )}

          {/* SEÇÃO PRINCIPAL: CATÁLOGO */}
          <section className="kg-section">
            <div className="kg-catalog-alert">
              <Clock size={16} color="#10b981" />
              <span>
                <strong>Aviso:</strong> Músicas adicionadas ficam disponíveis no servidor por{' '}
                <strong>24 horas</strong> e expiram automaticamente após esse período.
              </span>
            </div>

            <div className="kg-section-banner">
              <div className="kg-section-banner-left">
                <Compass size={18} color="#10b981" />
                <h2>
                  Explorar Catálogo{' '}
                  {catalogFilter !== 'Todos' ? `• ${catalogFilter}` : ''} ({filteredSongs.length})
                </h2>
              </div>

              <div className="kg-banner-actions">
                <button
                  type="button"
                  className="kg-btn-primary kg-btn-sm"
                  onClick={openWebSearchPanel}
                >
                  <Globe size={14} /> Adicionar Música
                </button>
                <button
                  type="button"
                  className="kg-chip-btn"
                  onClick={() => fetchSongs(apiBase)}
                  disabled={loadingSongs}
                >
                  <RefreshCw size={14} className={loadingSongs ? 'kg-spin' : ''} />
                  Atualizar
                </button>
              </div>
            </div>

            {filteredSongs.length === 0 ? (
              <div className="kg-empty-box">
                <Music size={28} color="#64748b" />
                <p>
                  {catalogQuery.trim()
                    ? `Nenhuma música no catálogo corresponde a "${catalogQuery}".`
                    : catalogFilter === 'Todos'
                    ? 'Nenhuma música processada ainda. Clique em "Adicionar Música" para buscar!'
                    : `Nenhuma música encontrada no gênero "${catalogFilter}".`}
                </p>
              </div>
            ) : (
              <div className="kg-cover-grid">
                {filteredSongs.map((song) => (
                  <article key={song.slug} className="kg-cover-card">
                    <div className="kg-artwork">
                      {song.has_cover ? (
                        <img
                          src={`${apiBase}/api/songs/${song.slug}/cover`}
                          alt={song.title}
                          onError={(e) => {
                            e.currentTarget.style.display = 'none';
                          }}
                        />
                      ) : (
                        <div className="kg-artwork-fallback tv">
                          <Mic2 size={34} color="#f9a8d4" />
                        </div>
                      )}

                      <span className="kg-art-tag ready">Pronta na tela</span>

                      {song.source !== 'initial' && (
                        <button
                          type="button"
                          className="kg-art-del"
                          title="Remover música"
                          onClick={(e) => handleDeleteSong(e, song.slug, song.title)}
                        >
                          <Trash2 size={14} />
                        </button>
                      )}
                    </div>

                    <div className="kg-card-meta">
                      <div className="kg-card-sub">
                        {song.genre || 'Outros'} • {song.requested_by || 'KaraoGO!'}
                      </div>
                      <div className="kg-card-title" title={song.title}>
                        {song.title}
                      </div>
                    </div>
                  </article>
                ))}
              </div>
            )}
          </section>
        </main>
      </div>
    </div>
  );
}
