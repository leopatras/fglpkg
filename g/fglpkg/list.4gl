#+ fglpkg list — the installed dependency tree
#+ port of internal/cli/list.go, plus the two list-serving helpers the
#+ Go side keeps in internal/installer (ListJars in installer.go and
#+ JarDeclarers/collectDeclared in crosscheck.go): the port has no
#+ crosscheck module yet, so the Java-declaration scan lives here until
#+ one exists.
#+
#+ The tree's shape comes from two different places, because the lock
#+ file only records half of it:
#+
#+  - BDL packages and webcomponents carry requiredBy (with the "<root>"
#+    sentinel for a direct dependency), so their parentage is exact and
#+    the tree is a straight inversion of those fields.
#+  - JARs do not: the lock's jars entries have no requiredBy field.
#+    Their parentage is reconstructed at display time from the bundled
#+    fglpkg.json of every installed package (jarDeclarers). A JAR no
#+    manifest on disk claims hangs off the root — the same honest
#+    fallback the CycloneDX SBOM makes for every JAR
#+    (sbom.buildDependencyEdges).
#+
#+ fglpkg does no transitive POM resolution, so a JAR never has
#+ children: every JAR node is a leaf one level below whoever declared
#+ it, and all of the tree's depth comes from the Genero package graph.
OPTIONS SHORT CIRCUIT
PACKAGE fglpkg
IMPORT os
IMPORT FGL fglpkg.fglpkgutils
IMPORT FGL fglpkg.glob
IMPORT FGL fglpkg.manifest
IMPORT FGL fglpkg.lockfile
IMPORT FGL fglpkg.installer
&include "myassert.inc"

#+the lock file's sentinel for "declared by the root project"
PRIVATE CONSTANT ROOT_LABEL = "<root>"

--tree glyphs; non-ASCII output is already established in this CLI (the
--✓ of the install progress lines, the ─ divider of `outdated`), so
--there is no ASCII fallback mode. NEVER slice or pad through these:
--STRING positions are byte-based and the glyphs are multi-byte UTF-8 —
--they are only ever appended whole.
PRIVATE CONSTANT GLYPH_TEE = "├─ "
PRIVATE CONSTANT GLYPH_ELBOW = "└─ "
PRIVATE CONSTANT GLYPH_PIPE = "│  "
PRIVATE CONSTANT GLYPH_BLANK = "   "
PRIVATE CONSTANT REPEAT_MARKER = " (*)"
PRIVATE CONSTANT REPEAT_LEGEND = "(*) subtree already shown above"
PRIVATE CONSTANT NO_LOCK_NOTE =
    "(no fglpkg.lock — run 'fglpkg install' to see the dependency tree)"
PRIVATE CONSTANT EMPTY_INSTALL = "No packages installed."
PRIVATE CONSTANT FLAT_HEADER = "Installed packages:"
PRIVATE CONSTANT FLAT_JAR_HEADER = "Installed JARs:"

--─── flags ──────────────────────────────────────────────────────────────────

#+the parsed arguments of `fglpkg list` (Go listFlags); flat selects the
#+pre-tree output (one line per package, plus a JAR section) and is also
#+the automatic fallback when no lock file can supply parentage; depth
#+caps how deep the tree recurses, 0 meaning unlimited
PUBLIC TYPE TListFlags RECORD
  local BOOLEAN,
  global BOOLEAN,
  flat BOOLEAN,
  depth INT
END RECORD

