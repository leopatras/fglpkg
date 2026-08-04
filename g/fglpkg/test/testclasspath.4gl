#+ tests for classpath.4gl (CLASSPATH anchor jar maintenance)
#+ port of internal/classpath/classpath_test.go
OPTIONS SHORT CIRCUIT
IMPORT os
IMPORT FGL testutils
IMPORT FGL fglpkg.fglpkgutils
IMPORT FGL fglpkg.classpath
&include "testassert.inc"

MAIN
  IF fglpkgutils.isWin() THEN
    DISPLAY "testclasspath: zip fixture tests need a Unix shell — skipped"
    EXIT PROGRAM 0
  END IF
  CALL testSyncBuildsValidJarWithClassPath()
  CALL testSyncEmptyDirWritesNothing()
  CALL testSyncMissingDirIsNoOp()
  CALL testSyncRemovesAnchorWhenLastJarGone()
  CALL testSyncExcludesItself()
  CALL testSyncRefreshesOnJarSetChange()
  CALL testSyncSkipsWriteWhenCurrent()
  CALL testHasDependencyJars()
  CALL testWrapManifestHeaderRoundTrips()
  CALL testManifestSurvivesZipRoundTrip()
  TSUMMARY()
END MAIN

#+the anchor's manifest as unzip -p prints it (loose read for substring
#+checks: getProgramOutput strips one trailing line terminator)
FUNCTION readManifest(jarPath STRING) RETURNS STRING
  RETURN fglpkgutils.getProgramOutput(
      SFMT("unzip -p %1 META-INF/MANIFEST.MF", fglpkgutils.quote(jarPath)))
END FUNCTION

#+the anchor's manifest byte-exact (redirected to a file and read back
#+whole, nothing stripped) -- for CRLF round-trip comparisons
FUNCTION readManifestExact(jarPath STRING) RETURNS STRING
  DEFINE code INT
  VAR tmp = fglpkgutils.makeTempName()
  LET code = 0
  RUN SFMT("unzip -p %1 META-INF/MANIFEST.MF > %2",
      fglpkgutils.quote(jarPath), fglpkgutils.quote(tmp))
      RETURNING code
  TEQ(fglpkgutils.childExitCode(code), 0)
  VAR content = fglpkgutils.readTextFile(tmp)
  CALL os.Path.delete(tmp) RETURNING status
  RETURN content
END FUNCTION

FUNCTION testSyncBuildsValidJarWithClassPath()
  VAR dir = fglpkgutils.makeTempDir()
  CALL fglpkgutils.writeStringToFile(os.Path.join(dir, "zeta.jar"), "zeta")
  CALL fglpkgutils.writeStringToFile(os.Path.join(dir, "alpha.jar"), "alpha")
  CALL fglpkgutils.writeStringToFile(
      os.Path.join(dir, "readme.txt"), "not a jar")

  TOK(classpath.sync(dir) IS NULL)
  VAR anchor = classpath.anchorPath(dir)
  TEQ(anchor, os.Path.join(dir, classpath.ANCHOR_NAME))

  VAR mf = readManifest(anchor)
  TOK(fglpkgutils.contains(mf, "Manifest-Version: 1.0\r\n"))
  --sorted, space-separated, basenames only (readme.txt excluded)
  TOK(fglpkgutils.contains(mf, "Class-Path: alpha.jar zeta.jar"))
  TOK(NOT fglpkgutils.contains(mf, "readme.txt"))
  CALL fglpkgutils.rmrf(dir)
END FUNCTION

FUNCTION testSyncEmptyDirWritesNothing()
  VAR dir = fglpkgutils.makeTempDir() --no jars
  TOK(classpath.sync(dir) IS NULL)
  TOK(NOT os.Path.exists(os.Path.join(dir, classpath.ANCHOR_NAME)))
  TOK(classpath.anchorPath(dir) IS NULL)
  CALL fglpkgutils.rmrf(dir)
END FUNCTION

FUNCTION testSyncMissingDirIsNoOp()
  VAR dir = fglpkgutils.makeTempDir()
  TOK(classpath.sync(os.Path.join(dir, "does-not-exist")) IS NULL)
  CALL fglpkgutils.rmrf(dir)
