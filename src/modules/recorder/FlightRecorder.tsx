import { useCallback, useEffect, useState } from 'react';
import { invoke } from '@tauri-apps/api/core';
import './recorder.css';
type Event = {id:number; timestamp:number; kind:string; severity:string; message:string};
type Settings = {retentionDays:number; maxEvents:number};
export function FlightRecorder() {
  const [events,setEvents]=useState<Event[]>([]); const [query,setQuery]=useState(''); const [kind,setKind]=useState(''); const [severity,setSeverity]=useState('');
  const [settings,setSettings]=useState<Settings>({retentionDays:30,maxEvents:10000}); const [error,setError]=useState(''); const [loading,setLoading]=useState(true);
  const refresh=useCallback(async()=>{try {setEvents(await invoke<Event[]>('recorder_events',{query,kind,severity}));setError('');}catch(e){setError(String(e));}finally{setLoading(false)}},[query,kind,severity]);
  useEffect(()=>{const t=setTimeout(()=>void refresh(),250); return ()=>clearTimeout(t)},[refresh]);
  useEffect(()=>{invoke<Settings>('recorder_settings').then(setSettings).catch(e=>setError(String(e)))},[]);
  async function save(){if(!window.confirm(`Apply retention of ${settings.retentionDays} days and ${settings.maxEvents} events? Older or excess events will be permanently deleted.`))return;try{await invoke('set_recorder_settings',settings);await refresh()}catch(e){setError(String(e))}}
  return <section className="panel recorder"><div className="panel-heading"><div><span className="eyebrow">LOCAL SQLITE / EVENT HISTORY</span><h2>Flight Recorder</h2></div><button onClick={()=>void refresh()}>Refresh</button></div><p className="muted">Application navigation and startup, observed network changes, and periodic telemetry are recorded while AEGIS is running. Confirmed diagnostic command outcomes appear as automation events.</p>
    <div className="recorder-controls"><label>Search<input value={query} maxLength={256} onChange={e=>setQuery(e.target.value)} placeholder="Search event messages"/></label><label>Type<select value={kind} onChange={e=>setKind(e.target.value)}><option value="">All types</option>{['application','system','telemetry','automation'].map(v=><option key={v}>{v}</option>)}</select></label><label>Severity<select value={severity} onChange={e=>setSeverity(e.target.value)}><option value="">All severities</option>{['info','warning','error'].map(v=><option key={v}>{v}</option>)}</select></label></div>
    {error && <p role="alert" className="notice">{error}</p>}{loading?<p>Loading events…</p>:events.length===0?<p className="muted">No events match these filters.</p>:<div className="events">{events.map(e=><article key={e.id}><time>{new Date(e.timestamp*1000).toLocaleString()}</time><span className="tag">{e.kind} / {e.severity}</span><p>{e.message}</p></article>)}</div>}<p className="muted">Showing up to 200 newest matching events. Refresh to see new events.</p>
    <h2>Retention</h2><div className="recorder-controls"><label>Days (1–3650)<input type="number" min="1" max="3650" value={settings.retentionDays} onChange={e=>setSettings({...settings,retentionDays:Number(e.target.value)})}/></label><label>Maximum events (100–100000)<input type="number" min="100" max="100000" value={settings.maxEvents} onChange={e=>setSettings({...settings,maxEvents:Number(e.target.value)})}/></label><button onClick={()=>void save()}>Apply retention</button></div></section>;
}
