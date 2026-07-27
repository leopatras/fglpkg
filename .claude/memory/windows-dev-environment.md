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
Java classes aren't found. Set `CLASSPATH` manually in that case instead
of relying on `eval`.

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