#+parses `fglpkg list`'s arguments (Go parseListFlags): list gets its
#+own parser rather than the shared parseFlags for the same reason env
#+does — --depth takes a VALUE, in both the "--depth 2" and "--depth=2"
#+spellings. Unknown arguments are rejected.
FUNCTION parseListFlags(args fglpkgutils.TStringArr)
    RETURNS(BOOLEAN, TListFlags, STRING)
  DEFINE f TListFlags
  DEFINE i INT
  DEFINE ok BOOLEAN
  DEFINE err STRING
  LET f.local = FALSE
  LET f.global = FALSE
  LET f.flat = FALSE
  LET f.depth = 0
  LET i = 1
  WHILE i <= args.getLength()
    VAR a = args[i]
    CASE
      WHEN a == "--local" OR a == "-l"
        LET f.local = TRUE
      WHEN a == "--global" OR a == "-g"
        LET f.global = TRUE
      WHEN a == "--flat"
        LET f.flat = TRUE
      WHEN a == "--depth"
        IF i + 1 > args.getLength() THEN
          RETURN FALSE, f,
              "--depth requires a value (a non-negative integer; 0 means unlimited)"
        END IF
        LET i = i + 1
        CALL parseDepth(args[i]) RETURNING ok, f.depth, err
        IF NOT ok THEN
          RETURN FALSE, f, err
        END IF
      WHEN fglpkgutils.startsWith(a, "--depth=")
        CALL parseDepth(a.subString(9, a.getLength()))
            RETURNING ok, f.depth, err
        IF NOT ok THEN
          RETURN FALSE, f, err
        END IF
      OTHERWISE
        RETURN FALSE, f, SFMT('unknown argument "%1"', a)
    END CASE
    LET i = i + 1
  END WHILE
  IF f.local AND f.global THEN
    RETURN FALSE, f, "--local and --global are mutually exclusive"
  END IF
  RETURN TRUE, f, NULL
END FUNCTION

#+parses a --depth value like Go's setDepth (strconv.Atoi + the n >= 0
#+check): optional single +/- sign, then digits only. Values above INT
#+range are clamped — every such depth behaves as "unlimited" anyway —
#+but the accept/reject decision itself matches Atoi exactly, including
#+the int64 range check on 19-digit values
PRIVATE FUNCTION parseDepth(v STRING) RETURNS(BOOLEAN, INT, STRING)
  DEFINE chars fglpkgutils.TStringArr
  DEFINE i, first INT
  DEFINE neg, valid BOOLEAN
  DEFINE n BIGINT

  LET chars = fglpkgutils.explodeChars(v)
  LET first = 1
  LET neg = FALSE
  IF chars.getLength() >= 1 AND (chars[1] == "+" OR chars[1] == "-") THEN
    LET neg = (chars[1] == "-")
    LET first = 2
  END IF
  LET valid = (chars.getLength() >= first)
  FOR i = first TO chars.getLength()
    IF NOT fglpkgutils.isDigit(chars[i]) THEN
      LET valid = FALSE
      EXIT FOR
    END IF
  END FOR
  LET n = 0
  IF valid THEN
    --leading zeros do not count against the range check (Atoi parses
    --the VALUE); a negative with any non-zero value is rejected below,
    --so its exact magnitude never matters
    WHILE first < chars.getLength() AND chars[first] == "0"
      LET first = first + 1
    END WHILE
    CASE
      WHEN chars.getLength() - first + 1 > 19
        LET valid = FALSE --beyond int64: Atoi ErrRange
      WHEN chars.getLength() - first + 1 == 19
        VAR digits = joinFrom(chars, first)
        IF (neg AND digits > "9223372036854775808")
            OR (NOT neg AND digits > "9223372036854775807") THEN
          LET valid = FALSE --beyond int64: Atoi ErrRange
        ELSE
          LET n = 9223372036854775807 --clamp; only the sign matters now
        END IF
      OTHERWISE
        FOR i = first TO chars.getLength()
          LET n = n * 10 + fglpkgutils.parseInt(chars[i])
        END FOR
    END CASE
    IF valid AND neg AND n != 0 THEN
      LET valid = FALSE --Atoi succeeded but n < 0
    END IF
  END IF
  IF NOT valid THEN
    RETURN FALSE, 0,
        SFMT('invalid --depth "%1" (want a non-negative integer; 0 means unlimited)',
            v)
  END IF
  IF n > 2147483647 THEN
    LET n = 2147483647
  END IF
  RETURN TRUE, n, NULL
END FUNCTION

#+the characters of chars from index first on, re-joined into one string
PRIVATE FUNCTION joinFrom(chars fglpkgutils.TStringArr, first INT)
    RETURNS STRING
  DEFINE i INT
  VAR sb = base.StringBuffer.create()
  FOR i = first TO chars.getLength()
    CALL sb.append(chars[i])
  END FOR
  RETURN sb.toString()
END FUNCTION

--─── command ────────────────────────────────────────────────────────────────

