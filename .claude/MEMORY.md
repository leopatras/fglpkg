# fglpkg project memory

Project-local knowledge base for fglpkg (Go package manager for Genero BDL + its 4GL reimplementation). Detail files live in `.claude/memory/`; the human-facing porting documentation is `g/PORTING.md`.

## 4GL port (g/fglpkg)

- [Port status](memory/port-4gl-status.md) — v4.0.6 feature sync done 2026-08-04 (GIS-346 merged root, env rewrite + shells, classpath anchor, lock drift detection, maven mirror); known-gaps list vs Go; Leo's confirmed layout/style decisions
- [BDL porting traps](memory/bdl-porting-traps.md) — compressed checklist of the Genero language/runtime traps hit during the port (full catalogue: `g/PORTING.md`)
- [E2E testing how-to](memory/e2e-testing-howto.md) — headless fglrun invocation, byte-diff vs `bin/fglpkg-go`, mock_registry.py (registry + OAuth + mock OSV `/v1/query`), env vars
- [Upstream Go quirks](memory/upstream-go-quirks.md) — bugs replicated on purpose for byte-parity (pluralY "vulnerabilitie", run vs bdl exit codes); fix both sides together
- Resolver benchmarks: see `g/BENCHMARKS.md` — Go's buildPlan is accidentally O(N²) (insertion sort over randomized map order), 4GL is linear (insertion-ordered getKeys); fair constant factor ≈ 20× in Go's favor; irrelevant below ~1000 packages

## Windows

- [Windows dev environment setup and Java-support validation](memory/windows-dev-environment.md) — go/gh via winget, PATH-refresh and UAC-consent gotchas, the x64-JVM-must-match-x64-fglrun architecture trap (32-bit SDK builds can't do Java Interface at all), `fglpkg env`'s batch-vs-POSIX output, and confirmation that `samples/consumers/java-deps-consumer` runs end-to-end on native Windows

## Registry, publishing, and CLI (applies to either implementation)

- [Registry publishing and variant resolution](memory/registry-publishing-and-variants.md) — live test registry usage, `unpublish` documented-but-not-implemented, `pickArtifact`'s exact-match/`default`/`arts[0]`-fallback algorithm (no version-aware fallback exists), the `bin`/`fglpkg run` Windows one-path-per-command limitation, and the `fglwebrun` example package (source-only self-compiling design)
- [FGL module resolution and shadowing](memory/fgl-module-resolution-and-shadowing.md) — FGLLDPATH search order, how to diagnose which `.42m` wins (`fglcomp --verbose`, `fglrun -r`'s `buildSource=`), the module-shadowing gap (GIS-346/GIS-376) reproduced via `samples/shadow-v5`, and why "Module overriding" is a documented *intentional* use of the same mechanism
- [Maven CLASSPATH handling and conflict detection](memory/maven-classpath-conflict-handling.md) — how plain Maven assembles a runtime CLASSPATH (`~/.m2` as a cache, `copy-dependencies`/`build-classpath`/shade uber-jar), why shading needs `banDuplicateClasses` as a guard, and the direct relevance to GIS-384's silent Java version-conflict gap
