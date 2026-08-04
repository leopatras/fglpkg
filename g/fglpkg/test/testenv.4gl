#+ tests for env.4gl — port of a representative subset of
#+ internal/env/{env,merged,resources,shell}_test.go (the fixture-driven
#+ scanner/plan/render tests; the pure shell matrix lives in testshell.4gl)
OPTIONS SHORT CIRCUIT
IMPORT os
IMPORT FGL testutils
IMPORT FGL fglpkg.env
IMPORT FGL fglpkg.fglpkgutils
IMPORT FGL fglpkg.shell
&include "testassert.inc"

MAIN
  CALL testLegacyStoreOnFGLLDPATH()
  CALL testMergedRootCoveredDropsStore()
  CALL testMixedPackageKeepsStore()
  CALL testProgramNeverForcesKeep()
  CALL testCorruptManifestKeepsStore()
  CALL testNoMergedRootKeepsMaterializedStore()
  CALL testAssetHarvestingLeafDirs()
  CALL testNoResourceVarsWhenOnlyModules()
  CALL testWebcomponentsImagePathAndGasHint()
  CALL testProfilesDeclaredOrderAndInversion()
  CALL testProfilesGlobalBeforeLocal()
  CALL testProfileWarnings()
  CALL testCollisionWarningBetweenPackages()
  CALL testNoCollisionForSamePackageAcrossScopes()
  CALL testCollisionWithinOnePackage()
  CALL testClasspathAnchor()
  CALL testGSTOutput()
  CALL testAlwaysLDAndEmptyLocal()
  CALL testGenerateGlobalIgnoresLocal()
  CALL testLocalEqualsGlobalNoDuplicates()
  CALL testShellThreading()
  CALL testRawEnvAndOrder()
  CALL testValueLengthWarning()
  CALL testWarningCap()
  CALL testWarningsReset()
  TSUMMARY()
END MAIN

--─── fixture helpers ─────────────────────────────────────────────────────────

#+creates a fresh project dir and chdirs into it; returns the RESOLVED
#+path (os.Path.pwd after chDir), so expectations match what env's
#+os.Path.fullPath(".fglpkg") computes even when the temp base is a
#+symlink (/tmp -> /private/tmp on macOS)
FUNCTION newProject() RETURNS STRING
  VAR dir = fglpkgutils.makeTempDir()
  TOK(os.Path.chDir(dir))
  RETURN os.Path.pwd()
END FUNCTION

#+writes a project-relative file (forward-slash rel), creating parents
FUNCTION writeFile(rel STRING, content STRING)
  VAR full = os.Path.join(os.Path.pwd(), rel)
  CALL fglpkgutils.mkdirp(os.Path.dirName(full))
  CALL fglpkgutils.writeStringToFile(full, content)
END FUNCTION

FUNCTION writeUnder(root STRING, rel STRING, content STRING)
  VAR full = os.Path.join(root, rel)
  CALL fglpkgutils.mkdirp(os.Path.dirName(full))
  CALL fglpkgutils.writeStringToFile(full, content)
END FUNCTION

#+a minimal loadable manifest; extra is spliced in after the version
#+(e.g. ', "profile": ["a.4gp"]')
FUNCTION manifestJSON(name STRING, extra STRING) RETURNS STRING
  RETURN SFMT('{ "name": "%1", "version": "1.0.0"%2, "dependencies": { "fgl": {} } }', name, NVL(extra, ""))
END FUNCTION

#+extracts the fglpkg-managed value of key from rendered sh lines,
#+stripping the prepend wrapper; NULL when key has no statement. The
#+wrapper is DERIVED by rendering sentinels through shell.prependLine
#+(quoted probe first — see Go's envLine for why that order is
#+unambiguous), so this helper cannot disagree with the emitter.
FUNCTION envValue(lines fglpkgutils.TStringArr, key STRING) RETURNS STRING
  DEFINE probes fglpkgutils.TStringArr
  DEFINE pi, i, idx INT
  LET probes[1] = "FGLPKG SENTINEL" --reproduces the quoted form
  LET probes[2] = "FGLPKGSENTINEL" --reproduces the bare form
  FOR pi = 1 TO 2
    VAR tpl = shell.prependLine("sh", key, probes[pi], env.pathSeparator())
    LET idx = tpl.getIndexOf(probes[pi], 1)
    TOK(idx > 0)
    VAR prefix = tpl.subString(1, idx - 1)
    VAR suffix = tpl.subString(idx + probes[pi].getLength(), tpl.getLength())
    FOR i = 1 TO lines.getLength()
      IF lines[i].getLength() >= prefix.getLength() + suffix.getLength() AND fglpkgutils.startsWith(lines[i], prefix) AND fglpkgutils.endsWith(lines[i], suffix) THEN
        VAR value = lines[i].subString(prefix.getLength() + 1, lines[i].getLength() - suffix.getLength())
        IF pi == 1 THEN
          LET value = fglpkgutils.replace(value, "'\\''", "'")
        END IF
        RETURN value
      END IF
    END FOR
  END FOR
  RETURN NULL
