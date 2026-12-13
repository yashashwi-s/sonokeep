"use client";

import { useState } from "react";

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

export function ColumnBrowserDemo() {
  const [selectedGenre, setSelectedGenre] = useState<GenreKey>("Jazz");
  const colState = COLUMN_DATA[selectedGenre];
  return (
    <div className="specimen" id="panel-songs">
      <div className="specimen-bar">
        <strong>Column Browser</strong>
        <span role="status">{selectedGenre} · {colState.summary}</span>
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
  );
}
