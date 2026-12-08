# pi-browser

A small native browser for agents: Swift/AppKit + WKWebView, a dependency-free
Node CLI, and a JSON operation protocol. macOS only; Node 22+ and Xcode Command
Line Tools. Named isolated profiles require macOS 14+.

```sh
make
bin/pibrowse.mjs --up --url https://example.com
bin/pibrowse.mjs '{"op":"snapshot","format":"text"}'
bin/pibrowse.mjs --down
make test
```

Install as a Pi skill: `ln -sfn ~/Documents/pi-browser ~/.pi/agent/skills/pi-browser`.
For OpenCode, link the same checkout:
`ln -sfn ~/Documents/pi-browser ~/.config/opencode/skills/pi-browser`.
Both integrations read the shared `SKILL.md` and call `bin/pibrowse.mjs`; there is
no copied browser implementation to update. After skill changes, use OpenCode's
`opencode reload` and verify `opencode api skill.list` includes `pi-browser` with
the current content. OpenCode's built-in Chromium browser is a separate tool;
when the user requests pi-browser, load this skill and use its native CLI.

## Pages and compatibility

Protocol version **2** is reported by `ping` and `blocks`. Legacy calls without
`page` target a lazily created `main` page; legacy `open` reuses it and legacy
`close` only hides it. Existing CLI flags keep those semantics.

For multiple pages, use **`create`**, not `open`:

```sh
bin/pibrowse.mjs '{"op":"create","url":"https://example.com","profile":"work","owner":"researcher","show":true}'
# Returns {ok:{page:"p1-…",block:"p1-…",profile:"work",…}}
bin/pibrowse.mjs '{"op":"blocks"}'
bin/pibrowse.mjs '{"op":"snapshot","page":"p1-…","format":"text"}'
bin/pibrowse.mjs '{"op":"eval","page":"p1-…","owner":"researcher","function":"document.title"}'
bin/pibrowse.mjs '{"op":"show","page":"p1-…","owner":"researcher"}'
bin/pibrowse.mjs '{"op":"hide","page":"p1-…","owner":"researcher"}'
bin/pibrowse.mjs '{"op":"close","page":"p1-…","owner":"researcher"}'
```

Use the actual returned page ID; the ellipsis above is illustrative. Explicit
`close` destroys the page, resolves pending replies with `not_found`, and never
resurrects its ID. `hide` preserves the page. At most 16 pages exist per process.
`create` defaults to visible (`show:true`) across CLI/skill integrations and the
DeepSeek wrapper. Pass `show:false` explicitly for background work; snapshot/eval
work without showing it. Native input and `pick` need a visible window and may
show it; agent input never takes the user's keyboard focus. Popups still navigate
the originating page rather than allocating another page.

Each page has a separate operation queue. Native input additionally shares a
process-wide focus lane, including delayed text insertion, so two agents cannot
steal focus midway through one another's action. Page IDs contain a process
nonce; element refs contain a random document nonce and must be treated as
opaque. Never reuse a ref on another page or after a new document loads.

## Window controls

Each card has a compact header: control/attention indicator, clickable title and
host, expand/restore, an overflow menu, and **Hide**. Drag the title to move the
card; click it or press **⌘L** to reveal and focus the address row. The optional
row provides Back, Forward, Reload/Stop, an HTTP/HTTPS address field, and external
open. It is an address field, not a search-suggestion service. **Escape** cancels
address editing, **⌘[ / ⌘]** navigate, **⌘R** reloads/stops, **⇧⌘F** toggles expansion,
and **⌘W** hides without destroying the session.

The overflow menu offers Copy URL, Open in Default Browser, navigation toolbar,
compact/medium sizing, four corner placements, Always on Top, control handoff,
a Pages submenu, Hide, and a separately confirmed Close Page. External opening
also asks the local human to confirm the destination; it transfers the URL, not
cookies/login state. Only HTTP/HTTPS pages may open externally. Agent protocol
calls explicitly requesting `openExternal` launch directly; `preview:true`
validates/returns the URL without launching. `copyURL` writes the current URL to
the system clipboard.

A menu-bar **pi-browser pages** icon remains available when all cards are hidden.
It lists titles, visibility, owner/control/loading state, and Show/Hide/Close
actions. Showing a card does not acquire control and does not queue behind page
JavaScript. Human navigation refuses to race active work or silently take over
an agent-controlled page: use the status/overflow control-handoff action first.
An orange Attention indicator opens pending dialog/file-selection UI. These
responses use the same handlers as the protocol, not a separate WebKit bypass.

