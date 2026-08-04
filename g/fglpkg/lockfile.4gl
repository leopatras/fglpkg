#+ fglpkg.lock management — the reproducible install record
#+ port of internal/lockfile/lockfile.go (JSON, committed to VCS)
OPTIONS SHORT CIRCUIT
PACKAGE fglpkg
IMPORT os
IMPORT util
IMPORT FGL fglpkg.fglpkgutils
IMPORT FGL fglpkg.glob
IMPORT FGL fglpkg.manifest
IMPORT FGL fglpkg.resolver
&include "myassert.inc"

PUBLIC CONSTANT LOCK_FILENAME = "fglpkg.lock"
PUBLIC CONSTANT LOCK_VERSION = 1

PUBLIC TYPE TLockedPackage RECORD
  name STRING,
  version STRING,
  genero STRING, --Genero constraint declared by this package version
  downloadUrl STRING,
  checksum STRING,
  generoMajor STRING, --variant selected, e.g. "4"; empty for legacy
  requiredBy fglpkgutils.TStringArr,
  scope STRING, --"", "dev" or "optional"
  --PACKAGE-aware materialization (GIS-346): namespaces this package's
  --library modules declare + merged-root-relative .42m paths it linked;
  --both additive/omitempty so pre-existing locks parse unchanged
  generoPackages fglpkgutils.TStringArr,
  materialized fglpkgutils.TStringArr
END RECORD

PUBLIC TYPE TLockedPackages DYNAMIC ARRAY OF TLockedPackage

PUBLIC TYPE TLockedWebcomponent RECORD
  name STRING,
  version STRING,
  downloadUrl STRING,
  checksum STRING,
  requiredBy fglpkgutils.TStringArr,
  scope STRING
END RECORD

PUBLIC TYPE TLockedWebcomponents DYNAMIC ARRAY OF TLockedWebcomponent

PUBLIC TYPE TLockedJAR RECORD
  key STRING, --groupId:artifactId
  groupId STRING,
  artifactId STRING,
  version STRING,
  downloadUrl STRING,
  checksum STRING,
  scope STRING
END RECORD

PUBLIC TYPE TLockedJARs DYNAMIC ARRAY OF TLockedJAR

#+one scope's declarations: FGL constraints by package name, per-dependency
#+repository pins, and canonicalised Java coordinates (Go ScopeDeps)
PUBLIC TYPE TScopeDeps RECORD
  fgl DICTIONARY OF STRING,
  fglRegistry DICTIONARY OF STRING,
  java fglpkgutils.TStringArr
END RECORD

#+per-scope snapshot of the root manifest's dependency declarations —
#+constraints as written, not the versions they resolved to (Go DeclaredDeps)
PUBLIC TYPE TDeclaredDeps RECORD
  dependencies TScopeDeps,
  devDependencies TScopeDeps,
  optionalDependencies TScopeDeps
END RECORD

PUBLIC TYPE TLockfile RECORD
  version INT ATTRIBUTES(json_name = "lockfileVersion"),
  generatedAt STRING,
  generoVersion STRING,
  rootManifest RECORD ATTRIBUTES(json_name = "root")
    name STRING,
    version STRING,
    --Go models an absent snapshot (a lock predating the field) as a nil
    --pointer; here declaredPresent distinguishes it from an
    --empty-but-present snapshot. load()/fromPlan() maintain the flag.
    declared TDeclaredDeps,
    declaredPresent BOOLEAN
  END RECORD,
  packages TLockedPackages,
  jars TLockedJARs,
  webcomponents TLockedWebcomponents
END RECORD

PUBLIC TYPE TLockValidation RECORD
  schemaError STRING,
  generoMismatch STRING, --formatted warning; empty when versions match
  manifestMismatch STRING, --one-line summary; empty when identity matches
  missingPackages fglpkgutils.TStringArr,
  missingWebcomponents fglpkgutils.TStringArr,
  missingJARs fglpkgutils.TStringArr --keys of locked JARs absent from jarsDir
END RECORD

FUNCTION lockPath(dir STRING) RETURNS STRING
  RETURN os.Path.join(dir, LOCK_FILENAME)