#+the list command; returns the process exit code (Go cmdList — flag
#+errors exit 2 like the Go ExitError, everything else 1)
FUNCTION cmdList(args fglpkgutils.TStringArr) RETURNS INT
  DEFINE flags TListFlags
  DEFINE ok BOOLEAN
  DEFINE err STRING
  DEFINE lf lockfile.TLockfile
  CALL parseListFlags(args) RETURNING ok, flags, err
  IF NOT ok THEN
    CALL fglpkgutils.printStderr(err)
    RETURN 2
  END IF
  VAR home = resolveListHome(flags.local, flags.global)

  --the lock lives beside fglpkg.json in the project directory, not
  --inside .fglpkg/, and there is none for the global store — so the
  --tree is only available for a local project
  VAR projectDir = os.Path.pwd()
  VAR hasLock = (NOT flags.global) AND lockfile.lockExists(projectDir)

  IF flags.flat OR NOT hasLock THEN
    --only call out the missing lock when a tree was what the user
    --asked for and could not be given: under --flat or --global, flat
    --output is the right answer, not a fallback
    RETURN listFlat(home, (NOT flags.flat) AND (NOT flags.global))
  END IF

  CALL lockfile.load(projectDir) RETURNING ok, lf, err
  IF NOT ok THEN
    CALL fglpkgutils.printStderr(
        SFMT("failed to load %1: %2", lockfile.LOCK_FILENAME, err))
    RETURN 1
  END IF
  RETURN listTree(home, lf, projectDir, flags.depth)
END FUNCTION

#+the fglpkg home based on context (private copy of cli.4gl's
#+resolveHome — Go keeps cmdList in the same package, the port keeps
#+each command module self-contained)
PRIVATE FUNCTION resolveListHome(forceLocal BOOLEAN, forceGlobal BOOLEAN)
    RETURNS STRING
  IF forceLocal THEN
    RETURN fglpkgutils.localHome(os.Path.pwd())
  END IF
  IF forceGlobal THEN
    RETURN fglpkgutils.globalHome()
  END IF
  IF fglpkgutils.isProjectDir(".") THEN
    RETURN fglpkgutils.localHome(os.Path.pwd())
  END IF
  RETURN fglpkgutils.globalHome()
END FUNCTION

--─── flat output ────────────────────────────────────────────────────────────

#+prints the flat listing (Go listFlat): one line per installed package
#+followed by one line per installed JAR — the pre-tree output, kept for
#+--flat and used automatically wherever no lock file can supply
#+parentage. noteMissingLock adds the hint pointing at the tree
PRIVATE FUNCTION listFlat(home STRING, noteMissingLock BOOLEAN) RETURNS INT
  VAR pkgs = installer.listInstalled(home)
  VAR jars = listJars(home)
  CALL fglpkgutils.printStdoutNoNL(renderFlat(pkgs, jars, noteMissingLock))
  RETURN 0
END FUNCTION

#+renders the flat listing to a string (the io.Writer half of Go's
#+listFlat, split out so tests can assert the exact output)
FUNCTION renderFlat(pkgs installer.TInstalledPackages,
    jars fglpkgutils.TStringArr, noteMissingLock BOOLEAN) RETURNS STRING
  DEFINE i INT
  VAR sb = base.StringBuffer.create()
  IF pkgs.getLength() == 0 AND jars.getLength() == 0 THEN
    CALL sb.append(EMPTY_INSTALL)
    CALL sb.append("\n")
    RETURN sb.toString()
  END IF
  IF pkgs.getLength() > 0 THEN
    CALL sb.append(FLAT_HEADER)
    CALL sb.append("\n")
    FOR i = 1 TO pkgs.getLength()
      CALL sb.append(SFMT("  %1 %2\n",
          fglpkgutils.padRight(pkgs[i].name, 30), pkgs[i].version))
    END FOR
  END IF
  IF jars.getLength() > 0 THEN
    IF pkgs.getLength() > 0 THEN
      CALL sb.append("\n")
    END IF
    CALL sb.append(FLAT_JAR_HEADER)
    CALL sb.append("\n")
    FOR i = 1 TO jars.getLength()
      CALL sb.append(SFMT("  %1\n", jars[i]))
    END FOR
  END IF
  IF noteMissingLock THEN
    CALL sb.append("\n")
    CALL sb.append(NO_LOCK_NOTE)
    CALL sb.append("\n")
  END IF
  RETURN sb.toString()