Loading uses a thin progress strip. Navigation failures show a dismissible banner
with Retry, which retries the failed URL rather than the previous successful
page. Back/forward availability follows WebKit history.

Window preferences retain only normal frame, toolbar visibility, and always-on-top
under `<state>/window-preferences/`. The legacy main card has its own preferences;
other cards share the last-used preferences for their profile and cascade newly
created cards to reduce overlap. Hide/show keeps the current frame. Expansion
remembers the exact prior frame and restores it; disconnected-display frames are
clamped to an available screen. These are corner-placement commands, not magnetic
drag snapping. Preferences do **not** reopen URLs, create pages, or restore agent
ownership after restart.

Window sizing leaves the configured logical viewport unchanged. Conventional
integral viewports (including the default 1280×800) use integral-sized fits to
avoid WebKit's one-pixel rounding drift when chrome changes. Unusual fractional
or coprime viewport dimensions remain subject to WebKit rounding.

```json
{"op":"window","page":"p1-…","owner":"agent","action":"toggle"}
{"op":"window","page":"p1-…","owner":"agent","action":"place","corner":"top-right"}
{"op":"window","page":"p1-…","owner":"agent","action":"float","enabled":false}
{"op":"window","page":"p1-…","owner":"agent","action":"toolbar","enabled":true}
{"op":"openExternal","page":"p1-…","owner":"agent","preview":true}
{"op":"copyURL","page":"p1-…","owner":"agent"}
```

`window.action` is `expand`, `restore`, `toggle`, `place` (requires `corner`),
`float`/`toolbar` (require `enabled`), or `dismissError`. Geometry reports expanded,
floating, toolbar/error visibility, screen bounds, and the restore frame. These
presentation operations remain available during pending JS, but geometry changes
return `busy` while native input is in progress. Hide, status and page switching
remain responsive. Both UI and CLI operations enforce the same page lifecycle
and owner checks; explicit local-human handoff/close actions use the page's current
owner and still honor busy checks/confirmation.

## Ownership and human handoff

`create` and `acquire` may reserve a page with an `owner` string. Mutations then
require the same owner; `state`, `snapshot`, `capture`, `events`, `geometry` and
`blocks` remain readable. Wait predicates can execute arbitrary JS, so `wait`
requires the owner too. Ownership is coordination, **not authentication or a
security sandbox**: local users with access to the socket can read pages.

```sh
bin/pibrowse.mjs '{"op":"acquire","page":"p1-…","owner":"agent"}'
bin/pibrowse.mjs '{"op":"release","page":"p1-…","owner":"agent"}'
```

The title bar and `state.control` report `agent`, `awaiting-human` or `human`.
`release` shows the page, clears ownership, resets dialog policy, disables
automatic downloads and cancels active transfers. It refuses with `busy` while
a page operation is active; respond to its pending dialog/chooser, cancel its
picker, or close the page first. A timed-out but still-running promise is still
active. Ordinary mutations automatically drive an unowned human page again;
read-only snapshots do not.

For driven pages, `dialogs.policy:"default"` holds JavaScript dialogs for an
explicit response, rather than silently confirming them. `state.dialog` exposes
the pending dialog. `respondDialog` remains available while an eval is waiting:

```json
{"op":"respondDialog","page":"p1-…","owner":"agent","accept":true,"text":"Ada"}
```

`dialogs` can explicitly choose `accept` or `dismiss`. Released/human pages use
native alert, confirm and prompt sheets. These are true human dialogs, not an
auto-accept policy. Closing/navigating dismisses stale pending requests.

## Picker, waits and files

- `pick` highlights hovered elements and consumes the selection click. Escape or
  `cancelPick` cancels. Returns `{picked:{ref,selector,tag,role,name,text,value?,box},url,title}`
  or `{cancelled:true,url,title}`. Bounds use CSS pixels; selectors are descriptive
  and relative to their DOM root, not cross-shadow-root locators. Password values
  are masked. Other operations on that page queue until the picker finishes.
- `wait` without conditions waits for WebKit loading. Conditions may be combined:
  `selector`, `state` (`present`, `visible`, `hidden`, `absent`), exact `url`,
  substring `text` (within the selector or body), and `predicate` (a JS function
  or expression, promises awaited). Conditions are polled every 100 ms; they are
  not a network-idle guarantee. `state` requires `selector`.
- `upload` takes a snapshot `ref` and `paths` of absolute readable regular files.
  It clicks the target with native input and supplies the next file chooser.
  Invalid paths or selection-count mismatches fail. An ordinary click can also
  open a pending chooser: inspect `state.fileChooser`, then answer with
  `files.paths`; an empty array cancels. Human pages use `NSOpenPanel`.