END FUNCTION

#+key's value split into individual path entries (empty when absent)
FUNCTION envParts(lines fglpkgutils.TStringArr, key STRING) RETURNS fglpkgutils.TStringArr
  DEFINE none fglpkgutils.TStringArr
  VAR value = envValue(lines, key)
  IF value IS NULL OR value.getLength() == 0 THEN
    RETURN none
  END IF
  RETURN fglpkgutils.splitOnChar(value, env.pathSeparator())
END FUNCTION

#+index of want as a whole entry (0 when absent) — substring matching is
#+not good enough: a store root is a path PREFIX of every leaf dir in it
FUNCTION indexOfPart(parts fglpkgutils.TStringArr, want STRING) RETURNS INT
  DEFINE i INT
  FOR i = 1 TO parts.getLength()
    IF parts[i] == want THEN
      RETURN i
    END IF
  END FOR
  RETURN 0
END FUNCTION

--─── FGLLDPATH: store dirs vs merged root ────────────────────────────────────

#+a legacy package (no generoPackages) keeps its store dir on FGLLDPATH
FUNCTION testLegacyStoreOnFGLLDPATH()
  DEFINE lines, parts fglpkgutils.TStringArr
  VAR proj = newProject()
  CALL writeFile(".fglpkg/packages/mylib/fglpkg.json", manifestJSON("mylib", ""))
  CALL writeFile(".fglpkg/packages/mylib/Root.42m", "M")
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  LET parts = envParts(lines, "FGLLDPATH")
  TEQ(parts.getLength(), 1)
  TEQ(parts[1], os.Path.join(proj, ".fglpkg/packages/mylib"))
  TEQ(env.envWarnings().getLength(), 0)
END FUNCTION

#+a materialized, fully merged package is dropped from FGLLDPATH: the
#+merged root alone carries its modules
FUNCTION testMergedRootCoveredDropsStore()
  DEFINE lines, parts fglpkgutils.TStringArr
  VAR proj = newProject()
  CALL writeFile(".fglpkg/packages/nslib/fglpkg.json", manifestJSON("nslib", ', "generoPackages": ["com.acme"]'))
  CALL writeFile(".fglpkg/packages/nslib/com/acme/Lib.42m", "LIB")
  CALL writeFile(".fglpkg/merged/com/acme/Lib.42m", "LIB")
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  LET parts = envParts(lines, "FGLLDPATH")
  TEQ(parts.getLength(), 1)
  TEQ(parts[1], os.Path.join(proj, ".fglpkg/merged"))
END FUNCTION

#+a materialized package still shipping an un-merged flat .42m keeps its
#+store entry (after the merged root, which is emitted first)
FUNCTION testMixedPackageKeepsStore()
  DEFINE lines, parts fglpkgutils.TStringArr
  VAR proj = newProject()
  CALL writeFile(".fglpkg/packages/nslib/fglpkg.json", manifestJSON("nslib", ', "generoPackages": ["com.acme"]'))
  CALL writeFile(".fglpkg/packages/nslib/com/acme/Lib.42m", "LIB")
  CALL writeFile(".fglpkg/packages/nslib/Extra.42m", "EXTRA")
  CALL writeFile(".fglpkg/merged/com/acme/Lib.42m", "LIB")
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  LET parts = envParts(lines, "FGLLDPATH")
  TEQ(parts.getLength(), 2)
  TEQ(parts[1], os.Path.join(proj, ".fglpkg/merged"))
  TEQ(parts[2], os.Path.join(proj, ".fglpkg/packages/nslib"))
END FUNCTION

#+declared program modules run by path and never force the store dir to
#+be kept, however un-merged they are
FUNCTION testProgramNeverForcesKeep()
  DEFINE lines, parts fglpkgutils.TStringArr
  VAR proj = newProject()
  CALL writeFile(".fglpkg/packages/nslib/fglpkg.json", manifestJSON("nslib", ', "generoPackages": ["com.acme"], "programs": ["test/TestProg"]'))
  CALL writeFile(".fglpkg/packages/nslib/com/acme/Lib.42m", "LIB")
  CALL writeFile(".fglpkg/packages/nslib/test/TestProg.42m", "PROG")
  CALL writeFile(".fglpkg/merged/com/acme/Lib.42m", "LIB")
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  LET parts = envParts(lines, "FGLLDPATH")
  TEQ(parts.getLength(), 1)
  TEQ(parts[1], os.Path.join(proj, ".fglpkg/merged"))