END FUNCTION

FUNCTION lockExists(dir STRING) RETURNS BOOLEAN
  RETURN os.Path.exists(lockPath(dir))
END FUNCTION

#+builds a lock file from a resolved plan and the root manifest; packages
#+with variant "webcomponent" land in webcomponents, everything else in
#+packages; all arrays sorted for stable diffs. mavenBase is the resolved
#+Maven mirror base (NULL for public Maven Central) recorded into each
#+JAR's downloadUrl so the pinned URL replays through the same source
FUNCTION fromPlan(plan resolver.TPlan, root manifest.TManifest,
    mavenBase STRING)
    RETURNS TLockfile
  DEFINE lf TLockfile
  DEFINE i, j INT
  DEFINE requiredBy fglpkgutils.TStringArr
  LET lf.version = LOCK_VERSION
  LET lf.generatedAt =
      util.Datetime.format(
          util.Datetime.getCurrentAsUTC(), "%Y-%m-%dT%H:%M:%SZ")
  LET lf.generoVersion = plan.generoVersion
  LET lf.rootManifest.name = root.name
  LET lf.rootManifest.version = root.version
  LET lf.rootManifest.declared = declaredFrom(root)
  LET lf.rootManifest.declaredPresent = TRUE

  FOR i = 1 TO plan.packages.getLength()
    CALL requiredBy.clear()
    FOR j = 1 TO plan.packages[i].requiredBy.getLength()
      LET requiredBy[j] = plan.packages[i].requiredBy[j]
    END FOR
    CALL glob.sortBytewise(requiredBy)
    IF resolver.isWebcomponentPackage(plan.packages[i]) THEN
      VAR wi = lf.webcomponents.getLength() + 1
      LET lf.webcomponents[wi].name = plan.packages[i].name
      LET lf.webcomponents[wi].version = plan.packages[i].version
      LET lf.webcomponents[wi].downloadUrl = plan.packages[i].downloadURL
      LET lf.webcomponents[wi].checksum = plan.packages[i].checksum
      CALL requiredBy.copyTo(lf.webcomponents[wi].requiredBy)
      LET lf.webcomponents[wi].scope = scopeLockString(plan.packages[i].scope)
    ELSE
      VAR pi = lf.packages.getLength() + 1
      LET lf.packages[pi].name = plan.packages[i].name
      LET lf.packages[pi].version = plan.packages[i].version
      LET lf.packages[pi].downloadUrl = plan.packages[i].downloadURL
      LET lf.packages[pi].checksum = plan.packages[i].checksum
      LET lf.packages[pi].generoMajor = plan.generoMajor
      CALL requiredBy.copyTo(lf.packages[pi].requiredBy)
      LET lf.packages[pi].scope = scopeLockString(plan.packages[i].scope)
    END IF
  END FOR
  CALL sortPackagesByName(lf.packages)
  CALL sortWebcomponentsByName(lf.webcomponents)

  FOR i = 1 TO plan.jars.getLength()
    LET lf.jars[i].key = manifest.javaKey(plan.jars[i])
    LET lf.jars[i].groupId = plan.jars[i].groupId
    LET lf.jars[i].artifactId = plan.jars[i].artifactId
    LET lf.jars[i].version = plan.jars[i].version
    LET lf.jars[i].downloadUrl = manifest.mavenURL(plan.jars[i], mavenBase)
    LET lf.jars[i].checksum = plan.jars[i].checksum
    IF plan.jarScopes.contains(lf.jars[i].key) THEN
      LET lf.jars[i].scope = scopeLockString(plan.jarScopes[lf.jars[i].key])
    END IF
  END FOR
  CALL sortJarsByKey(lf.jars)
  RETURN lf
END FUNCTION

#+production is stored as "" (omitted) so the lock file stays compact
PRIVATE FUNCTION scopeLockString(s STRING) RETURNS STRING
  IF s == manifest.SCOPE_DEV THEN
    RETURN "dev"
  END IF
  IF s == manifest.SCOPE_OPTIONAL THEN
    RETURN "optional"
  END IF
  RETURN NULL
