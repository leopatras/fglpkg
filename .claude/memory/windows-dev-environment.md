# Running fglpkg (and validating Java support) on Windows

Notes from setting up a fresh Windows-on-ARM dev machine (Leo's) to build
fglpkg and validate the Java dependency support (`samples/consumers/java-deps-consumer`)
end-to-end, 2026-07-27.

## Tooling install

- `go` and `gh` install cleanly via `winget install --id GoLang.Go -e` /
  `winget install --id GitHub.cli -e`. On Windows-on-ARM this grabs the
  arm64 builds automatically.
- After any winget install, PATH is updated at the machine/user registry
  level but **the current shell (and any already-running Claude Code
  session) won't see it** — needs a fresh terminal/process. `go version`
  etc. fail with "not recognized" until then even though
  `[System.Environment]::GetEnvironmentVariable("Path","Machine")`
  already shows the new entry.
- winget MSI installs (e.g. the Temurin JDK) can pop a **UAC elevation
  consent dialog** ("X is requesting your permission"). In a
  non-interactive/background shell nobody can click it, so it sits idle
  (msiexec process alive, ~0 CPU) until it times out: exit 1603, log
  says literally `Install server not responding`. Diagnose a stuck
  winget install with `Get-Process | Where MainWindowTitle -ne ''` —
  a `consent.exe` row with the publisher name is the tell. Retry after
  the user promises to click Yes promptly.

## Java Interface architecture-matching gotcha

`fglrun.exe`/`fglcomp.exe` embed the JVM in-process via JNI — **the JDK's
bitness must match the fglrun binary's architecture, not the host OS's**.
On this Windows-on-ARM machine:
- `fgl6.00.02`'s `fglrun.exe` is **x86-64** (`PE32+ ... x86-64`), despite
  the host being ARM64 — Four Js doesn't ship a native ARM64 Windows
  build. So the JDK must also be x64: `winget install --id
  EclipseAdoptium.Temurin.17.JDK` installs the x64 MSI regardless of host
  arch (confirmed via `winget show`), which is exactly right here — an
  ARM64 JDK would fail to load into that process.
- A **32-bit** Genero SDK build (`fglrun -V` reports `Target win32`, PE
  header `Intel i386`) does not support the Java Interface **at all**,
  independent of licensing: `fglcomp` fails every `IMPORT JAVA` line with
  `error:(-8303) Java is not supported`. Confirmed on a second SDK at
  `C:\w\fgl\opt\fgl` (6.00.03, 32-bit) on this machine — don't waste time
  debugging CLASSPATH/JAVA_HOME issues against a 32-bit SDK; check
  `file bin/fglrun.exe` (or `fglrun -V`'s `Target` line) first.

## `fglpkg env` emits Windows batch syntax, not POSIX

On Windows, `fglpkg env` prints `SET CLASSPATH=...;%CLASSPATH%` (cmd.exe
batch form), not `export CLASSPATH=...`. Correct for a native `cmd.exe`
workflow, but if you're driving fglpkg from git-bash/WSL-style bash on
Windows (as Claude Code's Bash tool does here), `eval "$(fglpkg env)"`
silently no-ops (bash treats `SET` as an unknown command, `CLASSPATH`
never gets set) with no error surfaced — you'll only notice because the
Java classes aren't found. **The documented fix** (`docs/user-guide.md`
"Windows (Git Bash / WSL)"): pass `--shell sh` explicitly — `eval
"$(fglpkg env --shell sh)"` — which keeps the Windows `;` path separator
(separator is GOOS-derived, shell syntax is `--shell`-derived, the two
are independent) but emits `export` lines bash can eval. Applied this to
`samples/consumers/merged-root-consumer/Makefile`'s `run`/`where` targets
2026-08-04 — they previously called plain `$(FGLPKG) env` and silently
no-opped the same way.

## GNU Make on native Windows: SHELL and multi-line recipes

Hit while making `samples/consumers/merged-root-consumer/Makefile` run
under `make` (GNU Make 4.4.1 "Built for Windows32") + Git Bash, 2026-08-04:

- **This native Windows GNU Make defaults `SHELL` to `cmd.exe`
  unconditionally** — it does *not* auto-detect `sh.exe`/`bash.exe` on
  PATH, and does *not* honor an inherited `$SHELL` env var the way Unix
  make does (confirmed: running `make` from inside Git Bash, which
  exports `SHELL=/usr/bin/bash.exe`, still executes recipes under
  `cmd.exe`; even `unset SHELL` first didn't change it). Every recipe
  written in POSIX sh (`eval`, `$$(...)`, `for`/`do`/`done`, `2>/dev/null`)
  silently misbehaves under cmd — e.g. `mkdir -p` errors "A subdirectory
  or file -p already exists" (cmd's `mkdir` treats `-p` as a literal dir
  name), and `VAR=val cmd` prefix syntax makes cmd try to execute a
  program literally named `VAR=val` ("The system cannot find the path
  specified."). **Fix**: force it explicitly at the top of the Makefile,
  before any `$(shell ...)` call:
  ```make
  ifeq ($(OS),Windows_NT)
  SHELL := C:/Program Files/Git/bin/bash.exe
  .SHELLFLAGS := -c
  endif
  ```
  (Command-line `make SHELL=... target` still overrides this, since plain
  `:=` inside the Makefile — not `override` — has lower precedence.)
- **Separate consecutive non-`@`/`@`-prefixed recipe lines can misfire**
  even after the SHELL fix above: a target written as multiple physical
  recipe lines (each its own `make`-spawned shell, e.g. `@echo ...; \` +
  `rm -rf foo` on one physical line, then `$(FGLPKG) relink --local` as a
  wholly separate next line) intermittently ran the *next* line's command
  with mismatched args — `fglpkg relink --local` came back `unknown
  command: "relink"` even though `make -n` printed the identical resolved
  command text, and running that exact text manually via `bash.exe -c
  "..."` outside make worked fine. Root cause not fully isolated (likely
  a bug in this specific native make.exe's per-recipe-line child-process
  spawning), but reliably fixed by joining the whole target's recipe into
  **one** shell invocation via trailing `\` continuations (matching the
  style already used by this file's `fixtures`/`clash` targets) instead
  of multiple independent recipe lines. If a Windows sample Makefile
  target does something inexplicable where the command that ran doesn't
  match the command that was echoed, try collapsing it to one shell
  invocation before looking anywhere else.
- The path-separator display trick `tr ':;' '\n\n'` (splitting on both
  possible separators to stay OS-agnostic) also splits Windows drive
  letters (`C:\...` → `C` + `\...`) since `:` is one of the two
  characters. Use an OS-conditional `PATHSEP` make variable (`;` on
  `Windows_NT`, `:` otherwise) and `tr '$(PATHSEP)' '\n'` instead.

## Confirmed working end-to-end

With an x64 JDK 17 + the x64 `fgl6.00.02` SDK (temp license current) +
`CLASSPATH` set to the `.fglpkg/jars/.classpath.jar` anchor:
`fglpkg install` (resolves+downloads jackson-core/annotations/databind +
guava) → `fglcomp -M consumer.4gl` → `fglrun consumer.42m` runs cleanly,
exercising both the classpath-anchor mechanism
([[maven-classpath-conflict-handling]]) and real jackson/guava calls
(`JsonFactory`/`ObjectMapper`/`ImmutableList`/`Joiner`) from BDL. This is
the first real validation of fglpkg's Java dependency support on native
Windows (previously only verified on Linux/qafgltty per
[[maven-classpath-conflict-handling]]).
