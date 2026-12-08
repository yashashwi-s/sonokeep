export function MigrationStrip() {
  return (
    <section
      className="section"
      id="story-details"
      aria-labelledby="make-it-yours-title"
    >
      <div className="wrap">
        <div className="editorial-row">
          <div className="editorial-lead">
            <h2 id="make-it-yours-title">Make it yours.</h2>
          </div>
          <div className="editorial-body">
            <p>
              Choose what&apos;s in the sidebar, how dense the list is, which
              columns you see and what sits beside your music. Save it as a
              layout and switch any time.
            </p>
            <ul className="ledger">
              <li>
                <strong>Sidebar &amp; density</strong>
                <span>
                  Show, hide, and reorder sidebar items (Folders visible by
                  default), and pick Compact, Standard, or Comfortable rows.
                </span>
              </li>
              <li>
                <strong>Columns &amp; side panel</strong>
                <span>
                  Set columns per layout and keep Queue, Lyrics,
                  Artwork/Inspector, or None beside your music.
                </span>
              </li>
              <li>
                <strong>Named layouts</strong>
                <span>
                  Save, rename, duplicate, delete, or reset layouts, or jump
                  between the 4 built-ins with <kbd>^⌘1</kbd> to{" "}
                  <kbd>^⌘4</kbd>.
                </span>
              </li>
            </ul>
          </div>
        </div>

        <div className="editorial-row">
          <div className="editorial-lead">
            <h2>Find the missing covers.</h2>
          </div>
          <div className="editorial-body">
            <p>
              See the matches before you choose one. In read-only mode, covers
              are saved in SonoKeep and not in your files.
            </p>
          </div>
        </div>

        <div className="editorial-row">
          <div className="editorial-lead">
            <h2>Your files stay yours.</h2>
          </div>
          <div className="editorial-body">
            <p>
              SonoKeep reads your folders where they are and does not change
              them. If you choose to write tags, it saves a backup first so you
              can undo the edit.
            </p>
            <ul className="ledger">
              <li>
                <strong>Read-only edits stay put</strong>
                <span>
                  Edited tags and covers stay in SonoKeep through rescans and
                  file changes.
                </span>
              </li>
              <li>
                <strong>Safe Tag Writing</strong>
                <span>
                  Opt in when you want to write to disk;{" "}
                  <span className="mono">.sktagbak</span> backups let you undo
                  any edit cleanly.
                </span>
              </li>
            </ul>
          </div>
        </div>

        <div className="editorial-row">
          <div className="editorial-lead">
            <h2>Serious sound when you want it.</h2>
          </div>
          <div className="editorial-body">
            <p>
              Exclusive Mode for USB DACs, automatic sample-rate switching,
              DSD64/128, parametric EQ and headphone profiles. Leave them alone
              and it just plays.
            </p>
          </div>
        </div>
      </div>
    </section>
  );
}
