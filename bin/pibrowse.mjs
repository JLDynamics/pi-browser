#!/usr/bin/env node
// pibrowse: drive the pi-browser panel with one JSON op per call.
import { writeFileSync } from "node:fs";
import { resolve } from "node:path";
import { parseOp, OPS } from "../lib/protocol.mjs";
import { run, up, down } from "../lib/panel.mjs";

const VALUE_FLAGS = { "--url": String, "--size": String, "--width": Number, "--height": Number, "--zoom": Number, "--out": String };
const BOOL_FLAGS = ["--up", "--down", "--json", "--help", "-h"];

const HELP = `pibrowse: drive the native pi-browser panel

  pibrowse '<json op>'        run one op (or pipe it on stdin)
  pibrowse --up [--url URL]   start the panel (or re-show it), on URL once loaded
           --size card|medium|full   --width W --height H (page size, default 1280x800)
           --zoom N                  page zoom, applied when the panel starts
  pibrowse --down             quit the panel
  --json                      pretty-print the reply
  --out FILE                  capture: write the image to FILE and reply with its path

ops: ${Object.keys(OPS).filter((o) => !OPS[o]["@cli"]).join(", ")}
  {"op":"snapshot","format":"text","nodes":40}
  {"op":"act","action":"click","ref":"e3"}
  actions: ${OPS.act.action.split("|").join(", ")}

PIBROWSE_STATE overrides the state dir (socket, log, profile id).`;

const flags = {};
const rest = [];
const argv = process.argv.slice(2);
for (let i = 0; i < argv.length; i++) {
  const a = argv[i];
  if (VALUE_FLAGS[a]) {
    flags[a.slice(2)] = VALUE_FLAGS[a](argv[++i]);
    if (Number.isNaN(flags[a.slice(2)])) await exit({ error: { kind: "invalid", message: `${a} takes a number` } });
  }
  else if (BOOL_FLAGS.includes(a)) flags[a.replace(/^-+/, "")] = true;
  else if (a.startsWith("-")) await exit({ error: { kind: "invalid", message: `unknown flag ${a}; try --help` } });
  else rest.push(a);
}

function exit(reply) {
  // Exit from the write callback, not straight after it: when stdout is a pipe
  // (a program reading this, not a terminal) a large reply — a `capture` is
  // ~150 KB — is still queued, and process.exit() would drop everything past
  // the 64 KB pipe buffer. The returned promise never settles, so an awaiting
  // caller stops here instead of running on until the callback fires.
  process.stdout.write(
    JSON.stringify(reply, null, flags.json ? 1 : 0) + "\n",
    () => process.exit(reply.error ? 1 : 0),
  );
  return new Promise(() => {});
}

function saveCapture(reply, file) {
  if (!reply.ok?.data) return reply;
  const { data, ...meta } = reply.ok;
  const path = resolve(file);
  writeFileSync(path, Buffer.from(data, "base64"));
  return { ok: { ...meta, path } };
}

async function readStdin() {
  if (process.stdin.isTTY) return "";
  const chunks = [];
  for await (const c of process.stdin) chunks.push(c);
  return Buffer.concat(chunks).toString().trim();
}

if (flags.help || flags.h) {
  console.log(HELP);
  process.exit(0);
}
if (flags.down) await exit(await down());
if (flags.up) await exit(await up(flags).then((ok) => ({ ok }), (e) => ({ error: { kind: "failed", message: e.message } })));

const raw = rest.join(" ") || (await readStdin());
if (!raw) {
  console.error("no op given; try: pibrowse --help");
  process.exit(2);
}
const parsed = parseOp(raw);
if (parsed.error) await exit(parsed);
const reply = await run(parsed.op);
await exit(flags.out && parsed.op.op === "capture" ? saveCapture(reply, flags.out) : reply);
