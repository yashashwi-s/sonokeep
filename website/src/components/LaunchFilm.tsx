"use client";

import { useEffect, useRef, useState } from "react";

const chapters = [
  ["Intro", 0], ["Library", 6.7], ["Record Rack", 12.4], ["Sound Map", 15.05],
  ["Sync", 17.9], ["iPhone", 22.9], ["iPad", 27.85], ["Audio", 32.65],
] as const;

// Keep the high-bitrate version out of the initial page load.
function InlineFilm({ onWatch, expanded }: { onWatch: () => void; expanded: boolean }) {
  const ref = useRef<HTMLVideoElement>(null);
  const [playing, setPlaying] = useState(false);
  const [time, setTime] = useState(0);
  const [visible, setVisible] = useState(false);
  const [foreground, setForeground] = useState(true);
  const [automatic, setAutomatic] = useState(false);
  const [manual, setManual] = useState<boolean>();

  useEffect(() => {
    const motion = window.matchMedia("(prefers-reduced-motion: reduce)");
    const connection = (navigator as Navigator & { connection?: { saveData?: boolean } }).connection;
    const update = () => setAutomatic(!motion.matches && !connection?.saveData);
    update();
    motion.addEventListener("change", update);
    const player = ref.current!;
    const observer = new IntersectionObserver(([entry]) => {
      setVisible(entry.intersectionRatio >= 0.2);
    }, { threshold: 0.2 });
    observer.observe(player);
    const visibility = () => setForeground(!document.hidden);
    visibility();
    document.addEventListener("visibilitychange", visibility);
    return () => {
      observer.disconnect();
      document.removeEventListener("visibilitychange", visibility);
      motion.removeEventListener("change", update);
    };
  }, []);

  function start(at?: number) {
    const player = ref.current!;
    if (!player.hasAttribute("src") || player.error) {
      player.src = window.matchMedia("(max-width: 760px)").matches
        ? "/film/yours-640.mp4" : "/film/yours-1024.mp4";
    }
    if (at !== undefined) player.currentTime = at;
    void player.play().catch(error => {
      if (error.name !== "AbortError") setManual(false);
    });
  }

  useEffect(() => {
    if (visible && foreground && !expanded && (manual ?? automatic)) start();
    else ref.current?.pause();
  }, [visible, foreground, expanded, manual, automatic]);

  function toggle() {
    if (playing) {
      ref.current?.pause();
      setManual(false);
    } else {
      setManual(true);
      start();
    }
  }

  return (
    <div className="screening" role="group" aria-label="Yours, the SonoKeep launch film">
      <button className="film-screen" type="button" onClick={onWatch} aria-haspopup="dialog" aria-label="Open the full film">
        <video ref={ref} muted playsInline loop preload="none" poster="/film/yours-wide.webp" aria-hidden="true"
          onPlay={() => setPlaying(true)} onPause={() => setPlaying(false)}
          onTimeUpdate={e => setTime(e.currentTarget.currentTime)} />
      </button>
      <div className="film-controls">
        <button type="button" className="inline-play" onClick={toggle} aria-label={playing ? "Pause film" : "Play muted film"}>
          <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true" fill="currentColor">
            <path d={playing ? "M3 2h3.5v12H3zm6.5 0H13v12H9.5z" : "M3 1l11 7-11 7z"} />
          </svg>
        </button>
        <span className="film-time">0:{String(Math.floor(time)).padStart(2, "0")} / 0:46</span>
        <div className="film-cuts" role="group" aria-label="Jump to a scene">
          {chapters.map(([title, at], i) => {
            const length = (chapters[i + 1]?.[1] ?? 46.5) - at;
            return (
              <button type="button" key={title} aria-label={title} title={title} style={{ flexGrow: length }}
                onClick={() => { setManual(true); start(at); }}>
                <span style={{ transform: "scaleX(" + Math.min(1, Math.max(0, (time - at) / length)) + ")" }} />
              </button>
            );
          })}
        </div>
        <button className="film-play" type="button" aria-haspopup="dialog" onClick={onWatch}>
          <svg width="18" height="18" fill="none" stroke="currentColor" strokeWidth="1.65" strokeLinecap="round" strokeLinejoin="round" viewBox="0 0 24 24" aria-hidden="true">
            <path d="M3 9V3h6M15 3h6v6M21 15v6h-6M9 21H3v-6"/>
          </svg>
          Watch full film
        </button>
      </div>
    </div>
  );
}

export function LaunchFilm({ onOpen }: { onOpen?: () => void }) {
  const dialog = useRef<HTMLDialogElement>(null);
  const video = useRef<HTMLVideoElement>(null);
  const [expanded, setExpanded] = useState(false);
  const [current, setCurrent] = useState(0);

  function playAt(seconds: number) {
    const player = video.current!;
    if (!player.hasAttribute("src")) {
      const portrait = window.matchMedia("(max-width: 760px) and (orientation: portrait)").matches;
      player.classList.toggle("portrait", portrait);
      player.poster = portrait ? "/film/yours-tall.webp" : "/film/yours-wide.webp";
      player.src = portrait ? "/film/yours-portrait.mp4" : "/film/yours.mp4";
    }
    player.currentTime = seconds;
    // If autoplay is blocked the native controls remain available.
    void player.play().catch(() => {});
  }

  return (
    <>
      <InlineFilm expanded={expanded} onWatch={() => {
        onOpen?.();
        setExpanded(true);
        dialog.current?.showModal();
        playAt(0);
      }} />
      <dialog ref={dialog} className="film-dialog" aria-label="Yours, the SonoKeep launch film"
        onClose={() => { video.current?.pause(); setExpanded(false); }}
        onClick={e => { if (e.target === e.currentTarget) dialog.current?.close(); }}>
        <div className="cinema">
          <div className="film-head">
            <img src="/assets/sonokeep-icon-128.png" width="40" height="40" alt="" />
            <strong>SonoKeep</strong> <em>Yours</em>
            <button type="button" onClick={() => dialog.current?.close()} aria-label="Close film">×</button>
          </div>
          <video controls playsInline preload="none" ref={video}
            aria-label="SonoKeep for Mac, iPhone and iPad. Silent film with on-screen text."
            onTimeUpdate={e => {
              const time = e.currentTarget.currentTime;
              setCurrent(chapters.filter(([, start]) => start <= time).length - 1);
            }}>
            <track kind="captions" src="/film/yours.vtt" srcLang="en" label="English"/>
          </video>
          <div className="chapters" role="group" aria-label="Film chapters">
            {chapters.map(([title, time], index) => (
              <button key={title} type="button" aria-current={current === index ? "true" : undefined}
                onClick={() => playAt(time)}>
                <span>0:{String(Math.floor(time)).padStart(2, "0")}</span> {title}
              </button>
            ))}
          </div>
        </div>
      </dialog>
    </>
  );
}
