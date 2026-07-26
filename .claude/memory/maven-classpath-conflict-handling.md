---
name: maven-classpath-conflict-handling
description: How plain Maven assembles a runtime CLASSPATH and detects duplicate-class conflicts — background research directly relevant to GIS-384 (fglpkg's Java dependency support)
type: project
last-updated: 2026-07-26
---

# Maven CLASSPATH handling and duplicate-class detection

Walked through live on `qafgltty` with 4 runnable sample Maven projects
(Jackson + Guava as the shared dependencies); posted as a comment on
GIS-384 along with a `demo.zip` of the samples. Kept here because it
bears directly on fglpkg's own Java-dependency design questions.

## What `~/.m2/repository` actually is

A per-user cache of jars keyed by `groupId/artifactId/version` — it
never unpacks or merges classes together. Every project on the machine
shares it (dedup, not a conflict-avoidance mechanism). Maven reads
classes straight out of the cached jars for compilation; nothing is
copied unless a plugin is explicitly told to.

## What actually prevents jar/classpath hell in Maven

Declarative `<dependencies>` + automatic transitive resolution +
version mediation (nearest-wins/first-declared) when two paths in the
graph want different versions of the same artifact. **This mediation
is a silent heuristic, not a guarantee** — it can pick an incompatible
version and only surface as a runtime `NoSuchMethodError`/
`NoClassDefFoundError`. fglpkg's Java-dependency resolver has the exact
same shape of gap (see GIS-384: "every JAR any reachable BDL package
declares is flattened into one `groupId:artifactId → JavaDependency`
map; if two packages want different versions, the higher semver
silently wins — no conflict is ever raised for Java, unlike FGL
packages").

## Three ways to get from resolved deps to a runnable CLASSPATH

1. `maven-dependency-plugin:copy-dependencies` — flattens all resolved
   jars into one folder (`target/dependency/*`), wildcard-friendly,
   duplicates jars on disk. Closest conceptual analog to fglpkg's own
   flat `.fglpkg/jars/` layout.
2. `maven-dependency-plugin:build-classpath` — writes a text file of
   full jar paths straight out of `~/.m2`, no copying. This is what the
   goal is actually documented for (feeding external scripts).
3. `maven-shade-plugin`/`maven-assembly-plugin` — merges everything
   into one uber jar with a `Main-Class` manifest entry; runs
   standalone via plain `java -jar`. Verified portable by copying just
   that one file to an unrelated directory with nothing else present.

None of these is "the" Maven-blessed answer — they suit different
delivery shapes (dev-time classpath vs. external script vs. shippable
single artifact).

## Shading's own conflict risk — and the standard guard

Merging jars into one file means two dependencies contributing a file
at the *same path* silently collide (last-processed wins). Confirmed
both harmlessly (Jackson/Guava jars overlap on `META-INF/LICENSE`,
`META-INF/NOTICE`, a multi-release `module-info` — non-fatal) and for
real: `commons-logging` vs `org.slf4j:jcl-over-slf4j` deliberately
re-implement 5 identical classes (`org/apache/commons/logging/Log`,
`LogFactory`, etc.) as a logging-bridge trick — a genuine collision.

**Standard fix:** `maven-enforcer-plugin` + `org.codehaus.mojo:extra-enforcer-rules`'s
`banDuplicateClasses` rule, bound to the `process-classes` phase
(before `package`/shade runs). Verified live: passes cleanly on a safe
dependency set, and fails the build immediately with the exact
colliding class names + both offending artifact coordinates when the
conflicting pair above is added. `org.basepom:duplicate-finder-maven-plugin`
is the other standard option, with exception-list support for
known-safe overlaps (license files, etc.).

**Relevance to GIS-384:** this is the standard Maven-ecosystem answer
to "silent Java version/class conflicts" — a fail-fast, build-time
check naming the exact collision, rather than fglpkg's current
silent-highest-semver-wins behavior with no detection at all. Worth
considering as a model if GIS-384 decides Java conflicts should at
least warn: fglpkg's flattened `groupId:artifactId → JavaDependency`
map could run an equivalent same-class-different-jar check (or even
just a same-coordinate-different-version check, which is the simpler
half of what `banDuplicateClasses` does) before finalizing the JAR set.

## Follow-up: the classpath-anchor-jar fix actually implemented

A separate, narrower question from the same conversation — "can fglpkg
adopt `copy-dependencies` to avoid enumerating every jar in CLASSPATH"
— led to a real Go-side change (`internal/env/classpath_anchor.go`).
Two mechanisms were tested live against a real `fglcomp`/`fglrun`:

- **Shell wildcard** (`dir/*`, what `copy-dependencies` + a wildcard
  classpath entry gives you in plain Maven/Java) — **fails**.
  `-Djava.class.path=dir/*` passed to fglrun resolves nothing; wildcard
  expansion is done by the `java`/`javac` **launcher**, not the JVM
  itself, and fglrun embeds the JVM directly via JNI, bypassing that
  launcher entirely.
- **JAR manifest `Class-Path:` attribute** — **works**. A genuine
  classloader-level feature (`java.net.URLClassLoader` honors it),
  not a launcher convenience, so it works identically under JNI.

Implemented: `classpathAnchorPath(dir)` (re)writes a tiny
`.fglpkg/jars/.classpath.jar` whose manifest's `Class-Path:` lists
every real jar in `dir` by filename (JAR-spec 72-byte-line wrapping
implemented and round-trip-tested). `fglpkg env`'s CLASSPATH becomes
one constant path per scope (local/global) instead of every jar
enumerated. Posted to GIS-384 with the full advantages/disadvantages
list — see that ticket rather than duplicating it here.
