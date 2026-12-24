// The job "Board" on GitHub (.github/workflows/board.yml) runs this. It carries the owner's comments from the board
// to where the cloud runs can read them, and pictures and films from the cloud runs to the board and the draft release.
import { execFileSync as run, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtempSync, readFileSync, writeFileSync, appendFileSync, statSync, existsSync, readdirSync, mkdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, basename } from "node:path";

const { BOARD_URL, BOARD_KEY, FILES_KEY, REPO = "yashashwi-s/sonokeep", RELEASE = "495869507" } = process.env;
const work = mkdtempSync(join(tmpdir(), "board-"));
const git = (...a) => run("git", a, { encoding: "utf8", maxBuffer: 1 << 28, timeout: 240000 }).trim();

export async function api(body) {
  for (let i = 0; ; i++) {
    try {
      const r = await fetch(`${BOARD_URL}/api/bridge`, {
        method: body ? "POST" : "GET", headers: { "x-board-key": BOARD_KEY, "content-type": "application/json" },
        body: body && JSON.stringify(body), signal: AbortSignal.timeout(30000),
      });
      if (!r.ok) throw new Error(`the board answered ${r.status}`);
      return await r.json();
    } catch (e) { if (i >= 2) throw e; await new Promise((f) => setTimeout(f, 3000)); }
  }
}

