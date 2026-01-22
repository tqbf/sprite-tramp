# PROGRESS.md — Implementation Status

## Current Status: Stage 5 Complete (Performance Optimizations)

### Completed

- [x] **Package structure** — MELPA-ready package layout
  - `sprite-tramp.el` — Main entry point with proper package headers
  - `sprite-api.el` — HTTP API client

- [x] **API client** (`sprite-api.el`)
  - `sprite-api-get-orgs` — Parse orgs from `sprite org list`
  - `sprite-api-get-token` — Extract Bearer token from `sprite api -o ORG / -v`
  - `sprite-api--request` — Generic HTTP request using `url.el`
  - `sprite-api-list-sprites` — GET `/v1/sprites` to list all sprites
  - `sprite-api-fs-list` — GET `/fs/list` for directory listings
  - `sprite-api-fs-read` — GET `/fs/read` for file contents
  - `sprite-api-fs-write` — PUT `/fs/write` for file writes
  - `sprite-api-fs-delete` — DELETE `/fs/delete` for file/directory deletion
  - `sprite-api-fs-rename` — POST `/fs/rename` for moving files
  - `sprite-api-fs-copy` — POST `/fs/copy` for copying files
  - `sprite-api-fs-chmod` — POST `/fs/chmod` for changing permissions
  - `sprite-api-exec` — POST `/exec` for running commands (used for mkdir)
  - `sprite-api--check-response-error` — Error mapping to Emacs file-error forms

- [x] **Stage 1: TRAMP Method Registration**
  - `sprite` method registered in `tramp-methods`
  - `sprite-tramp-file-name-p` predicate for foreign handler dispatch
  - `sprite-tramp-file-name-handler` dispatcher with full operation alist

- [x] **Stage 2: Read-Only FS Operations**
  - `file-attributes` — Real attributes from `/fs/list` with caching
  - `file-exists-p` — Via file-attributes
  - `file-readable-p`, `file-executable-p`, `file-modes` — From attributes
  - `directory-files-and-attributes` — Full directory listing from `/fs/list`
  - `file-name-all-completions` — Tab completion support
  - `insert-file-contents` — Read file via `/fs/read`
  - `file-local-copy` — Create temp copy via `/fs/read`
  - `insert-directory` — Dired support with proper ls-style output
  - Attribute caching with 15-second TTL

- [x] **Stage 3: Write/Save + Directory Creation**
  - `write-region` — Full implementation with append/visit semantics, mkdir=true for parent dirs
  - `make-directory` — Via exec `mkdir -p` for PARENTS support
  - `delete-file` — Via `/fs/delete`
  - `delete-directory` — Via `/fs/delete` with recursive support
  - `rename-file` — Via `/fs/rename` (same-sprite only)
  - `copy-file` — Via `/fs/copy` (same-sprite) or read+write (cross-sprite/local)
  - `set-file-modes` — Via `/fs/chmod`
  - `file-writable-p` — Now returns proper writable status based on mode bits
  - Cache invalidation on all write operations

### Stage 2 Tests Passed

```
=== Testing sprite-tramp read-only implementation ===

Test 1: file-attributes on /etc/passwd
  PASS: Got attributes
  Type: nil
  Size: 931
  Mode: 644

Test 2: file-exists-p
  /etc/passwd exists: t
  /nonexistent exists: nil

Test 3: directory-files-and-attributes on /etc
  PASS: Got 5 entries (limited to 5)

Test 4: insert-file-contents on /etc/hostname
  PASS: Inserted 1 bytes

Test 5: find-file on /etc/passwd
  PASS: Opened buffer passwd
  Buffer size: 931 bytes
  First line: root:x:0:0:root:/root:/bin/bash

=== Tests Complete ===
```

### Dired Works

```
=== Testing dired on sprite ===

PASS: Opened dired buffer
Buffer name: etc

First 20 lines:
    /sprite:demosprite:/:
    wildcard etc
    drwxr-xr-x  2 root root 4096 Jan  1 00:00 .
    drwxr-xr-x  2 root root 4096 Jan  1 00:00 ..
    -rw-------  1 root root        0 Sep 30 21:03 .pwd.lock
    drwxr-xr-x  1 root root     4096 Jan 13 16:35 X11
    -rw-r--r--  1 root root     3444 Aug 26 04:15 adduser.conf
    ...
```

### Usage

```elisp
;; Open a file
(find-file "/sprite:demosprite:/etc/passwd")

;; Browse with dired
(dired "/sprite:demosprite:/etc")

;; Check attributes
(file-attributes "/sprite:demosprite:/etc/passwd")

;; List sprites
M-x sprite-list-sprites
```

