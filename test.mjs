#!/usr/bin/env node
// End-to-end check of the core paths: the real CLI drives a real panel against
// demo/serve.mjs, in its own state dir so a panel pi is using is left alone.
//   make test
import { execFile, spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import net from "node:net";
import assert from "node:assert/strict";
import { parseOp } from "./lib/protocol.mjs";

const STATE = fs.mkdtempSync(path.join(os.tmpdir(), "pibrowse-test-"));
let URL_;
const raw = (payload) => new Promise((resolve, reject) => {
  const socket = net.createConnection(path.join(STATE, "panel.sock"));
  let buffer = "";
  socket.setTimeout(5000, () => socket.destroy(new Error("test socket timed out")));
  socket.on("error", reject);
  socket.on("connect", () => socket.write(typeof payload === "string" ? payload : JSON.stringify(payload) + "\n"));
  socket.on("data", chunk => {
    buffer += chunk;
    if (buffer.includes("\n")) { socket.destroy(); resolve(JSON.parse(buffer.split("\n")[0])); }
  });
});

const env = { ...process.env, PIBROWSE_STATE: STATE };
const pibrowse = (...args) =>
  new Promise((resolve) =>
    execFile("bin/pibrowse.mjs", args.map((a) => (typeof a === "string" ? a : JSON.stringify(a))), { env },
      (err, stdout) => resolve({ code: err?.code ?? 0, ...JSON.parse(stdout) })));
const ok = async (op) => {
  const r = await pibrowse(op);
  if (!r.ok) throw new Error(`${JSON.stringify(op)} -> ${JSON.stringify(r)}`);
  return r.ok;
};
const value = async (fn) => (await ok({ op: "eval", function: fn })).value;
const snapshot = async () => (await ok({ op: "snapshot", format: "text" })).text;
const refOf = (text, line) => text.split("\n").find((l) => l.includes(line))?.match(/\[(e[\w-]+)\]/)?.[1];

let failures = 0;
const check = (cond, what) => {
  console.log(`${cond ? "ok  " : "FAIL"} ${what}`);
  if (!cond) failures++;
};

const demo = spawn(process.execPath, ["demo/serve.mjs"], { env: { ...env, DEMO_PORT: "0" }, stdio: ["ignore", "pipe", "inherit"] });
await new Promise((resolve, reject) => {
  const timer = setTimeout(() => reject(new Error("demo did not start")), 5000);
  demo.stdout.on("data", data => {
    const match = String(data).match(/http:\/\/127\.0\.0\.1:\d+/);
    if (match) { URL_ = match[0] + "/"; clearTimeout(timer); resolve(); }
  });
  demo.once("error", reject);
});
let pid;
try {
  const up = await pibrowse("--up", "--url", URL_);
  pid = up.ok?.pid;
  check(up.ok?.url === URL_, "--up --url answers once the page loaded");

  const state = await ok({ op: "state" });
  check(state.url === URL_ && state.width === 1280 && state.loading === false && state.shown, "state reports the page");

  let text = await snapshot();
  const name = refOf(text, 'textbox "Your name"');
  check(name && refOf(text, 'button "increase"') && !text.includes("Confirm"),
    "snapshot has refs, reaches shadow DOM, prunes the closed modal");

  await ok({ op: "act", action: "fill", ref: name, text: "Ada" });
  await ok({ op: "act", action: "fill", ref: name, text: "Grace" });
  check(await value("() => document.getElementById('name').value") === "Grace", "fill replaces the field's value");

  await ok({ op: "act", action: "press", ref: name, keys: ["Backspace", "y"] });
  check(await value("() => document.getElementById('name').value") === "Gracy", "press sends named keys and characters");

  await ok({ op: "act", action: "select", ref: refOf(text, 'combobox "Favourite language"'), text: "rust" });
  await ok({ op: "act", action: "check", ref: refOf(text, 'checkbox "I am watching') });
  await ok({ op: "act", action: "click", ref: refOf(text, 'button "Submit form"') });
  check(await value("document.getElementById('out').textContent") === "Hello Gracy, you like rust. (submitted)"
    && (await value("document.getElementById('log').textContent")).includes("isTrusted=true"),
    "select, check and a trusted click submit the form");

  await ok({ op: "act", action: "click", ref: refOf(text, 'button "increase"') });
  check(await value("() => document.getElementById('widget').shadowRoot.getElementById('val').textContent") === "1",
    "click inside shadow DOM");

  await ok({ op: "act", action: "click", ref: refOf(text, 'button "Open modal"') });
  text = await snapshot();
  await ok({ op: "act", action: "click", ref: refOf(text, 'button "Confirm"') });
  check(await value("document.getElementById('out').textContent") === "Modal confirmed", "modal opens, shows in snapshot, confirms");

  await value(`() => {
    const field = document.getElementById('name');
    field.replaceWith(field.cloneNode(true));
  }`);
  await ok({ op: "act", action: "fill", ref: name, text: "Recovered" });
  check(await value("document.getElementById('name').value") === "Recovered", "refs recover an unambiguous replacement");
  await value(`() => {
    const field = document.getElementById('name');
    field.replaceWith(field.cloneNode(true), field.cloneNode(true));
  }`);
  check((await pibrowse({op: "act", action: "fill", ref: name, text: "Wrong"})).error?.kind === "not_found",
    "ref recovery refuses ambiguous replacements");
  await value(`() => {
    const box = document.createElement('div');
    box.id = 'scroller'; box.setAttribute('role', 'listbox'); box.setAttribute('aria-label', 'Scroll test');
    box.style.cssText = 'height:100px;overflow:auto';
    box.innerHTML = '<div style="height:1000px">scroll contents</div>';
    document.body.appendChild(box);
  }`);
  const scrollRef = refOf(await snapshot(), 'listbox "Scroll test"');
  await ok({ op: "act", action: "scroll", ref: scrollRef, dy: 80 });
  check(await value("document.getElementById('scroller').scrollTop") === 80, "ref scroll targets the container");

  for (const bad of [
    {op: "viewport", width: 100000, height: 800}, {op: "goto"},
    {op: "nav", go: "wrong"}, {op: "eval", function: "1", timeout: -1},
    {op: "snapshot", depth: 1.5}, {op: "snapshot", surprise: true},
    {op: "viewport", width: true, height: 800},
    {op: "create", show: "false"}, {op: "create", profile: "../escape"},
    {op: "files", paths: [true]}, {op: "wait", state: "visible"},
    {op: "input", events: [{type: "wheel", dy: 1e30}]},
  ]) {
    assert.equal(parseOp(JSON.stringify(bad)).error?.kind, "invalid");
    assert.equal((await raw(bad)).error?.kind, "invalid");
  }
  check(true, "CLI and native boundary reject invalid fields and limits");
  check((await raw("x".repeat(1_048_577))).error?.kind === "invalid", "oversized socket request is rejected");

  const slow = pibrowse({op: "eval", function: "() => new Promise(r => setTimeout(() => { window.ordered = 1; r(1); }, 250))"});
  await new Promise(r => setTimeout(r, 80));
  const ordered = pibrowse({op: "eval", function: "window.ordered"});
  await slow;
  check((await ordered).ok?.value === 1, "async operations execute in order");
  const blocker = pibrowse({op: "eval", function: "() => new Promise(r => setTimeout(r, 400))"});
  await new Promise(r => setTimeout(r, 80));
  const expired = await pibrowse({op: "eval", function: "window.shouldNotRun = true", timeout: 0.1});
  await blocker;
  check(expired.error?.kind === "timeout" && await value("window.shouldNotRun === undefined"),
    "expired queued work is removed without executing");
  const timeout = await pibrowse({op: "eval", function: "() => new Promise(r => setTimeout(() => { window.late = 7; r(7); }, 300))", timeout: 0.1});
  check(timeout.error?.kind === "timeout" && await value("window.late") === 7, "deadline replies once and keeps the lane until late work finishes");

  await value("() => { window.pickedClicks = 0; document.getElementById('reset').onclick = () => window.pickedClicks++; setTimeout(() => document.getElementById('reset').click(), 700); }");
  const picked = await ok({op: "pick", timeout: 3});
  check(picked.picked?.selector === "#reset" && picked.picked?.ref && await value("window.pickedClicks") === 0,
    "picker returns an actionable ref and suppresses the page click");
  await ok({op: "act", action: "click", ref: picked.picked.ref});
  check(await value("window.pickedClicks") === 1, "picked ref works with native act");
  const picking = pibrowse({op: "pick", timeout: 3});
  await new Promise(r => setTimeout(r, 300));
  await ok({op: "cancelPick"});
  check((await picking).ok?.cancelled === true, "picker can be cancelled through the control lane");
  await value("() => setTimeout(() => window.dispatchEvent(new KeyboardEvent('keydown', {key:'Escape'})), 700)");
  check((await ok({op: "pick", timeout: 3})).cancelled === true, "Escape cancels the picker");
  check((await pibrowse({op: "pick", timeout: 0.1})).error?.kind === "timeout", "picker deadline is enforced");
  check((await snapshot()).includes("document"), "picker timeout releases the operation lane");

  check(JSON.stringify(await value("[1, 2].map((x) => x * 2)")) === "[2,4]", "eval runs an expression containing an arrow");

  const bad = await pibrowse({ op: "act", action: "fill", ref: name });
  const unknown = await pibrowse({ op: "nope" });
  const stale = await pibrowse({ op: "act", action: "click", ref: "e999" });
  check(bad.code === 1 && bad.error.kind === "invalid" && unknown.error.kind === "invalid" && stale.error.kind === "not_found",
    "bad ops answer invalid, a stale ref answers not_found");
  check((await pibrowse({op: "eval", function: "() => (window.never = new Promise(() => {}))", timeout: 0.1})).error?.kind === "timeout",
    "never-resolving JavaScript has a bounded reply");
  const behindStuck = await pibrowse({op: "eval", function: "1", timeout: 0.1});
  const liveControl = await ok({op: "ping"});
  check(behindStuck.error?.kind === "timeout" && liveControl.pid === pid,
    "blocked operation lane retains responsive controls and queued deadlines");
} catch (e) {
  check(false, e.message);
} finally {
  const down = await pibrowse("--down");
  await new Promise((r) => setTimeout(r, 500));
  let alive = false;
  try { process.kill(pid, 0); alive = true; } catch {}
  check(down.ok?.stopped && !alive && !fs.existsSync(`${STATE}/panel.sock`), "--down quits the panel and removes its socket");
  demo.kill();
}
console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