END FUNCTION

--─── declared dependency snapshot (Go declaredFrom/scopeDepsFrom) ───────────

#+snapshots a root manifest's three dependency scopes
FUNCTION declaredFrom(m manifest.TManifest) RETURNS TDeclaredDeps
  DEFINE d TDeclaredDeps
  LET d.dependencies = scopeDepsFrom(m.dependencies)
  LET d.devDependencies = scopeDepsFrom(m.devDependencies)
  LET d.optionalDependencies = scopeDepsFrom(m.optionalDependencies)
  RETURN d
END FUNCTION

#+converts one manifest scope into its lock representation; empty
#+dictionaries/arrays stay empty so they omit cleanly on serialization.
#+fglRegistry stays empty: the manifest port does not yet parse
#+per-dependency repository pins (Go FGLPins, Artifactory feature)
FUNCTION scopeDepsFrom(dep manifest.TDependencies) RETURNS TScopeDeps
  DEFINE s TScopeDeps
  DEFINE i INT
  VAR keys = dep.fgl.getKeys()
  FOR i = 1 TO keys.getLength()
    LET s.fgl[keys[i]] = dep.fgl[keys[i]]
  END FOR
  FOR i = 1 TO dep.java.getLength()
    LET s.java[i] = javaDeclKey(dep.java[i])
  END FOR
  CALL glob.sortBytewise(s.java)
  RETURN s
END FUNCTION

#+canonicalises a Java dependency declaration: coordinates alone are not
#+enough — a changed jar name, URL override, or expected checksum all
#+change what gets downloaded, so each participates in staleness
FUNCTION javaDeclKey(dep manifest.TJavaDependency) RETURNS STRING
  VAR sb = base.StringBuffer.create()
  CALL sb.append(SFMT("%1:%2:%3", dep.groupId, dep.artifactId, dep.version))
  IF dep.jar IS NOT NULL THEN
    CALL sb.append(SFMT("|jar=%1", dep.jar))
  END IF
  IF dep.url IS NOT NULL THEN
    CALL sb.append(SFMT("|url=%1", dep.url))
  END IF
  IF dep.checksum IS NOT NULL THEN
    CALL sb.append(SFMT("|sha256=%1", dep.checksum))
  END IF
  RETURN sb.toString()
END FUNCTION

#+writes the lock file as formatted JSON to dir/fglpkg.lock
FUNCTION save(lf TLockfile, dir STRING) RETURNS(BOOLEAN, STRING)
  VAR path = lockPath(dir)
  TRY
    CALL fglpkgutils.writeStringToFile(path, toJSONString(lf) || "\n")
  CATCH
    RETURN FALSE, SFMT("cannot write %1: %2", path, err_get(status))
  END TRY
  RETURN TRUE, NULL
END FUNCTION

#+serializes with canonical field order and Go-compatible omission rules
FUNCTION toJSONString(lf TLockfile) RETURNS STRING
  DEFINE i INT
  VAR obj = util.JSONObject.create()
  CALL obj.put("lockfileVersion", lf.version)
  CALL obj.put("generatedAt", NVL(lf.generatedAt, ""))
  CALL obj.put("generoVersion", NVL(lf.generoVersion, ""))
  VAR rootObj = util.JSONObject.create()
  CALL rootObj.put("name", NVL(lf.rootManifest.name, ""))
  CALL rootObj.put("version", NVL(lf.rootManifest.version, ""))
  IF lf.rootManifest.declaredPresent THEN
    CALL rootObj.put("declared", declaredToJSON(lf.rootManifest.declared))
  ELSE
    --deliberately NOT omitted: Go's Declared is not omitempty, and a nil
    --snapshot marshals as JSON null (put with a NULL string emits null)
    CALL rootObj.put("declared", nullString())
  END IF
  CALL obj.put("root", rootObj)
  VAR pkgs = util.JSONArray.create()
  FOR i = 1 TO lf.packages.getLength()
    CALL pkgs.put(pkgs.getLength() + 1, lockedPackageToJSON(lf.packages[i]))
  END FOR
  CALL obj.put("packages", pkgs)
  VAR jars = util.JSONArray.create()
  FOR i = 1 TO lf.jars.getLength()
    CALL jars.put(jars.getLength() + 1, lockedJarToJSON(lf.jars[i]))
  END FOR
  CALL obj.put("jars", jars)
  IF lf.webcomponents.getLength() > 0 THEN
    VAR wcs = util.JSONArray.create()
    FOR i = 1 TO lf.webcomponents.getLength()
      CALL wcs.put(wcs.getLength() + 1,
          lockedWebcomponentToJSON(lf.webcomponents[i]))
    END FOR
    CALL obj.put("webcomponents", wcs)
  END IF
  RETURN manifest.prettyJSON(obj.toString())