---

## Stage 3 Features

### Write Region Semantics
- **APPEND**: If API can't append, emulates via read+concat+write
- **VISIT**: Properly sets buffer-file-name and clears modified flag
- **MUSTBENEW**: Signals `file-already-exists` if file exists
- **Parent directories**: Automatically created via `mkdir=true`

### Error Mapping
API errors are mapped to proper Emacs error forms:
- `ENOENT` / "not found" → `(file-missing ...)`
- `EACCES` / "permission" → `(file-error "Permission denied" ...)`
- "not a directory" → `(file-error "Not a directory" ...)`
- "directory not empty" → `(file-error "Directory not empty" ...)`
- "already exists" → `(file-already-exists ...)`

### User Test Checklist
- [x] `M-x find-file` → `sprite:demosprite:/home/sprite/testfile.txt`
- [x] Type stuff, `C-x C-s` saves without prompts
- [x] Reopen file and confirm persistence
- [ ] `C-x C-w` (write-file) into new directory path works

### Stage 4 Bugs Fixed

**Bug 1: `sprite:name:/path` (no leading /) didn't work**
- Symptom: `C-x d sprite:demosprite:/` hung
- Cause: `expand-file-name` expanded it as a relative path before our handler saw it
- Fix: Added special handling for `expand-file-name` in `sprite-tramp-rewrite-handler` to catch `sprite:` prefix early

**Bug 2: `directory-files` returned empty**
- Symptom: dired showed files but couldn't navigate into directories
- Cause: `tramp-handle-directory-files` wasn't working with our method
- Fix: Implemented our own `sprite-tramp-handle-directory-files`

**Bug 3: `file-directory-p` returned nil for directories**
- Symptom: Can't enter directories in dired
- Cause: `tramp-handle-file-directory-p` wasn't working with our method
- Fix: Implemented our own `sprite-tramp-handle-file-directory-p`

**Bug 4: `file-attributes` for directories returned wrong type**
- Symptom: `/etc` showed as file not directory
- Cause: API `/fs/list` for `/etc` returns contents OF /etc, not attributes OF /etc itself
- Fix: `file-attributes` now lists PARENT directory to find the entry's attributes

**Bug 5: `sprite org list` and `sprite api` ran on every operation**
- Symptom: Slow performance, multiple CLI invocations
- Fix: Added `sprite-api--orgs-cache` to cache org list; token was already cached

**Bug 6: Exec API returned framed output with control characters**
- Symptom: `file-truename` returned path with `^A` and newline at end, breaking `find-file`
- Cause: Exec API returns framed output: SOH (0x01) prefix + stdout + ETX (0x03) + null
- Fix: Added `sprite-api--strip-exec-framing` to strip framing bytes from exec output

---

### Stage 3 Bugs Fixed

**Bug 1: TRAMP foreign handler alist naming convention**
- Symptom: `void-variable sprite-tramp-foreign-file-name-handler-alist` on load
- Cause: `tramp-register-foreign-file-name-handler` derives the alist variable name from the handler function name
- Fix: Renamed prefix rewriter to `sprite-tramp-rewrite-handler`, kept TRAMP dispatcher as `sprite-tramp-file-name-handler` so TRAMP finds `sprite-tramp-file-name-handler-alist`

**Bug 2: API errors returned as raw JSON**
- Symptom: Opening non-existent file showed raw JSON error in buffer
- Cause: `sprite-api-fs-read` didn't check HTTP status codes
- Fix: Added status code checking and proper `file-missing` signal for 404 responses

**Bug 3: `insert-file-contents` didn't handle missing files**
- Symptom: `Wrong type argument: arrayp, nil` when opening new file
- Cause: Error from API propagated up, `buffer-file-name` never set, `file-truename(nil)` called
- Fix: Wrap read in `condition-case`, treat 404/not-found as empty new file (set content=nil, size=0), always set `buffer-file-name` when visiting

---

## Stage 4 Features

### Dual-Layer Caching
- **Attribute cache**: 15-second TTL for file-attributes
- **Directory listing cache**: 15-second TTL for /fs/list responses
- `file-attributes` checks directory cache first (avoids redundant API calls when dired lists a directory then queries each file)
- Cache invalidation on all write operations (both attribute and directory caches)
- `sprite-tramp-clear-caches` interactive command for debugging

