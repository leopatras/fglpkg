#+ CLASSPATH anchor jar maintenance: <jarsDir>/.classpath.jar
#+ port of internal/classpath/classpath.go
#+
#+ The anchor is a minimal jar whose META-INF/MANIFEST.MF Class-Path
#+ attribute lists every dependency jar sitting beside it; fglpkg's
#+ CLASSPATH then carries the one constant anchor path per scope instead
#+ of enumerating every jar. The anchor exists because fglrun's embedded
#+ JVM (loaded via JNI, not the java launcher) does not expand
#+ shell-style classpath wildcards (dir/*), while a jar's own manifest
#+ Class-Path is a classloader-level feature that works identically for
#+ an embedded JVM.
#+
#+ Write/read split: only the commands that mutate the jar set --
#+ install, update, remove -- call sync(). env/bdl are read->stdout
#+ commands and must never write to disk: they call anchorPath() to
#+ REFERENCE the anchor when it exists, and warn when it is missing.
#+
#+ Deviations from the Go source:
#+ - zip handling shells out (as pack.4gl/installer.4gl): the anchor jar
#+   is created with the external 'zip' tool from a temp staging tree,
#+   and its manifest is read back with 'unzip -p' (tar -xOf on Windows).
#+ - skip-when-current compares the MANIFEST CONTENT instead of Go's
#+   whole-jar byte compare: Info-ZIP output embeds timestamps and
#+   differs byte-for-byte from Go's archive/zip, so a whole-file compare
#+   would never match across regenerations; the manifest fully
#+   determines the anchor's meaning, so the semantics are equivalent.
#+ - the manifest's CRLF line endings are kept byte-exact by writing the
#+   staged MANIFEST.MF through a binary-mode channel ("wb" + writeNoNL,
#+   no LF->CRLF translation on Windows).
#+ - wrapManifestHeader counts STRING positions where Go counts bytes:
#+   identical for the ASCII jar basenames Maven produces (Go would
#+   split a multi-byte name mid-rune, which a BDL STRING cannot
#+   represent).
OPTIONS SHORT CIRCUIT
PACKAGE fglpkg
IMPORT os
IMPORT FGL fglpkg.fglpkgutils

#+the generated stub jar's filename -- dot-prefixed so it reads
#+unambiguously as fglpkg-managed tooling, never as one of the real
#+dependency jars sitting beside it
PUBLIC CONSTANT ANCHOR_NAME = ".classpath.jar"

#+returns the anchor's absolute path inside jarsDir when the anchor
#+exists on disk, NULL otherwise; read-only -- this is the env/bdl side
#+of the write/read split (see the module comment)
FUNCTION anchorPath(jarsDir STRING) RETURNS STRING
  VAR absDir = os.Path.fullPath(jarsDir)
  IF absDir IS NULL THEN
    RETURN NULL
  END IF
  VAR p = os.Path.join(absDir, ANCHOR_NAME)
  IF NOT os.Path.exists(p) OR os.Path.isDirectory(p) THEN
    RETURN NULL
  END IF
  RETURN p
END FUNCTION

#+reports whether jarsDir directly holds at least one real dependency
#+jar (any *.jar other than the anchor itself); env uses this to warn
#+when jars exist but the anchor is missing -- instead of silently
#+emitting no CLASSPATH
FUNCTION hasDependencyJars(jarsDir STRING) RETURNS BOOLEAN
  VAR jarNames = dependencyJars(jarsDir)
  RETURN jarNames.getLength() > 0
END FUNCTION

