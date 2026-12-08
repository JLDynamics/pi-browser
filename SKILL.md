---
name: pi-browser
description: Drive native WKWebView pages from agents - open isolated browser sessions, read DOM accessibility snapshots with stable refs, click/fill/press, upload/download, and hand control to the human. Use for live pages, logged-in sessions, JS-rendered content, and forms.
---

# pi-browser

Native macOS browser cards controlled by JSON operations. CLI:
`~/Documents/pi-browser/bin/pibrowse.mjs`. Every op answers `{"ok":…}` or
`{"error":{"kind","message"}}`; errors exit 1. Kinds include `invalid`,
`not_found`, `failed`, `timeout`, `busy`, and `unsupported`.

## Start a task

```sh
PIBROWSE="$HOME/Documents/pi-browser/bin/pibrowse.mjs"
"$PIBROWSE" '{"op":"create","url":"https://example.com","owner":"my-task","profile":"work","show":true}'
# Save the returned page ID; substitute it for PAGE below.
"$PIBROWSE" '{"op":"snapshot","page":"PAGE","format":"text","nodes":60}'
"$PIBROWSE" '{"op":"act","page":"PAGE","owner":"my-task","action":"click","ref":"RETURNED_REF"}'
"$PIBROWSE" '{"op":"close","page":"PAGE","owner":"my-task"}'
```

Pi and OpenCode load this shared skill and use the same CLI/native implementation.
Use the absolute CLI path above; a `pibrowse` command on PATH is not required.
OpenCode's built-in Chromium `browser` tools are separate: when asked for
pi-browser, use this skill's CLI rather than silently substituting that browser.

- **Create a page for your task.** `create` allocates a distinct page, visible by
  default (`show:true`). Use `show:false` only for explicitly requested background
  work. Up to 16 pages exist. Include `page` on subsequent calls and your
  `owner` on mutations/waits/control responses. IDs are opaque and process-scoped.
- `blocks` lists every page. Page queues are independent; native input shares a
  focus lane. Snapshot/eval can work hidden; native input and picking may show
  the page. Another task's ownership must not be bypassed.
- For old single-page workflows, `--up --url URL` and calls without `page` use
  `main`. `open` reuses that page. `close` without `page` only hides it; explicit
  `close` destroys its page. `hide` always preserves it. `--down` quits **all**
  pages: do not use it to clean up your one task when other tasks are active.
- Profiles persist. Same profile name in the same state dir shares logins;
  different names isolate storage. Default is `default`; named profiles require
  macOS 14+. Never use a personal browser profile.

## Operations

Full field types: `lib/protocol.json`. Every native op accepts `timeout` in seconds
(0.05–120, default 20). Page operations accept `page?`, `owner?` unless global.

| op | fields / behavior |
|---|---|
| `create` | `url?`, `show?`, `profile?`, `owner?`; returns page metadata |
| `blocks` | global registry; returns `version:2` and `blocks` |
| `open`, `show` | `url?`; reuse/show the target page |
| `hide` | hide, keep alive |
| `close` | explicit page: destroy; omitted page: legacy hide |
| `goto` | `url`; waits for WebKit loading |
| `nav` | `go`: back, forward, reload, stop |
| `wait` | `selector?`, `state?`, `url?`, `text?`, `predicate?`; see below |
| `state` | URL/title/loading, dimensions, shown/focused, owner/profile/control, pending dialog/chooser |
| `snapshot` | `root?` ref or CSS, `depth?`, `nodes?` (400, max 3000), `mode?`, `format?` text/tree |
| `act` | `action`, `ref?`, plus `text`, `keys`, `dx`, `dy` as needed |
| `eval` | `function`: JS function, expression or statements; promises awaited |
| `input` | `events`: mouse/wheel/key/text objects; max 1000 |
| `capture` | `format?` png/jpeg; base64 data and dimensions. Pass `--out FILE` to save the image and get its path instead |
| `events` | `from?`; navigation, responses, dialogs, control, download events |
| `viewport` | `width`, `height`, each 80–4096 CSS pixels |
| `resize` | `size`: card, medium, full (window size, not page size) |
| `pick` | hover highlight; click selects without activating; Escape cancels |
| `cancelPick` | cancel a pending picker; idempotent |
| `acquire` | `owner?`; reserve and drive an idle page |
| `release` | restore human control, clear owner/policies; busy if work is active |
| `dialogs` | `policy`: default (hold for response), accept, dismiss |
| `respondDialog` | `accept`, `text?`; resolve pending alert/confirm/prompt |
| `upload` | `ref`, `paths`: absolute readable regular files; click and supply chooser |
| `files` | `paths`: answer pending chooser; empty list cancels |
| `downloads` | list records, or set `enabled?`, absolute `directory?` |
| `window` | `action`: expand, restore, toggle, place (`corner`), float/toolbar (`enabled`), dismissError |
| `openExternal` | opens current HTTP/HTTPS URL in default browser; `preview:true` validates without opening |
| `copyURL` | writes current URL to the system clipboard |
| `geometry`, `ping` | geometry includes window/restore/screen frames and chrome state; ping reports pid/version |
| `quit` | global process shutdown; closes every page |