### Symlink Support
- `file-symlink-p` returns link target from API response type field
- `file-truename` uses `exec readlink -f` for full symlink resolution
- Dired displays symlinks with `l` type indicator and `-> target` notation
- `sprite-tramp--entry-to-attributes` handles symlink entries

### Process Execution
- `process-file` implemented via `/exec` HTTP endpoint
- Supports `M-x compile`, `M-x grep`, and other remote process operations
- Handles INFILE for stdin, BUFFER for output
- Working directory passed to exec API

### Dired Operations
All dired operations should now work:
- `D` (delete) → `sprite-tramp-handle-delete-file`
- `R` (rename) → `sprite-tramp-handle-rename-file`
- `C` (copy) → `sprite-tramp-handle-copy-file`
- `g` (refresh) → Uses cached listing with 15s TTL, doesn't hammer API

### User Test Checklist
- [ ] `C-x d sprite:my-sprite:/` shows directory listing
- [ ] `D` deletes a file
- [ ] `R` renames a file
- [ ] `C` copies a file
- [ ] `g` refreshes listing without hanging
- [ ] Rapid `g` refreshes don't hammer API (check with M-x toggle-debug-on-error or network monitor)
- [ ] `M-: (file-attributes "sprite:my-sprite:/etc/passwd")` returns plausible values
- [ ] `M-x compile` with a command works on remote sprite

---

## Stage 5: Performance Optimizations

### Problem: Minibuffer completion lag (1.5-2s per keystroke)

**Root cause**: Emacs calls `file-name-all-completions` on every keystroke, but also calls `file-exists-p` and `file-directory-p` on partial paths (e.g., `/home/s`, `/home/sp`) to check if they're directories. Each check triggered an API call even when the parent directory was already cached.

**Diagnosis via ELP profiling**:
- `file-name-all-completions` itself was efficient (used directory cache)
- The real culprit: `file-exists-p`/`file-directory-p` on non-existent partial paths
- Each call to `file-attributes` for `/home/xyz` made an API call to list `/home/` again, even though we already had `/home/` cached and knew `xyz` wasn't in it

### Fix 1: Negative Caching from Directory Listings

When `file-attributes` checks a path like `/home/xyz`:
1. Check attribute cache → miss
2. Check if parent `/home/` is in directory cache → **HIT**
3. Look for entry "xyz" in cached listing → **not found**
4. **OLD**: Fall through to API call (wasteful!)
5. **NEW**: Return `nil` immediately (file doesn't exist)

The key insight: if we have `/home/` cached and there's no entry for `xyz`, we *know* `/home/xyz` doesn't exist without asking the API.

**Code change** (`sprite-tramp-handle-file-attributes`):
```elisp
;; OLD: Used `or` which continues on nil
(or (cache-check) (parent-dir-check) (api-call))

;; NEW: Nested `if` that stops when parent is cached
(if (cache-hit) cached
  (if (parent-cached)
      (lookup-in-parent-or-nil)  ; returns nil if not found - NO API CALL
    (api-call)))                  ; only if parent not cached
```

### Fix 2: Increased Cache TTL

- **Before**: 2-3 seconds (too short, cache expired between keystrokes)
- **After**: 15 seconds (long enough for interactive use, short enough for freshness)

Both `sprite-tramp--attr-cache-ttl` and `sprite-tramp--dir-cache-ttl` set to 15 seconds.

### Performance Test Results

| Scenario | Before | After |
|----------|--------|-------|
| Check 6 non-existent paths after listing dir | 6 API calls | **0 API calls** |
| Cache lookup time | ~300ms (API) | ~1μs (hash table) |

### Design Decision: Simple Over Complex

We considered more complex solutions (separate exists cache, completion throttling, stale data fallback) but found that **negative caching + longer TTL** solved the problem with minimal code complexity:

- No new cache data structures needed
- No throttling logic needed
- Existing directory cache serves double duty (positive and negative lookups)
- Easy to understand and debug

---

## Next Steps

1. **File Watch** — `file-notify` via `/fs/watch` WebSocket (auto-revert support)
2. **Interactive Shell** — `start-file-process` via `/exec` WebSocket for shells

---

## Files

| File | Purpose | Status |
|------|---------|--------|
| `sprite-tramp.el` | Main package, TRAMP integration | Stage 5 complete (perf optimizations) |
| `sprite-api.el` | HTTP API client | Complete (read/write/exec) |
| `sprite-fs.el` | FS endpoint mappings | Merged into sprite-api.el |
| `sprite-exec.el` | Command exec support | Basic exec in sprite-api.el |
| `sprite-watch.el` | File watch via WebSocket | Not started |
