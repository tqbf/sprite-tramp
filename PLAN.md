# PLAN.md — TRAMP access to Sprites via Exec + FS APIs (no SSH)

> **Progress tracking:** See [PROGRESS.md](PROGRESS.md) for implementation status.

## 0. What a “Sprite” is (as implemented by sprites.dev)

A **Sprite** is a **hardware-isolated execution environment for arbitrary code**: effectively a **persistent Linux computer** you can programmatically run commands in and read/write files on. 
Sprites are described as Firecracker VMs with a durable ext4 filesystem that persists across runs. 

This plan builds an Emacs remote file integration that talks to the Sprites **REST + WebSocket APIs**, not SSH. The UX target is:

* `sprite:<name>:/path/in/sprite` (user-facing convenience)
* internally normalized to a TRAMP path, say `/sprite:<name>:/path/in/sprite`

---

## 1. Goals / non-goals

### Goals

* Open, edit, save files inside a Sprite using:

  * FS read/write/list/delete/rename/copy/chmod/chown
  * optional: exec for “missing primitives” (stat, mkdir, etc.)
* Make `find-file`, `save-buffer`, `dired`, and basic completion work.
* Avoid SSH and avoid pretending we’re speaking a shell protocol.

### Non-goals (v1)

* Perfect POSIX fidelity across every obscure Emacs file primitive.
* High-performance remote TRAMP shell workflows for everything (that can be later via `/exec`).
* Transparent remote TRAMP `eshell`/`shell` parity (possible, but not required to ship a useful v1).

---

## 2. API surface we are committing to

### Base addressing

Per-sprite base is `https://api.sprites.dev/v1/sprites/{name}` and auth is `Authorization: Bearer {token}`. 

### File operations (FS)

* Read: `GET /fs/read?path=...` (supports HTTP Range) 
* Write: `PUT /fs/write?path=...&mode=...&mkdir=...` 
* List: `GET /fs/list?path=...` returning entries with `type,size,mode,modTime,isDir` 
* Delete / Rename / Copy / Chmod / Chown 
* Watch: `WSS /fs/watch` subscribe/unsubscribe and receive change events 

### Command execution (Exec) (optional but strongly recommended)

* Non-interactive: `POST /exec?cmd=...` (raw stdin → raw stdout) 
* Interactive: `WSS /exec?cmd=...` with framed stdin/stdout/stderr and exit messages 

---

## 3. UX and name syntax

### User-facing

Support exactly:

* `sprite:<name>:/absolute/path`

### Internal normalization

TRAMP expects `/method:host:/path`. So implement a tiny filename rewriter:

* If filename matches `\`\`sprite:[^:]+:\`...` (the user format)
* Rewrite to `/sprite:<name>:/path`

This gives:

* normal Emacs UX (TRAMP’s caching, remote file predicates, etc.)
* the exact string you asked to type remains valid

Implementation detail: install a `file-name-handler-alist` entry **ahead of TRAMP** that performs rewrite + defers to TRAMP.

---

## 4. Package architecture

### Module breakdown

* `sprite-tramp.el` — TRAMP method registration, filename normalization, handler dispatch.
* `sprite-api.el` — HTTP + WebSocket client, auth, retries, response decoding.
* `sprite-fs.el` — pure mappings from Emacs file ops → FS endpoints.
* `sprite-exec.el` — optional command exec, used for process-file and “stat fallback”.
* `sprite-watch.el` — `/fs/watch` → Emacs file-notify adapter.

### Dependencies

* HTTP: Emacs `url.el` is enough for v1.
* WebSocket: either Emacs built-in websocket support if present in your target version, or depend on GNU ELPA/MELPA `websocket` (minimal and battle-tested).

---

## 5. Authentication strategy

### Token source

* Use `auth-source` keyed by machine `api.sprites.dev` (or `sprites.dev`) and user “sprites”.
* Cache token in-memory per Emacs session, never in buffers, never in file-local variables.

