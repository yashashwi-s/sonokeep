"use client";

import { useEffect, useRef, useState } from "react";
import { LAUNCH, say } from "@/lib/seo";
import { useThemeDarkMedia } from "@/lib/useThemeDarkMedia";

const screens = {
  iphone: [
    ["Now Playing", "phoneNow", "Check the format and sample rate as you listen. Set one EQ for your headphones and another for the car."],
    ["Up Next", "phoneQueue", "Undo a queue change, save tonight’s lineup or bring it back on the train tomorrow."],
    ["Lyrics", "lyricA", "Follow the words as each line lights up in time with the song."],
    ["Home", "home", "Move Loved to the top, hide a shelf or pin a playlist you keep coming back to."],
    ["Pairing", "pair", "Pair directly with your Mac over local Wi-Fi using the open SKS2 protocol. No cloud account needed."],
  ],
  ipad: [
    ["Lyrics", "padLyrics", "Read the lyrics beside the sleeve. With Studio Link, your iPad can also show the Mac’s meters and take over its queue."],
    ["Albums", "padAlbum", "Browse from the sidebar while the player stays in reach at the bottom."],
    ["Songs", "padSongs", "Scan titles, artists and albums side by side. Pick the next song without losing your place."],
    ["Queue", "padQueue", "Open Now Playing to put the cover and the rest of your queue side by side."],
  ],
  mac: [
    ["Albums", "gallery", "Browse by cover, then open the inspector to see the credits, release date and audio format."],
    ["Songs", "songs", "Narrow the list by genre, artist and album. Save the view you like as a layout."],
    ["Tags", "tags", "Fix a misspelled artist or add a release year. Your files stay untouched until you choose to write the tags."],
    ["Classical", "classical", "Pick a composer, find a work, then choose a recording. Movements stay together and in order."],
    ["Equalizer", "electronic", "Fine-tune ten bands, load a headphone profile or switch EQ off for a direct path to your audio device."],
  ],
} as const;

type Device = keyof typeof screens;
const names = { mac: "Mac", iphone: "iPhone", ipad: "iPad" };

function MacGallery({ priority }: { priority: boolean }) {
  const dark = useThemeDarkMedia();
  return (
    <picture>
      <source media={dark} srcSet="/previews/mac-dark.webp 640w, /assets/screenshot-dark-1000.webp 1000w, /assets/screenshot-dark.webp 2000w" sizes="(max-width: 760px) 80vw, min(68vw, 1000px)" />
      <source srcSet="/previews/mac-light.webp 640w, /assets/screenshot-light-1000.webp 1000w, /assets/screenshot-light.webp 2000w" sizes="(max-width: 760px) 80vw, min(68vw, 1000px)" />
      <img width="2908" height="1814" src="/assets/screenshot-light.png" alt="SonoKeep album gallery on Mac"
        loading={priority ? "eager" : "lazy"} fetchPriority={priority ? "high" : "auto"} />
    </picture>
  );
}

const dimensions = { iphone: [384, 835], ipad: [960, 667], mac: [960, 582] } as const;

const tourLinks = [
  ["Browse by cover", "craft", "Customize your view"],
  ["Find a song", "browse", "Try the column browser"],
  ["Edit album details", "tag-workbench", "How backups work"],
  ["Explore a symphony", "classical-cue", "See how CUE sheets work"],
  ["Adjust the sound", "headphones", "Explore headphone settings"],
];