END FUNCTION

#+the file names of all installed JARs, sorted for stable output (port
#+of Installer.ListJars). Unlike listInstalled there is no manifest to
#+consult: a JAR on disk is just a file, so the name is all there is.
#+Used by the flat mode, where no lock file is available to supply
#+coordinates
PRIVATE FUNCTION listJars(home STRING) RETURNS fglpkgutils.TStringArr
  DEFINE jars fglpkgutils.TStringArr
  DEFINE entry STRING
  VAR dir = fglpkgutils.jarsDir(home)
  IF NOT os.Path.exists(dir) THEN
    RETURN jars
  END IF
  VAR h = os.Path.dirOpen(dir)
  WHILE h > 0
    LET entry = os.Path.dirNext(h)
    IF entry IS NULL THEN
      EXIT WHILE
    END IF
    IF entry == "." OR entry == ".." THEN
      CONTINUE WHILE
    END IF
    IF os.Path.isDirectory(os.Path.join(dir, entry)) THEN
      CONTINUE WHILE
    END IF
    IF NOT isJarName(entry) THEN
      CONTINUE WHILE
    END IF
    LET jars[jars.getLength() + 1] = entry
  END WHILE
  IF h > 0 THEN
    CALL os.Path.dirClose(h)
  END IF
  CALL glob.sortBytewise(jars)
  RETURN jars
END FUNCTION

#+whether a file name is a JAR (Go: strings.EqualFold(filepath.Ext(name),
#+".jar") — a case-insensitive ".jar" suffix, which includes a file
#+named exactly ".jar")
PRIVATE FUNCTION isJarName(name STRING) RETURNS BOOLEAN
  VAR lower = name.toLowerCase()
  RETURN fglpkgutils.endsWith(lower, ".jar")
END FUNCTION

--─── tree command ───────────────────────────────────────────────────────────

#+prints the dependency tree recorded by the lock file (Go listTree);
#+the installed manifests are consulted only for JAR parentage, which
#+the lock does not record
PRIVATE FUNCTION listTree(home STRING, lf lockfile.TLockfile,
    projectDir STRING, maxDepth INT) RETURNS INT
  DEFINE root manifest.TManifest
  DEFINE ok BOOLEAN
  DEFINE err STRING
  DEFINE names fglpkgutils.TStringArr
  DEFINE jarParents DICTIONARY OF fglpkgutils.TStringArr
  DEFINE pool TListNodes
  DEFINE roots TIntArr
  DEFINE i INT
  IF lf.packages.getLength() == 0 AND lf.webcomponents.getLength() == 0
      AND lf.jars.getLength() == 0 THEN
    DISPLAY EMPTY_INSTALL
    RETURN 0
  END IF

  --a missing or unreadable root manifest costs only the root's own JAR
  --attributions, which then fall back to hanging off the root anyway —
  --so it is not worth failing the command over (load already returns
  --an empty manifest on failure)
  CALL manifest.load(projectDir) RETURNING ok, root, err
  FOR i = 1 TO lf.packages.getLength()
    LET names[i] = lf.packages[i].name
  END FOR

  CALL jarDeclarers(jarParents, home, root, names)
  CALL buildListTree(lf, jarParents, maxDepth) RETURNING pool, roots
  CALL fglpkgutils.printStdoutNoNL(writeTree(pool, roots, treeRootLabel(lf)))
  RETURN 0
END FUNCTION

#+renders the project heading, e.g. "myproject@1.0.0" (Go
#+treeRootLabel). A lock written for an unnamed project still needs a
#+root line for the tree to hang off, so fall back to the sentinel
FUNCTION treeRootLabel(lf lockfile.TLockfile) RETURNS STRING
  VAR name = lf.rootManifest.name
  VAR version = lf.rootManifest.version
  IF name IS NULL OR name.getLength() == 0 THEN
    RETURN ROOT_LABEL
  END IF
  IF version IS NULL OR version.getLength() == 0 THEN
    RETURN name
  END IF
  RETURN SFMT("%1@%2", name, version)
END FUNCTION

--─── JAR parentage ──────────────────────────────────────────────────────────

