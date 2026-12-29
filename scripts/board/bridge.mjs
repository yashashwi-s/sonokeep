// The job "Board" on GitHub (.github/workflows/board.yml) runs this. It carries the owner's comments from the board
// to where the cloud runs can read them, and pictures and films from the cloud runs to the board and the draft release.
// On the owner's Mac: node bridge.mjs page FILE, node bridge.mjs launch FILE.
import { execFileSync as run } from "node:child_process";
import { createHash, createHmac, createCipheriv, createDecipheriv, randomBytes } from "node:crypto";
import { mkdtempSync, readFileSync, writeFileSync, statSync, existsSync, readdirSync, mkdirSync, rmSync } from "node:fs";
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

// Everything the board shows lies sealed (AES-256-GCM, the key comes from the board's address) under one ref of this
// repository that is no branch: "s" is the list of everything, "f/..." are pictures and films. Nothing here has a readable name.
const REF = "refs/board/files";
const secret = createHash("sha256").update(`sonokeep board files ${BOARD_KEY}`).digest();
export const seal = (buf) => { const iv = randomBytes(12), c = createCipheriv("aes-256-gcm", secret, iv); return Buffer.concat([iv, c.update(buf), c.final(), c.getAuthTag()]); };
export const unseal = (buf) => { const d = createDecipheriv("aes-256-gcm", secret, buf.subarray(0, 12)); d.setAuthTag(buf.subarray(-16)); return Buffer.concat([d.update(buf.subarray(12, -16)), d.final()]); };
const place = (...of) => `f/${createHmac("sha256", secret).update(of.join("/")).digest("hex").slice(0, 32)}`;
const EMPTY = { media: {}, history: {}, comments: [] };
const store = join(work, "store"), index = { ...process.env, GIT_INDEX_FILE: join(work, "index") };
const at = (args, opt = {}) => run("git", ["-C", store, ...args], { maxBuffer: 1 << 28, timeout: 600000, ...opt });
let token = null;
function open() {
  if (token) return;
  token = process.env.GH_TOKEN || run("gh", ["auth", "token"], { encoding: "utf8" }).trim();
  run("git", ["init", "-q", store]);
  at(["remote", "add", "origin", `https://github.com/${REPO}.git`]);
  at(["config", "http.https://github.com/.extraheader", `AUTHORIZATION: basic ${Buffer.from(`x-access-token:${token}`).toString("base64")}`]);
  at(["config", "user.name", "board"]); at(["config", "user.email", "board@sonokeep.invalid"]);
}
/** What the board knows, and the commit it lies in. */
export function read() {
  open();
  const old = at(["ls-remote", "origin", REF], { encoding: "utf8" }).split("\t")[0].trim() || null;
  if (!old) return { old, state: structuredClone(EMPTY) };
  at(["fetch", "-q", "--depth=1", "--filter=blob:none", "origin", REF]);
  return { old, state: { ...structuredClone(EMPTY), ...JSON.parse(unseal(at(["show", `${old}:s`]))) } };
}
/** Changes it. Files that nothing names any more go. If somebody else wrote in between, it starts again. */
export async function save(edit, files = {}) {
  open();
  for (let i = 0; ; i++) {
    const { old, state } = read(), before = JSON.stringify(state);
    edit(state);
    if (JSON.stringify(state) === before) return state;
    const used = new Set(Object.values(state.media).flatMap((m) => [m.path, m.thumb?.path]).filter(Boolean));
    const kept = old ? at(["ls-tree", "-r", old, "f/"], { encoding: "utf8" }).split("\n").filter((l) => used.has(l.split("\t")[1])) : [];
    const have = new Set(kept.map((l) => l.split("\t")[1])), lines = [...kept];
    const add = (path, buf) => lines.push(`100644 blob ${at(["hash-object", "-w", "--stdin"], { input: buf, encoding: "utf8" }).trim()}\t${path}`);
    for (const [path, buf] of Object.entries(files)) if (used.has(path) && !have.has(path)) { add(path, buf); have.add(path); }
    for (const [n, m] of Object.entries(state.media)) if (!have.has(m.path) || (m.thumb && !have.has(m.thumb.path))) throw new Error(`the file of ${n} is missing`);
    add("s", seal(Buffer.from(JSON.stringify(state))));
    rmSync(index.GIT_INDEX_FILE, { force: true });
    at(["update-index", "--add", "--index-info"], { input: lines.join("\n") + "\n", env: index });
    const tree = at(["write-tree", "--missing-ok"], { env: index, encoding: "utf8" }).trim();
    const commit = at(["commit-tree", tree, ...(old ? ["-p", old] : []), "-m", "board"], { encoding: "utf8" }).trim();
    try { at(["push", "-q", "origin", `${commit}:${REF}`]); return state; } catch (e) { if (i >= 5) throw e; await new Promise((f) => setTimeout(f, 1000 + Math.random() * 3000)); }
  }
}

