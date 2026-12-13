"use client";

import { preload } from "react-dom";
import { LaunchFilm } from "./LaunchFilm";
import { useEffect, useRef, useState } from "react";
import waveforms from "@/data/waveforms.json";

const tracks = [
  { title: "Solstice", artist: "Alder Vale", id: "solstice", duration: 72 },
  { title: "Undertow", artist: "Mira Sound", id: "undertow", duration: 200 / 3 },
  { title: "Offset", artist: "Linear West", id: "offset", duration: 60 },
] as const;

function clock(seconds: number) {
  return `${Math.floor(seconds / 60)}:${String(Math.floor(seconds % 60)).padStart(2, "0")}`;
}

function SkipIcon() {
  return (
    <svg width="21" height="21" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">
      <path d="M5 5.8a1 1 0 0 1 1.56-.83l9.5 6.2a1 1 0 0 1 0 1.66l-9.5 6.2A1 1 0 0 1 5 18.2z" />
      <rect x="17" y="4.7" width="2.4" height="14.6" rx="1.2" />
    </svg>
  );
}

export function HeroStage() {
  preload("/previews/dunes.webp", { as: "image", fetchPriority: "high" });
  const audio = useRef<HTMLAudioElement>(null);
  const picker = useRef<HTMLInputElement>(null);
  const [local, setLocal] = useState<{ url: string; title: string; duration: number }>();
  const [index, setIndex] = useState(0);
  const [playing, setPlaying] = useState(false);
  const [position, setPosition] = useState(0);
  const [volume, setVolume] = useState(0.75);
  const [muted, setMuted] = useState(false);
  const [error, setError] = useState(false);
  const track = tracks[index];
  const bars = waveforms[track.id];
  const duration = local?.duration ?? track.duration;
  const progress = duration ? Math.min(position / duration, 1) : 0;
  const cover = local ? "/assets/sonokeep-icon-128.png" : "/previews/" + track.id + ".webp";

  useEffect(() => {
    const url = local?.url;
    return () => { if (url) URL.revokeObjectURL(url); };
  }, [local?.url]);

  function play(src: string, start: number) {
    const player = audio.current!;
    if (player.getAttribute("src") !== src || error) player.src = src;
    if (player.currentTime !== start) player.currentTime = start;
    player.volume = volume;
    setError(false);
    player.play().catch((reason) => {
      if (reason.name !== "AbortError") setError(true);
    });
  }

  function openFile(file: File) {
    const url = URL.createObjectURL(file);
    setLocal({ url, duration: 0, title: file.name });
    setPosition(0);
    play(url, 0);
  }

  function chooseTrack(selected: number, start: boolean) {
    setLocal(undefined);
    setIndex(selected);
    setPosition(0);
    setError(false);
    if (start) play("/records/" + tracks[selected].id + ".mp3", 0);
    else {
      audio.current!.removeAttribute("src");
      audio.current!.load();
    }
  }

  function skip(direction: number) {
    const selected = local ? (direction === 1 ? 0 : tracks.length - 1) : (index + direction + tracks.length) % tracks.length;
    chooseTrack(selected, playing);
  }

  function togglePlayback() {
    if (playing) audio.current!.pause();
    else play(local?.url ?? "/records/" + track.id + ".mp3", position >= duration ? 0 : position);
  }

  return (
    <>
      <section className="hero" aria-labelledby="hero-title">
        <div className="wrap hero-layout">
          <div className="intro">
            <h1 id="hero-title">Your music.<br /><em>Yours to keep<span>.</span></em></h1>
            <p>A free, open-source player for the music you own across Mac, iPhone, and iPad, with direct local Wi-Fi sync and zero cloud accounts.</p>
            <div className="hero-actions">
              <a className="btn listen-button" href="#listen" onClick={() => {
                if (!playing) togglePlayback();
              }}>
                <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true"><path fill="currentColor" d="M3 2a1 1 0 0 1 1.54-.85l9.5 6a1 1 0 0 1 0 1.7l-9.5 6A1 1 0 0 1 3 14Z"/></svg>
                {playing ? "Now playing" : "Play a track"}
              </a>
              <a className="browse-link" href="#mac">Explore the apps <span aria-hidden="true">↓</span></a>
            </div>
          </div>
          <LaunchFilm onOpen={() => audio.current?.pause()} />
        </div>
      </section>
      <section id="listen" className="listening-room" aria-labelledby="listen-title" data-track={track.id} data-playing={playing && !local}>
        <div className="wrap room-layout">
          <div className="rack" role="group" aria-label="Play a sample record">
            {tracks.map((item, i) => {
              const slot = (i - index + tracks.length) % tracks.length;
              const active = !local && slot === 0;
              return (
                <button type="button" key={item.id} className="record" data-slot={slot}
                  aria-label={(active && playing ? "Pause " : "Play ") + item.title + " by " + item.artist}
                  onClick={() => active ? togglePlayback() : chooseTrack(i, true)}>
                  {slot === 0 && <span className="vinyl" aria-hidden="true"><span className="label-print" data-catalog={"SK / 00" + (i + 1)} /></span>}
                  <img className="jacket" width="480" height="480" loading="lazy" src={"/previews/" + item.id + ".webp"} alt="" />
                </button>
              );
            })}
          </div>
          <div className="console">
            <h2 id="listen-title">Give it <em>a spin.</em></h2>
            <div className="deck" role="group" aria-label="Browser music player">
              <audio
                ref={audio}
                onLoadedMetadata={({ currentTarget }) => {
                  const { src, duration } = currentTarget;
                  if (Number.isFinite(duration)) setLocal(item => item?.url === src ? { ...item, duration } : item);
                }}
                muted={muted}
                onPlay={() => setPlaying(true)}
                onPause={() => setPlaying(false)}
                onTimeUpdate={({ currentTarget }) => setPosition(currentTarget.currentTime)}
                onEnded={() => { setPlaying(false); setPosition(0); }}
                onError={() => {
                  setPlaying(false);
                  setError(true);
                }}
              />
              <div className="now-playing" aria-live="polite">
                <img width="48" height="48" src={cover} alt="" />
                <div><strong>{local?.title ?? track.title}</strong><span>{error ? "Try another track" : local ? "On this device" : track.artist}</span></div>
              </div>
              <div className="transport">
                <button type="button" aria-label="Previous track" onClick={() => skip(-1)}><SkipIcon /></button>
                <button type="button" className="play" aria-label={playing ? "Pause" : "Play"} onClick={togglePlayback}>
                  <svg width="22" height="22" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">
                    {playing ? <path d="M6 5h4v14H6zm8 0h4v14h-4z" /> : <path d="M7 4.9a1 1 0 0 1 1.53-.85l11.2 7.1a1 1 0 0 1 0 1.7l-11.2 7.1A1 1 0 0 1 7 19.1z" />}
                  </svg>
                </button>
                <button type="button" aria-label="Next track" onClick={() => skip(1)}><SkipIcon /></button>
              </div>
              <div className="timeline">
                <span>{clock(position)}</span>
                <div className="waveform">
                  {local ? <progress max={1} value={progress} aria-hidden="true" /> : <svg aria-hidden="true" viewBox={`0 0 ${bars.length * 4} 44`} preserveAspectRatio="none">
                    <defs>
                      <linearGradient id="progress">
                        <stop offset={progress} stopColor="var(--label)" />
                        <stop offset={progress} stopColor="currentColor" />
                      </linearGradient>
                    </defs>
                    <path d={bars.map((height, bar) => `M${bar * 4 + 2} ${22 - height / 2}v${height}`).join("")}
                      stroke="url(#progress)" strokeWidth="2.4" strokeLinecap="round" />
                  </svg>}
                  <input type="range" min="0" max={duration} disabled={!duration} step="0.1" value={position} aria-label="Seek" aria-valuetext={clock(position)}
                    onChange={({ target }) => {
                      const seconds = target.valueAsNumber;
                      setPosition(seconds);
                      if (audio.current!.hasAttribute("src")) audio.current!.currentTime = seconds;
                    }} />
                </div>
                <span>{clock(duration)}</span>
              </div>
              <div className="volume">
                <button type="button" aria-label={muted || !volume ? "Unmute" : "Mute"} onClick={() => {
                  if (!volume) {
                    audio.current!.volume = 0.75;
                    setVolume(0.75);
                    setMuted(false);
                  } else setMuted(!muted);
                }}>
                  <svg width="21" height="21" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
                    <path d="M3 9h4l5-4v14l-5-4H3z" />
                    <path d={muted || !volume ? "m16 10 5 5m0-5-5 5" : "M15.6 9a4.5 4.5 0 0 1 0 6m3-9a8.5 8.5 0 0 1 0 12"} />
                  </svg>
                </button>
                <input type="range" min="0" max="100" value={muted ? 0 : Math.round(volume * 100)} aria-label="Volume" onChange={({ target }) => {
                  audio.current!.volume = target.valueAsNumber / 100;
                  setVolume(audio.current!.volume);
                  setMuted(false);
                }} />
              </div>
            </div>
            <div className="file-row">
              <input ref={picker} type="file" hidden accept="audio/*,.flac,.m4a,.wav,.mp3" aria-label="Choose a local track"
                onChange={event => {
                  const file = event.target.files?.[0];
                  if (file) openFile(file);
                  event.target.value = "";
                }} />
              <button className="file-button" type="button" onClick={() => picker.current?.click()}>
                <svg width="18" height="18" viewBox="0 0 20 20" fill="none" stroke="currentColor" strokeWidth="1.5" aria-hidden="true">
                  <path d="M2 5a1 1 0 0 1 1-1h4l2 2h8a1 1 0 0 1 1 1v9H2Z" strokeLinejoin="round"/>
                  <path d="M10 8.5v5M7.5 11h5"/>
                </svg>
                Play your own file
              </button>
              <p className="deck-note" role="status">
                {error ? "Your browser couldn’t play that file. Try an MP3." :
                  local ? "Playing locally. Use the arrows for samples." : "Your file stays on this device."}
              </p>
            </div>
          </div>
        </div>
      </section>
    </>
  );
}