END FUNCTION

#+a manifest read error must never drop a package from FGLLDPATH, and
#+resources are still harvested (a scan never fails)
FUNCTION testCorruptManifestKeepsStore()
  DEFINE lines, parts fglpkgutils.TStringArr
  VAR proj = newProject()
  CALL writeFile(".fglpkg/packages/broken/fglpkg.json", "{ not json")
  CALL writeFile(".fglpkg/packages/broken/com/acme/Lib.42m", "LIB")
  CALL writeFile(".fglpkg/packages/broken/forms/Customer.42f", "FORM")
  CALL writeFile(".fglpkg/merged/com/acme/Lib.42m", "LIB")
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  LET parts = envParts(lines, "FGLLDPATH")
  TEQ(parts.getLength(), 2)
  TEQ(parts[1], os.Path.join(proj, ".fglpkg/merged"))
  TEQ(parts[2], os.Path.join(proj, ".fglpkg/packages/broken"))
  LET parts = envParts(lines, "FGLRESOURCEPATH")
  TEQ(parts.getLength(), 1)
  TEQ(parts[1], os.Path.join(proj, ".fglpkg/packages/broken/forms"))
  TEQ(env.envWarnings().getLength(), 0)
END FUNCTION

#+covered requires an ACTIVE merged root: a materialized store with no
#+merged tree keeps resolving through its store dir
FUNCTION testNoMergedRootKeepsMaterializedStore()
  DEFINE lines, parts fglpkgutils.TStringArr
  VAR proj = newProject()
  CALL writeFile(".fglpkg/packages/nslib/fglpkg.json", manifestJSON("nslib", ', "generoPackages": ["com.acme"]'))
  CALL writeFile(".fglpkg/packages/nslib/com/acme/Lib.42m", "LIB")
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  LET parts = envParts(lines, "FGLLDPATH")
  TEQ(parts.getLength(), 1)
  TEQ(parts[1], os.Path.join(proj, ".fglpkg/packages/nslib"))
END FUNCTION

--─── asset harvesting ────────────────────────────────────────────────────────

#+resources are emitted per LEAF directory (searched by basename,
#+non-recursively — the store root would never resolve them); extension
#+matching is lowercased; dot-DIRS are skipped but dot-FILES kept
FUNCTION testAssetHarvestingLeafDirs()
  DEFINE lines, parts fglpkgutils.TStringArr
  VAR proj = newProject()
  VAR pkg = os.Path.join(proj, ".fglpkg/packages/poiapi")
  CALL writeFile(".fglpkg/packages/poiapi/fglpkg.json", manifestJSON("poiapi", ""))
  CALL writeFile(".fglpkg/packages/poiapi/com/fourjs/poiapi/Customer.42f", "FORM")
  CALL writeFile(".fglpkg/packages/poiapi/schema/stores.sch", "SCH")
  CALL writeFile(".fglpkg/packages/poiapi/img/logo.PNG", "PNG")
  CALL writeFile(".fglpkg/packages/poiapi/.git/secret.png", "SKIP")
  CALL writeFile(".fglpkg/packages/poiapi/.hidden.png", "KEEP")
  CALL writeFile(".fglpkg/packages/poiapi/Module.42m", "M")
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  LET parts = envParts(lines, "FGLRESOURCEPATH")
  TEQ(parts.getLength(), 1)
  TEQ(parts[1], os.Path.join(pkg, "com/fourjs/poiapi"))
  TEQ(indexOfPart(parts, pkg), 0)
  LET parts = envParts(lines, "FGLDBPATH")
  TEQ(parts.getLength(), 1)
  TEQ(parts[1], os.Path.join(pkg, "schema"))
  --walk order: the root's dot-file lands first, then img/
  LET parts = envParts(lines, "FGLIMAGEPATH")
  TEQ(parts.getLength(), 2)
  TEQ(parts[1], pkg)
  TEQ(parts[2], os.Path.join(pkg, "img"))
  TEQ(indexOfPart(parts, os.Path.join(pkg, ".git")), 0)
END FUNCTION

#+a modules-only package contributes no resource variables at all
FUNCTION testNoResourceVarsWhenOnlyModules()
  DEFINE lines fglpkgutils.TStringArr
  VAR proj = newProject()
  TOK(proj.getLength() > 0)
  CALL writeFile(".fglpkg/packages/mylib/fglpkg.json", manifestJSON("mylib", ""))
  CALL writeFile(".fglpkg/packages/mylib/Root.42m", "M")
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  TEQ(envValue(lines, "FGLRESOURCEPATH"), NULL)
  TEQ(envValue(lines, "FGLDBPATH"), NULL)
  TEQ(envValue(lines, "FGLIMAGEPATH"), NULL)
  TEQ(envValue(lines, "FGLPROFILE"), NULL)
