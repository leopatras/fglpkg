#+ tests for list.4gl — port of internal/cli/list_test.go
OPTIONS SHORT CIRCUIT
IMPORT FGL testutils
IMPORT FGL fglpkg.fglpkgutils
IMPORT FGL fglpkg.lockfile
IMPORT FGL fglpkg.installer
IMPORT FGL fglpkg.list
&include "testassert.inc"

MAIN
  CALL testParseListFlags()
  CALL testNestsAndOrders()
  CALL testUnattributedJarGoesToRoot()
  CALL testJarWithTwoParents()
  CALL testSharedSubtreeCollapses()
  CALL testCycleTerminates()
  CALL testDistinctVersionsBothExpand()
  CALL testAnnotations()
  CALL testStrayParentsCollapseToRoot()
  CALL testDepthLimit()
  CALL testTreeRootLabelFallbacks()
  CALL testRenderFlatEmpty()
  CALL testRenderFlat()
  TSUMMARY()
END MAIN

--─── helpers ────────────────────────────────────────────────────────────────

#+space-separated CSV -> argument array (empty array for "")
FUNCTION argsOf(csv STRING) RETURNS fglpkgutils.TStringArr
  DEFINE none fglpkgutils.TStringArr
  IF csv IS NULL OR csv.getLength() == 0 THEN
    RETURN none
  END IF
  RETURN fglpkgutils.splitOnChar(csv, " ")
END FUNCTION

#+appends a locked package; requiredByCSV is comma-separated ("" = none)
FUNCTION addPkg(lf lockfile.TLockfile INOUT, name STRING, version STRING,
    requiredByCSV STRING)
  VAR n = lf.packages.getLength() + 1
  LET lf.packages[n].name = name
  LET lf.packages[n].version = version
  IF requiredByCSV IS NOT NULL AND requiredByCSV.getLength() > 0 THEN
    LET lf.packages[n].requiredBy =
        fglpkgutils.splitOnChar(requiredByCSV, ",")
  END IF
END FUNCTION

#+appends a locked JAR (key derived like Go lockedJar)
FUNCTION addJar(lf lockfile.TLockfile INOUT, grp STRING, artifact STRING,
    version STRING)
  VAR n = lf.jars.getLength() + 1
  LET lf.jars[n].key = SFMT("%1:%2", grp, artifact)
  LET lf.jars[n].groupId = grp
  LET lf.jars[n].artifactId = artifact
  LET lf.jars[n].version = version
END FUNCTION

#+the whole pipeline under test: lock + JAR attribution -> text (the
#+render helper of list_test.go)
FUNCTION render(lf lockfile.TLockfile,
    jp DICTIONARY OF fglpkgutils.TStringArr, maxDepth INT) RETURNS STRING
  DEFINE pool list.TListNodes
  DEFINE roots list.TIntArr
  CALL list.buildListTree(lf, jp, maxDepth) RETURNING pool, roots
  RETURN list.writeTree(pool, roots, list.treeRootLabel(lf))
END FUNCTION

#+non-overlapping occurrences of sub in s (strings.Count)
FUNCTION countOccurrences(s STRING, sub STRING) RETURNS INT
  DEFINE cnt, idx INT
  LET idx = 1
  WHILE TRUE
    LET idx = s.getIndexOf(sub, idx)
    IF idx == 0 THEN
      EXIT WHILE
    END IF
    LET cnt = cnt + 1
    LET idx = idx + sub.getLength()
  END WHILE
  RETURN cnt
END FUNCTION

--─── flag parsing ───────────────────────────────────────────────────────────

FUNCTION checkFlagsOK(csv STRING, wantLocal BOOLEAN, wantGlobal BOOLEAN,
    wantFlat BOOLEAN, wantDepth INT)
  DEFINE ok BOOLEAN
  DEFINE f list.TListFlags
  DEFINE err STRING
  VAR args = argsOf(csv)
  CALL list.parseListFlags(args) RETURNING ok, f, err
  TOK(ok)
  TEQ(err, NULL)
  TOK(f.local == wantLocal)
  TOK(f.global == wantGlobal)
  TOK(f.flat == wantFlat)
  TEQ(f.depth, wantDepth)
END FUNCTION

FUNCTION checkFlagsErr(csv STRING, wantErr STRING)
  DEFINE ok BOOLEAN
  DEFINE f list.TListFlags
  DEFINE err STRING
  VAR args = argsOf(csv)
  CALL list.parseListFlags(args) RETURNING ok, f, err
  TOK(NOT ok)
  TEQ(err, wantErr)
