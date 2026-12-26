import { useEffect, useState } from 'react';
import { invoke, isTauri } from '@tauri-apps/api/core';
export interface Stats {
    cpuPercent: number;
    cpuCores: number[];
    memoryUsedGb: number;
    memoryTotalGb: number;
    memoryPercent: number;
    diskUsedGb: number;
    diskTotalGb: number;
    diskPercent: number;
    networkInterface: string | null;
    networkReceivedBytes: number | null;
    networkTransmittedBytes: number | null;
    sampleSeconds: number;
}
export interface Battery {
    percentage: number;
    status: string;
    powerSource: string;
    timeRemaining: string | null;
}
export interface Adapter {
    name: string;
    category: string;
    isPrimary: boolean;
    isUp: boolean | null;
    linkActive: boolean | null;
    totalReceivedBytes: number;
    totalTransmittedBytes: number;
}
export interface Point {
    time: string;
    cpu: number;
    memory: number;
}
export function useTelemetry() {
    const [stats, setStats] = useState<Stats | null>(null);
    const [battery, setBattery] = useState<Battery | null>(null);
    const [adapters, setAdapters] = useState<Adapter[]>([]);
    const [history, setHistory] = useState<Point[]>([]);
    const [error, setError] = useState<string | null>(null);
    const [auxError, setAuxError] = useState<string | null>(null);
    const [updated, setUpdated] = useState<Date | null>(null);
    useEffect(() => {
        if (!isTauri()) {
            setError('Native sensors require the AEGIS desktop app. Run npm run tauri dev.');
            return;
        }
        let active = true;
        let timer: ReturnType<typeof setTimeout>;
        let count = 0;
        async function sample() {
            try {
                const result = await invoke<Stats>('get_system_stats');
                if (!active)
                    return;
                setStats(result);
                setError(null);
                setUpdated(new Date());
                setHistory(h => [...h, { time: new Date().toLocaleTimeString(), cpu: result.cpuPercent, memory: result.memoryPercent }].slice(-120));
            }
            catch (e) {
                if (active) {
                    setError(String(e));
                    setStats(null);
                }
            }
            if (active && count++ % 8 === 0) {
                const [b, n] = await Promise.allSettled([invoke<Battery>('get_battery_stats'), invoke<Adapter[]>('get_network_inventory')]);
                if (!active)
                    return;
                setBattery(b.status === 'fulfilled' ? b.value : null);
                setAdapters(n.status === 'fulfilled' ? n.value : []);
                setAuxError([b.status === 'rejected' ? `Battery: ${b.reason}` : '', n.status === 'rejected' ? `Interfaces: ${n.reason}` : ''].filter(Boolean).join(' · ') || null);
            }
            if (active)
                timer = setTimeout(sample, 2000);
        }
        timer = setTimeout(sample, 1000);
        return () => { active = false; clearTimeout(timer); };
    }, []);
    return { stats, battery, adapters, history, error, auxError, updated };
}