END FUNCTION

#+the remove/prune contract: once no dependency jars remain, sync
#+deletes the anchor instead of leaving a stale, pointless CLASSPATH
#+entry behind
FUNCTION testSyncRemovesAnchorWhenLastJarGone()
  VAR dir = fglpkgutils.makeTempDir()
  VAR jar = os.Path.join(dir, "dep.jar")
  CALL fglpkgutils.writeStringToFile(jar, "dep")
  TOK(classpath.sync(dir) IS NULL)
  TOK(classpath.anchorPath(dir) IS NOT NULL)

  TOK(os.Path.delete(jar))
  TOK(classpath.sync(dir) IS NULL)
  TOK(classpath.anchorPath(dir) IS NULL)
  CALL fglpkgutils.rmrf(dir)
END FUNCTION

#+a previously-generated anchor jar is never listed as one of its own
#+Class-Path dependencies -- otherwise every regeneration would grow the
#+manifest by referencing itself
FUNCTION testSyncExcludesItself()
  VAR dir = fglpkgutils.makeTempDir()
  CALL fglpkgutils.writeStringToFile(os.Path.join(dir, "dep.jar"), "dep")

  TOK(classpath.sync(dir) IS NULL)
  TOK(classpath.sync(dir) IS NULL) --regenerate
  VAR mf = readManifest(classpath.anchorPath(dir))
  TOK(NOT fglpkgutils.contains(mf, classpath.ANCHOR_NAME))
  TOK(fglpkgutils.contains(mf, "Class-Path: dep.jar"))
  CALL fglpkgutils.rmrf(dir)
END FUNCTION

#+the anchor is regenerated (not left stale) when the jar set in dir
#+changes between calls -- the install/update/remove contract
FUNCTION testSyncRefreshesOnJarSetChange()
  VAR dir = fglpkgutils.makeTempDir()
  CALL fglpkgutils.writeStringToFile(os.Path.join(dir, "one.jar"), "one")

  TOK(classpath.sync(dir) IS NULL)
  VAR mf = readManifest(classpath.anchorPath(dir))
  TOK(fglpkgutils.contains(mf, "Class-Path: one.jar"))

  CALL fglpkgutils.writeStringToFile(os.Path.join(dir, "two.jar"), "two")
  TOK(classpath.sync(dir) IS NULL)
  LET mf = readManifest(classpath.anchorPath(dir))
  TOK(fglpkgutils.contains(mf, "Class-Path: one.jar two.jar"))
  CALL fglpkgutils.rmrf(dir)
END FUNCTION

#+the skip-when-current fast path: a sync against an unchanged jar set
#+leaves the anchor file untouched (same mtime), so repeated installs
#+don't churn a file that fglrun may be reading
FUNCTION testSyncSkipsWriteWhenCurrent()
  DEFINE dt DATETIME YEAR TO FRACTION(5)
  VAR dir = fglpkgutils.makeTempDir()
  CALL fglpkgutils.writeStringToFile(os.Path.join(dir, "dep.jar"), "dep")
  TOK(classpath.sync(dir) IS NULL)
  VAR anchor = classpath.anchorPath(dir)
  TOK(anchor IS NOT NULL)
  --backdate the anchor so an (unwanted) rewrite would visibly change
  --the mtime even on filesystems with coarse timestamps
  LET dt = "2020-01-01 12:00:00.00000"
  TOK(os.Path.setModificationTime(anchor, dt))
  VAR before = os.Path.mtime(anchor)
  TEQ(before, "2020-01-01 12:00:00")

  TOK(classpath.sync(dir) IS NULL)
  TEQ(os.Path.mtime(anchor), before)
  CALL fglpkgutils.rmrf(dir)
END FUNCTION

FUNCTION testHasDependencyJars()
  VAR dir = fglpkgutils.makeTempDir()
  TOK(NOT classpath.hasDependencyJars(dir))
  CALL fglpkgutils.writeStringToFile(
      os.Path.join(dir, classpath.ANCHOR_NAME), "anchor only")
  --the anchor itself must not count as a dependency jar
  TOK(NOT classpath.hasDependencyJars(dir))
  CALL fglpkgutils.writeStringToFile(os.Path.join(dir, "dep.jar"), "dep")
  TOK(classpath.hasDependencyJars(dir))
  CALL fglpkgutils.rmrf(dir)
