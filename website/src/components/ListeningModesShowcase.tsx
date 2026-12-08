"use client";

import Link from "next/link";
import { useRef, useState, type KeyboardEvent } from "react";
import { useThemeDarkMedia } from "@/lib/useThemeDarkMedia";

type ModeId = "albums" | "songs" | "classical" | "dacs";

const MODES: { id: ModeId; label: string }[] = [
  { id: "albums", label: "Albums" },
  { id: "songs", label: "Song lists" },
  { id: "classical", label: "Classical" },
  { id: "dacs", label: "USB DACs" },
];

type GenreKey = "Jazz" | "Electronic" | "Acoustic";

const COLUMN_DATA: Record<
  GenreKey,
  {
    artists: string[];
    albums: string[];
    tracks: { num: string; title: string; plays: string }[];
    summary: string;
  }
> = {
  Jazz: {
    artists: ["Ada Brennan Trio", "Coral Street Ensemble"],
    albums: ["Late Set at the Vellum", "Second Line"],
    tracks: [
      { num: "1", title: "Midnight Blue", plays: "41 plays" },
      { num: "2", title: "Velvet Brass", plays: "34 plays" },
      { num: "3", title: "Quiet Coda (Live)", plays: "27 plays" },
    ],
    summary: "3 of 12 tracks",
  },
  Electronic: {
    artists: ["Juno Fields", "Cassie Moreau"],
    albums: ["Afterhours in Lisbon", "Kitchen Radio"],
    tracks: [
      { num: "1", title: "Tram Velvet", plays: "52 plays" },
      { num: "2", title: "Dance Slow (Live)", plays: "29 plays" },
      { num: "3", title: "Rooftop Mirrorball", plays: "18 plays" },
    ],
    summary: "3 of 14 tracks",
  },
  Acoustic: {
    artists: ["Fox Ridge", "Ilse Karin"],
    albums: ["Small Fires", "Fjord Light"],
    tracks: [
      { num: "1", title: "Cedar Harbor", plays: "31 plays" },
      { num: "2", title: "Morning Salt", plays: "24 plays" },
      { num: "3", title: "Still Water", plays: "19 plays" },
    ],
    summary: "3 of 9 tracks",
  },
};