const digestOf = (f) => createHash("sha256").update(readFileSync(f)).digest("hex");
const ff = (...a) => run("ffmpeg", ["-v", "error", "-y", ...a]);
function facts(f) {
  const o = JSON.parse(run("ffprobe", ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height:format=duration", "-of", "json", f], { encoding: "utf8" }));
  return { w: o.streams[0].width, h: o.streams[0].height, seconds: Math.round(Number(o.format?.duration) * 10) / 10 || undefined };
}
/** Makes a version for the phone and a small one. Returns the entry for the board, the big file, sealed, and the small one, open. */
export function toBoard(file, name, more) {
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
  const digest = more.digest || digestOf(file), body = readFileSync(big), path = place(digest, name);
  return { entry: { path, type: film ? "video/mp4" : "image/jpeg", size: body.length, w: f.w, h: f.h, ...(film ? { seconds: f.seconds } : {}), ...more, digest }, path, body: seal(body), thumb: readFileSync(small) };
}
/** Many small pictures lie in one file, so that a phone does not have to ask a hundred times. */
export function pack(made, files = {}) {
  const list = Object.entries(made), media = {};
  for (let i = 0; i < list.length; i += 40) {
    const part = list.slice(i, i + 40), path = place("small", ...part.map(([n, m]) => n + m.entry.digest));
    let from = 0;
    for (const [n, m] of part) { media[n] = { ...m.entry, thumb: { path, at: [from, m.thumb.length] } }; files[m.path] = m.body; from += m.thumb.length; }
    files[path] = seal(Buffer.concat(part.map(([, m]) => m.thumb)));
  }
  return { media, files };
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

/** Opens one parcel (scripts/board/send.sh). "want" says which of its files are needed. */
function parcel(sha, want) {
  open();
  const dir = join(work, sha), show = (p, o) => writeFileSync(o, at(["show", `${sha}:${p}`]));
  at(["fetch", "-q", "--depth=1", "--filter=blob:none", "origin", sha]); mkdirSync(dir, { recursive: true });
  const names = at(["ls-tree", "-r", "--name-only", sha], { encoding: "utf8" }).trim().split("\n");
  if (!names.includes("list.enc")) return { area: "", list: [] };
  const key = (n) => { const k = join(dir, `${n}.key`); if (!existsSync(k)) { show(`${n}/key.enc`, `${k}.enc`); run("openssl", ["pkeyutl", "-decrypt", "-inkey", FILES_KEY, "-pkeyopt", "rsa_padding_mode:oaep", "-in", `${k}.enc`, "-out", k]); } return k; };
  show("list.enc", join(dir, "list.enc"));
  const list = run("openssl", ["enc", "-d", "-aes-256-ctr", "-pbkdf2", "-pass", `file:${key("1")}`, "-in", join(dir, "list.enc")], { encoding: "utf8" }), out = [];
  for (const line of list.split("\n").filter(Boolean)) {
    const [n, name, sum, caption] = line.split("\t");
    if (want && !want(name, sum)) continue;
    const file = join(dir, basename(name)), sealed = `${file}.enc`;
    writeFileSync(sealed, Buffer.concat(names.filter((p) => p.startsWith(`${n}/part-`)).sort().map((p) => at(["show", `${sha}:${p}`]))));
    run("openssl", ["enc", "-d", "-aes-256-ctr", "-pbkdf2", "-pass", `file:${key(n)}`, "-in", sealed, "-out", file]); rmSync(sealed);
    if (digestOf(file) !== sum) throw new Error(`${name} arrived damaged`);
    out.push({ name, sum, caption, file });
  }
  return { area: at(["show", `${sha}:area`], { encoding: "utf8" }).trim(), list: out };
}
const picture = (n) => /\.(png|jpe?g)$/i.test(n), preview = (n) => /-preview\.mp4$/i.test(n);

async function files() {
  if (draft().tag_name !== named.tag_name) change({});
  const refs = git("ls-remote", "origin", process.env.FILES_REFS || "refs/heads/claude/files-*").split("\n").filter(Boolean).map((l) => l.split("\t")).sort((a, b) => a[1].localeCompare(b[1]));
  for (const [sha, ref] of refs) {
    try {
      const made = {}, { area, list } = parcel(sha);
      for (const { name, sum, caption, file } of list) {
        if (!picture(name)) { run("gh", ["release", "upload", "film-cloud", file, "--clobber", "-R", REPO], { stdio: "inherit" }); console.log("kept", name, statSync(file).size); }
        if (picture(name) || preview(name)) { made[name] = toBoard(file, name, { digest: sum, area, caption, at: new Date().toISOString() }); console.log("made for the board", name); }
        rmSync(file, { force: true });
      }
      if (Object.keys(made).length) { const { media, files } = pack(made); await save((s) => { Object.assign(s.media, media); }, files); }
      git("push", "-q", "origin", `:${ref}`); // only now, so that nothing is lost on the way
    } catch (e) { console.log(`::warning::${ref}: ${String(e.message).slice(0, 300)}`); }
  }
}

/** Brings back what lay in the old store: GitHub still has every parcel, also after its branch is gone. */
async function again() {
  const gone = JSON.parse(run("bash", ["-c", 'gh api --paginate "$1" --jq ".[]" | jq -s .', "-", `repos/${REPO}/activity?activity_type=branch_deletion&per_page=100`], { encoding: "utf8", maxBuffer: 1 << 28 }))
    .filter((a) => /^refs\/heads\/claude\/files-/.test(a.ref)).sort((a, b) => b.timestamp.localeCompare(a.timestamp));
  const have = new Set(Object.keys(read().state.media)), made = {}, share = Number(process.env.SHARE || 0), of = Number(process.env.SHARES || 1), newest = {};
  // First only the lists: the newest version of each name counts.
  for (const a of gone) try { parcel(a.before, (name, sum) => { if ((picture(name) || preview(name)) && !/^test-/.test(name)) newest[name] ??= { sha: a.before, sum, at: a.timestamp }; return false; }); } catch (e) { console.log(`::warning::${a.ref}: ${String(e.message).slice(0, 200)}`); }
  const mine = Object.entries(newest).filter(([n]) => !have.has(n)).sort().filter((_, i) => i % of === share);
  console.log(Object.keys(newest).length, "files in all,", mine.length, "here");
  for (const [name, p] of mine) {
    try {
      const { area, list } = parcel(p.sha, (n) => n === name);
      for (const f of list) { made[name] = toBoard(f.file, name, { digest: f.sum, area, caption: f.caption, at: p.at }); rmSync(f.file, { force: true }); console.log("back", name); }
    } catch (e) { console.log(`::warning::${name}: ${String(e.message).slice(0, 200)}`); }
  }
  const { media, files } = pack(made);
  await save((s) => { for (const [n, m] of Object.entries(media)) if (!s.media[n]) s.media[n] = m; }, files);
}

/** The finished films in full quality stay in the private draft; the board links to them. */
function fulls(state) {
  for (const a of draft().assets) {
    const m = a.name.match(/^(film-(?:\d-(?:vertical|landscape)|old-landscape(?:-short)?)|(?:store|clip|short)-[\w-]+(?<!-preview))\.mp4$/), entry = m && state.media[`${m[1]}-preview.mp4`];
    if (entry && (entry.full?.url !== a.browser_download_url || entry.full.size !== a.size)) entry.full = { url: a.browser_download_url, size: a.size };
  }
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

if (process.argv[1]?.endsWith("bridge.mjs")) {
  const [, , what, file] = process.argv;
  if (what === "again") await again();
  if (what === "launch") await save((s) => { s.launch = JSON.parse(readFileSync(file, "utf8")); });
  if (what === "notes") await save((s) => { s.notes = JSON.parse(readFileSync(file, "utf8")); });
  if (what === "page") await save((s) => { s.page = { version: new Date().toISOString().replace(/\D/g, "").slice(0, 14), html: readFileSync(file, "utf8") }; });
  if (what === "sync") {
    await files();
    const inbox = await api().then((r) => r.inbox || []).catch((e) => { console.log(`::warning::comments: ${e.message}`); return []; });
    let old = null;
    if (process.env.GITHUB_EVENT_NAME !== "push" && new Date().getMinutes() < 10) try { old = history(); } catch (e) { console.log(`::warning::history: ${e.message.slice(0, 200)}`); }
    const state = await save((s) => {
      for (const c of inbox) {
        const i = s.comments.findIndex((k) => k.id === c.id);
        if (c.gone) { if (i >= 0) s.comments.splice(i, 1); } else if (i < 0) { s.comments.push(c); s.fetched = new Date().toISOString(); }
      }
      if (old) s.history = old;
      fulls(s);
    });
    const body = JSON.stringify([...(state.notes || []), ...state.comments.slice(-150).map(({ title, ...c }) => ({ ...c, about: title }))], null, 1);
    if (body !== draft().body && (state.comments.length || inbox.length || state.notes?.length)) { change({ body }); console.log(state.comments.length, "comments passed on"); await save(fulls); }
    if (inbox.length) await api({ taken: inbox.map((c) => (c.gone ? `-${c.id}` : c.id)) });
  }
}