END FUNCTION

#+the 72-byte-per-line wrapping (JAR manifest spec) produces lines that
#+never exceed the limit and, when unwrapped (continuation prefix space
#+and CRLF removed), reconstructs the exact original value -- both for a
#+short value (no wrapping needed) and a long one (many jar names,
#+forcing several continuation lines)
FUNCTION testWrapManifestHeaderRoundTrips()
  DEFINE names fglpkgutils.TStringArr
  DEFINE i INT
  VAR short = classpath.wrapManifestHeader("Class-Path", "a.jar b.jar")
  CALL assertLinesWithinLimit(short)
  CALL assertUnwrapsTo(short, "Class-Path", "a.jar b.jar")

  FOR i = 1 TO 40
    LET names[i] =
        SFMT("some-long-dependency-artifact-name-%1.jar",
            fglpkgutils.repeatStr("x", (i - 1) MOD 5))
  END FOR
  VAR value = fglpkgutils.joinArr(names, " ")
  VAR long = classpath.wrapManifestHeader("Class-Path", value)
  CALL assertLinesWithinLimit(long)
  CALL assertUnwrapsTo(long, "Class-Path", value)
END FUNCTION

#+splits a wrapped header into its physical lines (the trailing CRLF
#+removed first, like Go's TrimSuffix + Split)
PRIVATE FUNCTION wrappedLines(wrapped STRING) RETURNS fglpkgutils.TStringArr
  VAR body = wrapped
  IF fglpkgutils.endsWith(body, "\r\n") THEN
    LET body = body.subString(1, body.getLength() - 2)
  END IF
  RETURN fglpkgutils.splitOnString(body, "\r\n")
END FUNCTION

FUNCTION assertLinesWithinLimit(wrapped STRING)
  DEFINE i INT
  VAR lines = wrappedLines(wrapped)
  FOR i = 1 TO lines.getLength()
    --+2 for the \r\n the split stripped
    TOK(lines[i].getLength() + 2 <= 72)
  END FOR
END FUNCTION

FUNCTION assertUnwrapsTo(wrapped STRING, headerName STRING, want STRING)
  DEFINE i INT
  VAR lines = wrappedLines(wrapped)
  VAR sb = base.StringBuffer.create()
  VAR pfx = fglpkgutils.concat(headerName, ": ")
  FOR i = 1 TO lines.getLength()
    IF i == 1 THEN
      TOK(fglpkgutils.startsWith(lines[i], pfx))
      CALL sb.append(
          lines[i].subString(pfx.getLength() + 1, lines[i].getLength()))
    ELSE
      --continuation lines start with exactly one space
      TOK(fglpkgutils.startsWith(lines[i], " "))
      CALL sb.append(lines[i].subString(2, lines[i].getLength()))
    END IF
  END FOR
  TEQ(sb.toString(), want)
END FUNCTION

#+belt-and-suspenders: buildClasspathManifest's output, once written
#+into the real anchor jar, survives the zip round-trip byte-for-byte
#+(CRLF line endings included) when read back with unzip -p
FUNCTION testManifestSurvivesZipRoundTrip()
  DEFINE names fglpkgutils.TStringArr
  VAR dir = fglpkgutils.makeTempDir()
  CALL fglpkgutils.writeStringToFile(os.Path.join(dir, "a.jar"), "a")
  CALL fglpkgutils.writeStringToFile(os.Path.join(dir, "b.jar"), "b")
  TOK(classpath.sync(dir) IS NULL)

  LET names[1] = "a.jar"
  LET names[2] = "b.jar"
  VAR want = classpath.buildClasspathManifest(names)
  TOK(fglpkgutils.contains(want, "Class-Path: a.jar b.jar\r\n"))
  VAR got = readManifestExact(classpath.anchorPath(dir))
  TOK(got.equals(want))
  CALL fglpkgutils.rmrf(dir)
END FUNCTION