END FUNCTION

#+FGLIMAGEPATH gets the PARENT of a non-empty webcomponents dir (the
#+loader searches <dir>/webcomponents/<TYPE>/...), before any packaged
#+image dir, plus the GAS hint comment pointing at webcomponents/
FUNCTION testWebcomponentsImagePathAndGasHint()
  DEFINE lines, parts fglpkgutils.TStringArr
  DEFINE i, hintIdx INT
  VAR proj = newProject()
  CALL writeFile(".fglpkg/webcomponents/mywc/mywc.html", "WC")
  CALL writeFile(".fglpkg/packages/poiapi/fglpkg.json", manifestJSON("poiapi", ""))
  CALL writeFile(".fglpkg/packages/poiapi/img/logo.png", "PNG")
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  LET parts = envParts(lines, "FGLIMAGEPATH")
  TEQ(parts.getLength(), 2)
  TEQ(parts[1], os.Path.join(proj, ".fglpkg"))
  TEQ(parts[2], os.Path.join(proj, ".fglpkg/packages/poiapi/img"))
  LET hintIdx = 0
  FOR i = 1 TO lines.getLength()
    IF fglpkgutils.startsWith(lines[i], "# For GAS") THEN
      LET hintIdx = i
    END IF
  END FOR
  TOK(hintIdx > 0)
  TEQ(lines[hintIdx], SFMT("# For GAS: add to your .xcf's <WEB_COMPONENT_DIRECTORY>: %1", os.Path.join(os.Path.join(proj, ".fglpkg"), "webcomponents")))
END FUNCTION

--─── FGLPROFILE ──────────────────────────────────────────────────────────────

#+declaration order is preserved within a package; between two packages
#+in one scope the accumulation is REVERSED (zeta loads before alpha so
#+alpha wins last-wins merging)
FUNCTION testProfilesDeclaredOrderAndInversion()
  DEFINE lines, parts fglpkgutils.TStringArr
  VAR proj = newProject()
  CALL writeFile(".fglpkg/packages/alpha/fglpkg.json", manifestJSON("alpha", ', "profile": ["profiles/a1.4gp", "profiles/a2.4gp"]'))
  CALL writeFile(".fglpkg/packages/alpha/profiles/a1.4gp", "A1")
  CALL writeFile(".fglpkg/packages/alpha/profiles/a2.4gp", "A2")
  CALL writeFile(".fglpkg/packages/zeta/fglpkg.json", manifestJSON("zeta", ', "profile": ["app.4gp"]'))
  CALL writeFile(".fglpkg/packages/zeta/app.4gp", "Z")
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  LET parts = envParts(lines, "FGLPROFILE")
  TEQ(parts.getLength(), 3)
  TEQ(parts[1], os.Path.join(proj, ".fglpkg/packages/zeta/app.4gp"))
  TEQ(parts[2], os.Path.join(proj, ".fglpkg/packages/alpha/profiles/a1.4gp"))
  TEQ(parts[3], os.Path.join(proj, ".fglpkg/packages/alpha/profiles/a2.4gp"))
  TEQ(env.envWarnings().getLength(), 0)
END FUNCTION

#+across scopes the global block is loaded BEFORE the local one, so the
#+locally installed copy wins the last-wins merge
FUNCTION testProfilesGlobalBeforeLocal()
  DEFINE lines, parts fglpkgutils.TStringArr
  VAR proj = newProject()
  VAR home = fglpkgutils.makeTempDir()
  CALL writeFile(".fglpkg/packages/localpkg/fglpkg.json", manifestJSON("localpkg", ', "profile": ["profiles/local.4gp"]'))
  CALL writeFile(".fglpkg/packages/localpkg/profiles/local.4gp", "L")
  CALL writeUnder(home, "packages/globalpkg/fglpkg.json", manifestJSON("globalpkg", ', "profile": ["profiles/global.4gp"]'))
  CALL writeUnder(home, "packages/globalpkg/profiles/global.4gp", "G")
  LET lines = env.generateExports(home, "")
  LET parts = envParts(lines, "FGLPROFILE")
  TEQ(parts.getLength(), 2)
  TEQ(parts[1], os.Path.join(home, "packages/globalpkg/profiles/global.4gp"))
  TEQ(parts[2], os.Path.join(proj, ".fglpkg/packages/localpkg/profiles/local.4gp"))
END FUNCTION