END FUNCTION

FUNCTION testParseListFlags()
  CALL checkFlagsOK("", FALSE, FALSE, FALSE, 0)
  CALL checkFlagsOK("--flat", FALSE, FALSE, TRUE, 0)
  CALL checkFlagsOK("-l", TRUE, FALSE, FALSE, 0)
  CALL checkFlagsOK("-g", FALSE, TRUE, FALSE, 0)
  CALL checkFlagsOK("--depth 2", FALSE, FALSE, FALSE, 2)
  CALL checkFlagsOK("--depth=3", FALSE, FALSE, FALSE, 3)
  CALL checkFlagsOK("--depth=0", FALSE, FALSE, FALSE, 0)
  CALL checkFlagsOK("--global --flat --depth=1", FALSE, TRUE, TRUE, 1)
  --Atoi quirks the port must match: leading +, leading zeros, "-0"
  CALL checkFlagsOK("--depth=+2", FALSE, FALSE, FALSE, 2)
  CALL checkFlagsOK("--depth=007", FALSE, FALSE, FALSE, 7)
  CALL checkFlagsOK("--depth=-0", FALSE, FALSE, FALSE, 0)

  CALL checkFlagsErr("--local --global",
      "--local and --global are mutually exclusive")
  CALL checkFlagsErr("--force", 'unknown argument "--force"')
  --previously accepted and silently ignored; now an error, as for env
  CALL checkFlagsErr("somejunk", 'unknown argument "somejunk"')
  CALL checkFlagsErr("--depth",
      "--depth requires a value (a non-negative integer; 0 means unlimited)")
  CALL checkFlagsErr("--depth=abc",
      'invalid --depth "abc" (want a non-negative integer; 0 means unlimited)')
  CALL checkFlagsErr("--depth=-1",
      'invalid --depth "-1" (want a non-negative integer; 0 means unlimited)')
  CALL checkFlagsErr("--depth=",
      'invalid --depth "" (want a non-negative integer; 0 means unlimited)')
  CALL checkFlagsErr("--depth=1.5",
      'invalid --depth "1.5" (want a non-negative integer; 0 means unlimited)')
END FUNCTION

--─── tree building & rendering ──────────────────────────────────────────────

FUNCTION testNestsAndOrders()
  DEFINE lf lockfile.TLockfile
  DEFINE jp DICTIONARY OF fglpkgutils.TStringArr
  LET lf.rootManifest.name = "myproject"
  LET lf.rootManifest.version = "1.0.0"
  CALL addPkg(lf, "dbtools", "2.1.0", "<root>")
  CALL addPkg(lf, "myutils", "1.4.2", "dbtools")
  CALL addJar(lf, "com.google.code.gson", "gson", "2.10.1")
  CALL addJar(lf, "com.google.guava", "guava", "32.1.3-jre")
  CALL addJar(lf, "org.apache.poi", "poi", "5.2.5")
  LET jp["com.google.code.gson:gson"][1] = "<root>"
  LET jp["com.google.guava:guava"][1] = "myutils"
  LET jp["org.apache.poi:poi"][1] = "dbtools"

  VAR got = render(lf, jp, 0)
  VAR want = "myproject@1.0.0\n"
      || "\n"
      || "├─ dbtools@2.1.0\n"
      || "│  ├─ myutils@1.4.2\n"
      || "│  │  └─ com.google.guava:guava  32.1.3-jre\n"
      || "│  └─ org.apache.poi:poi  5.2.5\n"
      || "└─ com.google.code.gson:gson  2.10.1\n"
      || "\n"
      || "2 packages, 3 JARs.\n"
  TEQ(got, want)
END FUNCTION

#+a JAR that no installed manifest declares must still appear — at the
#+top level, which is the only honest place for it
FUNCTION testUnattributedJarGoesToRoot()
  DEFINE lf lockfile.TLockfile
  DEFINE jp DICTIONARY OF fglpkgutils.TStringArr
  LET lf.rootManifest.name = "app"
  LET lf.rootManifest.version = "0.1.0"
  CALL addPkg(lf, "dbtools", "2.1.0", "<root>")
  CALL addJar(lf, "org.orphan", "mystery", "1.0.0")
  VAR got = render(lf, jp, 0)
  TOK(fglpkgutils.contains(got, "└─ org.orphan:mystery  1.0.0"))
END FUNCTION

