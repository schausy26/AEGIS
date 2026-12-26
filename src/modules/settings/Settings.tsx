import { ThemeEditor, type ThemeController } from '../../ThemeEditor';
import './settings.css';

type Props = {
  appearance: ThemeController;
  compact: boolean;
  setCompact: (value: boolean) => void;
  networkFirst: boolean;
  setNetworkFirst: (value: boolean) => void;
};

export function Settings({
  appearance, compact, setCompact,
  networkFirst, setNetworkFirst
}: Props) {
  return <div className="settings-stack">
    <section className="intro">
      <div>
        <span className="eyebrow">PERSONAL CONFIGURATION</span>
        <h2>Make AEGIS yours.</h2>
        <p>Appearance and workspace preferences are stored locally.</p>
      </div>
      <span className="tag">LOCAL PREFERENCES</span>
    </section>

    <ThemeEditor {...appearance}/>

    <section className="panel">
      <span className="eyebrow">WORKSPACE / LAYOUT</span>
      <h2>Dashboard preferences</h2>

      <div className="settings-field">
        <span>Interface density</span>
        <div className="settings-actions">
          <button aria-pressed={compact}
            onClick={() => setCompact(true)}>Compact</button>
          <button aria-pressed={!compact}
            onClick={() => setCompact(false)}>Comfortable</button>
        </div>
      </div>

      <div className="settings-field">
        <span>Primary dashboard panel</span>
        <div className="settings-actions">
          <button aria-pressed={!networkFirst}
            onClick={() => setNetworkFirst(false)}>Performance</button>
          <button aria-pressed={networkFirst}
            onClick={() => setNetworkFirst(true)}>Network</button>
        </div>
      </div>

      <button onClick={() => {
        setCompact(true);
        setNetworkFirst(false);
      }}>Reset layout</button>
    </section>
  </div>;
}
