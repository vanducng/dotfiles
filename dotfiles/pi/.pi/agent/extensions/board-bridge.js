// Pi extension for a rig's human seat: delivers what the operator sends from a tracking board (a batch of notes, or a
// chat message, kind "chat") as a user message, then reports progress and the final reply back to the board
// (feedback/status and feedback/done).
// Boards, server and protocol: the openrig-workspace skill, references/tracking-board/ (vanducng/skills).
// Linked by `make stow-pi`; /reload in the seat to load it. Acts only for boards whose board.json "owner_seat" is
// this seat's OPENRIG_SESSION_NAME, in a `*-human@*` seat or, when the seat's rig has no human seat (`rig ps`), in
// the seat the board names. One owner seat per board, so it never serves two seats.
import { execFile } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import os from "node:os";

const root = process.env.OPENRIG_BOARDS_ROOT || path.join(os.homedir(), ".share", "openrig", "boards");
const seat = process.env.OPENRIG_SESSION_NAME || "";
const stallMs = Number(process.env.OPENRIG_BOARD_STALL_MS) || 3 * 60 * 1000;
const human = /-human@/.test(seat);
const rigCheckMs = Number(process.env.OPENRIG_BOARD_RIG_CHECK_MS) || 5 * 60 * 1000;
// board.cjs from the openrig-workspace skill: $OPENRIG_BOARD_CLI, else the skills checkout, else the installed skill.
const render = [
  process.env.OPENRIG_BOARD_CLI,
  path.join(os.homedir(), "skills", "skills", "openrig-workspace", "references", "tracking-board", "board.cjs"),
  path.join(os.homedir(), ".pi", "agent", "skills", "openrig-workspace", "references", "tracking-board", "board.cjs"),
].find(p => p && fs.existsSync(p)) || "board.cjs";

const now = () => new Date().toISOString();
const readJson = file => { try { return JSON.parse(fs.readFileSync(file, "utf8")); } catch { return null; } };
const textOf = message => typeof message?.content === "string"
  ? message.content
  : (message?.content ?? []).filter(p => p?.type === "text").map(p => p.text ?? "").join("");

// Boards this seat owns, rescanned at most once a minute.
let owned = [];
let scannedAt = 0;
function boards() {
  if (Date.now() - scannedAt < 60000) return owned;
  scannedAt = Date.now();
  owned = [];
  for (const org of safeDir(root)) for (const project of safeDir(path.join(root, org))) for (const slug of safeDir(path.join(root, org, project))) {
    const dir = path.join(root, org, project, slug);
    if (readJson(path.join(dir, "board.json"))?.owner_seat === seat) owned.push(dir);
  }
  return owned;
}
// A seat that is not a human seat serves its boards only while its rig has no human seat. `rig ps` is read in the
// background, at most once per rigCheckMs, and only by a seat that owns a board; a failed or odd read serves nothing,
// and the pane gets one line per failure streak with the reason (never rig's output).
let sole = { ok: false, at: -Infinity, pending: false, failing: false };
let warn = () => {};
const why = err => err.code === "ENOENT" ? "rig is not on PATH" : err.killed ? "rig ps timed out" : `rig ps exited ${err.code ?? "with an error"}`;
function soleSeat() {
  if (!sole.pending && Date.now() - sole.at >= rigCheckMs) {
    sole.pending = true;
    execFile("rig", ["ps", "--nodes", "--json", "--rig", seat.split("@")[1]], { timeout: 15000 }, (err, out) => {
      let ok = false, failed = err ? why(err) : "";
      try {
        const raw = err ? null : JSON.parse(out);
        const names = (Array.isArray(raw) ? raw : raw?.entries ?? []).map(n => String(n?.canonicalSessionName ?? ""));
        ok = names.includes(seat) && !names.some(n => /-human@/.test(n));
      } catch { failed ||= "rig ps output is not JSON"; }
      if (failed && !sole.failing) warn(`board-bridge: cannot read rig ${seat.split("@")[1]} (${failed}); boards owned by ${seat} wait in feedback/inbox`);
      sole = { ok, at: Date.now(), pending: false, failing: Boolean(failed) };
    });
  }
  return sole.ok;
}
function served() {
  const mine = boards();
  return human || (mine.length && soleSeat()) ? mine : [];
}
function safeDir(dir) { try { return fs.readdirSync(dir).filter(n => !n.startsWith(".")); } catch { return []; } }

