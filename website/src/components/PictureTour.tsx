"use client";

import { useState, type ReactNode } from "react";
import Link from "@/components/IntentLink";

// Four buttons, four pictures. Each view is [file in /studio, name, sentence].
export function PictureTour({ id, title, intro, label, views, first = 0, link }: {
  id: string;
  title: ReactNode;
  intro: string;
  label: string;
  views: readonly (readonly [string, string, string])[];
  first?: number;
  link: readonly [string, string];
}) {
  const [index, select] = useState(first);
  return (
    <section className="stages" id={id} aria-labelledby={id + "-heading"}>
      <div className="wrap">
        <div className="stage-copy">
          <h2 id={id + "-heading"}>{title}</h2>
          <p>{intro}</p>
          <div role="group" aria-label={label}>
            {views.map(([key, name], i) => (
              <button key={key} type="button" onClick={() => select(i)} aria-pressed={index === i}>{name}</button>
            ))}
          </div>
          <p aria-live="polite">{views[index][2]}</p>
          <Link href={link[0]}>{link[1]} ↗</Link>
        </div>
        <div className="stage-art">
          {views.map(([key, name], i) => (
            <img key={key} aria-hidden={index !== i} src={"/studio/" + key + ".webp"} alt={name + " in SonoKeep"} width="1440" height="912" loading="lazy" decoding="async" />
          ))}
        </div>
      </div>
    </section>
  );
}