END FUNCTION

PRIVATE FUNCTION lockedPackageToJSON(p TLockedPackage) RETURNS util.JSONObject
  DEFINE i INT
  VAR obj = util.JSONObject.create()
  CALL obj.put("name", NVL(p.name, ""))
  CALL obj.put("version", NVL(p.version, ""))
  IF p.genero IS NOT NULL THEN
    CALL obj.put("genero", p.genero)
  END IF
  CALL obj.put("downloadUrl", NVL(p.downloadUrl, ""))
  IF p.checksum IS NOT NULL THEN
    CALL obj.put("checksum", p.checksum)
  END IF
  IF p.generoMajor IS NOT NULL THEN
    CALL obj.put("generoMajor", p.generoMajor)
  END IF
  VAR arr = util.JSONArray.create()
  FOR i = 1 TO p.requiredBy.getLength()
    CALL arr.put(arr.getLength() + 1, p.requiredBy[i])
  END FOR
  CALL obj.put("requiredBy", arr)
  IF p.scope IS NOT NULL THEN
    CALL obj.put("scope", p.scope)
  END IF
  CALL putArrOpt(obj, "generoPackages", p.generoPackages)
  CALL putArrOpt(obj, "materialized", p.materialized)
  RETURN obj
END FUNCTION

#+the `declared` snapshot object: all three scopes always present (Go
#+DeclaredDeps has no omitempty on them), empty scopes serialize as {}
PRIVATE FUNCTION declaredToJSON(d TDeclaredDeps) RETURNS util.JSONObject
  VAR obj = util.JSONObject.create()
  CALL obj.put("dependencies", scopeDepsToJSON(d.dependencies))
  CALL obj.put("devDependencies", scopeDepsToJSON(d.devDependencies))
  CALL obj.put("optionalDependencies", scopeDepsToJSON(d.optionalDependencies))
  RETURN obj
END FUNCTION

PRIVATE FUNCTION scopeDepsToJSON(s TScopeDeps) RETURNS util.JSONObject
  VAR obj = util.JSONObject.create()
  IF s.fgl.getLength() > 0 THEN
    CALL obj.put("fgl", dictToJSON(s.fgl))
  END IF
  IF s.fglRegistry.getLength() > 0 THEN
    CALL obj.put("fglRegistry", dictToJSON(s.fglRegistry))
  END IF
  CALL putArrOpt(obj, "java", s.java)
  RETURN obj
END FUNCTION

#+emits a dictionary as a JSON object with byte-wise sorted keys
#+(Go's encoding/json sorts map keys)
PRIVATE FUNCTION dictToJSON(d DICTIONARY OF STRING) RETURNS util.JSONObject
  DEFINE i INT
  VAR obj = util.JSONObject.create()
  VAR keys = d.getKeys()
  CALL glob.sortBytewise(keys)
  FOR i = 1 TO keys.getLength()
    CALL obj.put(keys[i], d[keys[i]])
  END FOR
  RETURN obj
END FUNCTION

PRIVATE FUNCTION putArrOpt(
    obj util.JSONObject, key STRING, arr fglpkgutils.TStringArr)
  DEFINE i INT
  IF arr.getLength() == 0 THEN
    RETURN
  END IF
  VAR jarr = util.JSONArray.create()
  FOR i = 1 TO arr.getLength()
    CALL jarr.put(jarr.getLength() + 1, arr[i])
  END FOR
  CALL obj.put(key, jarr)
