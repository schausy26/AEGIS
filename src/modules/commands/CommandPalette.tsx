import { useState } from 'react';
import { invoke } from '@tauri-apps/api/core';
import { Search } from 'lucide-react';
import './commands.css';
const commands = [
  {id:'default-route',label:'Inspect default route',target:'/sbin/route -n get default'},
  {id:'battery-status',label:'Inspect battery status',target:'/usr/bin/pmset -g batt'},
  {id:'interface-list',label:'List network interfaces',target:'/sbin/ifconfig -a'},
  {id:'cpu-brand',label:'Read CPU brand',target:'/usr/sbin/sysctl -n machdep.cpu.brand_string'},
  {id:'performance-cores',label:'Read performance core count',target:'/usr/sbin/sysctl -n hw.perflevel0.physicalcpu'},
  {id:'efficiency-cores',label:'Read efficiency core count',target:'/usr/sbin/sysctl -n hw.perflevel1.physicalcpu'},
  {id:'swap-usage',label:'Inspect swap usage',target:'/usr/sbin/sysctl vm.swapusage'},
  {id:'vm-stat',label:'Inspect virtual memory',target:'/usr/bin/vm_stat'},
  {id:'memory-pressure',label:'Inspect memory pressure',target:'/usr/bin/memory_pressure'},
  {id:'smart-battery',label:'Inspect battery details',target:'/usr/sbin/ioreg -r -c AppleSmartBattery -d 1'},
] as const;
type Result = {success:boolean;output:string;elapsedMs:number;recordingError:string|null};
export function CommandPalette({modules,onNavigate,onClose}:{modules:ReadonlyArray<{id:string;title:string}>;onNavigate:(id:string)=>void;onClose:()=>void}) {
  const [query,setQuery]=useState(''); const [pending,setPending]=useState<(typeof commands)[number]|null>(null); const [running,setRunning]=useState(false); const [result,setResult]=useState<Result|null>(null); const [error,setError]=useState('');
  const matches=(text:string)=>text.toLowerCase().includes(query.toLowerCase());
  async function execute(){if(!pending || running)return;setRunning(true);setResult(null);setError('');try{setResult(await invoke<Result>('run_approved_command',{id:pending.id}));}catch(e){setError(String(e));}finally{setRunning(false)}}
  return <div className="overlay" onClick={onClose}><section role="dialog" aria-modal="true" aria-label="Command palette" className="palette command-palette" onClick={e=>e.stopPropagation()}>
    <div className="palette-input"><Search size={20}/><input autoFocus value={query} onChange={e=>{setQuery(e.target.value);setPending(null);setResult(null);}} placeholder="Search modules and approved commands…" onKeyDown={e=>{if(e.key!=='Enter' || pending)return; const m=modules.find(item=>matches(item.title)); const c=commands.find(item=>matches(`${item.label} ${item.id} ${item.target}`)); if(m)onNavigate(m.id); else if(c)setPending(c);}}/><button onClick={onClose}>Esc</button></div>
    {pending ? <div className="command-confirm"><span className="eyebrow">READ-ONLY COMMAND</span><h2>{pending.label}</h2><p>Run this fixed macOS command?</p><code>{pending.target}</code><p className="muted">The result is stored in Flight Recorder, limited to 4 KiB. It may include local system information.</p><div className="command-actions"><button onClick={()=>{setPending(null);setResult(null);setError('')}} disabled={running}>Back</button><button onClick={()=>void execute()} disabled={running}>{running?'Running…':'Confirm and run'}</button></div>{error && <p role="alert" className="notice">{error}</p>}{result && <div role="status"><p>{result.success?'Succeeded':'Failed'} · {result.elapsedMs} ms</p>{result.recordingError && <p className="notice">Result could not be recorded: {result.recordingError}</p>}<pre>{result.output || '(No output)'}</pre></div>}</div> : <div className="command-list">
      {modules.filter(m=>matches(m.title)).map(m=><button key={m.id} onClick={()=>onNavigate(m.id)}><span>{m.title}</span><small>Open module</small></button>)}
      {commands.filter(c=>matches(`${c.label} ${c.id} ${c.target}`)).map(c=><button key={c.id} onClick={()=>setPending(c)}><span>{c.label}</span><small>Confirm before running</small></button>)}
      {!modules.some(m=>matches(m.title)) && !commands.some(c=>matches(`${c.label} ${c.id} ${c.target}`)) && <p className="muted">No matching commands or modules.</p>}
    </div>}
  </section></div>;
}