#+fills out with "groupId:artifactId" -> the names of the root project
#+("<root>") and the installed packages whose bundled manifest declares
#+that JAR (port of Installer.JarDeclarers + the Java half of
#+collectDeclared). It is how the tree reconstructs JAR parentage, which
#+the lock file does not record. The key is version-independent by
#+construction, so joining a locked JAR to its declaration survives the
#+resolver's higher-version-wins dedup. Packages with no manifest on
#+disk (webcomponent-only) are silently skipped
PRIVATE FUNCTION jarDeclarers(out DICTIONARY OF fglpkgutils.TStringArr,
    home STRING, root manifest.TManifest, pkgNames fglpkgutils.TStringArr)
  DEFINE pm manifest.TManifest
  DEFINE ok BOOLEAN
  DEFINE err STRING
  DEFINE i INT
  CALL addManifestJars(out, root, ROOT_LABEL)
  FOR i = 1 TO pkgNames.getLength()
    CALL manifest.load(
            os.Path.join(fglpkgutils.packagesDir(home), pkgNames[i]))
        RETURNING ok, pm, err
    IF NOT ok THEN
      CONTINUE FOR --not on disk (webcomponent-only) or unreadable
    END IF
    CALL addManifestJars(out, pm, pkgNames[i])
  END FOR
END FUNCTION

#+folds one manifest's Java dependencies across the prod, optional, and
#+dev scopes into out (Go manifestJavaDeps feeding JarDeclarers).
#+Published package manifests carry no dev deps (stripped at publish),
#+so including dev is harmless and keeps the root-fold robust against a
#+consumer's dev-declared JARs
PRIVATE FUNCTION addManifestJars(out DICTIONARY OF fglpkgutils.TStringArr,
    m manifest.TManifest, pkg STRING)
  CALL addJavaScope(out, m.dependencies.java, pkg)
  CALL addJavaScope(out, m.optionalDependencies.java, pkg)
  CALL addJavaScope(out, m.devDependencies.java, pkg)
END FUNCTION

#+records pkg as a declarer of every coordinate in deps; the same
#+package declaring a coordinate twice (e.g. in both prod and optional)
#+is still one edge
PRIVATE FUNCTION addJavaScope(out DICTIONARY OF fglpkgutils.TStringArr,
    deps manifest.TJavaDependencies, pkg STRING)
  DEFINE i, j INT
  DEFINE seenPkg BOOLEAN
  FOR i = 1 TO deps.getLength()
    VAR key = manifest.javaKey(deps[i])
    LET seenPkg = FALSE
    IF out.contains(key) THEN
      FOR j = 1 TO out[key].getLength()
        IF out[key][j] == pkg THEN
          LET seenPkg = TRUE
          EXIT FOR
        END IF
      END FOR
    END IF
    IF NOT seenPkg THEN
      LET out[key][out[key].getLength() + 1] = pkg
    END IF
  END FOR
END FUNCTION

--─── tree model ─────────────────────────────────────────────────────────────

PRIVATE CONSTANT KIND_PKG = 0
PRIVATE CONSTANT KIND_WEBCOMPONENT = 1
PRIVATE CONSTANT KIND_JAR = 2

#+one rendered row of the tree (Go listNode). BDL records cannot nest
#+recursively, so children holds indices into the flat node pool that
#+buildListTree returns alongside the root level. repeated marks a node
#+whose subtree was already expanded elsewhere in the tree: it renders
#+with the (*) marker and is never recursed into, which is also what
#+makes a dependency cycle terminate
PUBLIC TYPE TListNode RECORD
  label STRING, --a package name or a JAR's "groupId:artifactId"
  version STRING,
  kind INT, --KIND_PKG / KIND_WEBCOMPONENT / KIND_JAR
  scope STRING, --"dev", "optional", or "" for production
  repeated BOOLEAN,
  children DYNAMIC ARRAY OF INTEGER --indices into the node pool
END RECORD

PUBLIC TYPE TListNodes DYNAMIC ARRAY OF TListNode

PUBLIC TYPE TIntArr DYNAMIC ARRAY OF INTEGER

#+one node candidate, indexed by its parent's name (Go's entry)
PRIVATE TYPE TEntry RECORD
  label STRING,
  version STRING,
  kind INT,
  scope STRING
END RECORD

PRIVATE TYPE TEntries DYNAMIC ARRAY OF TEntry