#+brings <jarsDir>/.classpath.jar in line with the dependency jars
#+beside it: (re)writes the anchor when jars exist, deletes it when none
#+remain, and leaves the file untouched when it is already current. The
#+write is atomic (sibling temp jar + rename) because the anchor is read
#+off a live CLASSPATH -- a torn write would corrupt a classpath entry
#+mid-run. install/update/remove call this after the jars dir settles;
#+those are the only commands that change the jar set, so the anchor can
#+never go stale between them. A missing jarsDir is a no-op.
#+Returns NULL on success, an error message on failure.
FUNCTION sync(jarsDir STRING) RETURNS STRING
  VAR absDir = os.Path.fullPath(jarsDir)
  IF absDir IS NULL THEN
    RETURN NULL --Go: a filepath.Abs failure is a no-op
  END IF
  VAR anchor = os.Path.join(absDir, ANCHOR_NAME)

  VAR jarNames = dependencyJars(absDir)
  IF jarNames.getLength() == 0 THEN
    --no dependency jars (or no dir at all): a leftover anchor would put
    --a stale, pointless entry on CLASSPATH -- remove it
    IF os.Path.exists(anchor) THEN
      IF NOT os.Path.delete(anchor) THEN
        RETURN SFMT("cannot remove %1", anchor)
      END IF
    END IF
    RETURN NULL
  END IF

  VAR manifestData = buildClasspathManifest(jarNames)
  --the manifest is deterministic, so comparing it against the existing
  --anchor's manifest detects "already current" and skips the write --
  --sync is safe to call from any install path, including no-op installs
  --(content compare instead of Go's jar byte compare: see module comment)
  IF os.Path.exists(anchor) THEN
    VAR existing = readAnchorManifest(anchor)
    IF existing IS NOT NULL AND existing.equals(manifestData) THEN
      RETURN NULL
    END IF
  END IF
  RETURN writeAnchor(absDir, anchor, manifestData)
END FUNCTION

#+the sorted basenames of every *.jar directly in dir, excluding the
#+anchor itself; missing/unreadable dirs yield an empty array
PRIVATE FUNCTION dependencyJars(dir STRING) RETURNS fglpkgutils.TStringArr
  DEFINE names fglpkgutils.TStringArr
  DEFINE entry STRING
  VAR h = os.Path.dirOpen(dir)
  WHILE h > 0
    LET entry = os.Path.dirNext(h)
    IF entry IS NULL THEN
      EXIT WHILE
    END IF
    IF entry == "." OR entry == ".." THEN
      CONTINUE WHILE
    END IF
    IF entry == ANCHOR_NAME
        OR NOT fglpkgutils.endsWith(entry, ".jar")
        OR os.Path.isDirectory(os.Path.join(dir, entry)) THEN
      CONTINUE WHILE
    END IF
    LET names[names.getLength() + 1] = entry
  END WHILE
  IF h > 0 THEN
    CALL os.Path.dirClose(h)
  END IF
  --byte-wise like Go's sort.Strings, not locale collation
  CALL fglpkgutils.sortStringArray(names)
  RETURN names
END FUNCTION

#+a JAR manifest (CRLF line endings, per the JAR spec) declaring
#+Class-Path: <jarNames, space-separated>, with the Class-Path header
#+wrapped at 72 bytes per line (including the line terminator) as the
#+spec requires: continuation lines begin with a single space. A
#+manifest header that violates this limit is corrupted silently from
#+the JVM's point of view (it just won't parse as one logical value),
#+so this must be exact, not approximate.
FUNCTION buildClasspathManifest(jarNames fglpkgutils.TStringArr)
    RETURNS STRING
  VAR sb = base.StringBuffer.create()
  CALL sb.append("Manifest-Version: 1.0\r\n")
  CALL sb.append(
      wrapManifestHeader("Class-Path", fglpkgutils.joinArr(jarNames, " ")))
  CALL sb.append("\r\n")
  RETURN sb.toString()
END FUNCTION

#+formats "name: value" per the JAR manifest spec's 72-bytes-per-line
#+limit (the limit includes the CRLF terminator, so 70 content bytes on
#+the first line and 69 on each continuation line, which starts with a
#+single leading space)
FUNCTION wrapManifestHeader(headerName STRING, value STRING) RETURNS STRING
  DEFINE firstLine BOOLEAN
  DEFINE pos, lim, lineLen INT
  CONSTANT maxLineBytes = 72
  VAR sb = base.StringBuffer.create()
  --NULL-safe concatenation: "" IS NULL and || propagates NULL
  VAR headerLine
      = fglpkgutils.concat(fglpkgutils.concat(headerName, ": "), value)
  LET lineLen = headerLine.getLength()
  LET pos = 1
  LET firstLine = TRUE
  WHILE pos <= lineLen
    LET lim = maxLineBytes - 2 --"\r\n"
    IF NOT firstLine THEN
      LET lim = lim - 1 --leading continuation space
      CALL sb.append(" ")
    END IF
    IF lineLen - pos + 1 <= lim THEN
      CALL sb.append(headerLine.subString(pos, lineLen))
      CALL sb.append("\r\n")
      EXIT WHILE
    END IF
    CALL sb.append(headerLine.subString(pos, pos + lim - 1))
    CALL sb.append("\r\n")
    LET pos = pos + lim
    LET firstLine = FALSE
  END WHILE
  RETURN sb.toString()
END FUNCTION

#+extracts META-INF/MANIFEST.MF from the anchor jar byte-exact (via a
#+redirected 'unzip -p' / 'tar -xOf', read back through a TEXT locate);
#+returns NULL when the jar is unreadable or lacks the entry
PRIVATE FUNCTION readAnchorManifest(jarPath STRING) RETURNS STRING
  DEFINE t TEXT
  DEFINE content STRING
  DEFINE code INT
  VAR tmp = fglpkgutils.makeTempName()
  VAR cmd =
      IIF(fglpkgutils.isWin(),
          SFMT("tar -xOf %1 META-INF/MANIFEST.MF > %2 2>NUL",
              fglpkgutils.quote(jarPath), fglpkgutils.quote(tmp)),
          SFMT("unzip -p %1 META-INF/MANIFEST.MF > %2 2>/dev/null",
              fglpkgutils.quote(jarPath), fglpkgutils.quote(tmp)))
  LET code = 0
  RUN cmd RETURNING code
  IF code THEN
    IF os.Path.exists(tmp) THEN
      CALL os.Path.delete(tmp) RETURNING status
    END IF
    RETURN NULL
  END IF
  TRY
    LOCATE t IN FILE tmp
    LET content = t
  CATCH
    LET content = NULL
  END TRY
  CALL os.Path.delete(tmp) RETURNING status
  RETURN content
END FUNCTION

#+creates the anchor jar: stages META-INF/MANIFEST.MF in a temp tree,
#+zips it into a temp jar BESIDE the anchor (so the final rename stays
#+on one filesystem, mirroring Go's atomicfile) and renames it over the
#+anchor; returns NULL on success, an error message on failure
PRIVATE FUNCTION writeAnchor(
    absDir STRING, anchor STRING, manifestData STRING) RETURNS STRING
  DEFINE code INT
  VAR staging = fglpkgutils.makeTempDir()
  CALL fglpkgutils.mkdirp(os.Path.join(staging, "META-INF"))
  VAR merr =
      writeRawFile(
          os.Path.join(os.Path.join(staging, "META-INF"), "MANIFEST.MF"),
          manifestData)
  IF merr IS NOT NULL THEN
    CALL fglpkgutils.rmrf(staging)
    RETURN merr
  END IF
  --the temp jar name never ends in ".jar", so a concurrent reader's
  --dependencyJars() scan can never pick it up as a dependency
  VAR tmpJar = os.Path.join(absDir, SFMT("%1.tmp%2", ANCHOR_NAME, fgl_getpid()))
  IF os.Path.exists(tmpJar) THEN
    --a leftover would make zip UPDATE the existing archive
    CALL os.Path.delete(tmpJar) RETURNING status
  END IF
  LET code = 0
  RUN SFMT("cd %1 && zip -r -X -q %2 .",
      fglpkgutils.quote(staging), fglpkgutils.quote(tmpJar))
      RETURNING code
  CALL fglpkgutils.rmrf(staging)
  IF code THEN
    IF os.Path.exists(tmpJar) THEN
      CALL os.Path.delete(tmpJar) RETURNING status
    END IF
    RETURN "cannot build classpath anchor jar (is 'zip' installed?)"
  END IF
  --on Unix rename(2) replaces an existing target atomically (verified);
  --Windows cannot rename over an existing file: remove and retry
  IF NOT os.Path.rename(tmpJar, anchor) THEN
    IF os.Path.exists(anchor) THEN
      CALL os.Path.delete(anchor) RETURNING status
    END IF
    IF NOT os.Path.rename(tmpJar, anchor) THEN
      CALL os.Path.delete(tmpJar) RETURNING status
      RETURN SFMT("cannot write %1", anchor)
    END IF
  END IF
  RETURN NULL
END FUNCTION

#+writes content to path byte-exact: binary mode ("wb") suppresses the
#+LF->CRLF translation base.Channel applies on Windows, and writeNoNL
#+appends no terminator of its own -- the manifest's CRLF line endings
#+land on disk exactly as built
PRIVATE FUNCTION writeRawFile(path STRING, content STRING) RETURNS STRING
  DEFINE ch base.Channel
  TRY
    LET ch = base.Channel.create()
    CALL ch.openFile(path, "wb")
    CALL ch.writeNoNL(content)
    CALL ch.close()
  CATCH
    RETURN SFMT("cannot write %1", path)
  END TRY
  RETURN NULL
END FUNCTION