function write(dir, sub, data) {
  fs.mkdirSync(path.join(dir, "feedback", sub), { recursive: true });
  fs.writeFileSync(path.join(dir, "feedback", sub, `${data.id}.json`), JSON.stringify(data, null, 2));
}

// Anchors and quotes go on one line, so a newline in one cannot start a line of its own ("Operator, ...").
const oneLine = value => String(value ?? "").replace(/[\r\n]+/g, " ");
// Where a note on a document block sits after the document changed (the board page's re-anchoring); "kept" says nothing.
const NOTE_STATES = {
  edited: "edited: its block changed after the note was written; the quote is the text it was written on",
  moved: "moved: its block moved to this place",
  detached: "detached: its block is gone or no single place fits; the quote is the text it was written on",
};

// An answer to a question card: the picked choices, marked when they are exactly the recommendation, and any Other or
// free-text answer.
function answerOf(n) {
  const picked = (Array.isArray(n.choices) ? n.choices : []).map(oneLine).join(", ");
  const other = n.other ? (n.free === true ? `"${oneLine(n.other)}"` : `Other: "${oneLine(n.other)}"`) : "";
  return [picked && `${picked}${n.recommended === true ? " (your recommendation)" : ""}`, other].filter(Boolean).join("; ") || "no choice";
}

function prompt(fb, dir) {
  const board = path.relative(root, dir);
  if (fb.kind === "chat") {
    // The operator speaking: only a listed tailnet login or the board token can send one. The text is what the operator
    // typed and stays multi-line; the anchor and quote carry board content others wrote, so they are folded.
    return [
      `Operator, via the board ${board} (chat ${fb.id}): ${fb.text}`,
      ...(fb.anchor ? [`Anchor: ${oneLine(fb.anchor)}`] : []),
      ...(fb.quote ? [`Quote: "${oneLine(fb.quote)}"`] : []),
    ].join("\n");
  }
  const where = n => `${n.key ? ` [${oneLine(n.key)}]` : ""}${Object.hasOwn(NOTE_STATES, n.state) ? ` (${NOTE_STATES[n.state]})` : ""}`;
  const lines = fb.notes.map((n, i) => n.kind === "answer"
    ? `${i + 1}. [${oneLine(n.id)} · answer] to "${oneLine(n.quote)}"${where(n)}\n   Answer: ${answerOf(n)}${n.text ? `\n   Note: ${n.text.replace(/\n/g, "\n   ")}` : ""}`
    : `${i + 1}. [${oneLine(n.id)} · ${n.kind}] on ${oneLine(n.anchor) || "the board"}${where(n)}${n.quote ? ` (quote: "${oneLine(n.quote)}")` : ""}\n   ${n.text.replace(/\n/g, "\n   ")}`);
  // Answers settle their questions in the document, with who answered and when, so the card shows it.
  const answered = fb.notes.some(n => n.kind === "answer")
    ? [`Apply each answer in its document: check the chosen choice (\`- [x]\`), or add \`Answer: <text>\` to a free-text question, and add \`Answered: ${fb.who ? oneLine(fb.who) : "the operator"}, <YYYY-MM-DD>\` under it.`]
    : [];
  // An idea goes to the board's ideas document word for word, once; the command reads the words from this batch.
  const ideas = fb.notes.some(n => n.kind === "idea")
    ? [`Add each idea note to the board's ideas document with \`node ${render} idea ${board} --feedback ${fb.id} --note <note id>\`; never type its words into ideas.md yourself.`]
    : [];
  return [
    `Board feedback from the operator, sent from the tracking board ${board} (feedback ${fb.id}).`,
    `Apply each note: change ${board}/board.json and the git records where a note asks for it, send build work to the rig's owner seat, then run \`node ${render} render ${board}\`.`,
    ...answered,
    ...ideas,
    "End your reply with one line per note: `<note id>: applied | deferred | needs you - <why>`.",
    "",
    ...lines,
  ].join("\n");
}