### Failure behavior

* 401/403: prompt once to configure auth-source (or optionally read from env `SPRITES_TOKEN` as an escape hatch).
* Any request should include `Authorization: Bearer ...` per API reference. 

---

## 6. TRAMP method definition (conceptual)

Define TRAMP method `"sprite"` but **do not** define `tramp-login-program`/`tramp-remote-shell` in the traditional way.

Instead:

* implement the necessary `tramp-handle-*` file operation handlers directly (see next section)
* for operations TRAMP would normally delegate to a remote shell, intercept and implement with FS/Exec

This is how docker/kubernetes-style TRAMP packages stay sane: they don’t actually “shell” unless they must.

---

## 7. Mapping: Emacs primitives → Sprite FS/Exec endpoints

### Core file primitives

1. **Read file**

   * `insert-file-contents` / `tramp-handle-insert-file-contents`
   * use `GET /fs/read?path=...` 
   * If Emacs requests partial reads: use HTTP `Range` (explicitly supported). 

2. **Write file**

   * `write-region` / `tramp-handle-write-region`
   * use `PUT /fs/write?path=...&mode=...&mkdir=true|false` 
   * Policy: if parent dirs absent, set `mkdir=true` (or only when user asks to create parents—config knob).

3. **List directory**

   * `directory-files`, `file-name-all-completions`, dired
   * use `GET /fs/list?path=...` 

4. **Delete / rename / copy**

   * `delete-file`, `delete-directory`, `rename-file`, `copy-file`
   * use FS endpoints: delete/rename/copy 

5. **Permissions / ownership**

   * `set-file-modes` → `/fs/chmod` 
   * `set-file-owner` (if you care) → `/fs/chown` 
   * These are optional in v1; if omitted, Emacs still edits fine, but some tooling complains.

### File attributes (the annoying one)

Emacs wants `file-attributes` and friends. FS list gives:

* size, mode, modTime, type/isDir 

But Emacs may ask for uid/gid, inode, link count, etc.

Plan:

* Implement **best-effort attributes** from FS list.
* For “missing fields”, optionally call:

  * `POST /exec?cmd=stat&cmd=-c&cmd=...&cmd=--&cmd=/path` 
* Cache results briefly (say 1–2s) to avoid hammering.

Opinion: don’t try to emulate every field perfectly; get dired and basic tooling happy, and punt the rest.

---

## 8. Optional: remote processes (compile, grep, shells)

Even if you only *asked* for opening files, you will want this within days.

### `process-file` (non-interactive)

Map to Exec HTTP:

* `POST /exec?cmd=...&dir=...&env=...` returning stdout bytes 

This supports `M-x compile` and friends if you route them carefully.

### Interactive shell buffer (nice-to-have)

Use Exec WebSocket with `tty=true`, `cols/rows`, and frame stdin/stdout. 
Plumb into a comint buffer (or vterm if you feel like suffering) and implement resize messages.

---

## 9. Watch integration: making remote edits feel real

Hook Emacs `file-notify-add-watch` to `/fs/watch`:

* open `WSS /fs/watch`
* send `{"type":"subscribe","paths":["/dir"],"recursive":true,"workingDir":"/"}` 
* translate incoming `event` messages into Emacs file-notify events 

Use this to:

* invalidate directory caches
* optionally auto-revert buffers when files change remotely

---

## 10. Caching + performance

### Cache layers

* Directory listing cache (path → entries + timestamp)
* Attribute cache (path → attrs + timestamp)
* Token cache (per session)

### Invalidations

* Any successful write/delete/rename/copy invalidates affected paths.
* `/fs/watch` events invalidate eagerly.
* TTL fallback (say 2–5s) so stale caches don’t linger if watch is unavailable.

### Large files

* Prefer Range reads when Emacs requests partial content (it often does for visiting large files). 

---

## 11. Robustness & error model

### Error mapping

API error responses are JSON `{error, code, path}`. 
Map to:

* `(file-missing ...)`, `(permission-denied ...)`, `(file-error ...)` as appropriate

### Retries

* Retry on: network errors, 502/503/504, and maybe 429.
* Don’t retry on 4xx except 409-ish “sprite waking” style responses (if those exist in practice).

### Sprite lifecycle

Sprites can be inactive/suspended; design the client so any FS/Exec call that fails due to “not running” triggers a small retry loop (or a “wake” by doing a harmless list on `/`). (The product promises fast cold start behavior, but treat that as an optimization, not a guarantee.) 

---

## 12. Security posture

* Token stays in auth-source + memory, never written to disk by the package.
* Provide user knobs:

  * `sprite-tramp-allow-exec` (default: true, but can be false for paranoid “files-only” mode)
  * `sprite-tramp-as-root` (default: false; only used if you later expose FS `asRoot` flags)

---

## 13. Developer ergonomics (the stuff that makes this actually usable)

* Provide `M-x sprite-tramp-browse` to open `/sprite:<name>:/` in dired (quick discovery).
* Provide `M-x sprite-tramp-list-sprites` (calls management list) so you don’t memorize names. 
* Add `tramp-remote-path` equivalent: not PATH, but “workingDir” default (`/`), configurable.

---

## 14. Test plan

### Unit tests (ERT)

* Stub HTTP responses for FS read/write/list and verify:

  * correct URL construction
  * correct decoding
  * correct errors

### Integration tests

* In CI (or local dev script):

  * create sprite (or assume one exists)
  * write a file, read it back, rename it, delete it
  * dired listing sanity

(If you later add exec integration: assert `process-file` runs `uname -a`.)

---

## 15. Stretch goals: LSP + port proxying (future)

Sprites include a raw TCP tunnel WebSocket `/proxy` where the first message selects `{host,port}` and then the stream is raw bytes. 
That’s enough to:

* run `gopls` (or any LSP server) inside the Sprite via `/exec`
* proxy the LSP TCP port back to localhost
* point Eglot at `localhost:<forwarded-port>`

This is the difference between “remote files work” and “remote dev environment is actually competitive”.

---

## 16. Deliverables

1. `sprite-tramp.el` package skeleton and documentation (README)
2. TRAMP method `sprite` + filename rewrite `sprite:<name>:/...`
3. FS-backed implementations for:

   * read/write/list/delete/rename/copy
   * minimal file-attributes
4. Optional v1.1:

   * file-notify via `/fs/watch`
   * `process-file` via `/exec` HTTP
5. Optional v1.2:

   * interactive shell via `/exec` WebSocket
   * LSP via `/proxy`

---

## 17. TRAMP Debugging Approach

**"I'm scared of TRAMP internals"** — work like this:

1. Turn on `tramp-verbose` 10, reproduce the failing operation once.
2. Find the first `tramp-handle-FOO` that gets invoked for your method.
3. Implement exactly that FOO handler for sprite.
4. Repeat.

This turns "understand TRAMP" into a finite list of primitives you can knock down one by one.

**Rule of thumb:** Make `file-attributes` and `directory-files-and-attributes` good early. Everything else gets easier.

---

## 17a. Lessons Learned: Debugging Emacs and TRAMP

Hard-won knowledge from implementing sprite-tramp:

### TRAMP Foreign Handler Naming Convention

`tramp-register-foreign-file-name-handler` expects a strict naming convention:
- If your handler is `foo-file-name-handler`, TRAMP looks for `foo-file-name-handler-alist`
- If you name it `foo-foreign-file-name-handler`, TRAMP looks for `foo-foreign-file-name-handler-alist`

**The alist name is derived from the handler function name.** Don't fight this—just name things consistently.

### The `insert-file-contents` Contract for New Files

When `find-file` opens a non-existent file, Emacs still calls `insert-file-contents`. Your handler MUST:
1. **Not signal an error** for missing files (catch `file-missing` / 404)
2. **Always set `buffer-file-name`** when the `visit` argument is non-nil
3. **Return `(filename 0)`** for empty/new files