const digestOf = (f) => createHash("sha256").update(readFileSync(f)).digest("hex");
const ff = (...a) => run("ffmpeg", ["-v", "error", "-y", ...a]);
function facts(f) {
  const o = JSON.parse(run("ffprobe", ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height:format=duration", "-of", "json", f], { encoding: "utf8" }));
  return { w: o.streams[0].width, h: o.streams[0].height, seconds: Math.round(Number(o.format?.duration) * 10) / 10 || undefined };
}
async function upload(file, name) {
  const digest = digestOf(file), size = statSync(file).size;
  const { url, path, type } = await api({ upload: { name, digest, size } });
  const r = await fetch(url, { method: "PUT", headers: { "content-type": type, "x-content-type": type }, body: readFileSync(file) });
  if (!r.ok) throw new Error(`upload of ${name}: ${r.status} ${(await r.text()).slice(0, 200)}`);
  return { path, type, size, digest };
}
/** Makes a version for the phone and a small one, stores both and returns the entry for the board. */
export async function toBoard(file, name, more) {
  const f = facts(file), film = /\.mp4$/i.test(name), stem = name.replace(/\.\w+$/, "");
  const small = join(work, `${stem}.small.jpg`), big = join(work, `${stem}.${film ? "mp4" : "jpg"}`);
  const fit = (n) => `scale='if(gt(iw,ih),min(${n},iw),-2)':'if(gt(iw,ih),-2,min(${n},ih))':flags=lanczos`;
  if (film) {
    ff("-i", file, "-vf", `scale='if(gt(iw,ih),-2,min(720,iw))':'if(gt(iw,ih),min(720,ih),-2)':flags=lanczos`, "-c:v", "libx264", "-preset", "medium", "-crf", "23", "-maxrate", "3500k", "-bufsize", "7000k", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart", big);
    ff("-ss", String(Math.min(3, (f.seconds || 6) / 3)), "-i", file, "-frames:v", "1", "-vf", fit(720), "-q:v", "4", small);
  } else {
    ff("-i", file, "-vf", `${fit(2000)},format=yuvj444p`, "-q:v", "3", big);
    ff("-i", file, "-vf", fit(760), "-q:v", "4", small);
  }
  const [b, s] = await Promise.all([upload(big, basename(big)), upload(small, basename(small))]);
  return { ...b, w: f.w, h: f.h, ...(film ? { seconds: f.seconds } : {}), thumb: { path: s.path }, digest: more.digest || digestOf(file), ...more };
}

/** GitHub takes the name off a draft whenever something else in it is changed without repeating it. Then nobody finds the films. */
const named = { tag_name: "film-cloud", name: "film-cloud", draft: true };
function change(fields) {
  writeFileSync(join(work, "change.json"), JSON.stringify({ ...named, ...fields }));
  run("gh", ["api", "-X", "PATCH", `repos/${REPO}/releases/${RELEASE}`, "--input", join(work, "change.json"), "--silent"]);
}
function draft() {
  const release = JSON.parse(run("gh", ["api", `repos/${REPO}/releases/${RELEASE}`], { encoding: "utf8" }));
  if (!release.draft) throw new Error("The release is not a draft any more. Nothing is written into it.");
  return release;
}

async function files() {
  if (draft().tag_name !== named.tag_name) change({});
  const refs = git("ls-remote", "origin", process.env.FILES_REFS || "refs/heads/claude/files-*").split("\n").filter(Boolean).map((l) => l.split("\t")).sort((a, b) => a[1].localeCompare(b[1]));
  const media = {};
  for (const [sha, ref] of refs) {
    try {
      git("fetch", "-q", "--depth=1", "origin", ref);
      const dir = join(work, sha); mkdirSync(dir); run("bash", ["-c", 'git archive "$1" | tar -x -C "$2"', "-", sha, dir]);
      const key = (n) => { const k = join(dir, `${n}.key`); if (!existsSync(k)) run("openssl", ["pkeyutl", "-decrypt", "-inkey", FILES_KEY, "-pkeyopt", "rsa_padding_mode:oaep", "-in", join(dir, n, "key.enc"), "-out", k]); return k; };
      const list = run("openssl", ["enc", "-d", "-aes-256-ctr", "-pbkdf2", "-pass", `file:${key("1")}`, "-in", join(dir, "list.enc")], { encoding: "utf8" });
      const area = readFileSync(join(dir, "area"), "utf8").trim();
      for (const line of list.split("\n").filter(Boolean)) {
        const [n, name, sum, caption] = line.split("\t");
        const out = join(dir, basename(name)), parts = readdirSync(join(dir, n)).filter((p) => p.startsWith("part-")).sort().map((p) => join(dir, n, p));
        run("bash", ["-c", 'k=$1; o=$2; shift 2; cat "$@" | openssl enc -d -aes-256-ctr -pbkdf2 -pass "file:$k" > "$o"', "-", key(n), out, ...parts]);
        if (digestOf(out) !== sum) throw new Error(`${name} arrived damaged`);
        const picture = /\.(png|jpe?g)$/i.test(name), preview = /-preview\.mp4$/i.test(name);
        if (!picture) { run("gh", ["release", "upload", "film-cloud", out, "--clobber", "-R", REPO], { stdio: "inherit" }); console.log("kept", name, statSync(out).size); }
        if (picture || preview) { media[name] = await toBoard(out, name, { digest: sum, area, caption, at: new Date().toISOString() }); console.log("on the board", name); }
      }
      git("push", "-q", "origin", `:${ref}`);
    } catch (e) { console.log(`::warning::${ref}: ${e.message.slice(0, 300)}`); }
  }
  return media;
}

/** The finished films in full quality, beside their small versions for the phone. */
export async function fulls() {
  const state = await api(), media = {};
  if (!state.full) return media; // the board is older than this
  for (const a of draft().assets) {
    const m = a.name.match(/^(film-(?:\d-(?:vertical|landscape)|old-landscape(?:-short)?)|(?:store|clip|short)-[\w-]+(?<!-preview))\.mp4$/), name = m && `${m[1]}-preview.mp4`, from = `${a.id}`;
    if (!m || a.size > 110e6 || !state.have[name] || state.full[name] === from) continue;
    try {
      if (spawnSync("ffmpeg", ["-version"]).error) run("bash", ["-c", "sudo apt-get update -qq; sudo apt-get install -y -qq ffmpeg > /dev/null"]);
      const raw = join(work, `raw-${a.name}`), out = join(work, a.name);
      run("bash", ["-c", 'gh api -H "Accept: application/octet-stream" "$1" > "$2"', "-", `repos/${REPO}/releases/assets/${a.id}`, raw]);
      ff("-i", raw, "-c", "copy", "-movflags", "+faststart", out);
      const f = facts(out), u = await upload(out, a.name);
      media[name] = { full: { path: u.path, size: u.size, w: f.w, h: f.h, from } }; console.log("full quality on the board", a.name);
    } catch (e) { console.log(`::warning::${a.name}: ${e.message.slice(0, 200)}`); }
  }
  return media;
}

function history() {
  const out = {};
  for (const l of git("ls-remote", "origin", "refs/heads/claude/*").split("\n").filter(Boolean)) {
    const b = l.split("\t")[1].slice(11);
    if (!/^claude\/(mac-app|iphone-ipad|sound-library|all)$/.test(b)) continue;
    git("fetch", "-q", "--filter=blob:none", "origin", b, "main");
    out[b] = git("log", "--no-merges", "-n", "250", "--format=%H%x09%cI%x09%an%x09%s", `origin/main..${l.split("\t")[0]}`).split("\n").filter(Boolean).map((x) => { const [sha, at, by, title] = x.split("\t"); return { sha, at, by: by === "Claude" ? "cloud" : "mac", title }; });
  }
  return out;
}

if (process.argv[1]?.endsWith("bridge.mjs") && process.argv[2] === "sync") {
  const media = await files();
  if (Object.keys(media).length) await api({ media });
  const big = await fulls();
  if (Object.keys(big).length) await api({ media: big });
  const { comments } = await api();
  const body = JSON.stringify(comments.slice(-150).map(({ title, ...c }) => ({ ...c, about: title })), null, 1);
  const fresh = body !== draft().body;
  if (fresh) { change({ body }); console.log(comments.length, "comments passed on"); }
  if (fresh || Object.keys(media).length) await api({ media, ...(fresh ? { fetched: new Date().toISOString() } : {}) });
  // The board reads the newest twenty commits by itself; the older ones come from here, now and then.
  if (process.env.GITHUB_EVENT_NAME !== "push" && new Date().getMinutes() < 10) { try { await api({ history: history() }); } catch (e) { console.log(`::warning::history: ${e.message.slice(0, 200)}`); } }
}