END FUNCTION

#+a NULL STRING for JSONObject.put — put(k, NULL) stores JSON null
PRIVATE FUNCTION nullString() RETURNS STRING
  DEFINE s STRING
  RETURN s
END FUNCTION

PRIVATE FUNCTION lockedWebcomponentToJSON(w TLockedWebcomponent)
    RETURNS util.JSONObject
  DEFINE i INT
  VAR obj = util.JSONObject.create()
  CALL obj.put("name", NVL(w.name, ""))
  CALL obj.put("version", NVL(w.version, ""))
  CALL obj.put("downloadUrl", NVL(w.downloadUrl, ""))
  IF w.checksum IS NOT NULL THEN
    CALL obj.put("checksum", w.checksum)
  END IF
  VAR arr = util.JSONArray.create()
  FOR i = 1 TO w.requiredBy.getLength()
    CALL arr.put(arr.getLength() + 1, w.requiredBy[i])
  END FOR
  CALL obj.put("requiredBy", arr)
  IF w.scope IS NOT NULL THEN
    CALL obj.put("scope", w.scope)
  END IF
  RETURN obj
END FUNCTION

PRIVATE FUNCTION lockedJarToJSON(j TLockedJAR) RETURNS util.JSONObject
  VAR obj = util.JSONObject.create()
  CALL obj.put("key", NVL(j.key, ""))
  CALL obj.put("groupId", NVL(j.groupId, ""))
  CALL obj.put("artifactId", NVL(j.artifactId, ""))
  CALL obj.put("version", NVL(j.version, ""))
  CALL obj.put("downloadUrl", NVL(j.downloadUrl, ""))
  IF j.checksum IS NOT NULL THEN
    CALL obj.put("checksum", j.checksum)
  END IF
  IF j.scope IS NOT NULL THEN
    CALL obj.put("scope", j.scope)
  END IF
  RETURN obj
END FUNCTION

#+reads and parses the lock file from dir/fglpkg.lock
FUNCTION load(dir STRING) RETURNS(BOOLEAN, TLockfile, STRING)
  DEFINE lf, empty TLockfile
  DEFINE rootObj util.JSONObject
  VAR path = lockPath(dir)
  IF NOT os.Path.exists(path) THEN
    RETURN FALSE, empty, SFMT("%1: no such file", path)
  END IF
  TRY
    VAR text = fglpkgutils.readTextFile(path)
    CALL util.JSON.parse(text, lf)
    --record whether the lock carries a declared snapshot: an absent or
    --null "declared" (a lock predating the field) must stay
    --distinguishable from an empty-but-present one (Go: nil pointer)
    LET lf.rootManifest.declaredPresent = FALSE
    VAR obj = util.JSONObject.parse(text)
    IF obj.has("root") AND obj.getType("root") == "OBJECT" THEN
      LET rootObj = obj.get("root")
      IF rootObj.has("declared")
          AND rootObj.getType("declared") == "OBJECT" THEN
        LET lf.rootManifest.declaredPresent = TRUE
      END IF
    END IF
  CATCH
    RETURN FALSE, empty, SFMT("invalid %1", LOCK_FILENAME)
  END TRY
  RETURN TRUE, lf, NULL
END FUNCTION

