"use client";

import { useState } from "react";
import {
  COMPARE_PLAYERS,
  COMPARE_ROWS,
  type PlayerId,
} from "@/data/compare";

type PresetId = "all" | "libraries" | "audiophile" | "mobile";

const PRESETS: { id: PresetId; label: string }[] = [
  { id: "all", label: "All 17 players" },
  { id: "libraries", label: "Mac libraries" },
  { id: "audiophile", label: "USB DAC & hi-res" },
  { id: "mobile", label: "Apple & mobile" },
];

export function CompareMatrix() {
  const [preset, setPreset] = useState<PresetId>("all");
  const [focusedRival, setFocusedRival] = useState<PlayerId | "">("");

  function isPlayerVisible(id: PlayerId, groups: ("libraries" | "audiophile" | "mobile")[]) {
    if (id === "sonokeep") return true;
    if (focusedRival) return id === focusedRival;
    if (preset === "all") return true;
    return groups.includes(preset);
  }

  const visibleCount = COMPARE_PLAYERS.filter((p) =>
    isPlayerVisible(p.id, p.groups)
  ).length;

  return (
    <>
      <div className="wrap">
        <div className="compare-controls">
          <div className="segmented" role="group" aria-label="Filter players">
            {PRESETS.map((item) => {
              const active = !focusedRival && preset === item.id;
              return (
                <button
                  key={item.id}
                  type="button"
                  className="seg-item"
                  aria-pressed={active ? "true" : "false"}
                  onClick={() => {
                    setFocusedRival("");
                    setPreset(item.id);
                  }}
                >
                  {item.label}
                </button>
              );
            })}
          </div>

          <label className="compare-select-wrap">
            <span>Compare 1-to-1:</span>
            <select
              className="compare-select"
              value={focusedRival}
              onChange={(e) => {
                const val = e.target.value as PlayerId | "";
                setFocusedRival(val);
                if (!val) setPreset("all");
              }}
            >
              <option value="">All visible players</option>
              {COMPARE_PLAYERS.filter((p) => !p.isSonoKeep).map((player) => (
                <option key={player.id} value={player.id}>
                  SonoKeep vs {player.name}
                </option>
              ))}
            </select>
          </label>
        </div>
        <p className="sr-only" aria-live="polite">
          Showing {visibleCount} of {COMPARE_PLAYERS.length} players
        </p>
      </div>

      <div className="wrap-wide">
        <div
          className="table-scroll"
          tabIndex={0}
          role="region"
          aria-label="Feature matrix, scrolls horizontally"
        >
          <table className="data-table compare-table">
            <caption>
              Technical comparison of SonoKeep against Apple Music, Swinsian 3,
              Fidelia 2, Pine Player, Roon, Audirvana, Foobar2000 Mac, MusicBee,
              Doppler, Colibri, Melody Haven, Petrichor, Tonal, Vespertine,
              Trove, and Sonora HiFi (last verified December 8, 2026)
            </caption>
            <thead>
              <tr>
                <th scope="col">Capability</th>
                {COMPARE_PLAYERS.map((player) => {
                  const visible = isPlayerVisible(player.id, player.groups);
                  const cls = [
                    player.isSonoKeep ? "col-sonokeep" : "",
                    visible ? "" : "col-hidden",
                  ]
                    .filter(Boolean)
                    .join(" ");
                  return (
                    <th key={player.id} scope="col" className={cls || undefined}>
                      {player.name}
                    </th>
                  );
                })}
              </tr>
            </thead>
            <tbody>
              {COMPARE_ROWS.map((row) => (
                <tr key={row.capability}>
                  <th scope="row">{row.capability}</th>
                  {COMPARE_PLAYERS.map((player) => {
                    const visible = isPlayerVisible(player.id, player.groups);
                    const cls = [
                      player.isSonoKeep ? "col-sonokeep" : "",
                      visible ? "" : "col-hidden",
                    ]
                      .filter(Boolean)
                      .join(" ");
                    return (
                      <td key={player.id} className={cls || undefined}>
                        {row.values[player.id]}
                      </td>
                    );
                  })}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>
    </>
  );
}
