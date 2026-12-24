"use client";

import Link from "@/components/IntentLink";
import { useEffect, useRef, useState, type ReactNode } from "react";
import { COMPARE_PLAYERS, COMPARE_ROWS, RIVALS, comparisonPath, type RivalId } from "@/data/compare";
import { CompareCell, DuelRows, OwnCell, TABLE_NOTE } from "./CompareCells";

const presets = [
  ["all", "All 17 players"], ["libraries", "Library tools"],
  ["audiophile", "Audio gear"], ["mobile", "Mobile apps"],
] as const;

function PlayerPicker({ value, onPick }: { value: RivalId; onPick: (id: RivalId) => void }) {
  const name = RIVALS.find(player => player.id === value)!.name;
  return (
    <label className="player-picker">
      <span aria-hidden="true">{name}</span>
      <svg aria-hidden="true" viewBox="0 0 24 24" width="24" height="24" fill="none">
        <path d="m5 9 7 7 7-7" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round"/>
      </svg>
      <select value={value} onChange={e => onPick(e.target.value as RivalId)} aria-label="Compare SonoKeep with">
        {RIVALS.map(player => <option key={player.id} value={player.id}>{player.name}</option>)}
      </select>
    </label>
  );
}

// `intro` is SonoKeep's side of the opening, `reasons` the strip below it.
export function CompareMatrix({ intro, reasons, about }: { intro: ReactNode; reasons: ReactNode; about: Record<RivalId, string> }) {
  const [rival, setRival] = useState<RivalId>("apple-music");
  const [preset, setPreset] = useState<typeof presets[number][0]>("all");
  const matrix = useRef<HTMLDetailsElement>(null);
  const duel = useRef<HTMLHeadingElement>(null);
  const other = RIVALS.find(player => player.id === rival)!;
  const players = COMPARE_PLAYERS.filter(p => preset === "all" || p.groups.includes(preset));

  useEffect(() => {
    function readLocation() {
      const url = new URL(window.location.href);
      const match = RIVALS.find(p => p.id === url.searchParams.get("with"));
      setRival(match?.id ?? "apple-music");
      if (url.hash === "#matrix-h2") matrix.current!.open = true;
    }
    readLocation();
    window.addEventListener("popstate", readLocation);
    return () => window.removeEventListener("popstate", readLocation);
  }, []);

  function pick(id: RivalId) {
    setRival(id);
    const url = new URL(window.location.href);
    url.searchParams.set("with", id);
    url.hash = "";
    window.history.replaceState(null, "", url);
  }

  return (
    <>
      <section className="matchup" aria-labelledby="compare-h1">
        <div className="wrap sides">
          <div className="side side-a">{intro}</div>
          <div className="versus" aria-hidden="true"><em>vs</em></div>
          <div className="side side-b">
            <p className="side-ask" aria-hidden="true">What do you use now?</p>
            <div className="side-name"><PlayerPicker value={rival} onPick={pick} /></div>
            <p className="side-about">{about[rival]}</p>
            <Link className="read-pair" href={comparisonPath(rival)}>SonoKeep vs {other.name} <span aria-hidden="true">↗</span></Link>
          </div>
        </div>
      </section>

      {reasons}

      <section className="wrap duel" aria-labelledby="duel-h2">
        <div className="duel-tools">
          <h2 id="duel-h2" ref={duel} tabIndex={-1}>SonoKeep <em>and {other.name}</em></h2>
          <a href="#matrix-h2" onClick={() => { matrix.current!.open = true; }}>All 17 players <span aria-hidden="true">↓</span></a>
        </div>
        <p className="sr-only" role="status">SonoKeep and {other.name}, {COMPARE_ROWS.length} rows</p>
        <table className="duel-table">
          <caption className="sr-only">SonoKeep and {other.name} compared for people with their own music files</caption>
          <thead><tr>
            <th scope="col">Your question</th>
            <th scope="col">SonoKeep</th>
            <th scope="col"><PlayerPicker value={rival} onPick={pick} /></th>
          </tr></thead>
          <DuelRows rows={COMPARE_ROWS} rival={rival} />
        </table>
        <p className="compare-note">{TABLE_NOTE}</p>

        <details className="all-players" ref={matrix} id="matrix-h2">
          <summary>All 17 players <em>at a glance.</em></summary>
          <div className="topic-buttons" role="group" aria-label="Filter the full comparison">
            {presets.map(([id, label]) => (
              <button key={id} type="button" aria-pressed={preset === id} onClick={() => setPreset(id)}>{label}</button>
            ))}
          </div>
          <p className="compare-note" role="status">Showing {players.length} players. Scroll across for more, or select a name to see it beside SonoKeep.</p>
          <div key={preset} className="table-scroll" tabIndex={0} role="region" aria-label="Feature matrix, scrolls horizontally">
            <table className="data-table compare-table">
              <caption>17 music players for Mac and Windows, December 2026</caption>
              <thead><tr>
                <th scope="col">Feature</th>
                {players.map(p => (
                  <th key={p.id} scope="col" className={p.isSonoKeep ? "col-sonokeep" : undefined}>
                    {p.isSonoKeep ? p.name :
                      <button type="button" onClick={() => {
                        pick(p.id as RivalId);
                        duel.current?.focus({ preventScroll: true });
                        duel.current?.scrollIntoView();
                      }}>{p.name} <span aria-hidden="true">↗</span></button>}
                  </th>
                ))}
              </tr></thead>
              <tbody>
                {COMPARE_ROWS.map(row => (
                  <tr key={row.id}>
                    <th scope="row">{row.capability}</th>
                    {players.map(p => (
                      <td key={p.id} className={p.isSonoKeep ? "col-sonokeep" : undefined}>
                        {p.isSonoKeep ? <OwnCell value={row.values.sonokeep} /> : <CompareCell value={row.values[p.id]} />}
                      </td>
                    ))}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </details>
      </section>
    </>
  );
}