If you signal an error or fail to set `buffer-file-name`, Emacs will call `file-truename(nil)` and explode with `Wrong type argument: arrayp, nil`.

### HTTP Error Handling in API Clients

Raw HTTP clients (like `url-retrieve-synchronously`) don't check status codes by default. You get the body regardless of whether it's a 200 or 404. Always:
1. Parse the status line: `(looking-at "HTTP/[0-9.]+ \\([0-9]+\\)")`
2. Check `(>= status-code 400)` before treating body as success
3. Map HTTP errors to appropriate Emacs signals (`file-missing`, `file-error`, etc.)

### Testing TRAMP Methods

Byte-compilation catches some issues but not runtime TRAMP interactions. Always test with:
```bash
emacs --batch -L . --eval "(require 'your-package)" 2>&1
```

For interactive testing, use `emacs -nw -Q` (no config) to avoid interference from user config. Test the actual `find-file` flow, not just individual functions.

### Error Signal Hierarchy

Emacs file errors have a hierarchy. Use the right one:
- `file-missing` — file doesn't exist (subtype of `file-error`)
- `file-already-exists` — for `mustbenew` violations
- `file-error` — generic file operation failure

`condition-case` can catch `file-missing` separately from `file-error`, which is useful for distinguishing "new file" from "real error".

### Debugging Cryptic TRAMP Errors

When you see errors like `void-variable` or `wrong-type-argument` during TRAMP operations:
1. Check the backtrace for which TRAMP handler is involved
2. Look at what that handler expects from your code
3. The bug is usually in the contract between your handler and TRAMP's expectations

TRAMP assumes handlers follow very specific conventions. Read the docstrings for `tramp-handle-*` functions you're delegating to.

---

## 17b. Performance Profiling with ELP

Hard-won knowledge from profiling sprite-tramp performance issues:

### The ELP Workflow

ELP (Emacs Lisp Profiler) is the right tool for finding performance bottlenecks in TRAMP handlers:

```elisp
;; 1. Instrument functions you suspect
(elp-instrument-function 'sprite-tramp-handle-file-attributes)
(elp-instrument-function 'sprite-api-fs-list)
(elp-instrument-function 'sprite-api-exec)
;; ... etc

;; 2. Clear caches to get cold-start behavior
(sprite-tramp-clear-caches)

;; 3. Run the slow operation
(file-attributes "/sprite:demosprite:/etc/passwd")

;; 4. View results sorted by total time
(elp-results)

;; 5. Reset for next test
(elp-reset-all)
```

### What We Found: Two Performance Issues

**Issue 1: `file-truename` was calling exec API**

Initial profiling showed `sprite-api-exec` taking 0.18s per call, and `file-truename` was the culprit—it ran `readlink -f` via HTTP exec on every call.

**Solution**: Rewrite `file-truename` to resolve symlinks iteratively using the `linkTarget` field from `/fs/list` responses, plus a 60-second truename cache. Result: eliminated exec calls entirely, subsequent lookups in microseconds.

**Issue 2: Minibuffer completion hammered the API**

Users reported 1.5-2s lag between keystrokes when typing paths like `/sprite:demosprite:/home/sprite/...`. Profiling revealed:

- Emacs calls `file-name-all-completions` on **every keystroke** for auto-completion
- Each call triggered `sprite-api-fs-list` (~300-400ms network latency)
- The 3-second cache TTL was too short—cache expired between keystrokes

**Solution** (multi-pronged):

1. **Increase cache TTLs**: 3s → 30s for directory listings, 2s → 30s for attributes
2. **Add completion-specific cache**: Store pre-computed name lists to avoid re-processing
3. **Add API throttling**: 0.5s minimum between API calls; return stale cached data while throttled
4. **Make TTLs customizable**: `sprite-tramp-dir-cache-ttl` etc. via defcustom

Result: 90% reduction in API calls during fast typing, instant response on cache hits.

