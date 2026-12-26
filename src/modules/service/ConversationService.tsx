import { useEffect, useState } from 'react';
import { invoke, isTauri } from '@tauri-apps/api/core';
import { Activity, HeartPulse, Lock, RefreshCw, Server, ShieldCheck } from 'lucide-react';
import './service.css';

type Capability = {
  id: string;
  name: string;
  state: string;
  readOnly: boolean;
  implemented: boolean;
  authorization: string;
};

type ServiceStatus = {
  connection: string;
  reason: string | null;
  protocolVersion: number | null;
  polledAtMs: number;
  heartbeatAgeMs: number | null;
  heartbeatFresh: boolean | null;
  serviceUpdatedAt: string | null;
  label: string | null;
  identifier: string | null;
  state: string | null;
  serviceReason: string | null;
  launchAttempt: number | null;
  listenerLock: string | null;
  refreshStatus: string | null;
  refreshLastSuccessAt: string | null;
  refreshLastObservedAt: string | null;
  refreshFailureCount: number | null;
  capabilities: Capability[];
  operational: boolean;
  failureSide: string | null;
  verificationStage: string | null;
  osStatus: number | null;
};

const POLL_INTERVAL_MS = 5000;

function unavailable(reason: string): ServiceStatus {
  return {
    connection: 'unavailable',
    reason,
    protocolVersion: null,
    polledAtMs: Date.now(),
    heartbeatAgeMs: null,
    heartbeatFresh: null,
    serviceUpdatedAt: null,
    label: null,
    identifier: null,
    state: null,
    serviceReason: null,
    launchAttempt: null,
    listenerLock: null,
    refreshStatus: null,
    refreshLastSuccessAt: null,
    refreshLastObservedAt: null,
    refreshFailureCount: null,
    capabilities: [],
    operational: false,
    failureSide: null,
    verificationStage: null,
    osStatus: null,
  };
}

function connectionLabel(connection: string) {
  switch (connection) {
    case 'connected': return 'CONNECTED / READ ONLY';
    case 'stale': return 'STALE HEARTBEAT';
    case 'offline': return 'OFFLINE / NOT RUNNING';
    case 'unauthorized': return 'UNAUTHORIZED PEER';
    case 'incompatible_protocol': return 'INCOMPATIBLE PROTOCOL';
    case 'timeout': return 'RESPONSE TIMEOUT';
    case 'disconnected': return 'DISCONNECTED';
    case 'malformed_response': return 'INVALID RESPONSE';
    default: return 'UNAVAILABLE';
  }
}

function connectionExplanation(status: ServiceStatus) {
  const reason = status.reason ?? 'unknown';
  switch (status.connection) {
    case 'offline':
      return 'The permanent service is not reachable. No live status is claimed. Start or verify it under supervised approval.';
    case 'unauthorized': {
      const stage = status.verificationStage ? `, stage ${status.verificationStage}` : '';
      const os = status.osStatus !== null ? `, OSStatus ${status.osStatus}` : '';
      if (status.failureSide === 'service_authentication') {
        return `This Command Center could not verify the service's code signature (${reason}${stage}${os}). No service data is shown. The service may still be running; check that this account can read the service executable for code-signature validation.`;
      }
      if (status.failureSide === 'client_authorization') {
        return `The service refused this Command Center as an unauthorized client (${reason}${stage}${os}). Check the signed client-pin manifest, the service denial log, and account separation.`;
      }
      return `The management connection was refused (${reason}). The deny-all client pin or peer signature check is still in force.`;
    }
    case 'incompatible_protocol':
      return `The service reported protocol version ${status.protocolVersion ?? 'unknown'}. This Command Center supports version 1 only.`;
    case 'timeout':
      return 'The service did not answer within the request deadline. Previous state is cleared and is not shown as current.';
    case 'disconnected':
      return 'The service closed the connection before a complete response. No live status is claimed.';
    case 'malformed_response':
      return `The response failed strict validation (${reason}). No fields from it are shown as service state.`;
    case 'stale':
      return `The service answered, but its last heartbeat is older than 30 seconds (${reason}). Data below is marked stale, not current.`;
    default:
      return `The management socket is unavailable (${reason}). Check the socket boundary and supervised deployment.`;
  }
}

