---
name: port-4gl-status
description: Status of the Genero 4GL port in g/fglpkg — v4.0.6 feature sync done 2026-08-04, module list, known gaps vs Go
type: project
last-updated: 2026-08-04
---

# 4GL port status

**Full command parity with the Go binary reached 2026-07-11** (Phases
1–3, 24 commands, byte-identical helps/outputs; branch `4gl-port`,
since merged to main).

**v4.0.6 feature sync completed 2026-08-04**, then extended the same
day to upstream `056166e` (post-v4.0.6 follow-ups: PR #63 classpath
anchor merged upstream; `fglpkg list` dependency tree ported as
`list.4gl` — 114 checks, 31 byte-parity scenarios; #62/#64 added to
the gap list). Ported, tested, and byte-parity-verified vs
`bin/fglpkg-go`:

- GIS-346 merged FGLLDPATH root end to end: new `genpkg.4gl`
  (PACKAGE parser), `materialize.4gl` (merged-root engine, clash
  detection), `relink` command, install/remove sync, lock recording of
  `generoPackages`/`materialized`, legacy namespace inference + note.
- env engine rewrite: new `shell.4gl` (sh/powershell/cmd emitters +
  quoting + `--shell`), scanner/plan `env.4gl` with
  FGLRESOURCEPATH/FGLDBPATH/FGLPROFILE, extended FGLIMAGEPATH,
  basename-collision/profile/limit warnings on stderr; `bdl` (runner)
  now sets all six vars via `rawEnv`/`rawEnvOrder`.
- classpath anchor: new `classpath.4gl` — written by
  install/update/remove (`classpath.sync`, delete-when-empty,
  content-compare skip), referenced-only by env/bdl, missing-anchor
  warning, prune-safe.
- lockfile: `declared` dependency-set snapshot + drift detection
  (exact stale reasons), `missingJARs` validation, mavenBase-pinned
  downloadUrls. manifest: `profile`, `generoPackages`, `mavenMirror`
  (+ validation), `mavenURL(dep, mirrorBase)`.
- pack: records `generoPackages` from the staged layout (adjacent
  no-PACKAGE source excluded, declared-set drift warning) and always
  ships declared `profile` files.
- Maven mirror: `FGLPKG_MAVEN_URL` / manifest `mavenMirror` →
  `installer.setMavenBase` (no global config.json in the port).

Byte-parity spot checks (all BYTE-IDENTICAL incl. exit codes): `env
--local` stdout+stderr over a merged/legacy/anchor/resources/profile
fixture, `env --gst`, `env --shell powershell`, `relink --local`
(linked summary, clash error, inference note), `relink`/`env` helps,
shipped pack manifest. `make test`: 21 programs (testenv pending from
the env rewrite), ~1500 checks.

**Known gaps vs the current Go binary** (never ported — see
`g/fglpkg/README.md` §Scope for the canonical list): `fglpkg registry`
+ multi-registry/Artifactory routing + `search --registry` + the
consume-side default registry (GIS-364/#62), package signature
verification (`--no-verify-signature`, #64), self-update/update-check,
`deprecate`, install prune (`--no-prune`/`--frozen`),
`ReconcileAfterRemove`, `importRoot`, manifest lint, global
`config.json`.

**Decisions confirmed by Leo** (do not re-litigate): flat gwa-style
layout, `PACKAGE fglpkg`, Genero 4.01 compat target, shell-out zip
handling, PAT-then-OAuth auth order, key-logic tests + mock-registry
E2E depth, Windows browser open via gwabrowser's `start` + winQuoteUrl
(NOT rundll32).

**How to apply:** before extending the port, read `g/PORTING.md`
(philosophy, traps, sync checklist) and `g/fglpkg/README.md` (module
map, deviations). Go reference build: `go build -o bin/fglpkg-go
./cmd/fglpkg` (Go 1.26.5 in `~/sdk/go`, add `$HOME/sdk/go/bin` to PATH).