#+a missing profile file and an escaping path are dropped and reported
#+with the exact Go warning strings; the variable is not emitted
FUNCTION testProfileWarnings()
  DEFINE lines, w fglpkgutils.TStringArr
  VAR proj = newProject()
  CALL writeFile(".fglpkg/packages/poiapi/fglpkg.json", manifestJSON("poiapi", ', "profile": ["profiles/gone.4gp"]'))
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  TEQ(envValue(lines, "FGLPROFILE"), NULL)
  LET w = env.envWarnings()
  TEQ(w.getLength(), 1)
  TEQ(w[1], SFMT("FGLPROFILE: package \"poiapi\" declares profile \"profiles/gone.4gp\", but no such file is installed at %1; ignoring it.", os.Path.join(proj, ".fglpkg/packages/poiapi/profiles/gone.4gp")))
  --an escaping relative path, and an absolute one
  VAR proj2 = newProject()
  TOK(proj2.getLength() > 0)
  CALL writeFile(".fglpkg/packages/evil/fglpkg.json", manifestJSON("evil", ', "profile": ["../../../etc/passwd", "/abs/x.4gp"]'))
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  TEQ(envValue(lines, "FGLPROFILE"), NULL)
  LET w = env.envWarnings()
  TEQ(w.getLength(), 2)
  TEQ(w[1], "FGLPROFILE: package \"evil\" declares profile \"../../../etc/passwd\", which escapes the package directory; ignoring it.")
  TEQ(w[2], "FGLPROFILE: package \"evil\" declares profile \"/abs/x.4gp\", which escapes the package directory; ignoring it.")
END FUNCTION

--─── collisions ──────────────────────────────────────────────────────────────

#+basename shadowing between two packages is loud, names both packages
#+and the winning directory, and never reaches stdout lines
FUNCTION testCollisionWarningBetweenPackages()
  DEFINE lines, w fglpkgutils.TStringArr
  VAR proj = newProject()
  CALL writeFile(".fglpkg/packages/alpha/fglpkg.json", manifestJSON("alpha", ""))
  CALL writeFile(".fglpkg/packages/alpha/forms/Customer.42f", "FORM")
  CALL writeFile(".fglpkg/packages/beta/fglpkg.json", manifestJSON("beta", ""))
  CALL writeFile(".fglpkg/packages/beta/forms/Customer.42f", "FORM")
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  LET w = env.envWarnings()
  TEQ(w.getLength(), 1)
  TEQ(w[1], SFMT("FGLRESOURCEPATH: \"Customer.42f\" is shipped by both \"alpha\" (local) and \"beta\" (local).\n  These variables are searched by basename, first match wins: the copy in\n  %1 will be used and beta's is shadowed.\n  Rename one of the two files, or set FGLRESOURCEPATH yourself to pick a winner.", os.Path.join(proj, ".fglpkg/packages/alpha/forms")))
  --both directories still land on the path (first match wins at runtime)
  LET lines = lines
  VAR parts = envParts(lines, "FGLRESOURCEPATH")
  TEQ(parts.getLength(), 2)
END FUNCTION

#+the same package installed locally and globally is precedence, not a
#+clash — no warning
FUNCTION testNoCollisionForSamePackageAcrossScopes()
  DEFINE lines fglpkgutils.TStringArr
  VAR proj = newProject()
  TOK(proj.getLength() > 0)
  VAR home = fglpkgutils.makeTempDir()
  CALL writeFile(".fglpkg/packages/poiapi/fglpkg.json", manifestJSON("poiapi", ""))
  CALL writeFile(".fglpkg/packages/poiapi/forms/Customer.42f", "FORM")
  CALL writeUnder(home, "packages/poiapi/fglpkg.json", manifestJSON("poiapi", ""))
  CALL writeUnder(home, "packages/poiapi/forms/Customer.42f", "FORM")
  LET lines = env.generateExports(home, "")
  TEQ(env.envWarnings().getLength(), 0)
END FUNCTION

#+one package shipping the same basename in two directories makes the
#+second unreachable — also reported, with the exact string
FUNCTION testCollisionWithinOnePackage()
  DEFINE lines, w fglpkgutils.TStringArr
  VAR proj = newProject()
  CALL writeFile(".fglpkg/packages/uikit/fglpkg.json", manifestJSON("uikit", ""))
  CALL writeFile(".fglpkg/packages/uikit/com/acme/Customer.42f", "A")
  CALL writeFile(".fglpkg/packages/uikit/forms/Customer.42f", "B")
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  LET w = env.envWarnings()
  TEQ(w.getLength(), 1)
  TEQ(w[1], SFMT("FGLRESOURCEPATH: package \"uikit\" ships \"Customer.42f\" in two directories, %1 and %2; the first is searched first and the second is unreachable.", os.Path.join(proj, ".fglpkg/packages/uikit/com/acme"), os.Path.join(proj, ".fglpkg/packages/uikit/forms")))
END FUNCTION

--─── CLASSPATH anchor ────────────────────────────────────────────────────────

