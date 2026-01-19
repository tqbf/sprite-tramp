# PROGRESS.md — Implementation Status

## Current Status: Hello-World Complete

### Completed

- [x] **Package structure** — MELPA-ready package layout
  - `sprite-tramp.el` — Main entry point with proper package headers
  - `sprite-api.el` — HTTP API client

- [x] **API client** (`sprite-api.el`)
  - `sprite-api-get-orgs` — Parse orgs from `sprite org list`
  - `sprite-api-get-token` — Extract Bearer token from `sprite api -o ORG / -v`
  - `sprite-api--request` — Generic HTTP request using `url.el`
  - `sprite-api-list-sprites` — GET `/v1/sprites` to list all sprites

- [x] **Hello-world command** (`sprite-tramp.el`)
  - `M-x sprite-list-sprites` — Lists all sprites across all orgs in a buffer

### Tested

```
$ emacs --batch -L . -l sprite-api -l sprite-tramp --eval '(sprite-list-sprites) ...'

Sprites
======================================================================

Org: thomas-ptacek
----------------------------------------------------------------------
  brakwich             warm       https://brakwich-jpn.sprites.app
  demosprite           warm       https://demosprite-jpn.sprites.app
  giffwd               cold       https://giffwd-jpn.sprites.app
  playlistbot3000      warm       https://playlistbot3000-jpn.sprites.app
  slack-hearts         running    https://slack-hearts-jpn.sprites.app
  throw-4              warm       https://throw-4-jpn.sprites.app
  tqbf-web-1           warm       https://tqbf-web-1-jpn.sprites.app
  tqbfslop             warm       https://tqbfslop-jpn.sprites.app
```

---

## Next Steps (from PLAN.md)

1. **TRAMP method registration** — Define `"sprite"` method, filename rewriting
2. **FS operations** — Map Emacs file primitives to `/fs/*` endpoints:
   - `insert-file-contents` → `GET /fs/read`
   - `write-region` → `PUT /fs/write`
   - `directory-files` → `GET /fs/list`
   - `delete-file`, `rename-file`, `copy-file` → corresponding `/fs/*` endpoints
3. **File attributes** — Best-effort from `/fs/list`, optional `stat` fallback via `/exec`
4. **Caching** — Directory listing cache, attribute cache, token cache

---

## Files

| File | Purpose | Status |
|------|---------|--------|
| `sprite-tramp.el` | Main package, TRAMP integration | Started |
| `sprite-api.el` | HTTP API client | Complete (basic) |
| `sprite-fs.el` | FS endpoint mappings | Not started |
| `sprite-exec.el` | Command exec support | Not started |
| `sprite-watch.el` | File watch via WebSocket | Not started |