#+checks whether the lock file is consistent with the current environment
#+and manifest; currentGenero may be NULL to skip that check, likewise
#+packagesDir / webcomponentsDir / jarsDir for the on-disk presence checks
FUNCTION validate(
    lf TLockfile, root manifest.TManifest, currentGenero STRING,
    packagesDir STRING, webcomponentsDir STRING, jarsDir STRING)
    RETURNS TLockValidation
  DEFINE res TLockValidation
  DEFINE i INT
  DEFINE curDecl TDeclaredDeps
  DEFINE jdep manifest.TJavaDependency

  IF lf.version != LOCK_VERSION THEN
    LET res.schemaError =
        SFMT("lock file schema version %1 is not supported (expected %2)",
            lf.version, LOCK_VERSION)
    RETURN res --nothing else makes sense to check
  END IF

  --Genero version check: warning only
  IF currentGenero IS NOT NULL AND lf.generoVersion != currentGenero THEN
    LET res.generoMismatch =
        SFMT("lock file was generated with Genero %1 but current runtime is %2.\nRun 'fglpkg install' to re-resolve for the current Genero version.",
            lf.generoVersion, currentGenero)
  END IF

  --root manifest identity check, then its dependency set: the dependency
  --check is what catches a hand-edited fglpkg.json
  IF lf.rootManifest.name != root.name THEN
    LET res.manifestMismatch = mismatchSummary("project name",
        lf.rootManifest.name, root.name)
  ELSE
    IF lf.rootManifest.version != root.version THEN
      LET res.manifestMismatch = mismatchSummary("project version",
          lf.rootManifest.version, root.version)
    ELSE
      LET curDecl = declaredFrom(root)
      LET res.manifestMismatch = diffDeclared(
          lf.rootManifest.declaredPresent, lf.rootManifest.declared, curDecl)
    END IF
  END IF

  --on-disk presence checks
  IF packagesDir IS NOT NULL THEN
    FOR i = 1 TO lf.packages.getLength()
      IF NOT os.Path.exists(os.Path.join(packagesDir, lf.packages[i].name)) THEN
        LET res.missingPackages[res.missingPackages.getLength() + 1] =
            lf.packages[i].name
      END IF
    END FOR
  END IF
  IF webcomponentsDir IS NOT NULL THEN
    FOR i = 1 TO lf.webcomponents.getLength()
      IF NOT dirNonEmpty(webcomponentsDir) THEN
        LET res.missingWebcomponents[res.missingWebcomponents.getLength() + 1] =
            lf.webcomponents[i].name
      END IF
    END FOR
  END IF
  --JAR presence check: a locked JAR lands in jarsDir under the same
  --artifactId-version.jar name the installer writes, so a deleted or
  --never-fetched JAR is detectable by a plain stat
  IF jarsDir IS NOT NULL THEN
    FOR i = 1 TO lf.jars.getLength()
      INITIALIZE jdep TO NULL
      LET jdep.groupId = lf.jars[i].groupId
      LET jdep.artifactId = lf.jars[i].artifactId
      LET jdep.version = lf.jars[i].version
      IF NOT os.Path.exists(
          os.Path.join(jarsDir, manifest.jarFileName(jdep))) THEN
        LET res.missingJARs[res.missingJARs.getLength() + 1] = lf.jars[i].key
      END IF
    END FOR
  END IF
  RETURN res
END FUNCTION

#+one-line summary of a field-level manifest mismatch
#+(Go ManifestMismatchError.Summary with Reason unset)
PRIVATE FUNCTION mismatchSummary(field STRING, inLock STRING,
    inManifest STRING) RETURNS STRING
  RETURN SFMT('%1 changed from "%2" (lock) to "%3" (manifest)',
      field, inLock, inManifest)
END FUNCTION

#+full error form of a manifest mismatch, or NULL when there is none
#+(Go ManifestMismatchError.Error)
FUNCTION mismatchError(res TLockValidation) RETURNS STRING
  IF res.manifestMismatch IS NULL THEN
    RETURN NULL
  END IF
  RETURN SFMT("lock file is stale: %1", res.manifestMismatch)
END FUNCTION

#+one-line description of why validationNeedsResolve is true, for
#+inlining in a progress message; NULL when no re-resolution is needed
#+(Go ValidationResult.StaleReason)
FUNCTION staleReason(res TLockValidation) RETURNS STRING
  IF res.manifestMismatch IS NOT NULL THEN
    RETURN res.manifestMismatch
  END IF
  IF res.schemaError IS NOT NULL THEN
    RETURN res.schemaError
  END IF
  RETURN NULL
END FUNCTION

--─── declared snapshot diffing (Go diffDeclared/diffScope/sortedKeys) ───────