#+CLASSPATH references <jarsDir>/.classpath.jar only when it exists;
#+jars without an anchor warn (exact string) and env NEVER writes the
#+anchor itself (read->stdout command, eval'd from shell profiles)
FUNCTION testClasspathAnchor()
  DEFINE lines, w fglpkgutils.TStringArr
  VAR proj = newProject()
  VAR jarsDir = os.Path.join(proj, ".fglpkg/jars")
  CALL writeFile(".fglpkg/jars/poi-5.2.5.jar", "JAR")
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  TEQ(envValue(lines, "CLASSPATH"), NULL)
  LET w = env.envWarnings()
  TEQ(w.getLength(), 1)
  TEQ(w[1], SFMT("%1 holds JAR dependencies but no .classpath.jar; run 'fglpkg install' to regenerate the classpath anchor.", jarsDir))
  TOK(NOT os.Path.exists(os.Path.join(jarsDir, ".classpath.jar")))
  --with the anchor present it is the single CLASSPATH entry, unwarned
  CALL writeFile(".fglpkg/jars/.classpath.jar", "ANCHOR")
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  TEQ(envValue(lines, "CLASSPATH"), os.Path.join(jarsDir, ".classpath.jar"))
  TEQ(env.envWarnings().getLength(), 0)
END FUNCTION

--─── Genero Studio output ────────────────────────────────────────────────────

#+GST mode: $(ProjectDir) templates, ";" always, canonical order, no
#+comment lines; the covered-store drop applies here too
FUNCTION testGSTOutput()
  DEFINE lines fglpkgutils.TStringArr
  DEFINE i INT
  VAR proj = newProject()
  TOK(proj.getLength() > 0)
  CALL writeFile(".fglpkg/packages/poiapi/fglpkg.json", manifestJSON("poiapi", ', "profile": ["profiles/a.4gp"]'))
  CALL writeFile(".fglpkg/packages/poiapi/com/fourjs/poiapi/Customer.42f", "FORM")
  CALL writeFile(".fglpkg/packages/poiapi/schema/stores.sch", "SCH")
  CALL writeFile(".fglpkg/packages/poiapi/profiles/a.4gp", "A")
  CALL writeFile(".fglpkg/webcomponents/mywc/mywc.html", "WC")
  CALL writeFile(".fglpkg/jars/.classpath.jar", "ANCHOR")
  LET lines = env.generateGST(fglpkgutils.makeTempDir())
  TEQ(lines.getLength(), 6)
  TEQ(lines[1], "FGLLDPATH=$(ProjectDir)/.fglpkg/packages/poiapi;$(FGLLDPATH)")
  TEQ(lines[2], "CLASSPATH=$(ProjectDir)/.fglpkg/jars/.classpath.jar;$(CLASSPATH)")
  TEQ(lines[3], "FGLRESOURCEPATH=$(ProjectDir)/.fglpkg/packages/poiapi/com/fourjs/poiapi;$(FGLRESOURCEPATH)")
  TEQ(lines[4], "FGLDBPATH=$(ProjectDir)/.fglpkg/packages/poiapi/schema;$(FGLDBPATH)")
  TEQ(lines[5], "FGLIMAGEPATH=$(ProjectDir)/.fglpkg;$(FGLIMAGEPATH)")
  TEQ(lines[6], "FGLPROFILE=$(ProjectDir)/.fglpkg/packages/poiapi/profiles/a.4gp;$(FGLPROFILE)")
  FOR i = 1 TO lines.getLength()
    TOK(NOT fglpkgutils.startsWith(lines[i], "#"))
    TOK(NOT fglpkgutils.contains(lines[i], "For GAS"))
  END FOR
  --a covered package resolves through the merged root in GST form too
  VAR proj2 = newProject()
  TOK(proj2.getLength() > 0)
  CALL writeFile(".fglpkg/packages/nslib/fglpkg.json", manifestJSON("nslib", ', "generoPackages": ["com.acme"]'))
  CALL writeFile(".fglpkg/packages/nslib/com/acme/Lib.42m", "LIB")
  CALL writeFile(".fglpkg/merged/com/acme/Lib.42m", "LIB")
  LET lines = env.generateGST(fglpkgutils.makeTempDir())
  TEQ(lines.getLength(), 1)
  TEQ(lines[1], "FGLLDPATH=$(ProjectDir)/.fglpkg/merged;$(FGLLDPATH)")
END FUNCTION

--─── modes and scopes ────────────────────────────────────────────────────────