#+a JAR declared by two packages appears under both: the tree answers
#+"who asked for this", and both did
FUNCTION testJarWithTwoParents()
  DEFINE lf lockfile.TLockfile
  DEFINE jp DICTIONARY OF fglpkgutils.TStringArr
  LET lf.rootManifest.name = "app"
  LET lf.rootManifest.version = "0.1.0"
  CALL addPkg(lf, "alpha", "1.0.0", "<root>")
  CALL addPkg(lf, "beta", "1.0.0", "<root>")
  CALL addJar(lf, "commons-io", "commons-io", "2.15.1")
  LET jp["commons-io:commons-io"][1] = "alpha"
  LET jp["commons-io:commons-io"][2] = "beta"
  VAR got = render(lf, jp, 0)
  --the second occurrence collapses to a (*) leaf, and the count is not
  --double-charged
  TEQ(countOccurrences(got, "commons-io:commons-io"), 2)
  TOK(fglpkgutils.contains(got, "commons-io:commons-io  2.15.1 (*)"))
  TOK(fglpkgutils.contains(got, "2 packages, 1 JAR."))
  TOK(fglpkgutils.contains(got, "(*) subtree already shown above"))
END FUNCTION

#+a shared transitive dependency expands once, then collapses
FUNCTION testSharedSubtreeCollapses()
  DEFINE lf lockfile.TLockfile
  DEFINE jp DICTIONARY OF fglpkgutils.TStringArr
  LET lf.rootManifest.name = "app"
  LET lf.rootManifest.version = "0.1.0"
  CALL addPkg(lf, "alpha", "1.0.0", "<root>")
  CALL addPkg(lf, "beta", "1.0.0", "<root>")
  CALL addPkg(lf, "shared", "3.0.0", "alpha,beta")
  CALL addPkg(lf, "deep", "4.0.0", "shared")
  VAR got = render(lf, jp, 0)
  TEQ(countOccurrences(got, "deep@4.0.0"), 1)
  TOK(fglpkgutils.contains(got, "shared@3.0.0 (*)"))
  TOK(fglpkgutils.contains(got, "4 packages, 0 JARs."))
END FUNCTION

#+a dependency cycle in a hand-edited lock must terminate
FUNCTION testCycleTerminates()
  DEFINE lf lockfile.TLockfile
  DEFINE jp DICTIONARY OF fglpkgutils.TStringArr
  LET lf.rootManifest.name = "app"
  LET lf.rootManifest.version = "0.1.0"
  CALL addPkg(lf, "a", "1.0.0", "<root>,b")
  CALL addPkg(lf, "b", "1.0.0", "a")
  --a is attached to both the root and b, so it appears twice: expanded
  --under the root, then collapsed where the cycle closes. b appears once
  VAR got = render(lf, jp, 0)
  TOK(fglpkgutils.contains(got, "a@1.0.0 (*)"))
  TEQ(countOccurrences(got, "a@1.0.0"), 2)
  TEQ(countOccurrences(got, "b@1.0.0"), 1)
  TOK(fglpkgutils.contains(got, "2 packages, 0 JARs."))
END FUNCTION

#+two versions of the same name are distinct nodes: dedup keys on
#+identity, not on the name alone
FUNCTION testDistinctVersionsBothExpand()
  DEFINE lf lockfile.TLockfile
  DEFINE jp DICTIONARY OF fglpkgutils.TStringArr
  LET lf.rootManifest.name = "app"
  LET lf.rootManifest.version = "0.1.0"
  CALL addPkg(lf, "alpha", "1.0.0", "<root>")
  CALL addPkg(lf, "alpha", "2.0.0", "<root>")
  VAR got = render(lf, jp, 0)
  TOK(NOT fglpkgutils.contains(got, "(*)"))
  TOK(fglpkgutils.contains(got, "2 packages, 0 JARs."))
END FUNCTION

FUNCTION testAnnotations()
  DEFINE lf lockfile.TLockfile
  DEFINE jp DICTIONARY OF fglpkgutils.TStringArr
  LET lf.rootManifest.name = "app"
  LET lf.rootManifest.version = "0.1.0"
  CALL addPkg(lf, "testkit", "1.0.0", "<root>")
  CALL addPkg(lf, "maybe", "1.0.0", "<root>")
  LET lf.packages[1].scope = "dev"
  LET lf.packages[2].scope = "optional"
  LET lf.webcomponents[1].name = "chart-3d"
  LET lf.webcomponents[1].version = "0.9.0"
  LET lf.webcomponents[1].requiredBy[1] = "<root>"

  VAR got = render(lf, jp, 0)
  TOK(fglpkgutils.contains(got, "testkit@1.0.0 (dev)"))
  TOK(fglpkgutils.contains(got, "maybe@1.0.0 (optional)"))
  TOK(fglpkgutils.contains(got, "chart-3d@0.9.0 (webcomponent)"))
  TOK(fglpkgutils.contains(got, "2 packages, 1 webcomponent, 0 JARs."))