#+compares the dependency snapshot recorded in the lock against the root
#+manifest's current declarations, returning the first difference found as
#+a one-line reason (or NULL when they agree). An absent lock snapshot
#+means the lock predates dependency tracking: reported as stale so one
#+re-resolve records it. Scopes are checked prod -> dev -> optional, keys
#+within a scope in byte-sorted order, for a deterministic report.
FUNCTION diffDeclared(inLockPresent BOOLEAN, inLock TDeclaredDeps,
    inManifest TDeclaredDeps) RETURNS STRING
  DEFINE reason STRING
  IF inLockPresent IS NULL OR NOT inLockPresent THEN
    RETURN "it predates dependency-set tracking, so changes to fglpkg.json cannot be detected — re-resolving once to record it"
  END IF
  LET reason = diffScope("dependencies",
      inLock.dependencies, inManifest.dependencies)
  IF reason IS NOT NULL THEN
    RETURN reason
  END IF
  LET reason = diffScope("devDependencies",
      inLock.devDependencies, inManifest.devDependencies)
  IF reason IS NOT NULL THEN
    RETURN reason
  END IF
  RETURN diffScope("optionalDependencies",
      inLock.optionalDependencies, inManifest.optionalDependencies)
END FUNCTION

#+reports the first difference between one scope's locked and current
#+declarations, or NULL when they agree
FUNCTION diffScope(scopeLabel STRING, inLock TScopeDeps,
    inManifest TScopeDeps) RETURNS STRING
  DEFINE i, lockLen, curLen, n INT
  VAR keys = sortedKeys(inLock.fgl, inManifest.fgl)
  FOR i = 1 TO keys.getLength()
    VAR nm = keys[i]
    VAR wasLocked = inLock.fgl.contains(nm)
    VAR isDeclared = inManifest.fgl.contains(nm)
    IF wasLocked AND NOT isDeclared THEN
      RETURN SFMT('dependency "%1" was removed from %2', nm, scopeLabel)
    END IF
    IF isDeclared AND NOT wasLocked THEN
      RETURN SFMT('dependency "%1" was added to %2', nm, scopeLabel)
    END IF
    IF NOT strEq(inLock.fgl[nm], inManifest.fgl[nm]) THEN
      RETURN SFMT(
          'constraint for "%1" in %2 changed from "%3" (lock) to "%4" (manifest)',
          nm, scopeLabel, inLock.fgl[nm], inManifest.fgl[nm])
    END IF
  END FOR
  LET keys = sortedKeys(inLock.fglRegistry, inManifest.fglRegistry)
  FOR i = 1 TO keys.getLength()
    VAR pinName = keys[i]
    IF NOT strEq(inLock.fglRegistry[pinName],
        inManifest.fglRegistry[pinName]) THEN
      RETURN SFMT(
          'repository pin for "%1" in %2 changed from "%3" (lock) to "%4" (manifest)',
          pinName, scopeLabel,
          inLock.fglRegistry[pinName], inManifest.fglRegistry[pinName])
    END IF
  END FOR
  --Java coordinates are canonicalised and sorted by scopeDepsFrom, so a
  --straight positional walk finds the first divergence
  LET lockLen = inLock.java.getLength()
  LET curLen = inManifest.java.getLength()
  LET n = lockLen
  IF curLen > n THEN
    LET n = curLen
  END IF
  FOR i = 1 TO n
    IF i > curLen THEN
      RETURN SFMT('java dependency "%1" was removed from %2',
          inLock.java[i], scopeLabel)
    END IF
    IF i > lockLen THEN
      RETURN SFMT('java dependency "%1" was added to %2',
          inManifest.java[i], scopeLabel)
    END IF
    IF NOT strEq(inLock.java[i], inManifest.java[i]) THEN
      RETURN SFMT('java dependency "%1" in %2 changed to "%3"',
          inLock.java[i], scopeLabel, inManifest.java[i])
    END IF
  END FOR
  RETURN NULL
END FUNCTION