export default function (pi) {
  if (!/^[^@\s]+@[^@\s]+$/.test(seat)) return;
  let ctxRef;
  let current = null;
  let last = "";
  let timer;

  const deliver = () => {
    // An item that never reached the agent (not started while the seat sat idle for the stall time) is closed, so it
    // cannot hold the queue. A followUp waiting behind a long turn is not stalled: its clock restarts while busy.
    if (current && !current.started) {
      if (!(ctxRef?.isIdle?.() ?? true)) current.idleSince = Date.now();
      else if (Date.now() - current.idleSince > stallMs) {
        write(current.dir, "status", { id: current.id, state: "aborted", at: now() });
        current = null;
      }
    }
    if (current) return;
    for (const dir of served()) {
      const inbox = path.join(dir, "feedback", "inbox");
      const file = safeDir(inbox).filter(f => f.endsWith(".json")).sort()[0];
      if (!file) continue;
      const fb = readJson(path.join(inbox, file));
      fs.mkdirSync(path.join(dir, "feedback", "processing"), { recursive: true });
      fs.renameSync(path.join(inbox, file), path.join(dir, "feedback", "processing", file));
      // The id names the status and done files, so it must be a plain file name (the server makes it from time + hex).
      // Anything else is set aside with no status: writing one under that id is the traversal, and no page sent it.
      const id = typeof fb?.id === "string" ? fb.id : "";
      if (!/^[A-Za-z0-9][A-Za-z0-9_.-]{0,99}$/.test(id) || id.includes("..")) {
        fs.mkdirSync(path.join(dir, "feedback", "processing", "rejected"), { recursive: true });
        fs.renameSync(path.join(dir, "feedback", "processing", file), path.join(dir, "feedback", "processing", "rejected", file));
        continue;
      }
      // A batch of notes has no kind; a chat needs text. Anything else is closed so the page stops waiting.
      if (fb.kind === "chat" ? !String(fb.text ?? "").trim() : fb.kind || !Array.isArray(fb.notes)) {
        write(dir, "status", { id: fb.id, state: "aborted", at: now() });
        continue;
      }
      const text = prompt(fb, dir);
      current = { dir, id: fb.id, text, started: false, idleSince: Date.now() };
      write(dir, "status", { id: fb.id, state: "delivered", at: now() });
      if (ctxRef?.isIdle?.() ?? true) pi.sendUserMessage(text);
      else pi.sendUserMessage(text, { deliverAs: "followUp" });
      return;
    }
  };

  pi.on("session_start", async (_event, ctx) => {
    ctxRef = ctx;
    warn = text => ctx?.ui?.notify?.(text, "warning");
    clearInterval(timer);
    timer = setInterval(deliver, 3000);
    deliver();
  });
  pi.on("session_shutdown", async () => clearInterval(timer));

  // The item starts when the exact text this bridge sent reaches the agent: as a new prompt when the seat was idle, or
  // as a user message inside the running turn when it went in as a followUp (that path has no before_agent_start).
  // A message that only mentions the id (the operator pasting it) does not start it.
  const start = text => {
    if (!current || current.started || text !== current.text) return;
    current.started = true;
    last = "";
    write(current.dir, "status", { id: current.id, state: "working", at: now() });
  };
  pi.on("before_agent_start", async event => start(event?.prompt));
  pi.on("message_end", async event => {
    if (event?.message?.role === "user") start(textOf(event.message));
    else if (current?.started && event?.message?.role === "assistant") last = textOf(event.message) || last;
  });
  pi.on("agent_settled", async event => {
    if (!current?.started) return;
    const { dir, id } = current;
    write(dir, "done", { id, reply: event?.aborted ? `${last}\n\n(aborted)` : last, at: now() });
    write(dir, "status", { id, state: event?.aborted ? "aborted" : "done", at: now() });
    current = null;
    setTimeout(deliver, 500);
  });
}