export function ListeningModesShowcase() {
  const [activeMode, setActiveMode] = useState<ModeId>("albums");
  const [selectedGenre, setSelectedGenre] = useState<GenreKey>("Jazz");
  const darkMedia = useThemeDarkMedia();
  const tabRefs = useRef<(HTMLButtonElement | null)[]>([]);

  function handleTabKeyDown(e: KeyboardEvent<HTMLButtonElement>, idx: number) {
    let nextIdx: number | null = null;
    if (e.key === "ArrowRight") {
      nextIdx = (idx + 1) % MODES.length;
    } else if (e.key === "ArrowLeft") {
      nextIdx = (idx - 1 + MODES.length) % MODES.length;
    } else if (e.key === "Home") {
      nextIdx = 0;
    } else if (e.key === "End") {
      nextIdx = MODES.length - 1;
    }
    if (nextIdx !== null) {
      e.preventDefault();
      setActiveMode(MODES[nextIdx].id);
      tabRefs.current[nextIdx]?.focus();
    }
  }

  const colState = COLUMN_DATA[selectedGenre];

  return (
    <section
      className="section section-surface"
      id="modes"
      aria-labelledby="modes-title"
    >
      <div className="wrap">
        <div className="modes-head">
          <div className="section-header">
            <h2 id="modes-title">Albums or songs. Your call.</h2>
            <p>
              Flip through covers, narrow things down by genre and artist, or
              type a few letters and jump to the song. SonoKeep opens where you
              left off.
            </p>
          </div>
          <div
            className="segmented"
            role="tablist"
            aria-label="Listening modes"
          >
            {MODES.map((mode, idx) => {
              const selected = activeMode === mode.id;
              return (
                <button
                  key={mode.id}
                  ref={(el) => {
                    tabRefs.current[idx] = el;
                  }}
                  className="seg-item"
                  type="button"
                  role="tab"
                  id={`tab-${mode.id}`}
                  aria-selected={selected ? "true" : "false"}
                  aria-controls={`panel-${mode.id}`}
                  tabIndex={selected ? 0 : -1}
                  onClick={() => setActiveMode(mode.id)}
                  onKeyDown={(e) => handleTabKeyDown(e, idx)}
                >
                  {mode.label}
                </button>
              );
            })}
          </div>
        </div>

        <div className="mode-stage">
          <div
            className="mode-panel"
            role="tabpanel"
            id="panel-albums"
            aria-labelledby="tab-albums"
            data-active={activeMode === "albums" ? "true" : "false"}
            aria-hidden={activeMode === "albums" ? undefined : "true"}
            tabIndex={activeMode === "albums" ? 0 : -1}
          >
            <div className="mode-copy">
              <h3>Artwork-first shelves and booklets</h3>
              <p>
                Browse cover art in Gallery or Focus layouts, filter by Album
                Type, resume long live sets, and open liner-note booklets.
              </p>
              <p className="mode-note">
                5 free accents &middot; Named layouts &middot; Custom sidebar
                and columns
              </p>
            </div>
            <div className="mode-shot">
              <picture>
                <source
                  media={darkMedia}
                  srcSet="/assets/screenshot-dark-1000.webp?v=5"
                  type="image/webp"
                />
                <source
                  media={darkMedia}
                  srcSet="/assets/screenshot-dark.png?v=5"
                  type="image/png"
                />
                <source
                  srcSet="/assets/screenshot-light-1000.webp?v=5"
                  type="image/webp"
                />
                <img
                  src="/assets/screenshot-light.png?v=5"
                  width={2908}
                  height={1814}
                  alt="SonoKeep album gallery view"
                  loading="lazy"
                />
              </picture>
            </div>
          </div>

          <div
            className="mode-panel"
            role="tabpanel"
            id="panel-songs"
            aria-labelledby="tab-songs"
            data-active={activeMode === "songs" ? "true" : "false"}
            aria-hidden={activeMode === "songs" ? undefined : "true"}
            tabIndex={-1}
          >
            <div className="mode-copy">
              <h3>Dense song tables and Column Browser</h3>
              <p>
                Filter Genre, Album Artist, and Album at once, browse your
                folder tree, or keep Smart Playlists in tabs.
              </p>
              <p className="mode-note">
                Live type-to-filter across 500,000 tracks
              </p>
            </div>
            <div className="specimen">
              <div className="specimen-bar">
                <strong>Column Browser</strong>
                <span>{colState.summary}</span>
              </div>
              <div className="cb-demo">
                <div className="cb-col" role="group" aria-label="Genre">
                  <span className="cb-col-head" aria-hidden="true">
                    Genre
                  </span>
                  {(["Jazz", "Electronic", "Acoustic"] as GenreKey[]).map(
                    (genre) => (
                      <button
                        key={genre}
                        type="button"
                        className="cb-option"
                        data-selected={
                          selectedGenre === genre ? "true" : "false"
                        }
                        aria-pressed={selectedGenre === genre}
                        tabIndex={activeMode === "songs" ? 0 : -1}
                        onClick={() => setSelectedGenre(genre)}
                      >
                        {genre}
                      </button>
                    )
                  )}
                </div>
                <div className="cb-col" aria-hidden="true">
                  <span className="cb-col-head">Artist</span>
                  {colState.artists.map((artist, i) => (
                    <span
                      key={artist}
                      className="cb-option"
                      data-selected={i === 0 ? "true" : "false"}
                    >
                      {artist}
                    </span>
                  ))}
                </div>
                <div className="cb-col" aria-hidden="true">
                  <span className="cb-col-head">Album</span>
                  {colState.albums.map((album, i) => (
                    <span
                      key={album}
                      className="cb-option"
                      data-selected={i === 0 ? "true" : "false"}
                    >
                      {album}
                    </span>
                  ))}
                </div>
              </div>
              {colState.tracks.map((track) => (
                <div key={track.num} className="sp-row">
                  <span>{track.num}</span>
                  <strong>{track.title}</strong>
                  <span>{track.plays}</span>
                </div>
              ))}
            </div>
          </div>

          <div
            className="mode-panel"
            role="tabpanel"
            id="panel-classical"
            aria-labelledby="tab-classical"
            data-active={activeMode === "classical" ? "true" : "false"}
            aria-hidden={activeMode === "classical" ? undefined : "true"}
            tabIndex={activeMode === "classical" ? 0 : -1}
          >
            <div className="mode-copy">
              <h3>Composer, work, and movement</h3>
              <p>
                Group symphonies and box sets by Composer, Work, Conductor, and
                movements, with single and multi-file{" "}
                <span className="mono">.cue</span> playback and editing.
              </p>
              <p className="mode-note">
                Grouping-aware track numbering and work indexing
              </p>
            </div>
            <div className="specimen" aria-hidden="true">
              <div className="specimen-bar">
                <strong>Symphony No. 7 in A major, Op. 92</strong>
                <span>Beethoven &middot; 2018</span>
              </div>
              <div className="sp-row">
                <span>I</span>
                <strong>Poco sostenuto, Vivace</strong>
                <span>13:24</span>
              </div>
              <div className="sp-row">
                <span>II</span>
                <strong>Allegretto</strong>
                <span>08:51</span>
              </div>
              <div className="sp-row">
                <span>III</span>
                <strong>Presto, Assai meno presto</strong>
                <span>08:12</span>
              </div>
              <div className="sp-row">
                <span>IV</span>
                <strong>Allegro con brio</strong>
                <span>07:38</span>
              </div>
            </div>
          </div>

          <div
            className="mode-panel"
            role="tabpanel"
            id="panel-dacs"
            aria-labelledby="tab-dacs"
            data-active={activeMode === "dacs" ? "true" : "false"}
            aria-hidden={activeMode === "dacs" ? undefined : "true"}
            tabIndex={activeMode === "dacs" ? 0 : -1}
          >
            <div className="mode-copy">
              <h3>Sends untouched audio to your DAC</h3>
              <p>
                Plays high-resolution PCM up to 384 kHz and DSD64/128 at each
                track&apos;s native sample rate, bypassing macOS system mixing.
                10-band EQ and AutoEQ stay off until enabled.
              </p>
              <p className="mode-note">
                File &rarr; Exclusive access &rarr; Your DAC
              </p>
            </div>
            <div className="specimen" aria-hidden="true">
              <div className="specimen-bar">
                <strong>Signal Path</strong>
                <span>
                  <span className="indicator-dot" />
                  Bit-perfect
                </span>
              </div>
              <div className="sp-row sp-row-signal">
                <span>File</span>
                <strong>FLAC 24/192</strong>
                <em>Decoded in-app</em>
              </div>
              <div className="sp-row sp-row-signal">
                <span>Exclusive access</span>
                <strong>Native rate</strong>
                <em>No resampling</em>
              </div>
              <div className="sp-row sp-row-signal">
                <span>Your DAC</span>
                <strong>USB output</strong>
                <em>192 kHz locked</em>
              </div>
            </div>
          </div>
        </div>

        <div className="section-foot">
          <Link className="text-link" href="/features">
            Explore all features
          </Link>
        </div>
      </div>
    </section>
  );
}