- `downloads` lists records, or configures `enabled` and an absolute `directory`.
  Downloads are off by default. Enabling without a directory uses
  `<state>/downloads`. Files get a UUID prefix, avoiding overwrite and filename
  traversal. Records/events report `started`, `downloading`, `completed` or
  `failed`; completion includes the destination path. Disabling cancels active
  transfers. Up to 16 transfers run per page and 200 records are retained;
  resumable transfers are not implemented.

```json
{"op":"wait","page":"p1-…","owner":"agent","selector":"#results","state":"visible","text":"Ready","timeout":30}
{"op":"upload","page":"p1-…","owner":"agent","ref":"RETURNED_REF","paths":["/absolute/file.txt"]}
{"op":"downloads","page":"p1-…","owner":"agent","enabled":true,"directory":"/absolute/downloads"}
```

## Profiles and limits

`state/` (or `$PIBROWSE_STATE`) holds the socket, log, default `profile-id.txt`,
`profiles/<name>.txt` mappings, and default downloads. WebKit keeps the actual
persistent website data in its own storage. Profile names are 1–64 ASCII letters,
numbers, underscores or hyphens. The same name in the same state directory shares
logins/storage; different names isolate them. Mappings persist across restarts.
Changing/deleting a mapping creates a new profile, not deletion of old WebKit data.
Never point this tool at a personal browser profile.

The CLI and native boundary validate against `lib/protocol.json`; unknown fields
are errors. Viewports are 80–4096 CSS pixels per dimension; input batches max out
at 1000 events, file lists at 100 paths, request buffers at 1 MiB, concurrent socket
connections at 32, and page queues at 64. Socket permissions are owner-only.

All operations accept `timeout` (seconds, 0.05–120, default 20). Deadlines include
queue time; expired queued work never executes. Arbitrary JS cannot be safely
cancelled: it receives one timeout reply but keeps its page lane until its native
callback completes. Other pages and control operations remain usable. Explicitly
close the stuck page, or quit the process. Read-only native controls are immediate;
`respondDialog`, `files`, `downloads` and `cancelPick` bypass the page queue so they
can resolve pending work. Socket I/O has a 130-second timeout.

## Implementation

```
lib/protocol.json          shared operation schema
lib/protocol.mjs           CLI validation
lib/panel.mjs              process lifecycle and socket client
lib/page.js                isolated-world DOM snapshot, refs, targeting and picker
native/Session.swift       registry, profiles, ownership routing, page destruction
native/Ops.swift           per-page queue, deadlines and operation handlers
native/Validation.swift    native-boundary schema validation and limits
native/Browser.swift       WebKit configuration, navigation, events and JS calls
native/BrowserControl.swift dialogs, chooser, download delegate, human control
native/Transfers.swift     upload/download/dialog operation handlers
native/Input.swift         native input and process-wide focus lane
native/Card.swift          window chrome, shortcuts, geometry and preferences
native/SessionUI.swift     page/status menus and human action routing
native/WindowOps.swift     protocol window, clipboard and external-open handlers
native/Panel.swift         launch wiring and protocol/handler consistency check
native/SocketServer.swift  bounded newline-delimited JSON transport
```

Snapshots are DOM-derived accessibility outlines, not a full native AX dump. Open
shadow roots are traversed; iframe documents and closed shadow roots are not.
Fingerprint recovery can recover an unambiguous replacement node; ambiguous
matches fail. Input uses native AppKit events; select uses DOM events. Navigation
uses WebKit loading state; use condition waits for application readiness.

`lib/page.js` was originally adapted from a script recovered from Tern 0.9.3. Local
changes include fingerprint recovery, document-scoped refs, container scrolling
and the picker. This provenance is **not an open-source license grant**; clarify
redistribution rights before publishing it.

## Tests

`make test` builds and runs the suites with unique state directories and ephemeral
localhost ports, leaving normal profiles/panels alone. `test.mjs` covers the core
input, picker and transport paths. `test-sessions.mjs` covers parallel pages and
native fills, ownership/handoff, pending dialogs, condition waits, native file
uploads, download bytes/events, destruction during pending work, and profile
isolation/persistence. `test-windows.mjs` covers frame/viewport invariants, window
preferences, navigation errors, and responsiveness during pending work.
`tests/window-ui.swift` exercises native widget callbacks, shortcuts, menus and
URL-scheme checks without posting OS input, writing the clipboard or launching
external browsers. These are not screenshot/visual-layout tests.
Picker click/Escape selection is scripted; returned refs
are subsequently exercised with native input. Tests retain temporary state/logs
for diagnosis. They do not establish universal website compatibility.
