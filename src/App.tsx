import { useTheme } from './ThemeEditor';
import { Settings } from './modules/settings/Settings';
import { Settings as SettingsIcon } from 'lucide-react';
import { useEffect, useState } from 'react';
import { Activity, Shield, Network, Zap, BrainCircuit, FolderSearch, Search, Cpu, Database, HardDrive, Wifi, Command, LayoutDashboard, ShieldCheck } from 'lucide-react';
import { AreaChart, Area, ResponsiveContainer, XAxis, YAxis, CartesianGrid, Tooltip } from 'recharts';
import { useTelemetry } from './modules/system/useTelemetry';
import './App.css';
import { invoke, isTauri } from '@tauri-apps/api/core';
import { FlightRecorder } from './modules/recorder/FlightRecorder';
import { CommandPalette } from './modules/commands/CommandPalette';
import { ConversationService } from './modules/service/ConversationService';
const modules = [
    { id: 'overview', title: 'Command Center', icon: LayoutDashboard },
    { id: 'system', title: 'System Intelligence', icon: Activity },
    { id: 'network', title: 'Network Intelligence', icon: Network },
    { id: 'automation', title: 'Automation Engine', icon: Zap },
    { id: 'ai', title: 'AI Agent Integration', icon: BrainCircuit },
    { id: 'service', title: 'Conversation Service', icon: ShieldCheck },
    { id: 'files', title: 'Knowledge & Files', icon: FolderSearch },
    { id: 'recorder', title: 'Flight Recorder', icon: Database },
    { id: 'settings', title: 'Settings', icon: SettingsIcon },
] as const;
type Page = typeof modules[number]['id'];
function preference(key: string) { try {
    return localStorage.getItem(key);
}
catch {
    return null;
} }
function App() {
    const appearance = useTheme();
    const [page, setPage] = useState<Page>('overview');
    const [palette, setPalette] = useState(false);
    const [compact, setCompact] = useState(() => preference('aegis.compact') !== 'false');
    const [networkFirst, setNetworkFirst] = useState(() => preference('aegis.networkFirst') === 'true');
    const { stats: s, battery, adapters, history, error, auxError, updated } = useTelemetry();
    useEffect(() => {
        try {
            localStorage.setItem('aegis.compact', String(compact));
            localStorage.setItem('aegis.networkFirst', String(networkFirst));
        }
        catch { /* Layout preferences are optional. */ }
    }, [compact, networkFirst]);
    useEffect(() => {
        function key(e: KeyboardEvent) {
            if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') {
                e.preventDefault();
                setPalette(v => !v);
            }
            if (e.key === 'Escape')
                setPalette(false);
            if (e.altKey && /^Digit[1-9]$/.test(e.code) && Number(e.code.slice(-1)) <= modules.length) {
                e.preventDefault();
                setPage(modules[Number(e.code.slice(-1)) - 1].id);
            }
        }
        window.addEventListener('keydown', key);
        return () => window.removeEventListener('keydown', key);
    }, []);
    useEffect(() => { if (isTauri()) void invoke('record_navigation', { page }).catch(console.error); }, [page]);
    const current = modules.find(m => m.id === page)!;
    const rate = (bytes: number | null) => s && bytes !== null && s.networkInterface && s.sampleSeconds > 0 ? (bytes / s.sampleSeconds / 1048576).toFixed(3) : '—';
    const network = <section className="panel"><div className="panel-heading"><div><span className="eyebrow">INTERFACE COUNTERS</span><h2>Network traffic</h2></div><Wifi size={18}/></div>
    <div className="traffic"><div><strong>{rate(s?.networkReceivedBytes ?? null)}</strong><span>MiB/s received</span></div><div><strong>{rate(s?.networkTransmittedBytes ?? null)}</strong><span>MiB/s transmitted</span></div></div>
    <p className="muted">Default route: {s?.networkInterface ?? 'unavailable'} · traffic is measured locally; this does not establish internet connectivity.</p>
    <div className="table-wrap"><table><thead><tr><th>Interface</th><th>Link</th><th>Received total</th><th>Sent total</th></tr></thead><tbody>{adapters.map(a => <tr key={a.name}><td>{a.name}{a.isPrimary ? ' • primary' : ''}<small>{a.category}</small></td><td>{a.linkActive === null ? 'Unknown' : a.linkActive ? 'Active' : 'Inactive'}</td><td>{(a.totalReceivedBytes / 1048576).toFixed(1)} MiB</td><td>{(a.totalTransmittedBytes / 1048576).toFixed(1)} MiB</td></tr>)}</tbody></table></div>
    {!adapters.length && <p className="muted">No interface inventory available.</p>}
    {page === 'network' && <p className="notice">Latency, packet loss, DNS diagnostics, and outage history are planned. No external probes are sent in this milestone.</p>}
  </section>;
    const timeline = <section className="panel"><div className="panel-heading"><div><span className="eyebrow">ROLLING HISTORY / UP TO 4 MINUTES</span><h2>Performance timeline</h2></div><span className="tag">CPU / RAM</span></div>
    <div className="chart"><ResponsiveContainer width="100%" height="100%"><AreaChart data={history}><CartesianGrid stroke="var(--theme-border)" vertical={false}/><XAxis dataKey="time" stroke="var(--theme-muted)" fontSize={10} minTickGap={55}/><YAxis domain={[0, 100]} width={32} stroke="var(--theme-muted)" fontSize={10}/><Tooltip contentStyle={{ background: 'var(--theme-surface)', border: '1px solid var(--theme-border)' }}/><Area type="linear" dataKey="cpu" name="CPU %" stroke="var(--theme-accent)" fill="var(--theme-accent)" fillOpacity={0.12} isAnimationActive={false}/><Area type="linear" dataKey="memory" name="RAM %" stroke="var(--theme-text)" fill="none" isAnimationActive={false}/></AreaChart></ResponsiveContainer></div>
    <p className="muted">Only successful native samples are plotted. History remains in memory and resets on restart. Sampling pauses between requests to prevent overlap.</p>
  </section>;
    return <div className={`shell ${compact ? 'compact' : ''}`}>
    <aside><div className="brand"><Shield size={30}/><div>AEGIS<small>PERSONAL COMMAND CENTER</small></div></div><span className="nav-label">WORKSTATION / MODULES</span><nav>{modules.map((m, i) => <button key={m.id} className={page === m.id ? 'active' : ''} onClick={() => setPage(m.id)}><m.icon size={18}/><span>{m.title}</span><kbd>{i + 1}</kbd></button>)}</nav><div className="sidebar-bottom"><span className="tag">LOCAL / RECORDER ACTIVE</span><p>No paid APIs configured.<br />Offline AI deferred.</p><button className="palette-trigger" onClick={() => setPalette(true)}><Search size={15}/> Commands <kbd>⌘ K</kbd></button></div></aside>
    <main><header><div><span className="eyebrow">AEGIS / ENGINEERING WORKSTATION</span><h1>{current.title}</h1></div><div className="header-controls"><span className={`status ${s ? 'live' : ''}`}>{s ? '● LIVE TELEMETRY' : error ? '○ UNAVAILABLE' : '○ CONNECTING'}</span><button onClick={() => setCompact(v => !v)}>{compact ? 'Comfortable' : 'Compact'}</button><button aria-label="Open command palette" onClick={() => setPalette(true)}><Command size={16}/></button></div></header>
      {error && <div role="status" className="notice">{error}</div>}
      {auxError && <div role="status" className="notice">{auxError}</div>}
      {(page === 'overview' || page === 'system') && <><div className="intro"><div><span className="eyebrow">SYSTEM INTELLIGENCE</span><h2>Your Mac, instrumented.</h2><p>Native measurements. Explicit availability. Local execution.</p></div><span className="tag">FOUNDATION / 0.1.0</span></div><section className="metrics">
        <Metric title="CPU LOAD" icon={Cpu} value={s ? s.cpuPercent.toFixed(1) : '—'} unit="%" detail={s ? `${s.cpuCores.length} logical cores` : 'Waiting for complete sample'}/>
        <Metric title="UNIFIED MEMORY" icon={Database} value={s ? s.memoryPercent.toFixed(1) : '—'} unit="%" detail={s ? `${s.memoryUsedGb.toFixed(2)} / ${s.memoryTotalGb.toFixed(2)} GiB` : 'Unavailable'}/>
        <Metric title="ROOT FILESYSTEM" icon={HardDrive} value={s && s.diskTotalGb > 0 ? s.diskPercent.toFixed(1) : '—'} unit="%" detail={s && s.diskTotalGb > 0 ? `${s.diskUsedGb.toFixed(1)} / ${s.diskTotalGb.toFixed(1)} GiB` : 'Unavailable'}/>
        <Metric title="BATTERY" icon={Activity} value={battery ? String(battery.percentage) : '—'} unit="%" detail={battery ? `${battery.status} · ${battery.powerSource}` : 'Unavailable'}/>
      </section><div className="workspace-grid"><div className="stack">{networkFirst ? network : timeline}<section className="panel"><div className="panel-heading"><div><span className="eyebrow">LOGICAL CPU CORES</span><h2>Core activity</h2></div><span className="tag">NATIVE COUNTERS</span></div><div className="cores">{s?.cpuCores.map((v, i) => <div key={i}><div className="core-label"><span>CORE {String(i + 1).padStart(2, '0')}</span><strong>{v.toFixed(1)}%</strong></div><div className="track"><div style={{ width: `${Math.max(0, Math.min(100, v))}%` }}/></div></div>) ?? <p className="muted">Waiting for CPU counters.</p>}</div><p className="muted">Per-core utilization from sysinfo/macOS; efficiency and performance core mapping is unavailable.</p></section></div><div className="stack">{networkFirst ? timeline : network}<section className="panel"><span className="eyebrow">SENSOR COVERAGE</span><h2>Availability</h2><div className="fact"><span>GPU utilization</span><b>Unavailable</b></div><div className="fact"><span>Thermal sensors / fan</span><b>Unavailable</b></div><div className="fact"><span>Process monitoring</span><b>Planned</b></div><p className="muted">No privileged collector is installed. Missing sensors are never represented as zero.</p><button onClick={() => setNetworkFirst(v => !v)}>Swap graph and network panels</button></section></div></div></>}
      {page === 'network' && network}
      {page === 'recorder' && <FlightRecorder />}
      {page === 'settings' && <Settings appearance={appearance} compact={compact} setCompact={setCompact} networkFirst={networkFirst} setNetworkFirst={setNetworkFirst}/>}
      {page === 'automation' && <Module title="Controlled workflows" status="PLANNED"><p>Playwright, macOS Shortcuts, optional Hammerspoon, scheduling, execution logs, and a task queue will use an allowlisted workflow registry. No workflows are registered or executable in this milestone.</p><p>Each consequential action must show its exact target and request approval before execution. The earlier prototype’s service and automation commands are disconnected from native IPC.</p></Module>}
      {page === 'ai' && <Module title="AI adapter boundary" status="DEFERRED"><p>Codex and Claude Code can contribute through the repository workflow described in CONTRIBUTING.md. In-app AI adapters are not connected.</p><div className="fact"><span>ChatGPT Plus / Claude Pro</span><b>No API entitlement assumed</b></div><div className="fact"><span>Local models / Ollama</span><b>Disabled for this milestone</b></div><p>No tokens, credentials, model downloads, billing configuration, or unofficial authentication are used.</p></Module>}
      {page === 'service' && <ConversationService />}
      {page === 'files' && <Module title="User-approved knowledge" status="PLANNED"><p>Directory approval, bounded metadata indexing, search, previews, are the next foundation layer. No user directories are indexed by this build.</p><p>The planned Rust boundary will enforce canonical approved roots and reject path and symlink escapes. File deletion and modification are not exposed.</p></Module>}
      <footer><span>AEGIS 0.1.0 · LOCAL FOUNDATION</span><span>Last sample {updated ? updated.toLocaleTimeString() : '—'}{error && updated ? ' · stale' : ''}</span><span>⌘K commands · ⌥1–{Math.min(modules.length, 9)} modules</span></footer>
    </main>
    {palette && <CommandPalette modules={modules} onClose={() => setPalette(false)} onNavigate={id => { setPage(id as Page); setPalette(false); }} />}

  </div>;
}
function Metric({ title, icon: Icon, value, unit, detail }: {
    title: string;
    icon: typeof Cpu;
    value: string;
    unit: string;
    detail: string;
}) { return <div className="metric"><div className="panel-heading"><span className="eyebrow">{title}</span><Icon size={17}/></div><div className="metric-value">{value}<small>{unit}</small></div><p className="muted">{detail}</p></div>; }
function Module({ title, status, children }: {
    title: string;
    status: string;
    children: React.ReactNode;
}) { return <section className="panel module"><span className="tag">{status}</span><h2>{title}</h2>{children}</section>; }
export default App;