#+assembles the root project's children from a loaded lock file plus a
#+JAR-key -> declaring-package map (Go buildListTree). maxDepth caps
#+recursion depth, 0 meaning unlimited. Pure — every input is a value —
#+so the whole tree shape is unit-testable without a filesystem.
#+Returns the node pool and the indices of the root's children
FUNCTION buildListTree(lf lockfile.TLockfile,
    jarParents DICTIONARY OF fglpkgutils.TStringArr, maxDepth INT)
    RETURNS(TListNodes, TIntArr)
  DEFINE pool TListNodes
  DEFINE roots TIntArr
  DEFINE byParent DICTIONARY OF TEntries
  DEFINE known, seen DICTIONARY OF BOOLEAN
  DEFINE parents fglpkgutils.TStringArr
  DEFINE e TEntry
  DEFINE i, j INT

  --known records which parent names actually exist as packages, so an
  --unknown parent can be collapsed onto the root instead of dropped
  FOR i = 1 TO lf.packages.getLength()
    IF lf.packages[i].name IS NOT NULL THEN
      LET known[lf.packages[i].name] = TRUE
    END IF
  END FOR
  FOR i = 1 TO lf.webcomponents.getLength()
    IF lf.webcomponents[i].name IS NOT NULL THEN
      LET known[lf.webcomponents[i].name] = TRUE
    END IF
  END FOR

  FOR i = 1 TO lf.packages.getLength()
    LET e.label = lf.packages[i].name
    LET e.version = lf.packages[i].version
    LET e.kind = KIND_PKG
    LET e.scope = lf.packages[i].scope
    CALL attach(byParent, known, lf.packages[i].requiredBy, e)
  END FOR
  FOR i = 1 TO lf.webcomponents.getLength()
    LET e.label = lf.webcomponents[i].name
    LET e.version = lf.webcomponents[i].version
    LET e.kind = KIND_WEBCOMPONENT
    LET e.scope = lf.webcomponents[i].scope
    CALL attach(byParent, known, lf.webcomponents[i].requiredBy, e)
  END FOR
  FOR i = 1 TO lf.jars.getLength()
    LET e.label = lf.jars[i].key
    LET e.version = lf.jars[i].version
    LET e.kind = KIND_JAR
    LET e.scope = lf.jars[i].scope
    VAR k = lf.jars[i].key
    IF k IS NULL OR NOT jarParents.contains(k)
        OR jarParents[k].getLength() == 0 THEN
      --no manifest on disk declares it — the root is the only honest
      --place left to put it
      CALL appendEntry(byParent, ROOT_LABEL, e)
      CONTINUE FOR
    END IF
    FOR j = 1 TO jarParents[k].getLength()
      VAR parent = jarParents[k][j]
      IF parent IS NULL OR parent == ROOT_LABEL
          OR NOT known.contains(parent) THEN
        LET parent = ROOT_LABEL
      END IF
      CALL appendEntry(byParent, parent, e)
    END FOR
  END FOR

  --Genero packages and webcomponents before JARs at every level, then
  --alphabetical within each group — applied per node, not only at the
  --top
  LET parents = byParent.getKeys()
  FOR i = 1 TO parents.getLength()
    CALL sortEntries(byParent[parents[i]])
  END FOR

  LET roots = expand(pool, byParent, seen, ROOT_LABEL, 1, maxDepth)
  RETURN pool, roots
END FUNCTION

#+applies the same three rules as sbom.buildDependencyEdges — keep the
#+two in step: no requiredBy at all means a stray entry, which we assume
#+is direct; the "<root>" sentinel means direct; and an unknown parent
#+collapses onto the root rather than vanishing from the output
PRIVATE FUNCTION attach(byParent DICTIONARY OF TEntries,
    known DICTIONARY OF BOOLEAN, requiredBy fglpkgutils.TStringArr,
    e TEntry)
  DEFINE i INT
  IF requiredBy.getLength() == 0 THEN
    CALL appendEntry(byParent, ROOT_LABEL, e)
    RETURN
  END IF
  FOR i = 1 TO requiredBy.getLength()
    VAR parent = requiredBy[i]
    IF parent IS NULL OR parent == ROOT_LABEL
        OR NOT known.contains(parent) THEN
      LET parent = ROOT_LABEL
    END IF
    CALL appendEntry(byParent, parent, e)
  END FOR