#+the union of two dictionaries' keys in byte-sorted order
PRIVATE FUNCTION sortedKeys(a DICTIONARY OF STRING, b DICTIONARY OF STRING)
    RETURNS fglpkgutils.TStringArr
  DEFINE i INT
  DEFINE seen DICTIONARY OF BOOLEAN
  DEFINE keys fglpkgutils.TStringArr
  VAR ka = a.getKeys()
  FOR i = 1 TO ka.getLength()
    IF NOT seen.contains(ka[i]) THEN
      LET seen[ka[i]] = TRUE
      LET keys[keys.getLength() + 1] = ka[i]
    END IF
  END FOR
  VAR kb = b.getKeys()
  FOR i = 1 TO kb.getLength()
    IF NOT seen.contains(kb[i]) THEN
      LET seen[kb[i]] = TRUE
      LET keys[keys.getLength() + 1] = kb[i]
    END IF
  END FOR
  CALL glob.sortBytewise(keys)
  RETURN keys
END FUNCTION

#+string equality where NULL equals NULL (Go compares "" values)
PRIVATE FUNCTION strEq(a STRING, b STRING) RETURNS BOOLEAN
  IF a IS NULL THEN
    RETURN b IS NULL
  END IF
  IF b IS NULL THEN
    RETURN FALSE
  END IF
  RETURN a == b
END FUNCTION

PRIVATE FUNCTION dirNonEmpty(dir STRING) RETURNS BOOLEAN
  DEFINE entry STRING
  IF NOT os.Path.exists(dir) THEN
    RETURN FALSE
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
    CALL os.Path.dirClose(h)
    RETURN TRUE
  END WHILE
  IF h > 0 THEN
    CALL os.Path.dirClose(h)
  END IF
  RETURN FALSE
END FUNCTION

FUNCTION validationIsClean(res TLockValidation) RETURNS BOOLEAN
  RETURN res.schemaError IS NULL
      AND res.generoMismatch IS NULL
      AND res.manifestMismatch IS NULL
      AND res.missingPackages.getLength() == 0
      AND res.missingWebcomponents.getLength() == 0
      AND res.missingJARs.getLength() == 0
END FUNCTION

#+a full re-resolution is required (schema incompatible or manifest changed)
FUNCTION validationNeedsResolve(res TLockValidation) RETURNS BOOLEAN
  RETURN res.schemaError IS NOT NULL OR res.manifestMismatch IS NOT NULL
END FUNCTION

#+returns the subset to install for `--production`: everything except
#+dev-scoped entries (optional entries are retained)
FUNCTION filterForProduction(lf TLockfile) RETURNS TLockfile
  DEFINE out TLockfile
  DEFINE i INT
  LET out.version = lf.version
  LET out.generatedAt = lf.generatedAt
  LET out.generoVersion = lf.generoVersion
  LET out.rootManifest = lf.rootManifest
  FOR i = 1 TO lf.packages.getLength()
    IF lf.packages[i].scope == "dev" THEN
      CONTINUE FOR
    END IF
    LET out.packages[out.packages.getLength() + 1] = lf.packages[i]
  END FOR
  FOR i = 1 TO lf.jars.getLength()
    IF lf.jars[i].scope == "dev" THEN
      CONTINUE FOR
    END IF
    LET out.jars[out.jars.getLength() + 1] = lf.jars[i]
  END FOR
  FOR i = 1 TO lf.webcomponents.getLength()
    IF lf.webcomponents[i].scope == "dev" THEN
      CONTINUE FOR
    END IF
    LET out.webcomponents[out.webcomponents.getLength() + 1] =
        lf.webcomponents[i]
  END FOR
  RETURN out
END FUNCTION

--─── sorting helpers ────────────────────────────────────────────────────────
--native sort driver with the byte-wise comparator (Go sort.Slice parity)

PRIVATE FUNCTION sortPackagesByName(arr TLockedPackages)
  CALL arr.sortByComparisonFunction("name", FALSE, FUNCTION fglpkgutils.cmpBytes)
END FUNCTION

PRIVATE FUNCTION sortWebcomponentsByName(arr TLockedWebcomponents)
  CALL arr.sortByComparisonFunction("name", FALSE, FUNCTION fglpkgutils.cmpBytes)
END FUNCTION

PRIVATE FUNCTION sortJarsByKey(arr TLockedJARs)
  CALL arr.sortByComparisonFunction("key", FALSE, FUNCTION fglpkgutils.cmpBytes)
END FUNCTION