#+the default mode emits FGLLDPATH even when empty (historical
#+behaviour); local/GST modes emit nothing for an empty project
FUNCTION testAlwaysLDAndEmptyLocal()
  DEFINE lines fglpkgutils.TStringArr
  VAR proj = newProject()
  TOK(proj.getLength() > 0)
  LET lines = env.generateExports(fglpkgutils.makeTempDir(), "")
  TEQ(lines.getLength(), 1)
  TEQ(lines[1], "export FGLLDPATH=\"${FGLLDPATH:+:$FGLLDPATH}\"")
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  TEQ(lines.getLength(), 0)
  LET lines = env.generateGST(fglpkgutils.makeTempDir())
  TEQ(lines.getLength(), 0)
END FUNCTION

#+--global emits the global scope only, ignoring the local project
FUNCTION testGenerateGlobalIgnoresLocal()
  DEFINE lines, parts fglpkgutils.TStringArr
  VAR proj = newProject()
  VAR home = fglpkgutils.makeTempDir()
  CALL writeFile(".fglpkg/packages/localpkg/fglpkg.json", manifestJSON("localpkg", ""))
  CALL writeFile(".fglpkg/packages/localpkg/forms/Local.42f", "L")
  CALL writeUnder(home, "packages/globalpkg/fglpkg.json", manifestJSON("globalpkg", ""))
  CALL writeUnder(home, "packages/globalpkg/forms/Global.42f", "G")
  LET lines = env.generateGlobal(home, "")
  LET parts = envParts(lines, "FGLRESOURCEPATH")
  TOK(indexOfPart(parts, os.Path.join(home, "packages/globalpkg/forms")) > 0)
  TEQ(indexOfPart(parts, os.Path.join(proj, ".fglpkg/packages/localpkg/forms")), 0)
  LET parts = envParts(lines, "FGLLDPATH")
  TOK(indexOfPart(parts, os.Path.join(home, "packages/globalpkg")) > 0)
  TEQ(indexOfPart(parts, os.Path.join(proj, ".fglpkg/packages/localpkg")), 0)
END FUNCTION

#+running inside the directory that IS the fglpkg home must not list
#+every path twice (the local == global guard)
FUNCTION testLocalEqualsGlobalNoDuplicates()
  DEFINE lines, parts fglpkgutils.TStringArr
  VAR proj = newProject()
  CALL writeFile(".fglpkg/packages/poiapi/fglpkg.json", manifestJSON("poiapi", ""))
  CALL writeFile(".fglpkg/packages/poiapi/forms/Customer.42f", "FORM")
  LET lines = env.generateExports(os.Path.join(proj, ".fglpkg"), "")
  LET parts = envParts(lines, "FGLLDPATH")
  TEQ(parts.getLength(), 1)
  TEQ(parts[1], os.Path.join(proj, ".fglpkg/packages/poiapi"))
  LET parts = envParts(lines, "FGLRESOURCEPATH")
  TEQ(parts.getLength(), 1)
END FUNCTION

#+the shell argument changes the wrapper, never the value; the
#+separator stays platform-derived even under --shell cmd/powershell
FUNCTION testShellThreading()
  DEFINE lines fglpkgutils.TStringArr
  VAR proj = newProject()
  VAR store = os.Path.join(proj, ".fglpkg/packages/mylib")
  CALL writeFile(".fglpkg/packages/mylib/fglpkg.json", manifestJSON("mylib", ""))
  CALL writeFile(".fglpkg/packages/mylib/Root.42m", "M")
  VAR sep = env.pathSeparator()
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  TEQ(lines.getLength(), 1)
  TEQ(lines[1], shell.prependLine("sh", "FGLLDPATH", store, sep))
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "cmd")
  TEQ(lines.getLength(), 1)
  TEQ(lines[1], fglpkgutils.concat(fglpkgutils.concat("SET FGLLDPATH=", store), sep || "%FGLLDPATH%"))
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "powershell")
  TEQ(lines.getLength(), 1)
  TEQ(lines[1], SFMT("$env:FGLLDPATH = '%1' + $(if ($env:FGLLDPATH) { '%2' + $env:FGLLDPATH })", store, sep))
END FUNCTION