function capabilityLabel(state: string) {
  switch (state) {
    case 'disabled_by_default': return 'Disabled by default';
    case 'not_approved': return 'Not approved for service';
    case 'unimplemented': return 'Not implemented';
    case 'kill_switch_active': return 'Kill switch active';
    case 'kill_switch_unavailable': return 'Kill switch unavailable';
    case 'enabled': return 'Enabled';
    default: return state.replace(/_/g, ' ');
  }
}

function recoveryLabel(status: ServiceStatus) {
  if (status.state === 'crash_loop_stopped') return 'Crash loop stopped';
  if (status.state === 'refused') return `Startup refused (${status.serviceReason ?? 'unknown'})`;
  if (status.state === 'ready') return 'Running — no recovery failure reported';
  return status.state ? status.state.replace(/_/g, ' ') : 'Unavailable';
}

export function ConversationService() {
  const [status, setStatus] = useState<ServiceStatus | null>(null);
  const [lastError, setLastError] = useState('');

  useEffect(() => {
    let active = true;
    let timer: number | undefined;

    async function load() {
      if (!isTauri()) {
        if (active) setStatus(unavailable('native_ipc_unavailable'));
        return;
      }
      try {
        const next = await invoke<ServiceStatus>('conversation_service_status');
        if (!active) return;
        setStatus(next);
        setLastError('');
      } catch {
        if (!active) return;
        setStatus(unavailable('native_ipc_failed'));
        setLastError('The native management command did not return a response.');
      }
    }

    async function loop() {
      await load();
      if (active) timer = window.setTimeout(loop, POLL_INTERVAL_MS);
    }
    void loop();
    return () => {
      active = false;
      if (timer !== undefined) window.clearTimeout(timer);
    };
  }, []);

  if (!status) {
    return <section className="panel service-page" aria-live="polite">
      <div className="panel-heading"><div><span className="eyebrow">PERMANENT SERVICE</span><h2>Conversation Service</h2></div><Server size={18} /></div>
      <p className="muted">Reading the read-only management socket… No status is claimed yet.</p>
    </section>;
  }

  const connected = status.connection === 'connected' || status.connection === 'stale';
  const isStale = status.connection === 'stale';
  const operational = connected && !isStale && status.operational;

  return <div className="service-page" aria-live="polite">
    <section className="panel service-hero">
      <div className="panel-heading">
        <div><span className="eyebrow">PERMANENT SERVICE / READ-ONLY MANAGEMENT</span><h2>Conversation Service</h2></div>
        <span className={`tag service-connection ${operational ? 'ok' : connected ? 'warn' : 'off'}`}>{connectionLabel(status.connection)}</span>
      </div>
      <p className="muted">{connected ? 'Live response from the local authenticated management socket. No control command is exposed.' : connectionExplanation(status)}</p>
      {lastError && <p className="notice" role="status">{lastError}</p>}
      {isStale && <p className="notice service-stale" role="status">STALE HEALTH: this response is older than 30 seconds and is not current. The service is not shown as operational.</p>}
      {connected && !operational && <p className="notice service-stale" role="status">The service answered but does not meet the operational check: current heartbeat, ready state, and held listener lock are all required.</p>}
      {!connected && <div className="service-disconnected">
        <span className="eyebrow">NO LIVE DATA</span>
        <p>Previous responses are cleared when the connection drops. No capability or heartbeat below is displayed as live.</p>
      </div>}
      {connected && <>
        <div className="service-facts">
          <div><span>Service state</span><b>{status.state ?? 'unknown'}</b></div>
          <div><span>Operational</span><b>{operational ? 'Yes — current and ready' : 'No'}</b></div>
          <div><span>Listener lock</span><b>{status.listenerLock ?? 'unknown'}</b></div>
          <div><span>Last heartbeat</span><b>{status.serviceUpdatedAt ?? 'unknown'}</b></div>
          <div><span>Heartbeat age</span><b>{status.heartbeatAgeMs === null ? 'unknown' : `${Math.max(0, Math.round(status.heartbeatAgeMs / 1000))} s`}{status.heartbeatFresh ? ' — current' : ' — stale'}</b></div>
          <div><span>Protocol</span><b>v{status.protocolVersion ?? '?'}</b></div>
        </div>
      </>}
    </section>

    {connected && <>
      <div className="service-grid">
        <section className="panel">
          <div className="panel-heading"><div><span className="eyebrow">SERVICE DIAGNOSTICS</span><h2>Runtime identity</h2></div><ShieldCheck size={18} /></div>
          <div className="fact"><span>Label</span><b>{status.label ?? 'unknown'}</b></div>
          <div className="fact"><span>Identifier</span><b>{status.identifier ?? 'unknown'}</b></div>
          <div className="fact"><span>Health reason</span><b>{status.serviceReason ?? 'none'}</b></div>
          <div className="fact"><span>Launch attempt</span><b>{status.launchAttempt ?? 'unknown'}</b></div>
          <div className="fact"><span>Recovery status</span><b>{recoveryLabel(status)}</b></div>
          <div className="fact"><span>Listener lock</span><b>{status.listenerLock ?? 'unknown'}</b></div>
        </section>

        <section className="panel">
          <div className="panel-heading"><div><span className="eyebrow">PROVIDER REFRESH</span><h2>Freshness</h2></div><RefreshCw size={18} /></div>
          <div className="fact"><span>Refresh status</span><b>{status.refreshStatus === 'none' ? 'Not reported' : status.refreshStatus ?? 'unknown'}</b></div>
          <div className="fact"><span>Last success</span><b>{status.refreshLastSuccessAt ?? 'none reported'}</b></div>
          <div className="fact"><span>Last observation</span><b>{status.refreshLastObservedAt ?? 'none reported'}</b></div>
          <div className="fact"><span>Failure count</span><b>{status.refreshFailureCount ?? 'Not reported'}</b></div>
          <p className="muted">Refresh status is reported by the service. It does not mean live Crimson Hub access or that a capability is active.</p>
        </section>
      </div>

      <section className="panel">
        <div className="panel-heading"><div><span className="eyebrow">CAPABILITY AVAILABILITY</span><h2>Capabilities</h2></div><Activity size={18} /></div>
        {status.capabilities.length === 0 && <p className="muted">The service reported no capabilities. Treat availability as unknown, not enabled.</p>}
        <div className="service-capabilities">
          {status.capabilities.map(capability => <article key={capability.id} className="service-capability">
            <div className="panel-heading">
              <div><span className="eyebrow">{capability.id}</span><h3>{capability.name}</h3></div>
              <span className={`tag ${capability.state === 'enabled' ? 'ok' : 'off'}`}>{capabilityLabel(capability.state)}</span>
            </div>
            <div className="fact"><span>Implemented</span><b>{capability.implemented ? 'Yes' : 'No'}</b></div>
            <div className="fact"><span>Read only</span><b>{capability.readOnly ? 'Yes' : 'No'}</b></div>
            <div className="fact"><span>Authorization</span><b>{capability.authorization}</b></div>
          </article>)}
        </div>
      </section>
    </>}

    <section className="panel service-locked">
      <div className="panel-heading"><div><span className="eyebrow">CONTROL BOUNDARY</span><h2>Live controls locked</h2></div><Lock size={18} /></div>
      <p className="muted">This build exposes read-only management commands only. It has no start, stop, restart, approval, activation, or message-send control. Service control and capability activation need separate implementation and supervised approval.</p>
      <div className="service-heartbeat"><HeartPulse size={14} /><span>Last Command Center poll: {new Date(status.polledAtMs).toLocaleTimeString()}</span></div>
    </section>
  </div>;
}