## Rules for acting

- **Snapshot first; never guess a ref.** Refs are opaque, page/document-scoped,
  and must not be reused after a new document loads. Unambiguous re-rendered
  controls can be recovered by fingerprint; ambiguous matches fail.
- `act` actions: `click`, `dblclick`, `hover`, `fill` (`text`), `press` (`keys`),
  `select` (`text` = option value), `check`, `uncheck`, `scroll` (`dx`, `dy`).
  No-ref scroll targets the page; ref scroll targets that element.
- Native clicks/text behave like real input. `fill` replaces existing contents.
  `press` accepts a chord or list: `"Enter"`, `"Meta+a"`, `["Backspace","x"]`.
- `pick` returns `{picked:{ref,selector,tag,role,name,text,value?,box},url,title}`
  or `{cancelled:true,url,title}`. Ask the human to select an element when needed.
  Use its ref, not its descriptive selector. Other page work queues behind pick;
  cancel it before trying another action on the same page.
- `wait` conditions are ANDed and polled: selector state is present/visible/hidden/
  absent; URL is exact; text is a substring of the selected element or body.
  Predicate is a JS function/expression with promises awaited. Without conditions,
  wait only watches loading, not SPA/network readiness. `state` requires selector.

## Window UI

Cards provide a clickable/draggable title, status/attention button, expand/restore,
overflow menu and Hide. **⌘L** reveals the address row; **Escape** leaves editing,
**⌘[ / ⌘]** navigate, **⌘R** reloads/stops, **⇧⌘F** expands/restores, and **⌘W**
hides. Address entry is HTTP/HTTPS only. The optional toolbar has navigation and
external-open controls; an error banner provides Retry/dismissal.

The overflow menu exposes URL copy/external open, size/corner placement,
always-on-top, handoff, page switching and a confirmed destructive Close Page.
A menu-bar page switcher recovers hidden windows even when no card is shown.
Human navigation requires finishing active work and releasing agent control;
window presentation does not silently acquire it. Attention opens pending dialog
or file-selection UI. External opening does not transfer login cookies and asks
the human to confirm when launched from the UI. An explicit protocol call opens
directly, so do not call it without task authorization.

`window` operations accept `page`/`owner` as usual. Corner names are `top-left`,
`top-right`, `bottom-left`, `bottom-right`. Expand/restore preserves the configured
page viewport and remembers the previous frame; float/toolbar change presentation
only. Window controls can run while JS is pending, but return `busy` during native
input to avoid moving its target. Hide/show and read-only controls stay responsive.
Preferences save normal frame, toolbar and floating state only—never previous URLs
or ownership. Conventional viewport sizes avoid fractional WebKit layout drift;
unusual dimensions can still round by a CSS pixel.

## Handoff and files

`state.control` is `agent`, `awaiting-human`, or `human`; the title bar also shows
it. Driven default-policy dialogs wait for `respondDialog`, which can run while
an eval is blocked. File choosers expose `state.fileChooser` and accept `files`.
Do not approve a confirm or upload personal files without task authorization.

For human handoff, finish pending work, then `release`. It shows the page, clears
ownership, restores native human dialog handling, resets policy, and disables/
cancels automatic downloads. `acquire` resumes driving. Ordinary mutations can
also drive an unowned human page; snapshots do not. Ownership is a coordination
mechanism, not a security boundary or protection against the local user.

Downloads are off by default. Enable only when needed, with an absolute directory
(or default `<state>/downloads`). Files use unique prefixes, never overwrite an
existing file, and emit completion/failure events. Poll `downloads` for final
status/path before reading a file. Upload via `upload` or answer a pending chooser
with `files`; lists max out at 100 paths. Downloads are not resumable.

## Failure recovery

Operations on one page run in order. Deadlines include queue time; expired queued
work never executes. Arbitrary JS may still finish after a timeout, so its lane
stays occupied until its callback completes. Native controls, dialog/file
responses, picker cancellation and other pages stay available. If a promise never
resolves, explicitly close that page rather than quitting everybody's session.
Handoff refuses to race active work; cancel/resolve it or destroy the page.

Socket requests are limited to 1 MiB. `eval` must return JSON-serialisable values;
DOM nodes are not valid responses. Snapshot traverses open shadow roots but does
not enter iframe documents or closed shadow roots. Popups reuse the same page.

After source changes: `make`; restart the relevant panel to load the binary.
`PIBROWSE_STATE` selects the state directory; normal logs are `state/panel.log`.
