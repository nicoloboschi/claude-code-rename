#!/usr/bin/env node
// auto-rename: every few turns, name the session after what it is about.
//
//   stop   <dataDir>  (Stop hook)  count the turn; every EVERY turns start `gen`
//                                  in the background and return at once.
//   gen    <dataDir> <sessionId> <transcript>
//                                  ask Haiku for a title, leave it in <sid>.pending.
//   prompt <dataDir>  (UserPromptSubmit) hand the waiting title to Claude Code
//                                  as `sessionTitle`, the same as /rename.
//
// A name you give by hand (/rename, --name) is never overwritten: the session
// is left alone from then on. Every path exits 0, so a failure never blocks you.

import { spawn, execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync, mkdirSync, existsSync, unlinkSync, openSync, readSync, fstatSync, closeSync } from 'node:fs';
import { join } from 'node:path';
import { homedir } from 'node:os';
import { fileURLToPath } from 'node:url';

const EVERY = Math.max(1, parseInt(process.env.CLAUDE_RENAME_EVERY || '5', 10) || 5);
const MODEL = process.env.CLAUDE_RENAME_MODEL || 'haiku';
const CHILD = 'CLAUDE_RENAME_CHILD';
const TAIL_BYTES = 512 * 1024;
const CONTEXT_CHARS = 8000;
const MAX_TITLE = 60;

// ---- pure helpers (tested) -------------------------------------------------

/** The plain conversation from transcript lines: what you said, what it said. */
export function conversation(lines) {
  const out = [];
  for (const line of lines) {
    let row;
    try { row = JSON.parse(line); } catch { continue; }
    if (row.isSidechain || row.isMeta) continue;
    if (row.type !== 'user' && row.type !== 'assistant') continue;
    const c = row.message?.content;
    const parts = typeof c === 'string' ? [c] : Array.isArray(c) ? c.filter(b => b?.type === 'text').map(b => b.text) : [];
    let text = parts.join('\n').replace(/<([a-z-]+)>[\s\S]*?<\/\1>/g, ' ').replace(/\s+/g, ' ').trim();
    if (!text) continue;
    out.push(`${row.type === 'user' ? 'User' : 'Assistant'}: ${text.slice(0, 600)}`);
  }
  // Keep the newest, within budget.
  const kept = [];
  let size = 0;
  for (let i = out.length - 1; i >= 0 && size + out[i].length <= CONTEXT_CHARS; i--) {
    kept.unshift(out[i]);
    size += out[i].length;
  }
  return kept.join('\n');
}

