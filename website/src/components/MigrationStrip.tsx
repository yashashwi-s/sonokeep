export function MigrationStrip() {
  return (
    <section
      className="section"
      id="migration"
      aria-labelledby="migration-title"
    >
      <div className="wrap">
        <div className="editorial-row">
          <div className="editorial-lead">
            <h2 id="migration-title">
              Keep years of playlists and play history.
            </h2>
          </div>
          <div className="editorial-body">
            <p>
              Bring over playlists, ratings, play counts, skip counts, and Date
              Added.
            </p>
            <ul className="ledger">
              <li>
                <strong>Apple Music</strong>
                <span>
                  Incremental re-import keeps custom artwork untouched.
                </span>
              </li>
              <li>
                <strong>MusicBee</strong>
                <span>Direct library migration to Mac.</span>
              </li>
              <li>
                <strong>foobar2000</strong>
                <span>
                  Imports <span className="mono">.fpl</span> playlists and{" "}
                  <span className="mono">foo_playcount</span>.
                </span>
              </li>
              <li>
                <strong>Swinsian 3</strong>
                <span>
                  Carries over playlists, ratings, counts, and Date Added.
                </span>
              </li>
            </ul>
          </div>
        </div>

        <div className="editorial-row">
          <div className="editorial-lead">
            <h2>Your folders stay untouched until you ask.</h2>
          </div>
          <div className="editorial-body">
            <p>
              Folders open read-only by default. Opt into Safe Tag Writing for{" "}
              <span className="mono">.sktagbak</span> rollback snapshots, or New
              Music Inbox with one-step undo.
            </p>
            <ul className="ledger">
              <li>
                <strong>FFT spectrogram</strong>
                <span>
                  Inspect any track to catch upsamples and lossy transcodes.
                </span>
              </li>
              <li>
                <strong>Duplicate matrix</strong>
                <span>Verified lossless always outranks upsamples.</span>
              </li>
            </ul>
          </div>
        </div>
      </div>
    </section>
  );
}