#+rawEnv values are never shell-quoted (they feed the child process
#+environment directly), absent variables are omitted, and the key
#+order helper lists all six managed variables
FUNCTION testRawEnvAndOrder()
  DEFINE raw fglpkgutils.TStringDict
  DEFINE lines fglpkgutils.TStringArr
  VAR proj = newProject()
  VAR formsDir = os.Path.join(proj, ".fglpkg/packages/poiapi/my forms")
  CALL writeFile(".fglpkg/packages/poiapi/fglpkg.json", manifestJSON("poiapi", ""))
  CALL writeFile(".fglpkg/packages/poiapi/my forms/Customer.42f", "FORM")
  LET raw = env.rawEnv(fglpkgutils.makeTempDir())
  TEQ(raw["FGLLDPATH"], os.Path.join(proj, ".fglpkg/packages/poiapi"))
  TEQ(raw["FGLRESOURCEPATH"], formsDir) --space kept raw, no quotes
  TOK(NOT raw.contains("CLASSPATH"))
  TOK(NOT raw.contains("FGLDBPATH"))
  TOK(NOT raw.contains("FGLIMAGEPATH"))
  TOK(NOT raw.contains("FGLPROFILE"))
  --the rendered sh line quotes the same value; the extracted value is
  --byte-identical to the raw one
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  TEQ(envValue(lines, "FGLRESOURCEPATH"), formsDir)
  VAR order = env.rawEnvOrder()
  TEQ(order.getLength(), 6)
  TEQ(order[1], "FGLLDPATH")
  TEQ(order[2], "CLASSPATH")
  TEQ(order[3], "FGLRESOURCEPATH")
  TEQ(order[4], "FGLDBPATH")
  TEQ(order[5], "FGLIMAGEPATH")
  TEQ(order[6], "FGLPROFILE")
  --buildFGLLDPATH is the same plan's raw FGLLDPATH value
  TEQ(env.buildFGLLDPATH(fglpkgutils.makeTempDir()), os.Path.join(proj, ".fglpkg/packages/poiapi"))
END FUNCTION

#+a value past 8000 bytes draws the exact environment-size warning
FUNCTION testValueLengthWarning()
  DEFINE lines, w, expected fglpkgutils.TStringArr
  DEFINE i INT
  VAR proj = newProject()
  CALL writeFile(".fglpkg/packages/big/fglpkg.json", manifestJSON("big", ""))
  VAR pkg = os.Path.join(proj, ".fglpkg/packages/big")
  VAR stem = fglpkgutils.repeatStr("x", 200)
  FOR i = 1 TO 40
    VAR dname = SFMT("d%1%2", stem, 100 + i)
    CALL writeFile(SFMT(".fglpkg/packages/big/%1/f%2.42f", dname, i), "F")
    LET expected[i] = os.Path.join(pkg, dname)
  END FOR
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  VAR value = envValue(lines, "FGLRESOURCEPATH")
  TEQ(value, fglpkgutils.joinArr(expected, env.pathSeparator()))
  LET w = env.envWarnings()
  TEQ(w.getLength(), 1)
  TEQ(w[1], SFMT("FGLRESOURCEPATH: the generated value is %1 characters across %2 entries, which may exceed the platform's environment size limit.", value.getLength(), 40))
END FUNCTION

#+diagnostics are capped at 20 per run, with an overflow tail counting
#+the suppressed remainder (note the leading ellipsis)
FUNCTION testWarningCap()
  DEFINE lines, w fglpkgutils.TStringArr
  DEFINE i INT
  VAR proj = newProject()
  TOK(proj.getLength() > 0)
  VAR sb = base.StringBuffer.create()
  CALL sb.append('{ "name": "noisy", "version": "1.0.0", "profile": [')
  FOR i = 1 TO 21
    IF i > 1 THEN
      CALL sb.append(", ")
    END IF
    CALL sb.append(SFMT('"m%1.4gp"', 100 + i))
  END FOR
  CALL sb.append('], "dependencies": { "fgl": {} } }')
  CALL writeFile(".fglpkg/packages/noisy/fglpkg.json", sb.toString())
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  LET w = env.envWarnings()
  TEQ(w.getLength(), 21)
  TOK(fglpkgutils.contains(w[1], "\"m101.4gp\""))
  TOK(fglpkgutils.contains(w[20], "\"m120.4gp\""))
  TEQ(w[21], "… and 1 more environment warning(s) suppressed.")
END FUNCTION

#+envWarnings reflects the most recent call only — never stale, never
#+cumulative
FUNCTION testWarningsReset()
  DEFINE lines fglpkgutils.TStringArr
  DEFINE first, second INT
  VAR proj = newProject()
  TOK(proj.getLength() > 0)
  CALL writeFile(".fglpkg/packages/alpha/fglpkg.json", manifestJSON("alpha", ""))
  CALL writeFile(".fglpkg/packages/alpha/forms/Customer.42f", "FORM")
  CALL writeFile(".fglpkg/packages/beta/fglpkg.json", manifestJSON("beta", ""))
  CALL writeFile(".fglpkg/packages/beta/forms/Customer.42f", "FORM")
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  LET first = env.envWarnings().getLength()
  TEQ(first, 1)
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  LET second = env.envWarnings().getLength()
  TEQ(second, first)
  --a clean project resets to zero
  VAR proj2 = newProject()
  TOK(proj2.getLength() > 0)
  LET lines = env.generateLocal(fglpkgutils.makeTempDir(), "")
  TEQ(env.envWarnings().getLength(), 0)
END FUNCTION
