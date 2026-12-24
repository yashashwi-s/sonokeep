"use client";

import Link from "@/components/IntentLink";
import { useEffect, useRef, useState } from "react";
import {
  COMPARE_PLAYERS, COMPARE_ROWS, MATCHUPS, TOPICS, RIVALS, comparisonPath, type RivalId,
} from "@/data/compare";

const presets = [
  ["all", "All 17 players"], ["libraries", "Library tools"],
  ["audiophile", "Audio gear"], ["mobile", "Mobile apps"],
] as const;
const topics = [...TOPICS, "All topics"] as const;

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

export function CompareMatrix() {
  const [rival, setRival] = useState<RivalId>("apple-music");
  const [topic, setTopic] = useState<typeof topics[number]>(topics[0]);
  const [preset, setPreset] = useState<typeof presets[number][0]>("all");
  const matrix = useRef<HTMLDetailsElement>(null);
  const heading = useRef<HTMLHeadingElement>(null);
  const other = RIVALS.find(player => player.id === rival)!;
  const matchup = MATCHUPS[rival];
  const players = COMPARE_PLAYERS.filter(p => preset === "all" || p.groups.includes(preset));
  const rows = COMPARE_ROWS.filter(row => topic === "All topics" || row.topic === topic);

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
      <section className="matchup" aria-labelledby="tradeoffs-h2">
        <div className="wrap">
          <h1 className="sr-only" id="tradeoffs-h2" ref={heading} tabIndex={-1}>Music players for Mac compared: SonoKeep and {other.name}</h1>
          <div className="sides">
            <div className="side side-a">
              <div className="side-name"><img src="/assets/sonokeep-icon-128.png" alt="" width="68" height="68" />SonoKeep</div>
              <p><strong>Choose it if</strong> {matchup.here}</p>
            </div>
            <div className="versus" aria-hidden="true"><em>vs</em></div>
            <div className="side side-b">
              <div className="side-name"><PlayerPicker value={rival} onPick={pick} /></div>
              <p><strong>Choose it if</strong> {matchup.there}</p>
              <Link className="read-pair" href={comparisonPath(rival)}>Read the full comparison ↗</Link>
            </div>
          </div>
        </div>
      </section>

      <section className="wrap duel" aria-label="Side-by-side comparison">
        <div className="duel-tools">
          <div className="topic-buttons" role="group" aria-label="Compare by topic">
            {topics.map(label => (
              <button key={label} type="button" aria-pressed={topic === label} onClick={() => setTopic(label)}>{label}</button>
            ))}
          </div>
          <a href="#matrix-h2" onClick={() => { matrix.current!.open = true; }}>Compare all 17 players <span aria-hidden="true">↓</span></a>
        </div>
        <p className="sr-only" role="status">{topic}, SonoKeep and {other.name}, {rows.length} comparisons</p>
        <table className="duel-table">
          <caption className="sr-only">SonoKeep and {other.name} compared by {topic.toLowerCase()}</caption>
          <thead><tr>
            <th scope="col">What matters to you?</th>
            <th scope="col">SonoKeep</th>
            <th scope="col"><PlayerPicker value={rival} onPick={pick} /></th>
          </tr></thead>
          <tbody>
            {rows.map(row => (
              <tr key={row.capability}>
                <th scope="row">
                  <details className="explain">
                    <summary>{row.question}<span aria-hidden="true">?</span></summary>
                    <p>{row.explanation}</p>
                  </details>
                </th>
                <td>{row.values.sonokeep}</td>
                <td>{row.values[rival]}</td>
              </tr>
            ))}
          </tbody>
        </table>
        <p className="compare-note">Select a question for an explanation. “Not documented” means we couldn’t confirm a feature from the available information.</p>

        <details className="all-players" ref={matrix} id="matrix-h2">
          <summary>All 17 players <em>at a glance.</em></summary>
          <div className="topic-buttons" role="group" aria-label="Filter the full comparison">
            {presets.map(([id, label]) => (
              <button key={id} type="button" aria-pressed={preset === id} onClick={() => setPreset(id)}>{label}</button>
            ))}
          </div>
          <p className="compare-note" role="status">Showing {players.length} players. Scroll across for more, or select a player’s name for a head-to-head comparison.</p>
          <div key={preset} className="table-scroll" tabIndex={0} role="region" aria-label="Feature matrix, scrolls horizontally">
            <table className="data-table compare-table">
              <caption>Technical specifications by player, December 2026</caption>
              <thead><tr>
                <th scope="col">Feature</th>
                {players.map(p => (
                  <th key={p.id} scope="col" className={p.isSonoKeep ? "col-sonokeep" : undefined}>
                    {p.isSonoKeep ? p.name :
                      <button type="button" onClick={() => {
                        pick(p.id as RivalId);
                        heading.current?.focus({ preventScroll: true });
                        window.scrollTo({ top: 0 });
                      }}>{p.name} <span aria-hidden="true">↗</span></button>}
                  </th>
                ))}
              </tr></thead>
              <tbody>
                {COMPARE_ROWS.map(row => (
                  <tr key={row.capability}>
                    <th scope="row">{row.capability}</th>
                    {players.map(p => <td key={p.id} className={p.isSonoKeep ? "col-sonokeep" : undefined}>{row.values[p.id]}</td>)}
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