export function AppPreview({ device, tour = false }: { device: Device; tour?: boolean }) {
  const [selection, select] = useState(0);
  const [shown, show] = useState(0);
  const [nearby, setNearby] = useState(false);
  const [zoomed, setZoomed] = useState(false);
  const [failed, setFailed] = useState<number | null>(null);
  const stage = useRef<HTMLSpanElement>(null);
  const dialog = useRef<HTMLDialogElement>(null);
  const views = screens[device];
  const [title, file, description] = views[shown];
  const name = names[device];
  const alt = "SonoKeep on " + name + ": " + title;
  const [width, height] = dimensions[device];

  // Start the small phone shots at low priority before the video begins
  // streaming. A direct jump to iPhone otherwise queues them behind the
  // whole Mac gallery. Larger screens wait until they are close to view.
  const warm = device === "iphone" || nearby;
  useEffect(() => {
    if (device === "iphone" || !("IntersectionObserver" in window)) return;
    const observer = new IntersectionObserver(entries => {
      if (!entries.some(entry => entry.isIntersecting)) return;
      setNearby(true);
      observer.disconnect();
    }, { rootMargin: "400px 0px" });
    observer.observe(stage.current!);
    return () => observer.disconnect();
  }, [device]);

  // Leave the last image in place until the requested one is drawable. Rapid
  // taps can finish out of order, so ignore an obsolete decode.
  useEffect(() => {
    if (selection === shown) return;
    let cancelled = false;
    const image = stage.current!.querySelector<HTMLImageElement>(`[data-view="${selection}"] img`)!;
    image.decode().then(() => {
      if (!cancelled) show(selection);
    }).catch(() => {
      if (!cancelled) {
        select(shown);
        setFailed(selection);
      }
    });
    return () => { cancelled = true; };
  }, [selection, shown]);

  return (
    <div className={"exhibit " + device + (tour ? " tour" : "")} data-nearby={nearby}>
      <div className="photo">
        <button className="enlarge" type="button" aria-label={"Enlarge " + alt}
          aria-haspopup="dialog" onClick={() => {
            setZoomed(true);
            dialog.current?.showModal();
          }}>
          {tour && <span aria-hidden="true" className="tour-record"><span /></span>}
          {device === "iphone" && <span className="handset rear" aria-hidden="true">
            <img alt="" src="/previews/phoneAlbum.webp" width="384" height="835" loading="lazy" />
          </span>}
          <span ref={stage} className={device === "iphone" ? "handset front" : device === "ipad" ? "tablet" : "desktop"}
            aria-busy={shown !== selection}>
            {views.map(([label, id], index) => {
              if (index === failed) return null;
              if (index !== 0 && !warm && index !== selection && index !== shown) return null;
              return (
                <span className="screen-layer" key={id} data-view={index} aria-hidden={index !== shown}>
                  {id === "gallery" ? <MacGallery priority={tour} /> :
                    <img src={"/previews/" + id + ".webp"} width={width} height={height}
                      loading={index === 0 && !nearby ? "lazy" : "eager"}
                      fetchPriority={index === selection ? "auto" : "low"}
                      decoding="async" alt={"SonoKeep on " + name + ": " + label} />}
                </span>
              );
            })}
          </span>
          <span className="zoom-in" aria-hidden="true">+</span>
        </button>
        <dialog className="zoom" ref={dialog} aria-label={alt}
          onClose={() => setZoomed(false)} onClick={() => dialog.current?.close()}>
          <button type="button" aria-label="Close screenshot">×</button>
          {zoomed && <ZoomImage file={file} alt={alt} />}
        </dialog>
      </div>
      <div className="device-copy">
        {tour ? (
          <div className="tour-intro">
            <h1 id="features-h1">Inside <em>SonoKeep.</em></h1>
            <p>Start with a folder of music on your Mac. It becomes a library you can search, tidy up and play, without moving a file.</p>
          </div>
        ) : <>
        <p className="platform-name">{name}{device !== "mac" && <span>{device === "iphone" ? "iOS" : "iPadOS"} 17+{say(` · ${LAUNCH}`, "")}</span>}</p>
        {device === "iphone" && <h2 id="iphone-title">In your <em>pocket.</em></h2>}
        {device === "ipad" && <h2 id="ipad-title">Room for <em>lyrics.</em></h2>}
        {device === "mac" && <h2 id="mac-title">Your whole <em>collection.</em></h2>}
        </>}
        <div className="view-list" role="group" aria-label={name + " screenshots"}>
          {views.map(([label, id], index) => (
            <button key={label} id={tour ? "tab-" + id : undefined} type="button" aria-pressed={index === selection}
              onClick={() => { setFailed(null); select(index); }}>
              {tour ? <>
                <span className="tour-title"><span aria-hidden="true">0{index + 1}</span>{tourLinks[index][0]}</span>
                <span className="tour-small">{label}</span>
              </> : label}
            </button>
          ))}
        </div>
        <p className="shot-caption" aria-live="polite">{failed !== null ? "Couldn’t load that screen. Try again." : description}
          {tour && <a href={"#" + tourLinks[shown][1]}>{tourLinks[shown][2]} ↓</a>}
        </p>
      </div>
    </div>
  );
}

// Keep a cached preview behind the full image, even if the latter fails.
function ZoomImage({ file, alt }: { file: string; alt: string }) {
  const theme = useThemeDarkMedia() === "all" ? "dark" : "light";
  const preview = file === "gallery" ? "/previews/mac-" + theme : "/previews/" + file;
  const original = file === "gallery" ? "/assets/screenshot-" + theme : "/screens/" + file;
  const [loaded, setLoaded] = useState("");
  return (
    <div className="zoom-frame" style={{ backgroundImage: "url(" + preview + ".webp)" }}>
      <img src={original + ".webp"} alt={alt} onLoad={() => setLoaded(original)}
        style={{ opacity: loaded === original ? 1 : 0 }} />
    </div>
  );
}