### Key Insight: Network Latency vs. Local Expectations

Emacs file operations assume local disk speeds (~1ms). TRAMP methods with network backends (HTTP, SSH) break this assumption. The solution is aggressive caching with long TTLs, plus throttling to prevent API hammering during interactive use.

**Cache TTL tradeoffs**:
- Too short (2-3s): Cache misses during normal typing, feels sluggish
- Too long (5+ min): Stale data causes confusion when files change
- Sweet spot (30-60s): Responsive for interactive use, refresh with `g` in dired or `revert-buffer`

### Profiling Checklist for TRAMP Methods

When debugging slowness:

1. **Profile the handler dispatch**: Is `sprite-tramp-file-name-handler` being called too often?
2. **Profile API calls**: Which HTTP endpoints are slow? Are they being called redundantly?
3. **Check cache hit rates**: Are caches working? What's the TTL vs. typical access pattern?
4. **Profile completion specifically**: `file-name-all-completions` is called on every keystroke
5. **Look for exec calls**: Shell execution via API is always expensive; avoid if possible

### Testing Interactive Scenarios

For minibuffer lag, simulate keystrokes programmatically:

```elisp
;; Fast typing (100ms between keys)
(let ((dir "/sprite:demosprite:/etc/"))
  (dotimes (i 10)
    (file-name-all-completions "hos" dir)
    (sit-for 0.1)))

;; Check: How many API calls? Should be 1-2, not 10.
```

---

## 17c. Negative Caching Pattern

A critical optimization for TRAMP methods with network backends.

### The Problem

When typing `/sprite:demosprite:/home/sprite` in the minibuffer, Emacs/Helm calls `file-exists-p` and `file-directory-p` on partial paths like `/home/s`, `/home/sp`, `/home/spr` to check if they're directories (for completion display). Each check was making an API call, causing 1.5-2s lag per keystroke.

### The Insight

If we've listed `/home/` and it contains `["sprite/", "ubuntu/"]`, we already know:
- `/home/sprite` exists
- `/home/ubuntu` exists
- `/home/s` does NOT exist
- `/home/anything-else` does NOT exist

The absence of an entry in a cached directory listing is **proof of non-existence**. We don't need to ask the API.

### The Fix

In `file-attributes`, change from `or` (continues on nil) to nested `if` (stops when parent is cached):

```elisp
;; WRONG: `or` continues when inner forms return nil
(or (check-attr-cache path)           ; nil → continue
    (when (parent-cached-p)           ; nil → continue (even if parent WAS cached!)
      (lookup-in-parent path))
    (make-api-call path))             ; RUNS even when parent was cached

;; RIGHT: nested `if` returns nil without API call
(if (check-attr-cache path)
    cached-attrs
  (let ((parent-cache (get-parent-cache)))
    (if parent-cache
        (lookup-in-parent-or-nil)     ; returns nil if not found - STOPS HERE
      (make-api-call path))))         ; only runs if parent NOT cached
```

### Key Principle

**A cache miss within a cached container is a negative cache hit.**

When you cache a collection (directory listing, search results, etc.), you implicitly cache the non-existence of anything not in that collection. Exploit this to avoid redundant network calls.

### Cache TTL Considerations

For negative caching to work well during interactive use:
- TTL must exceed typical typing speed (15-30 seconds minimum)
- Too short: cache expires mid-interaction, negative lookups hit API
- Too long: stale data confuses users when files are added externally

Current setting: 15 seconds (good balance for interactive use).

---

## 18. Open questions (to resolve while implementing, but plan-worthy)

* Do FS endpoints require Sprite to be “running”, or do they wake it implicitly?
* Exact error codes for “sprite asleep / provisioning / suspended”.
* Does FS list expose symlinks distinctly? (If not, stat fallback via exec becomes important.)
* Limits: max file size for PUT, timeouts, etc.

(These don’t block the plan; they shape the retry + fallback logic.)