END FUNCTION

PRIVATE FUNCTION appendEntry(byParent DICTIONARY OF TEntries,
    parent STRING, e TEntry)
  LET byParent[parent][byParent[parent].getLength() + 1].* = e.*
END FUNCTION

#+orders one sibling group: JARs after everything else, then label, then
#+version (Go's sort.SliceStable less function). A stable insertion sort
#+— sibling groups are small, and stability keeps equal entries in
#+attach order like SliceStable does
PRIVATE FUNCTION sortEntries(kids TEntries)
  DEFINE i, j INT
  DEFINE tmp TEntry
  FOR i = 2 TO kids.getLength()
    LET tmp.* = kids[i].*
    LET j = i - 1
    WHILE j >= 1 AND cmpEntries(kids[j], tmp) > 0
      LET kids[j + 1].* = kids[j].*
      LET j = j - 1
    END WHILE
    LET kids[j + 1].* = tmp.*
  END FOR
END FUNCTION

PRIVATE FUNCTION cmpEntries(a TEntry, b TEntry) RETURNS INT
  DEFINE c INT
  VAR ja = (a.kind == KIND_JAR)
  VAR jb = (b.kind == KIND_JAR)
  IF ja != jb THEN
    RETURN IIF(jb, -1, 1) --non-JARs before JARs
  END IF
  LET c = fglpkgutils.cmpBytes(a.label, b.label)
  IF c != 0 THEN
    RETURN c
  END IF
  RETURN fglpkgutils.cmpBytes(a.version, b.version)
END FUNCTION

#+the dedup key: the identity of a node, not just its name, so two
#+versions of the same package both expand while a genuine repeat does
#+not (Go's key closure)
PRIVATE FUNCTION entryKey(e TEntry) RETURNS STRING
  RETURN SFMT("%1|%2@%3", e.kind, e.label, e.version)
END FUNCTION

#+expands one sibling level into pool nodes and returns their indices
#+(Go's expand closure). Duplicate entries collapse to a (*) leaf:
#+deduping on first VISIT rather than after the fact is what bounds a
#+cycle — a package that (transitively) requires itself is already seen
#+by the time we get back to it. JARs never have children (no transitive
#+POM resolution), so the depth cap only ever truncates the Genero graph
PRIVATE FUNCTION expand(pool TListNodes, byParent DICTIONARY OF TEntries,
    seen DICTIONARY OF BOOLEAN, parent STRING, depth INT, maxDepth INT)
    RETURNS TIntArr
  DEFINE out TIntArr
  DEFINE i, n INT
  IF NOT byParent.contains(parent) THEN
    RETURN out
  END IF
  VAR kids = byParent[parent]
  FOR i = 1 TO kids.getLength()
    VAR key = entryKey(kids[i])
    LET n = pool.getLength() + 1
    LET pool[n].label = kids[i].label
    LET pool[n].version = kids[i].version
    LET pool[n].kind = kids[i].kind
    LET pool[n].scope = kids[i].scope
    LET pool[n].repeated = FALSE
    IF seen.contains(key) THEN
      LET pool[n].repeated = TRUE
      LET out[out.getLength() + 1] = n
      CONTINUE FOR
    END IF
    LET seen[key] = TRUE
    IF maxDepth == 0 OR depth < maxDepth THEN
      LET pool[n].children =
          expand(pool, byParent, seen, kids[i].label, depth + 1, maxDepth)
    END IF
    LET out[out.getLength() + 1] = n
  END FOR
  RETURN out
END FUNCTION

--─── rendering ──────────────────────────────────────────────────────────────

#+renders the tree under a root heading, followed by a count summary and
#+— only when something was collapsed — the (*) legend (Go writeTree).
#+Returns the full text so tests can assert the exact output (the role
#+the io.Writer plays in Go)
FUNCTION writeTree(pool TListNodes, nodes TIntArr, rootHeading STRING)
    RETURNS STRING
  DEFINE pkgs, wcs, jars INT
  DEFINE repeated BOOLEAN
  VAR sb = base.StringBuffer.create()
  CALL sb.append(rootHeading)
  CALL sb.append("\n\n")
  CALL writeNodes(sb, pool, nodes, "")

  CALL countNodes(pool, nodes) RETURNING pkgs, wcs, jars, repeated
  CALL sb.append("\n")
  CALL sb.append(SFMT("%1 package%2", pkgs, pluralS(pkgs)))
  IF wcs > 0 THEN
    CALL sb.append(SFMT(", %1 webcomponent%2", wcs, pluralS(wcs)))
  END IF
  CALL sb.append(SFMT(", %1 JAR%2", jars, pluralS(jars)))
  CALL sb.append(".\n")
  IF repeated THEN
    CALL sb.append(REPEAT_LEGEND)
    CALL sb.append("\n")
  END IF
  RETURN sb.toString()