/** The model's reply made into a title, or null. */
export function cleanTitle(raw) {
  const line = String(raw || '').split('\n').map(s => s.trim()).find(Boolean) || '';
  let t = line.replace(/^(title|name)\s*:\s*/i, '').replace(/^["'`*#\s]+|["'`*.\s]+$/g, '').replace(/\s+/g, ' ');
  if (!t || /[\x00-\x1f]/.test(t)) return null;
  if (t.length > MAX_TITLE) t = t.slice(0, MAX_TITLE).replace(/\s+\S*$/, '');
  return t || null;
}

// ---- state -----------------------------------------------------------------

const safeId = id => /^[A-Za-z0-9_-]{1,100}$/.test(id || '') ? id : null;
const readJson = (f, d) => { try { return JSON.parse(readFileSync(f, 'utf8')); } catch { return d; } };
const writeJson = (f, v) => writeFileSync(f, JSON.stringify(v));

function dirs(arg) {
  const dir = arg && !arg.includes('${') ? arg : join(homedir(), ".claude", "auto-rename");
  mkdirSync(dir, { recursive: true });
  return dir;
}

// Titles this plugin gave, across sessions: /clear carries the old name into the
// new session, and this is how we tell our name from one you typed.
function owned(dir) { return readJson(join(dir, 'owned.json'), []); }
function own(dir, title) {
  const list = owned(dir).filter(t => t !== title);
  list.push(title);
  writeJson(join(dir, 'owned.json'), list.slice(-500));
}

function readStdin() {
  try { return JSON.parse(readFileSync(0, 'utf8')); } catch { return {}; }
}

function tail(path) {
  const fd = openSync(path, 'r');
  try {
    const size = fstatSync(fd).size;
    const len = Math.min(size, TAIL_BYTES);
    const buf = Buffer.alloc(len);
    readSync(fd, buf, 0, len, size - len);
    const lines = buf.toString('utf8').split('\n');
    if (len < size) lines.shift(); // partial first line
    return lines;
  } finally { closeSync(fd); }
}

// ---- commands --------------------------------------------------------------

function stop(dir) {
  const input = readStdin();
  const sid = safeId(input.session_id);
  if (!sid || !input.transcript_path) return;
  const f = join(dir, `${sid}.json`);
  const st = readJson(f, { turns: 0 });
  if (st.manual) return;
  st.turns += 1;
  writeJson(f, st);
  if (st.turns !== 1 && st.turns % EVERY !== 0) return;
  const child = spawn(process.execPath, [fileURLToPath(import.meta.url), 'gen', dir, sid, input.transcript_path], {
    detached: true, stdio: 'ignore', env: { ...process.env, [CHILD]: '1' },
  });
  child.unref();
}

function gen(dir, sid, transcript) {
  if (!safeId(sid) || !existsSync(transcript)) return;
  const convo = conversation(tail(transcript));
  if (!convo) return;
  const current = readJson(join(dir, `${sid}.json`), {}).last;
  const prompt = [
    'Name this coding session in 3 to 6 words, Sentence case, no quotes, no trailing period.',
    'Say what is being worked on, as specifically as the conversation allows.',
    current ? `Current name: "${current}". Keep it unless the work has clearly moved on.` : '',
    'Reply with the name only.',
    '',
    '<conversation>', convo, '</conversation>',
  ].filter(s => s !== '').join('\n');
  let out;
  try {
    out = execFileSync('claude', [
      '-p', '--model', MODEL, '--no-session-persistence', '--setting-sources', '',
      '--strict-mcp-config', '--disable-slash-commands', '--tools', '',
    ], { input: prompt, encoding: 'utf8', timeout: 90_000, stdio: ['pipe', 'pipe', 'ignore'] });
  } catch { return; }
  const title = cleanTitle(out);
  if (title) writeFileSync(join(dir, `${sid}.pending`), title);
}

function prompt(dir) {
  const input = readStdin();
  const sid = safeId(input.session_id);
  if (!sid) return;
  const f = join(dir, `${sid}.json`);
  const st = readJson(f, { turns: 0 });
  const named = input.session_title;
  // A name we didn't give: yours. Hands off this session for good.
  if (named && named !== st.last && !owned(dir).includes(named)) {
    st.manual = true;
    writeJson(f, st);
  }
  const pf = join(dir, `${sid}.pending`);
  if (!existsSync(pf)) return;
  const title = readFileSync(pf, 'utf8').trim();
  unlinkSync(pf);
  if (st.manual || !title || title === named) return;
  own(dir, title);
  st.last = title;
  writeJson(f, st);
  process.stdout.write(JSON.stringify({ hookSpecificOutput: { hookEventName: 'UserPromptSubmit', sessionTitle: title } }));
}

// ---- main ------------------------------------------------------------------

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const [cmd, dataDir, ...rest] = process.argv.slice(2);
  try {
    // The Haiku call is itself a Claude Code; it must never name anything.
    if (process.env[CHILD] && cmd !== 'gen') process.exit(0);
    const dir = dirs(dataDir);
    if (cmd === 'stop') stop(dir);
    else if (cmd === 'prompt') prompt(dir);
    else if (cmd === 'gen') gen(dir, ...rest);
  } catch { /* never block a turn */ }
  process.exit(0);
}
