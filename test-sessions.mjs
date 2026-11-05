#!/usr/bin/env node
import { execFile, spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import assert from 'node:assert/strict';

const state = fs.mkdtempSync(path.join(os.tmpdir(), 'pibrowse-sessions-'));
const env = {...process.env, PIBROWSE_STATE: state};
const pause = ms => new Promise(r => setTimeout(r, ms));
const call = op => new Promise((resolve, reject) => execFile('bin/pibrowse.mjs', [JSON.stringify(op)], {env}, (error, out) => {
  try { resolve(JSON.parse(out)); } catch { reject(new Error(out || error?.message)); }
}));
const ok = async op => {
  const result = await call(op);
  assert.ok(result.ok, `${JSON.stringify(op)} => ${JSON.stringify(result)}`);
  return result.ok;
};
let checks = 0;
const check = (condition, label) => { assert.ok(condition, label); checks++; console.log('ok  ', label); };
const until = async (predicate, label) => {
  for (let i = 0; i < 60; i++) { const value = await predicate(); if (value) return value; await pause(100); }
  throw new Error('timed out: ' + label);
};
const demo = spawn(process.execPath, ['demo/serve.mjs'], {env:{...env, DEMO_PORT:'0'}, stdio:['ignore','pipe','inherit']});
let url;
try {
  url = await new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('demo startup')), 5000);
    demo.stdout.on('data', data => {
      const match = String(data).match(/http:\/\/127\.0\.0\.1:\d+/);
      if (match) { clearTimeout(timer); resolve(match[0] + '/'); }
    });
    demo.once('error', reject);
  });
  const a = await ok({op:'create', url, owner:'agent-a', profile:'work'});
  const b = await ok({op:'create', url, owner:'agent-b', profile:'private', show:false});
  const A = op => ok({...op, page:a.page, owner:'agent-a'});
  const B = op => ok({...op, page:b.page, owner:'agent-b'});
  const av = fn => A({op:'eval', function:fn}).then(x => x.value);
  const bv = fn => B({op:'eval', function:fn}).then(x => x.value);
  check(a.page !== b.page && a.shown && !b.shown, 'create defaults to visible and honors explicit show:false');
  check((await ok({op:'blocks'})).blocks.length === 2, 'blocks lists the page registry without creating main');
  check((await call({op:'goto', page:a.page, url})).error?.kind === 'busy', 'owner is required for mutations on a leased page');
  check((await call({op:'close', page:a.page, owner:'agent-b'})).error?.kind === 'busy', 'another owner cannot close the page');

  const treeA = await A({op:'snapshot', format:'text'});
  const ref = treeA.text.match(/textbox "Your name" \[(e[\w-]+)\]/)?.[1];
  await B({op:'snapshot'});
  check((await call({op:'act', page:b.page, owner:'agent-b', action:'click', ref})).error?.kind === 'not_found', 'refs cannot cross page boundaries');
  await A({op:'goto', url});
  const currentTree = await A({op:'snapshot', format:'text'});
  const currentRef = currentTree.text.match(/textbox "Your name" \[(e[\w-]+)\]/)?.[1];
  const bTree = await B({op:'snapshot', format:'text'});
  const bRef = bTree.text.match(/textbox "Your name" \[(e[\w-]+)\]/)?.[1];
  await Promise.all([
    A({op:'act', action:'fill', ref:currentRef, text:'Page A'}),
    B({op:'act', action:'fill', ref:bRef, text:'Page B'}),
  ]);
  check(await av("document.getElementById('name').value") === 'Page A' && await bv("document.getElementById('name').value") === 'Page B',
    'concurrent native fills share focus safely without crossing pages');
  check((await call({op:'act', page:a.page, owner:'agent-a', action:'click', ref})).error?.kind === 'not_found', 'refs cannot cross navigation boundaries');

  await av("() => { localStorage.setItem('profile-test', 'work'); document.cookie = 'session=work; path=/'; }");
  check(await bv("localStorage.getItem('profile-test')") === null, 'different named profiles isolate storage');
  const shared = await ok({op:'create', url, profile:'work'});
  check((await ok({op:'eval', page:shared.page, function:"localStorage.getItem('profile-test')"})).value === 'work', 'same named profile shares storage');
  await ok({op:'close', page:shared.page});

  const slow = A({op:'eval', function:'() => new Promise(r => setTimeout(() => r(1), 1500))'});
  const start = Date.now();
  check(await bv('21 * 2') === 42 && Date.now() - start < 1200, 'different pages have independent operation lanes');
  await slow;

  await av("() => setTimeout(() => { const el = document.createElement('div'); el.id='ready'; el.innerText='loaded'; document.body.appendChild(el); }, 350)");
  check((await A({op:'wait', selector:'#ready', state:'visible', text:'loaded'})).matched, 'wait polls selector visibility and text');
  check((await A({op:'wait', url, predicate:'() => document.title.includes("demo")'})).matched, 'wait supports URL and JavaScript predicates');
  check((await call({op:'wait', page:a.page, owner:'agent-a', selector:'#never', timeout:0.15})).error?.kind === 'timeout', 'condition wait has a bounded deadline');
  check(await av('2') === 2, 'timed-out condition polling frees its operation lane');

  const confirmation = A({op:'eval', function:'() => confirm("Proceed?")'});
  await until(async () => (await A({op:'state'})).dialog?.kind === 'confirm', 'pending confirm');
  check((await A({op:'state'})).control === 'awaiting-human', 'driven dialogs expose awaiting-human state');
  await A({op:'respondDialog', accept:false});
  check((await confirmation).value === false, 'dialog control lane responds while eval is awaiting');
  const prompt = A({op:'eval', function:'() => prompt("Name?", "default")'});
  await until(async () => (await A({op:'state'})).dialog?.kind === 'prompt', 'pending prompt');
  await A({op:'respondDialog', accept:true, text:'Ada'});
  check((await prompt).value === 'Ada', 'prompt responses return supplied text');
  await A({op:'dialogs', policy:'dismiss'});
  check(await av('() => confirm("No")') === false, 'explicit dismiss policy resolves dialogs');
  await av('() => setTimeout(() => confirm("Human dialog"), 500)');
  const released = await A({op:'release'});
  check(released.control === 'human' && released.owner === null && released.driven === false, 'release clears ownership and restores human control');
  await until(async () => (await ok({op:'state', page:a.page})).dialog?.message === 'Human dialog', 'human dialog sheet');
  check((await ok({op:'state', page:a.page})).control === 'human', 'released page retains human control when a real dialog opens');
  await ok({op:'respondDialog', page:a.page, accept:false});
  await ok({op:'acquire', page:a.page, owner:'new-owner'});
  check((await call({op:'eval', page:a.page, owner:'agent-a', function:'1'})).error?.kind === 'busy', 'old owner cannot mutate after reacquisition');
  await ok({op:'release', page:a.page, owner:'new-owner'});
  await ok({op:'acquire', page:a.page, owner:'agent-a'});
  const resetDialog = A({op:'eval', function:'() => confirm("Policy reset?")'});
  await until(async () => (await A({op:'state'})).dialog != null, 'reset policy');
  await A({op:'respondDialog', accept:true});
  check((await resetDialog).value === true, 'handoff resets the automation dialog policy');

  const file = path.join(state, 'upload.txt');
  fs.writeFileSync(file, 'upload fixture');
  await av(`() => { const el=document.createElement('input'); el.type='file'; el.id='upload'; el.setAttribute('aria-label','Upload fixture'); document.body.prepend(el); }`);
  const uploadTree = await A({op:'snapshot', root:'#upload', format:'text'});
  const uploadRef = uploadTree.text.match(/\[(e[\w-]+)\]/)?.[1];
  check((await A({op:'upload', ref:uploadRef, paths:[file]})).count === 1, 'upload supplies files through the native file chooser');
  check(await av("document.getElementById('upload').files[0].name") === 'upload.txt', 'page receives the uploaded file');
  await A({op:'act', action:'click', ref:uploadRef});
  await until(async () => (await A({op:'state'})).fileChooser, 'pending chooser');
  await A({op:'files', paths:[]});
  check((await A({op:'state'})).fileChooser === false, 'pending file chooser can be cancelled');
  check((await call({op:'upload', page:a.page, owner:'agent-a', ref:uploadRef, paths:['relative.txt']})).error?.kind === 'invalid', 'uploads reject invalid paths');

  const directory = path.join(state, 'downloads');
  await A({op:'downloads', enabled:true, directory});
  await av(`() => { const a=document.createElement('a'); a.href=${JSON.stringify(url + 'download')}; a.download='fixture.txt'; document.body.appendChild(a); a.click(); }`);
  const completed = await until(async () => (await A({op:'downloads'})).downloads.find(d => d.status === 'completed'), 'download completion');
  check(fs.readFileSync(completed.path, 'utf8') === 'pi-browser download fixture\n', 'downloads write bytes and report completion');
  check((await A({op:'events'})).events.some(e => e.type === 'download' && e.status === 'completed'), 'download completion emits an event');
  await av(`() => { const a=document.createElement('a'); a.href=${JSON.stringify(url + 'slow-download')}; a.download='slow.bin'; document.body.appendChild(a); a.click(); }`);
  const transferring = await until(async () => (await A({op:'downloads'})).downloads.find(d => d.status === 'downloading'), 'slow download start');
  const stopped = await A({op:'downloads', enabled:false});
  check(stopped.downloads.find(d => d.id === transferring.id)?.status === 'failed', 'disabling downloads cancels transfers and finalizes their records');
  await A({op:'downloads', enabled:true, directory});
  await A({op:'release'});
  check((await ok({op:'downloads', page:a.page})).enabled === false, 'handoff disables automatic downloads');
  await ok({op:'acquire', page:a.page, owner:'agent-a'});

  await A({op:'show'});
  await A({op:'hide'});
  check((await A({op:'state'})).shown === false, 'hide preserves a live page');
  check(await av('6 * 7') === 42, 'hidden page remains usable for JavaScript');
  const inFlight = call({op:'eval', page:a.page, owner:'agent-a', function:'() => (window.never = new Promise(() => {}))', timeout:10});
  await pause(200);
  check((await call({op:'release', page:a.page, owner:'agent-a'})).error?.kind === 'busy', 'handoff refuses to race active work');
  await A({op:'close'});
  check((await inFlight).error?.kind === 'not_found', 'closing a page terminates pending operation replies');
  check((await call({op:'state', page:a.page})).error?.kind === 'not_found', 'closed explicit page IDs never silently resurrect');
  check(await bv('42') === 42, 'closing a stuck page does not affect another page');
  await B({op:'close'});
  check((await ok({op:'blocks'})).blocks.length === 0, 'all pages can be destroyed independently');
  check((await call({op:'create', profile:'../escape'})).error?.kind === 'invalid', 'profile names reject path traversal');
  check((await call({op:'create', url:'http://127.0.0.1:1/', timeout:1})).error != null && (await ok({op:'blocks'})).blocks.length === 0,
    'failed creation cleans up its page registry entry');
  check((await ok({op:'state'})).page === 'main', 'legacy calls lazily recreate the default page');
  await ok({op:'close'});
  check((await ok({op:'state'})).shown === false, 'legacy close still hides rather than destroys main');

  // Verify the mapping survives the native process, not just concurrent views.
  await ok({op:'quit'});
  await pause(500);
  const reopened = await ok({op:'create', url, profile:'work'});
  check((await ok({op:'eval', page:reopened.page, function:"localStorage.getItem('profile-test')"})).value === 'work', 'named profile survives a process restart');
  console.log(`${checks} session checks passed`);
} finally {
  await call({op:'quit'}).catch(() => {});
  demo.kill();
}
