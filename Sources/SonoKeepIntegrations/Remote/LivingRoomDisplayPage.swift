import Foundation

/// Self-contained, offline, read-only Living-Room Web Display page for SonoKeep.
///
/// Serves zero external fonts, scripts, stylesheets, or network references.
/// All live metadata is retrieved from `/display/state` and rendered strictly via `.textContent`
/// (never `.innerHTML`) to eliminate DOM XSS vectors.
public enum LivingRoomDisplayPage {
    /// Escapes HTML metacharacters so untrusted track metadata or lyrics can never inject markup.
    public static func escapeHTML(_ raw: String) -> String {
        var result = ""
        result.reserveCapacity(raw.count)
        for ch in raw {
            switch ch {
            case "&": result.append("&amp;")
            case "<": result.append("&lt;")
            case ">": result.append("&gt;")
            case "\"": result.append("&quot;")
            case "'": result.append("&#39;")
            default: result.append(ch)
            }
        }
        return result
    }

    private static func scriptText(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "<", with: "\\x3C")
    }

    /// Returns static UTF-8 HTML for the Living-Room Display without any interpolated user data.
    public static func renderStaticHTML() -> String {
        staticHTML
    }

    public static func renderStaticHTMLData() -> Data {
        Data(staticHTML.utf8)
    }

    // Zero external URLs (not even SVG xmlns) so offline LAN displays never touch the internet.
    private static let staticHTML = """
    <!DOCTYPE html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0, viewport-fit=cover">
    <title>SonoKeep · Living-Room Display</title>
    <style>
    :root {
      --canvas: #0B0C0E;
      --surface: #111317;
      --ink: #F2F0EB;
      --ink-secondary: rgba(242, 240, 235, 0.62);
      --ink-muted: rgba(242, 240, 235, 0.34);
      --hairline: rgba(242, 240, 235, 0.11);
      --hairline-strong: rgba(242, 240, 235, 0.22);
      --accent: #D4A857;
      --art-filter: none;
      --serif: ui-serif, "New York", "Iowan Old Style", Georgia, serif;
      --sans: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", Arial, sans-serif;
      --mono: ui-monospace, "SF Mono", Menlo, Monaco, Consolas, monospace;
    }

    body.mode-night {
      --canvas: #050506;
      --surface: #090A0C;
      --ink: #B5B1A8;
      --ink-secondary: rgba(181, 177, 168, 0.56);
      --ink-muted: rgba(181, 177, 168, 0.26);
      --hairline: rgba(181, 177, 168, 0.08);
      --hairline-strong: rgba(181, 177, 168, 0.16);
      --accent: #9C7A3C;
      --art-filter: brightness(0.70) contrast(0.96);
    }

    *, *::before, *::after {
      box-sizing: border-box;
      margin: 0;
      padding: 0;
    }

    html, body {
      width: 100%;
      height: 100%;
      background-color: var(--canvas);
      color: var(--ink);
      font-family: var(--sans);
      -webkit-font-smoothing: antialiased;
      -moz-osx-font-smoothing: grayscale;
      overflow: hidden;
      transition: background-color 280ms ease, color 280ms ease;
    }

    .display-shell {
      display: grid;
      grid-template-rows: auto 1fr auto;
      width: 100vw;
      height: 100vh;
      max-width: 1920px;
      margin: 0 auto;
      padding: clamp(18px, 2.4vh, 32px) clamp(24px, 3.6vw, 56px) clamp(16px, 2vh, 26px);
      gap: clamp(14px, 2vh, 26px);
    }

    /* Top Gallery Bar */
    .topbar {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 16px;
      padding-bottom: clamp(10px, 1.3vh, 16px);
      border-bottom: 1px solid var(--hairline);
    }

    .brand-cluster {
      display: flex;
      align-items: center;
      gap: 12px;
      min-width: 0;
    }

    .status-dot {
      width: 7px;
      height: 7px;
      border-radius: 50%;
      background: var(--ink-muted);
      flex: 0 0 auto;
      transition: background-color 220ms ease, box-shadow 220ms ease;
    }

    .status-dot.playing {
      background: var(--accent);
      box-shadow: 0 0 0 3px rgba(212, 168, 87, 0.16);
    }

    .brand-wordmark {
      font-family: var(--mono);
      font-size: 11px;
      letter-spacing: 0.22em;
      text-transform: uppercase;
      color: var(--ink-secondary);
      white-space: nowrap;
    }

    .host-sep {
      color: var(--ink-muted);
      font-size: 11px;
    }

    .host-label {
      font-size: 12px;
      color: var(--ink-secondary);
      white-space: nowrap;
      overflow: hidden;
      text-overflow: ellipsis;
    }

    .mode-controls {
      display: flex;
      align-items: center;
      gap: 8px;
      flex: 0 0 auto;
    }

    .conn-badge {
      font-family: var(--mono);
      font-size: 10px;
      letter-spacing: 0.08em;
      text-transform: uppercase;
      color: var(--accent);
      margin-right: 6px;
      display: none;
    }

    .conn-badge.visible {
      display: inline-block;
    }

    .mode-btn {
      appearance: none;
      background: transparent;
      border: 1px solid var(--hairline);
      color: var(--ink-secondary);
      border-radius: 4px;
      padding: 4px 10px;
      font-family: var(--mono);
      font-size: 11px;
      letter-spacing: 0.06em;
      cursor: pointer;
      display: inline-flex;
      align-items: center;
      gap: 6px;
      transition: border-color 160ms ease, color 160ms ease, background-color 160ms ease;
    }

    .mode-btn:hover {
      border-color: var(--hairline-strong);
      color: var(--ink);
    }

    .mode-btn[aria-pressed="true"] {
      border-color: var(--accent);
      color: var(--ink);
      background: rgba(212, 168, 87, 0.09);
    }

    .mode-key {
      color: var(--ink-muted);
      font-size: 10px;
    }

    .mode-btn[aria-pressed="true"] .mode-key {
      color: var(--accent);
    }

    /* Main Stage */
    .stage {
      min-height: 0;
      display: grid;
      grid-template-columns: minmax(280px, 42%) minmax(320px, 58%);
      align-items: center;
      gap: clamp(28px, 4.4vw, 72px);
    }

    /* Centered Gallery Collapse (when instrumental OR Gallery mode active) */
    body.no-lyrics .stage,
    body.mode-gallery .stage {
      grid-template-columns: minmax(280px, min(52vh, 38vw)) minmax(280px, 48%);
      justify-content: center;
      gap: clamp(32px, 5vw, 80px);
    }

    body.no-lyrics .lyrics-pane,
    body.mode-gallery .lyrics-pane {
      display: none;
    }

    body.no-lyrics .identity-col,
    body.mode-gallery .identity-col {
      display: contents;
    }

    body.no-lyrics .artwork-wrap,
    body.mode-gallery .artwork-wrap {
      width: 100%;
      max-width: min(56vh, 40vw);
      justify-self: end;
    }

    body.no-lyrics .meta-block,
    body.mode-gallery .meta-block {
      align-self: center;
      max-width: 620px;
    }

    body.no-lyrics .track-title,
    body.mode-gallery .track-title {
      font-size: clamp(2rem, 3.6vw, 3.35rem);
    }

    /* Libretto Focus Mode */
    body.mode-libretto .stage {
      grid-template-columns: minmax(220px, 28%) 1fr;
      gap: clamp(24px, 3.8vw, 56px);
    }

    body.mode-libretto .artwork-wrap {
      max-width: min(30vh, 22vw);
    }

    body.mode-libretto .track-title {
      font-size: clamp(1.35rem, 2vw, 1.95rem);
    }

    body.mode-libretto .lyric-line {
      font-size: clamp(1.45rem, 2.45vw, 2.35rem);
    }

    .identity-col {
      min-width: 0;
      display: flex;
      flex-direction: column;
      gap: clamp(16px, 2.4vh, 28px);
    }

    .artwork-wrap {
      position: relative;
      width: 100%;
      max-width: min(46vh, 34vw);
      aspect-ratio: 1 / 1;
      background: var(--surface);
      border: 1px solid var(--hairline);
      border-radius: 3px;
      overflow: hidden;
      box-shadow: 0 24px 60px rgba(0, 0, 0, 0.55);
    }

    .artwork-img {
      width: 100%;
      height: 100%;
      object-fit: cover;
      display: none;
      filter: var(--art-filter);
      transition: filter 280ms ease;
    }

    .artwork-img.loaded {
      display: block;
    }

    .artwork-fallback {
      position: absolute;
      inset: 0;
      display: flex;
      flex-direction: column;
      align-items: center;
      justify-content: center;
      gap: 12px;
      color: var(--ink-muted);
      background: radial-gradient(circle at 50% 45%, rgba(242, 240, 235, 0.04), transparent 68%);
    }

    .artwork-fallback.hidden {
      display: none;
    }

    .vinyl-svg {
      width: 44%;
      height: 44%;
      stroke: currentColor;
      fill: none;
    }

    .meta-block {
      min-width: 0;
      display: flex;
      flex-direction: column;
      gap: 8px;
    }

    .eyebrow-badge {
      font-family: var(--mono);
      font-size: 11px;
      letter-spacing: 0.14em;
      text-transform: uppercase;
      color: var(--accent);
      min-height: 15px;
    }

    .track-title {
      font-family: var(--serif);
      font-weight: 500;
      font-size: clamp(1.65rem, 2.7vw, 2.65rem);
      line-height: 1.12;
      letter-spacing: -0.015em;
      color: var(--ink);
      display: -webkit-box;
      -webkit-line-clamp: 2;
      -webkit-box-orient: vertical;
      overflow: hidden;
    }

    .track-artist {
      font-size: clamp(1.02rem, 1.45vw, 1.38rem);
      font-weight: 400;
      color: var(--ink-secondary);
      white-space: nowrap;
      overflow: hidden;
      text-overflow: ellipsis;
    }

    .track-album {
      font-size: clamp(0.88rem, 1.1vw, 1.05rem);
      color: var(--ink-muted);
      white-space: nowrap;
      overflow: hidden;
      text-overflow: ellipsis;
    }

    /* Synchronized Lyrics Rail */
    .lyrics-pane {
      position: relative;
      height: 100%;
      min-height: 0;
      display: flex;
      flex-direction: column;
      justify-content: center;
      border-left: 1px solid var(--hairline);
      padding-left: clamp(22px, 3vw, 44px);
      overflow: hidden;
    }

    .lyrics-rail {
      height: 100%;
      max-height: 68vh;
      overflow-y: auto;
      scrollbar-width: none;
      -ms-overflow-style: none;
      padding: 22vh 0 28vh;
      mask-image: linear-gradient(to bottom, transparent 0%, black 16%, black 84%, transparent 100%);
      -webkit-mask-image: linear-gradient(to bottom, transparent 0%, black 16%, black 84%, transparent 100%);
    }

    .lyrics-rail::-webkit-scrollbar {
      display: none;
    }

    .lyrics-rail.plain-mode {
      padding: 28px 0 40px;
      mask-image: linear-gradient(to bottom, transparent 0%, black 6%, black 90%, transparent 100%);
      -webkit-mask-image: linear-gradient(to bottom, transparent 0%, black 6%, black 90%, transparent 100%);
    }

    .lyric-line {
      font-family: var(--serif);
      font-size: clamp(1.22rem, 1.85vw, 1.78rem);
      line-height: 1.46;
      color: var(--ink-muted);
      padding: 7px 0 7px 14px;
      border-left: 2px solid transparent;
      transition: color 240ms ease, border-color 240ms ease, opacity 240ms ease, transform 240ms ease;
    }

    .lyric-line.past {
      color: rgba(242, 240, 235, 0.28);
    }

    body.mode-night .lyric-line.past {
      color: rgba(181, 177, 168, 0.22);
    }

    .lyric-line.active {
      color: var(--ink);
      border-left-color: var(--accent);
    }

    .lyrics-rail.plain-mode .lyric-line {
      font-size: clamp(1.08rem, 1.45vw, 1.38rem);
      line-height: 1.65;
      color: var(--ink-secondary);
      padding: 3px 0;
      border-left: none;
    }

    /* Bottom Technical Strip */
    .footer-strip {
      display: flex;
      flex-direction: column;
      gap: clamp(10px, 1.4vh, 16px);
    }

    .progress-track {
      position: relative;
      width: 100%;
      height: 2px;
      background: var(--hairline);
      overflow: hidden;
    }

    .progress-fill {
      height: 100%;
      width: 0%;
      background: var(--ink);
      transition: width 90ms linear;
    }

    .tech-grid {
      display: grid;
      grid-template-columns: auto minmax(180px, 1.7fr) repeat(3, auto) minmax(160px, 1.2fr);
      align-items: center;
      gap: clamp(14px, 2.2vw, 32px);
    }

    .tech-cell {
      min-width: 0;
      display: flex;
      flex-direction: column;
      gap: 3px;
    }

    .tech-label {
      font-family: var(--mono);
      font-size: 9.5px;
      letter-spacing: 0.14em;
      text-transform: uppercase;
      color: var(--ink-muted);
    }

    .tech-val {
      font-family: var(--mono);
      font-variant-numeric: tabular-nums;
      font-size: 12.5px;
      color: var(--ink-secondary);
      white-space: nowrap;
      overflow: hidden;
      text-overflow: ellipsis;
    }

    .tech-val.strong {
      color: var(--ink);
    }

    @media (max-width: 960px) {
      html, body {
        overflow: auto;
      }
      .display-shell {
        height: auto;
        min-height: 100vh;
      }
      .stage,
      body.no-lyrics .stage,
      body.mode-gallery .stage,
      body.mode-libretto .stage {
        grid-template-columns: 1fr;
        gap: 22px;
      }
      .artwork-wrap,
      body.no-lyrics .artwork-wrap,
      body.mode-gallery .artwork-wrap,
      body.mode-libretto .artwork-wrap {
        max-width: min(72vw, 360px);
        justify-self: start;
      }
      .lyrics-pane {
        border-left: none;
        border-top: 1px solid var(--hairline);
        padding-left: 0;
        padding-top: 16px;
        max-height: 46vh;
      }
      .tech-grid {
        grid-template-columns: repeat(2, minmax(0, 1fr));
        gap: 12px 18px;
      }
    }
    </style>
    </head>
    <body class="no-lyrics">
      <div class="display-shell">
        <header class="topbar">
          <div class="brand-cluster">
            <span id="statusDot" class="status-dot" aria-hidden="true"></span>
            <span class="brand-wordmark">SonoKeep</span>
            <span class="host-sep" aria-hidden="true">/</span>
            <span id="hostName" class="host-label">\(escapeHTML(String(localized: "Living-Room Display")))</span>
          </div>
          <div class="mode-controls" role="group" aria-label="\(escapeHTML(String(localized: "Display mode")))">
            <span id="connBadge" class="conn-badge">\(escapeHTML(String(localized: "Reconnecting")))</span>
            <button id="btnGallery" class="mode-btn" type="button" aria-pressed="false" title="\(escapeHTML(String(localized: "Gallery view (G)")))">
              <span class="mode-key">G</span><span>\(escapeHTML(String(localized: "Gallery")))</span>
            </button>
            <button id="btnLibretto" class="mode-btn" type="button" aria-pressed="false" title="\(escapeHTML(String(localized: "Libretto focus (L)")))">
              <span class="mode-key">L</span><span>\(escapeHTML(String(localized: "Libretto")))</span>
            </button>
            <button id="btnNight" class="mode-btn" type="button" aria-pressed="false" title="\(escapeHTML(String(localized: "Dim night mode (N)")))">
              <span class="mode-key">N</span><span>\(escapeHTML(String(localized: "Night")))</span>
            </button>
          </div>
        </header>

        <main class="stage">
          <section class="identity-col" aria-label="\(escapeHTML(String(localized: "Now Playing")))">
            <div class="artwork-wrap">
              <img id="artworkImg" class="artwork-img" alt="\(escapeHTML(String(localized: "Album artwork")))">
              <div id="artworkFallback" class="artwork-fallback" aria-hidden="true">
                <svg class="vinyl-svg" viewBox="0 0 120 120">
                  <circle cx="60" cy="60" r="46" stroke-width="1.4"/>
                  <circle cx="60" cy="60" r="32" stroke-width="0.9" stroke-opacity="0.55"/>
                  <circle cx="60" cy="60" r="18" stroke-width="1.1"/>
                  <circle cx="60" cy="60" r="4" stroke-width="1.4"/>
                </svg>
              </div>
            </div>
            <div class="meta-block">
              <div id="formatBadge" class="eyebrow-badge"></div>
              <h1 id="trackTitle" class="track-title">\(escapeHTML(String(localized: "Not Playing")))</h1>
              <div id="trackArtist" class="track-artist"></div>
              <div id="trackAlbum" class="track-album"></div>
            </div>
          </section>

          <section class="lyrics-pane" aria-label="\(escapeHTML(String(localized: "Synchronized lyrics")))">
            <div id="lyricsRail" class="lyrics-rail"></div>
          </section>
        </main>

        <footer class="footer-strip" aria-label="\(escapeHTML(String(localized: "Technical telemetry")))">
          <div class="progress-track" aria-hidden="true">
            <div id="progressFill" class="progress-fill"></div>
          </div>
          <div class="tech-grid">
            <div class="tech-cell">
              <span class="tech-label">\(escapeHTML(String(localized: "Time")))</span>
              <span id="timeVal" class="tech-val strong">00:00 / -00:00</span>
            </div>
            <div class="tech-cell">
              <span class="tech-label">\(escapeHTML(String(localized: "Signal Path")))</span>
              <span id="signalPathVal" class="tech-val">—</span>
            </div>
            <div class="tech-cell">
              <span class="tech-label">LUFS-S</span>
              <span id="lufsVal" class="tech-val">—</span>
            </div>
            <div class="tech-cell">
              <span class="tech-label">\(escapeHTML(String(localized: "Phase Φ")))</span>
              <span id="phaseVal" class="tech-val">—</span>
            </div>
            <div class="tech-cell">
              <span class="tech-label">\(escapeHTML(String(localized: "Dynamic")))</span>
              <span id="drVal" class="tech-val">—</span>
            </div>
            <div class="tech-cell">
              <span class="tech-label">\(escapeHTML(String(localized: "Up Next")))</span>
              <span id="upNextVal" class="tech-val">—</span>
            </div>
          </div>
        </footer>
      </div>

      <script>
      (() => {
        const el = {
          statusDot: document.getElementById('statusDot'),
          hostName: document.getElementById('hostName'),
          connBadge: document.getElementById('connBadge'),
          artworkImg: document.getElementById('artworkImg'),
          artworkFallback: document.getElementById('artworkFallback'),
          formatBadge: document.getElementById('formatBadge'),
          trackTitle: document.getElementById('trackTitle'),
          trackArtist: document.getElementById('trackArtist'),
          trackAlbum: document.getElementById('trackAlbum'),
          lyricsRail: document.getElementById('lyricsRail'),
          progressFill: document.getElementById('progressFill'),
          timeVal: document.getElementById('timeVal'),
          signalPathVal: document.getElementById('signalPathVal'),
          lufsVal: document.getElementById('lufsVal'),
          phaseVal: document.getElementById('phaseVal'),
          drVal: document.getElementById('drVal'),
          upNextVal: document.getElementById('upNextVal'),
          btnGallery: document.getElementById('btnGallery'),
          btnLibretto: document.getElementById('btnLibretto'),
          btnNight: document.getElementById('btnNight')
        };

        let snapState = {
          isPlaying: false,
          elapsedSeconds: 0,
          durationSeconds: 0,
          receivedAtMs: performance.now()
        };
        let lastArtworkKey = '';
        let artworkFailures = 0;
        let artworkRetryAt = Infinity;
        let lastLyricsKey = '';
        let parsedLRC = [];
        let isPlainLyrics = false;
        let lastActiveLyricIdx = -1;
        let lyricNodes = [];

        function formatMMSS(sec) {
          const safe = Math.max(0, Math.floor(Number.isFinite(sec) ? sec : 0));
          const m = Math.floor(safe / 60);
          const s = safe % 60;
          return String(m).padStart(2, '0') + ':' + String(s).padStart(2, '0');
        }

        function parseLRC(lrcText) {
          if (!lrcText || !lrcText.trim()) return [];
          const lines = lrcText.split(/\\r?\\n/);
          let offsetSec = 0;
          const entries = [];
          const tsRegex = /\\[(\\d{1,3}):(\\d{2})(?:[.:](\\d{1,3}))?\\]/g;
          const offsetRegex = /^\\[offset:\\s*([+-]?\\d+)\\s*\\]$/i;
          const wordTagRegex = /<\\d{1,3}:\\d{2}(?:[.:]\\d{1,3})?>/g;

          for (const rawLine of lines) {
            const trimmed = rawLine.trim();
            if (!trimmed) continue;
            const offsetMatch = trimmed.match(offsetRegex);
            if (offsetMatch) {
              offsetSec = -(parseInt(offsetMatch[1], 10) || 0) / 1000;
            }
          }

          for (const rawLine of lines) {
            const trimmed = rawLine.trim();
            if (!trimmed) continue;
            if (offsetRegex.test(trimmed)) continue;
            tsRegex.lastIndex = 0;
            const timestamps = [];
            let match;
            while ((match = tsRegex.exec(trimmed)) !== null) {
              const mins = parseInt(match[1], 10) || 0;
              const secs = parseInt(match[2], 10) || 0;
              const fracRaw = match[3] || '';
              let frac = 0;
              if (fracRaw.length === 1) frac = parseInt(fracRaw, 10) / 10;
              else if (fracRaw.length === 2) frac = parseInt(fracRaw, 10) / 100;
              else if (fracRaw.length === 3) frac = parseInt(fracRaw, 10) / 1000;
              timestamps.push(mins * 60 + secs + frac);
            }
            if (timestamps.length === 0) continue;
            const text = trimmed.replace(tsRegex, '').replace(wordTagRegex, '').trim();
            if (!text) continue;
            for (const t of timestamps) {
              entries.push({ time: Math.max(0, t + offsetSec), text });
            }
          }
          entries.sort((a, b) => a.time - b.time);
          return entries;
        }

        function renderLyrics(syncedLRC, plainText) {
          const synced = parseLRC(syncedLRC || '');
          el.lyricsRail.textContent = '';
          lyricNodes = [];
          lastActiveLyricIdx = -1;

          if (synced.length > 0) {
            parsedLRC = synced;
            isPlainLyrics = false;
            el.lyricsRail.classList.remove('plain-mode');
            document.body.classList.remove('no-lyrics');
            for (const item of synced) {
              const div = document.createElement('div');
              div.className = 'lyric-line';
              div.textContent = item.text;
              el.lyricsRail.appendChild(div);
              lyricNodes.push(div);
            }
            return;
          }

          const plainLines = (plainText || '')
            .split(/\\r?\\n/)
            .map(s => s.trim())
            .filter(Boolean);

          if (plainLines.length > 0) {
            parsedLRC = [];
            isPlainLyrics = true;
            el.lyricsRail.classList.add('plain-mode');
            document.body.classList.remove('no-lyrics');
            for (const line of plainLines) {
              const div = document.createElement('div');
              div.className = 'lyric-line';
              div.textContent = line;
              el.lyricsRail.appendChild(div);
              lyricNodes.push(div);
            }
            return;
          }

          parsedLRC = [];
          isPlainLyrics = false;
          el.lyricsRail.classList.remove('plain-mode');
          document.body.classList.add('no-lyrics');
        }

        function updateArtwork(snap) {
          const hasTrack = Boolean(snap.trackID || snap.artworkHash);
          const key = hasTrack ? (snap.artworkHash || snap.trackID || '') : 'none';
          if (key !== lastArtworkKey) artworkFailures = 0;
          else if (Date.now() < artworkRetryAt) return;
          lastArtworkKey = key;
          artworkRetryAt = Infinity;

          if (!hasTrack) {
            el.artworkImg.classList.remove('loaded');
            el.artworkImg.removeAttribute('src');
            el.artworkFallback.classList.remove('hidden');
            return;
          }

          el.artworkImg.onload = () => {
            el.artworkImg.classList.add('loaded');
            el.artworkFallback.classList.add('hidden');
          };
          el.artworkImg.onerror = () => {
            el.artworkImg.classList.remove('loaded');
            el.artworkFallback.classList.remove('hidden');
            // The connection may have been gone for a moment. The song has a cover, so the page asks for it again: soon at first,
            // then ever more rarely, because a picture this screen cannot show would be loaded without end.
            if (snap.artworkHash) {
              artworkRetryAt = Date.now() + Math.min(60, 2 ** artworkFailures) * 1000;
              artworkFailures += 1;
            }
          };
          el.artworkImg.src = '/display/artwork?v=' + encodeURIComponent(key);
        }

        function applySnapshot(snap) {
          el.connBadge.classList.remove('visible');
          el.statusDot.classList.toggle('playing', Boolean(snap.isPlaying));
          el.hostName.textContent = snap.hostName && snap.hostName.trim() ? snap.hostName : '\(scriptText(String(localized: "Living-Room Display")))';

          el.formatBadge.textContent = snap.formatBadge || '';
          el.trackTitle.textContent = snap.title && snap.title.trim() ? snap.title : '\(scriptText(String(localized: "Not Playing")))';
          el.trackArtist.textContent = snap.artist || '';

          const albumParts = [];
          if (snap.album && snap.album.trim()) albumParts.push(snap.album.trim());
          if (typeof snap.year === 'number' && snap.year > 0) albumParts.push(String(snap.year));
          el.trackAlbum.textContent = albumParts.join(' · ');

          const spSummary = snap.signalPathSummary || snap.formatBadge || snap.signalPathBadge || '—';
          el.signalPathVal.textContent = spSummary || '—';

          if (typeof snap.shortTermLUFS === 'number' && Number.isFinite(snap.shortTermLUFS)) {
            el.lufsVal.textContent = snap.shortTermLUFS.toFixed(1) + ' LUFS';
          } else {
            el.lufsVal.textContent = '—';
          }

          if (typeof snap.phaseCorrelation === 'number' && Number.isFinite(snap.phaseCorrelation)) {
            const p = snap.phaseCorrelation;
            el.phaseVal.textContent = (p >= 0 ? '+' : '') + p.toFixed(2);
          } else {
            el.phaseVal.textContent = '—';
          }

          if (typeof snap.dynamicRangeDR === 'number' && Number.isFinite(snap.dynamicRangeDR) && snap.dynamicRangeDR > 0) {
            el.drVal.textContent = 'DR' + Math.round(snap.dynamicRangeDR);
          } else {
            el.drVal.textContent = '—';
          }

          if (snap.upNextTitle && snap.upNextTitle.trim()) {
            const nextArtist = snap.upNextArtist && snap.upNextArtist.trim() ? ' — ' + snap.upNextArtist.trim() : '';
            el.upNextVal.textContent = snap.upNextTitle.trim() + nextArtist;
          } else {
            el.upNextVal.textContent = '\(scriptText(String(localized: "End of Queue")))';
          }

          const lyricsKey = (snap.trackID || '') + '|' + (snap.lyricsSyncedLRC || '') + '|' + (snap.lyricsPlain || '');
          if (lyricsKey !== lastLyricsKey) {
            lastLyricsKey = lyricsKey;
            renderLyrics(snap.lyricsSyncedLRC, snap.lyricsPlain);
          }

          updateArtwork(snap);

          snapState = {
            isPlaying: Boolean(snap.isPlaying),
            elapsedSeconds: Number.isFinite(snap.elapsedSeconds) ? snap.elapsedSeconds : 0,
            durationSeconds: Number.isFinite(snap.durationSeconds) ? snap.durationSeconds : 0,
            receivedAtMs: performance.now()
          };
        }

        function tickPlaybackUI() {
          const delta = snapState.isPlaying ? Math.max(0, (performance.now() - snapState.receivedAtMs) / 1000) : 0;
          const dur = Math.max(0, snapState.durationSeconds);
          const cur = dur > 0 ? Math.min(dur, snapState.elapsedSeconds + delta) : (snapState.elapsedSeconds + delta);
          const rem = Math.max(0, dur - cur);

          el.timeVal.textContent = formatMMSS(cur) + ' / -' + formatMMSS(rem);
          const pct = dur > 0 ? Math.min(100, Math.max(0, (cur / dur) * 100)) : 0;
          el.progressFill.style.width = pct.toFixed(2) + '%';

          if (!isPlainLyrics && parsedLRC.length > 0 && lyricNodes.length === parsedLRC.length) {
            let activeIdx = -1;
            for (let i = 0; i < parsedLRC.length; i++) {
              if (parsedLRC[i].time <= cur + 0.12) {
                activeIdx = i;
              } else {
                break;
              }
            }
            if (activeIdx !== lastActiveLyricIdx) {
              lastActiveLyricIdx = activeIdx;
              for (let i = 0; i < lyricNodes.length; i++) {
                const node = lyricNodes[i];
                node.classList.toggle('active', i === activeIdx);
                node.classList.toggle('past', activeIdx >= 0 && i < activeIdx);
              }
              if (activeIdx >= 0 && lyricNodes[activeIdx]) {
                lyricNodes[activeIdx].scrollIntoView({ behavior: 'smooth', block: 'center' });
              }
            }
          }
          requestAnimationFrame(tickPlaybackUI);
        }

        function syncModeButtons() {
          el.btnGallery.setAttribute('aria-pressed', String(document.body.classList.contains('mode-gallery')));
          el.btnLibretto.setAttribute('aria-pressed', String(document.body.classList.contains('mode-libretto')));
          el.btnNight.setAttribute('aria-pressed', String(document.body.classList.contains('mode-night')));
        }

        function toggleGallery() {
          const next = !document.body.classList.contains('mode-gallery');
          document.body.classList.toggle('mode-gallery', next);
          if (next) document.body.classList.remove('mode-libretto');
          syncModeButtons();
        }

        function toggleLibretto() {
          const next = !document.body.classList.contains('mode-libretto');
          document.body.classList.toggle('mode-libretto', next);
          if (next) document.body.classList.remove('mode-gallery');
          syncModeButtons();
        }

        function toggleNight() {
          document.body.classList.toggle('mode-night');
          syncModeButtons();
        }

        el.btnGallery.addEventListener('click', toggleGallery);
        el.btnLibretto.addEventListener('click', toggleLibretto);
        el.btnNight.addEventListener('click', toggleNight);

        document.addEventListener('keydown', (ev) => {
          if (ev.metaKey || ev.ctrlKey || ev.altKey) return;
          const k = ev.key.toLowerCase();
          if (k === 'g') toggleGallery();
          else if (k === 'l') toggleLibretto();
          else if (k === 'n') toggleNight();
        });

        let authStopped = false;
        let pollTimerId = null;

        async function pollState() {
          if (authStopped) return;
          // After the Mac slept or changed its network, a request can hang for minutes and hold up all the next ones.
          const stopper = typeof AbortController === 'function' ? new AbortController() : null;
          const patience = setTimeout(() => { if (stopper) stopper.abort(); }, 8000);
          try {
            const resp = await fetch('/display/state', {
              method: 'GET',
              credentials: 'same-origin',
              cache: 'no-store',
              signal: stopper ? stopper.signal : undefined
            });
            if (resp.status === 401 || resp.status === 403) {
              authStopped = true;
              if (pollTimerId !== null) {
                clearTimeout(pollTimerId);
                pollTimerId = null;
              }
              el.connBadge.classList.add('visible');
              return;
            }
            if (!resp.ok) throw new Error('HTTP ' + resp.status);
            const snap = await resp.json();
            applySnapshot(snap);
          } catch (_) {
            el.connBadge.classList.add('visible');
          } finally {
            clearTimeout(patience);
            if (!authStopped) {
              pollTimerId = setTimeout(pollState, 1000);
            }
          }
        }

        requestAnimationFrame(tickPlaybackUI);
        pollState();
      })();
      </script>
    </body>
    </html>
    """
}