END FUNCTION

#+an entry whose requiredBy names a package that isn't in the lock, or
#+is empty, collapses onto the root rather than vanishing (the sbom
#+rules)
FUNCTION testStrayParentsCollapseToRoot()
  DEFINE lf lockfile.TLockfile
  DEFINE jp DICTIONARY OF fglpkgutils.TStringArr
  LET lf.rootManifest.name = "app"
  LET lf.rootManifest.version = "0.1.0"
  CALL addPkg(lf, "ghost-child", "1.0.0", "not-in-this-lock")
  CALL addPkg(lf, "no-parent", "2.0.0", "")
  VAR got = render(lf, jp, 0)
  TOK(fglpkgutils.contains(got, "├─ ghost-child@1.0.0"))
  TOK(fglpkgutils.contains(got, "└─ no-parent@2.0.0"))
END FUNCTION

FUNCTION testDepthLimit()
  DEFINE lf lockfile.TLockfile
  DEFINE jp DICTIONARY OF fglpkgutils.TStringArr
  LET lf.rootManifest.name = "app"
  LET lf.rootManifest.version = "0.1.0"
  CALL addPkg(lf, "level1", "1.0.0", "<root>")
  CALL addPkg(lf, "level2", "1.0.0", "level1")
  CALL addPkg(lf, "level3", "1.0.0", "level2")
  VAR got = render(lf, jp, 2)
  TOK(fglpkgutils.contains(got, "level2@1.0.0"))
  TOK(NOT fglpkgutils.contains(got, "level3"))
  --truncated entries are not counted: the counts reflect what was
  --rendered
  TOK(fglpkgutils.contains(got, "2 packages"))
END FUNCTION

#+a lock naming no project still needs a heading for the tree to hang off
FUNCTION testTreeRootLabelFallbacks()
  DEFINE lf lockfile.TLockfile
  LET lf.rootManifest.name = "myproject"
  LET lf.rootManifest.version = "1.0.0"
  TEQ(list.treeRootLabel(lf), "myproject@1.0.0")
  LET lf.rootManifest.version = NULL
  TEQ(list.treeRootLabel(lf), "myproject")
  LET lf.rootManifest.name = NULL
  TEQ(list.treeRootLabel(lf), "<root>")
END FUNCTION

--─── flat output ────────────────────────────────────────────────────────────

FUNCTION testRenderFlatEmpty()
  DEFINE pkgs installer.TInstalledPackages
  DEFINE jars fglpkgutils.TStringArr
  TEQ(list.renderFlat(pkgs, jars, FALSE), "No packages installed.\n")
  --the missing-lock note is suppressed when there is nothing to list
  TEQ(list.renderFlat(pkgs, jars, TRUE), "No packages installed.\n")
END FUNCTION

FUNCTION testRenderFlat()
  DEFINE pkgs installer.TInstalledPackages
  DEFINE jars fglpkgutils.TStringArr
  LET pkgs[1].name = "dbtools"
  LET pkgs[1].version = "2.1.0"
  LET pkgs[2].name = "myutils"
  LET pkgs[2].version = "1.4.2"
  LET jars[1] = "gson-2.10.1.jar"
  VAR want = "Installed packages:\n"
      || "  dbtools                        2.1.0\n"
      || "  myutils                        1.4.2\n"
      || "\n"
      || "Installed JARs:\n"
      || "  gson-2.10.1.jar\n"
  TEQ(list.renderFlat(pkgs, jars, FALSE), want)
  VAR wantNote = want || "\n"
      || "(no fglpkg.lock — run 'fglpkg install' to see the dependency tree)\n"
  TEQ(list.renderFlat(pkgs, jars, TRUE), wantNote)

  --JARs only: no blank separator before the JAR header
  CALL pkgs.clear()
  VAR wantJarsOnly = "Installed JARs:\n  gson-2.10.1.jar\n"
  TEQ(list.renderFlat(pkgs, jars, FALSE), wantJarsOnly)
END FUNCTION
