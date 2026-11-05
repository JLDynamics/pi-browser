#!/usr/bin/env node
import {execFile, spawn} from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import assert from 'node:assert/strict';
import {parseOp} from './lib/protocol.mjs';

const state = fs.mkdtempSync(path.join(os.tmpdir(), 'pibrowse-windows-'));
const env = {...process.env, PIBROWSE_STATE:state};
const pause = ms => new Promise(r => setTimeout(r, ms));
const call = op => new Promise((resolve, reject) => execFile('bin/pibrowse.mjs', [JSON.stringify(op)], {env}, (error, out) => {
  try { resolve(JSON.parse(out)); } catch { reject(new Error(out || error?.message)); }
}));
const ok = async op => { const r = await call(op); assert.ok(r.ok, JSON.stringify({op, reply:r})); return r.ok; };
let checks = 0;
const check = (value, label) => { assert.ok(value, label); checks++; console.log('ok  ', label); };
const same = (a,b) => ['x','y','w','h'].every(k => Math.abs(a[k]-b[k]) < 1);
const demo = spawn(process.execPath, ['demo/serve.mjs'], {env:{...env, DEMO_PORT:'0'}, stdio:['ignore','pipe','inherit']});
try {
  const url = await new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('demo startup')),5000);
    demo.stdout.on('data', data => { const m=String(data).match(/http:\/\/127\.0\.0\.1:\d+/); if(m){clearTimeout(timer);resolve(m[0]+'/');} });
    demo.once('error', reject);
  });
  const page = (await ok({op:'create',url,profile:'window-test',owner:'windows',show:true})).page;
  const P = op => ok({...op,page,owner:'windows'});
  const raw = op => call({...op,page,owner:'windows'});
  const geometry = () => P({op:'geometry'});
  const viewport = () => P({op:'eval',function:'({width:innerWidth,height:innerHeight})'}).then(x=>x.value);
  const initial = await geometry();
  const initialViewport = await viewport();
  const expanded = await P({op:'window',action:'expand'});
  check(expanded.expanded && same(expanded.window,expanded.screen), 'expand fills the available screen');
  check(JSON.stringify(await viewport()) === JSON.stringify(initialViewport), 'expansion preserves the logical page viewport');
  const restored = await P({op:'window',action:'restore'});
  check(!restored.expanded && same(initial.window,restored.window), 'restore returns to the exact previous frame');
  await P({op:'window',action:'restore'});
  check(same(initial.window,(await geometry()).window), 'restore is idempotent');
  await P({op:'resize',size:'medium'});
  const medium = await geometry();
  await P({op:'window',action:'toggle'});
  const toggle = await P({op:'window',action:'toggle'});
  check(same(medium.window,toggle.window), 'toggle remembers a resized window frame');
  await P({op:'window',action:'toolbar',enabled:true});
  const toolbarViewport = await viewport();
  check((await geometry()).toolbar && Math.abs(toolbarViewport.width-initialViewport.width)<=1 && Math.abs(toolbarViewport.height-initialViewport.height)<=1,
    `navigation toolbar preserves the logical viewport (${JSON.stringify(initialViewport)} → ${JSON.stringify(toolbarViewport)})`);
  await P({op:'window',action:'toolbar',enabled:false});
  check(!(await geometry()).toolbar, 'navigation toolbar can be hidden');
  for (const corner of ['top-left','top-right','bottom-left','bottom-right']) {
    const g = await P({op:'window',action:'place',corner});
    const x = corner.endsWith('left') ? g.screen.x+12 : g.screen.x+g.screen.w-g.window.w-12;
    const y = corner.startsWith('top') ? g.screen.y+g.screen.h-g.window.h-12 : g.screen.y+12;
    check(Math.abs(g.window.x-x)<1 && Math.abs(g.window.y-y)<1, `place snaps to ${corner}`);
  }
  await P({op:'window',action:'float',enabled:false});
  check(!(await geometry()).floating, 'always-on-top can be disabled');
  await P({op:'window',action:'float',enabled:true});
  check((await geometry()).floating, 'always-on-top can be restored');
  check((await P({op:'openExternal',preview:true})).url === url, 'external-browser preview validates the current HTTP URL without launching');
  check((await call({op:'window',page,action:'toggle'})).error?.kind === 'busy', 'window operations respect page ownership');
  for (const op of [{op:'window',action:'place'}, {op:'window',action:'float'}, {op:'window',action:'toolbar',enabled:'true'}]) {
    check(parseOp(JSON.stringify(op)).error?.kind === 'invalid', 'window action requirements are validated');
  }

  await P({op:'goto',url:url+'?first'});
  await P({op:'goto',url:url+'?second'});
  await P({op:'nav',go:'back'});
  check((await P({op:'state'})).url === url+'?first', 'navigation back works with window chrome enabled');
  await P({op:'nav',go:'forward'});
  check((await P({op:'state'})).url === url+'?second', 'navigation forward works with window chrome enabled');
  check((await raw({op:'goto',url:'http://127.0.0.1:1/',timeout:2})).error != null, 'failed navigation returns an error');
  check((await geometry()).errorVisible, 'failed navigation exposes the error banner');
  await P({op:'window',action:'dismissError'});
  check(!(await geometry()).errorVisible, 'error banner can be dismissed');
  await raw({op:'nav',go:'reload',timeout:2});
  check((await geometry()).errorVisible, 'retry attempts the failed URL and shows a fresh error');
  await P({op:'goto',url});
  check(!(await geometry()).errorVisible, 'successful navigation clears the error banner');

  await P({op:'window',action:'toolbar',enabled:true});
  await P({op:'window',action:'float',enabled:false});
  await P({op:'resize',size:'card'});
  await P({op:'window',action:'place',corner:'bottom-left'});
  const savedFrame = (await geometry()).window;
  await P({op:'window',action:'expand'});
  await P({op:'hide'});
  check(!(await P({op:'state'})).shown, 'hide works with expanded window chrome');
  await P({op:'show'});
  check((await P({op:'state'})).shown && (await geometry()).expanded, 'show retains the current expansion state');

  const stuck = raw({op:'eval',function:'() => (window.never = new Promise(() => {}))',timeout:10});
  await pause(200);
  await P({op:'hide'}); await P({op:'show'});
  check((await P({op:'state'})).shown, 'hide/show remain responsive during a stuck page promise');
  check((await P({op:'window',action:'restore'})).expanded === false, 'presentation controls remain responsive during a stuck promise');
  await P({op:'close'});
  check((await stuck).error?.kind === 'not_found', 'closing from an expanded session ends pending work');
  await ok({op:'quit'}); await pause(500);
  check((await ok({op:'blocks'})).blocks.length===0, 'restart does not reopen pages or restore ownership');
  const fresh = await ok({op:'create',profile:'window-test'});
  const g = await ok({op:'geometry',page:fresh.page});
  check(same(g.window,savedFrame) && !g.expanded, 'preferences restore the normal frame, not expanded state');
  check(g.toolbar && !g.floating, 'toolbar and always-on-top preferences persist');
  check(fresh.owner === null && fresh.url === 'about:blank', 'new page does not restore a previous URL or owner');
  check((await call({op:'openExternal',page:fresh.page,preview:true})).error?.kind === 'invalid', 'non-HTTP pages cannot launch external applications');
  console.log(`${checks} window checks passed`);
} finally {
  await call({op:'quit'}).catch(()=>{});
  demo.kill();
}
