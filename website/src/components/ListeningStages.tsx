"use client";

import { useState } from "react";
import Link from "@/components/IntentLink";

const stages = [
  ["reel", "Open Reel", "Two spinning reels, a tape path and a counter that follows the music."],
  ["tape", "Cassette", "A C-60 deck with the track title, file format and sample rate printed right on the label."],
  ["disc", "Jog Disc", "In the app, drag the machined disc to scrub back to the beginning of a solo."],
  ["vinyl", "Vinyl", "Put the sleeve front and center with the record turning behind it."],
] as const;

export function ListeningStages() {
  const [index, select] = useState(1);
  return (
    <section className="stages" id="stages" aria-labelledby="stage-heading">
      <div className="wrap">
        <div className="stage-copy">
          <h2 id="stage-heading">A tape deck<br /> for <em>FLACs.</em></h2>
          <p>Pick a face for Now Playing.</p>
          <div role="group" aria-label="Listening Room previews">
            {stages.map(([key, name], i) => (
              <button key={key} type="button" onClick={() => select(i)} aria-pressed={index === i}>{name}</button>
            ))}
          </div>
          <p aria-live="polite">{stages[index][2]}</p>
          <Link href="/features#stages-detail">Explore Listening Room ↗</Link>
        </div>
        <div className="stage-art">
          {stages.map(([key, name], i) => (
            <img key={key} aria-hidden={index !== i} src={"/studio/" + key + ".webp"} alt={name + " in SonoKeep"} width="1440" height="912" loading="lazy" decoding="async" />
          ))}
        </div>
      </div>
    </section>
  );
}
