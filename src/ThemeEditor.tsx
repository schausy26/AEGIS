import { useEffect, useState } from 'react';

export const presets = {
  Midnight: {
    accent: '#80bfff',
    text: '#e2eaf4',
    surface: '#151c26',
    start: '#0d1118',
    middle: '#111720',
    end: '#172438',
    opacity: 90,
    blur: 12,
    direction: 135
  },
  'OLED Black': {
    accent: '#b8c4d4',
    text: '#ffffff',
    surface: '#080808',
    start: '#000000',
    middle: '#000000',
    end: '#000000',
    opacity: 100,
    blur: 0,
    direction: 135
  },
  Matrix: {
    accent: '#00ff88',
    text: '#b5ffce',
    surface: '#08150d',
    start: '#000500',
    middle: '#031008',
    end: '#082016',
    opacity: 90,
    blur: 12,
    direction: 135
  },
  Arctic: {
    accent: '#a5e7ff',
    text: '#edfaff',
    surface: '#20394c',
    start: '#101e2c',
    middle: '#20394c',
    end: '#34566c',
    opacity: 90,
    blur: 16,
    direction: 135
  }
};

export type Theme = typeof presets.Midnight;
type SavedThemes = Record<string, Theme>;

function readStorage<T>(key: string, fallback: T): T {
  try {
    const value = localStorage.getItem(key);
    return value ? JSON.parse(value) : fallback;
  } catch {
    return fallback;
  }
}

function persist(key: string, value: unknown) {
  try {
    localStorage.setItem(key, JSON.stringify(value));
  } catch {
    // Appearance remains usable without storage.
  }
}

export function useTheme() {
  const [theme, setTheme] = useState<Theme>(() => ({
    ...presets.Midnight,
    ...readStorage('aegis.theme', {})
  }));

  const [saved, setSaved] = useState<SavedThemes>(() =>
    readStorage('aegis.savedThemes', {})
  );

  useEffect(() => {
    for (const [key, value] of Object.entries(theme)) {
      document.documentElement.style.setProperty(
        '--theme-' + key,
        String(value)
      );
    }
    persist('aegis.theme', theme);
  }, [theme]);

  useEffect(() => {
    persist('aegis.savedThemes', saved);
  }, [saved]);

  return { theme, setTheme, saved, setSaved };
}

export type ThemeController = ReturnType<typeof useTheme>;

export function ThemeEditor({
  theme, setTheme, saved, setSaved
}: ThemeController) {
  const [name, setName] = useState('');
  const [message, setMessage] = useState('');

  function saveTheme() {
    const key = name.trim();
    if (!key) return;
    if (Object.prototype.hasOwnProperty.call(saved, key)) {
      setMessage('A theme with that name already exists.');
      return;
    }
    setSaved(previous => ({ ...previous, [key]: { ...theme } }));
    setName('');
    setMessage('Theme saved.');
  }

  return <div className="settings-stack">
    <section className="panel">
      <span className="eyebrow">APPEARANCE / PRESETS</span>
      <h2>Theme presets</h2>
      <div className="theme-presets">
        {Object.entries(presets).map(([key, value]) =>
          <button key={key} className="theme-preset"
            aria-pressed={JSON.stringify(theme) === JSON.stringify(value)}
            onClick={() => setTheme({ ...value })}>
            <div className="theme-preview" style={{
              background: `linear-gradient(${value.direction}deg, ${value.start}, ${value.middle}, ${value.end})`,
              color: value.accent
            }}>
              <div className="preview-sidebar"/>
              <div className="preview-content">
                <strong>AEGIS</strong>
                <div className="preview-metrics">
                  <i/><i/><i/>
                </div>
                <div className="preview-panel"/>
              </div>
            </div>
            <strong>{key}</strong>
          </button>
        )}
      </div>
    </section>

    <section className="panel">
      <span className="eyebrow">APPEARANCE / CUSTOMIZATION</span>
      <h2>Custom appearance</h2>
      <div className="settings-fields">
        {(['accent', 'text', 'surface', 'start', 'middle', 'end'] as const).map(key =>
          <label className="settings-field" key={key}>
            <span>{key}</span>
            <code>{theme[key]}</code>
            <input type="color" value={theme[key]}
              onChange={e => setTheme(t => ({ ...t, [key]: e.target.value }))}/>
          </label>
        )}

        {([
          ['opacity', 'Surface opacity', 20, 100, '%'],
          ['blur', 'Backdrop blur', 0, 40, 'px'],
          ['direction', 'Gradient direction', 0, 360, '°']
        ] as const).map(([key, label, min, max, unit]) =>
          <label className="settings-field" key={key}>
            <span>{label}</span>
            <code>{theme[key]}{unit}</code>
            <input type="range" min={min} max={max}
              value={theme[key]}
              onChange={e => setTheme(t => ({
                ...t, [key]: Number(e.target.value)
              }))}/>
          </label>
        )}
      </div>
      <button onClick={() => setTheme({ ...presets.Midnight })}>
        Restore defaults
      </button>
    </section>

    <section className="panel">
      <span className="eyebrow">APPEARANCE / LIBRARY</span>
      <h2>Saved themes</h2>
      <div className="settings-actions">
        <input type="text" placeholder="Custom theme name"
          maxLength={60} value={name}
          onChange={e => { setName(e.target.value); setMessage(''); }}/>
        <button disabled={!name.trim()} onClick={saveTheme}>
          Save current theme
        </button>
      </div>
      {message && <p role="status">{message}</p>}
      {!Object.keys(saved).length &&
        <p className="muted">No custom themes saved.</p>}
      {Object.entries(saved).map(([key, value]) =>
        <div className="saved-theme" key={key}>
          <span>{key}</span>
          <button onClick={() => setTheme({ ...presets.Midnight, ...value })}>
            Apply
          </button>
          <button onClick={() => {
            const next = window.prompt('Rename theme', key)?.trim();
            if (!next || next === key || Object.prototype.hasOwnProperty.call(saved, next)) return;
            setSaved(previous => {
              const copy = { ...previous };
              delete copy[key];
              return { ...copy, [next]: value };
            });
          }}>Rename</button>
          <button onClick={() => {
            if (!window.confirm(`Delete "${key}"?`)) return;
            setSaved(previous => {
              const copy = { ...previous };
              delete copy[key];
              return copy;
            });
          }}>Delete</button>
        </div>
      )}
    </section>
  </div>;
}