END FUNCTION

#+counts distinct entries per kind (a repeat is counted at its first,
#+expanded occurrence) and reports whether anything was collapsed
PRIVATE FUNCTION countNodes(pool TListNodes, nodes TIntArr)
    RETURNS(INT, INT, INT, BOOLEAN)
  DEFINE pkgs, wcs, jars, cp, cw, cj, i, n INT
  DEFINE repeated, cr BOOLEAN
  LET repeated = FALSE
  FOR i = 1 TO nodes.getLength()
    LET n = nodes[i]
    IF pool[n].repeated THEN
      LET repeated = TRUE
      CONTINUE FOR
    END IF
    CASE pool[n].kind
      WHEN KIND_WEBCOMPONENT
        LET wcs = wcs + 1
      WHEN KIND_JAR
        LET jars = jars + 1
      OTHERWISE
        LET pkgs = pkgs + 1
    END CASE
    CALL countNodes(pool, pool[n].children) RETURNING cp, cw, cj, cr
    LET pkgs = pkgs + cp
    LET wcs = wcs + cw
    LET jars = jars + cj
    IF cr THEN
      LET repeated = TRUE
    END IF
  END FOR
  RETURN pkgs, wcs, jars, repeated
END FUNCTION

#+renders one sibling level, threading the prefix that draws the
#+ancestors' continuation lines (Go writeNodes)
PRIVATE FUNCTION writeNodes(sb base.StringBuffer, pool TListNodes,
    nodes TIntArr, prefix STRING)
  DEFINE i INT
  DEFINE glyph, cont STRING
  FOR i = 1 TO nodes.getLength()
    IF i == nodes.getLength() THEN
      LET glyph = GLYPH_ELBOW
      LET cont = GLYPH_BLANK
    ELSE
      LET glyph = GLYPH_TEE
      LET cont = GLYPH_PIPE
    END IF
    IF prefix IS NOT NULL THEN
      CALL sb.append(prefix)
    END IF
    CALL sb.append(glyph)
    CALL sb.append(nodeText(pool, nodes[i]))
    CALL sb.append("\n")
    CALL writeNodes(sb, pool, pool[nodes[i]].children,
        fglpkgutils.concat(prefix, cont))
  END FOR
END FUNCTION

#+renders a single node: "myutils@1.4.2 (dev)" for a package,
#+"com.google.code.gson:gson  2.10.1" for a JAR (two spaces, matching
#+the coordinate/version layout of `fglpkg audit`)
PRIVATE FUNCTION nodeText(pool TListNodes, n INT) RETURNS STRING
  VAR sb = base.StringBuffer.create()
  IF pool[n].label IS NOT NULL THEN
    CALL sb.append(pool[n].label)
  END IF
  IF pool[n].version IS NOT NULL AND pool[n].version.getLength() > 0 THEN
    IF pool[n].kind == KIND_JAR THEN
      CALL sb.append("  ")
    ELSE
      CALL sb.append("@")
    END IF
    CALL sb.append(pool[n].version)
  END IF
  IF pool[n].kind == KIND_WEBCOMPONENT THEN
    CALL sb.append(" (webcomponent)")
  END IF
  IF pool[n].scope IS NOT NULL AND pool[n].scope.getLength() > 0 THEN
    CALL sb.append(SFMT(" (%1)", pool[n].scope))
  END IF
  IF pool[n].repeated THEN
    CALL sb.append(REPEAT_MARKER)
  END IF
  RETURN sb.toString()
END FUNCTION

#+"s" when n != 1 (Go pluralS, audit.go)
PRIVATE FUNCTION pluralS(n INT) RETURNS STRING
  RETURN IIF(n == 1, "", "s")
END FUNCTION
