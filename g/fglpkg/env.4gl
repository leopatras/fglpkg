#+ Genero environment computation (FGLLDPATH/CLASSPATH/FGLRESOURCEPATH/
#+ FGLDBPATH/FGLIMAGEPATH/FGLPROFILE) — port of internal/env/env.go
#+
#+ Computes the environment variables that make installed fglpkg packages
#+ resolvable, and renders them for a shell (`eval`), for Genero Studio,
#+ or for a child process. Shell rendering is selected explicitly — sh,
#+ PowerShell or cmd — and quotes values only when they would otherwise
#+ be mis-parsed (see shell.4gl). The Genero Studio and child-process
#+ paths are never shell-quoted.
#+
#+ Six variables are managed, in two shapes:
#+ - FGLLDPATH resolves program modules by NAMESPACE PATH, so installed
#+   packages are exposed through a single synthetic merged root laid
#+   out by `PACKAGE` namespace (GIS-346/358/359).
#+ - CLASSPATH lists the per-scope .classpath.jar anchor (see
#+   classpath.4gl) — referenced when present, NEVER written here.
#+ - FGLRESOURCEPATH, FGLDBPATH and FGLIMAGEPATH are directory search
#+   paths looked up by BASENAME, non-recursively; the scanner emits
#+   every leaf directory that DIRECTLY holds a match.
#+ - FGLPROFILE is an ordered list of FILES, merged with later entries
#+   overriding earlier ones — so it accumulates in the OPPOSITE order
#+   to the search-path variables.
#+
#+ Basename-addressed variables cannot be disambiguated by namespace, so
#+ collisions between packages are recorded as warnings for the CLI to
#+ print to stderr (never stdout, which must stay `eval`-safe and, under
#+ --gst, a strict VAR=value list). envWarnings() returns the warnings
#+ of the most recent generate*/rawEnv call.
OPTIONS SHORT CIRCUIT
PACKAGE fglpkg
IMPORT os
IMPORT FGL fglpkg.classpath
IMPORT FGL fglpkg.fglpkgutils
IMPORT FGL fglpkg.manifest
IMPORT FGL fglpkg.shell
IMPORT FGL fglpkg.workspace

--the managed variable names (Go: envVar constants)
PRIVATE CONSTANT C_VAR_LD = "FGLLDPATH"
PRIVATE CONSTANT C_VAR_CLASS = "CLASSPATH"
PRIVATE CONSTANT C_VAR_RESOURCE = "FGLRESOURCEPATH"
PRIVATE CONSTANT C_VAR_DB = "FGLDBPATH"
PRIVATE CONSTANT C_VAR_IMAGE = "FGLIMAGEPATH"
PRIVATE CONSTANT C_VAR_PROFILE = "FGLPROFILE"

#+caps the diagnostics emitted per run: two badly overlapping packages
#+could otherwise print hundreds of lines on every shell startup
PRIVATE CONSTANT C_MAX_WARNINGS = 20

#+the point past which a variable's value is worth warning about:
#+Windows caps the whole environment block at ~32 KB
PRIVATE CONSTANT C_MAX_VALUE_LEN = 8000

#+everything one walk of a single installed package's store dir yields
#+(Go: storeScan); scanned once per store dir and cached per run
PRIVATE TYPE TStoreScan RECORD
  pkg STRING, --manifest name, else the store dir's basename
  dir STRING, --absolute store dir walked
  --"<var>\n<leaf dir>" -> basenames found there (flattened two-level map)
  assets DICTIONARY OF fglpkgutils.TStringArr,
  assetDirs DICTIONARY OF fglpkgutils.TStringArr, --var -> dirs, walk order
  profiles fglpkgutils.TStringArr, --absolute, existence-checked FILES
  covered BOOLEAN, --materialized AND every importable .42m is merged
  warnings fglpkgutils.TStringArr --problems found in this package
END RECORD

#+one .fglpkg tree to harvest; scopes are listed in precedence order
#+(local before global), which is also the order their paths appear in
#+every emitted value
PRIVATE TYPE TEnvScope RECORD
  name STRING, --"local" | "global" — verbatim in collision warnings
  root STRING, --absolute .fglpkg dir
  packagesDir STRING,
  mergedDir STRING,
  jarsDir STRING,
  wcDir STRING
END RECORD
PRIVATE TYPE TEnvScopeArr DYNAMIC ARRAY OF TEnvScope

#+which package first put a basename on a variable's search path, so a
#+later package shipping the same basename is reported as shadowed
PRIVATE TYPE TOwner RECORD
  scope STRING,
  pkg STRING,
  dir STRING
END RECORD

#+the mode-independent result of scanning: an ordered, deduplicated
#+value per variable; every output mode renders the same plan
PRIVATE TYPE TEnvPlan RECORD
  ldpath fglpkgutils.TStringArr,
  classpath fglpkgutils.TStringArr,
  assets DICTIONARY OF fglpkgutils.TStringArr, --RESOURCE/DB/IMAGE -> dirs
  profiles fglpkgutils.TStringArr, --ordered full FILE paths
  wcParents fglpkgutils.TStringArr, --parents of webcomponents/ (GAS hint)
  seen DICTIONARY OF BOOLEAN, --"<var>\n<dir>"
  owners DICTIONARY OF TOwner, --"<var>\n<basename>"
  warnings fglpkgutils.TStringArr,
  dropped INT --warnings suppressed by C_MAX_WARNINGS
END RECORD

#+diagnostics from the most recent generate*/rawEnv call — reset at the
#+top of each, so envWarnings() is never stale or cumulative. This
#+module never prints; the CLI writes these to stderr.
PRIVATE DEFINE modWarnings fglpkgutils.TStringArr

#+per-run scan cache: each store dir is walked at most once per command
#+invocation (Go: scanner); cleared by runPlan
PRIVATE DEFINE scanCache DICTIONARY OF TStoreScan

--─── output modes ────────────────────────────────────────────────────────────

#+shell statements suitable for eval, covering workspace members plus
#+the local and global scopes (Go Generate()). FGLLDPATH is emitted even
#+when empty, preserving the historical behaviour of the default mode.
#+The generated statements PREPEND fglpkg-managed paths to any existing
#+value, so user or system entries are never lost.
FUNCTION generateExports(home STRING, shellName STRING)
    RETURNS fglpkgutils.TStringArr
  DEFINE p TEnvPlan
  DEFINE scopes TEnvScopeArr
  DEFINE lines fglpkgutils.TStringArr
  CALL runPlan(home, TRUE, TRUE, TRUE) RETURNING p, scopes
  CALL renderShell(p, targetShell(shellName), TRUE) RETURNING lines
  LET modWarnings = finalWarnings(p)
  RETURN lines
END FUNCTION

#+export lines using only the local project's .fglpkg/ (Go GenerateLocal)
FUNCTION generateLocal(home STRING, shellName STRING)
    RETURNS fglpkgutils.TStringArr
  DEFINE p TEnvPlan
  DEFINE scopes TEnvScopeArr
  DEFINE lines fglpkgutils.TStringArr
  CALL runPlan(home, TRUE, FALSE, FALSE) RETURNING p, scopes
  CALL renderShell(p, targetShell(shellName), FALSE) RETURNING lines
  LET modWarnings = finalWarnings(p)
  RETURN lines
END FUNCTION

#+export lines using only the global fglpkg home, ignoring any local
#+project .fglpkg/ — `fglpkg env --global` must emit the global scope
#+only, not merge in the current project's packages (GIS-290)
FUNCTION generateGlobal(home STRING, shellName STRING)
    RETURNS fglpkgutils.TStringArr
  DEFINE p TEnvPlan
  DEFINE scopes TEnvScopeArr
  DEFINE lines fglpkgutils.TStringArr
  CALL runPlan(home, FALSE, TRUE, FALSE) RETURNING p, scopes
  CALL renderShell(p, targetShell(shellName), FALSE) RETURNING lines
  LET modWarnings = finalWarnings(p)
  RETURN lines
END FUNCTION

#+environment assignments in Genero Studio format, local scope only:
#+$(ProjectDir) base, $(VARIABLE) references, ';' separator (always).
#+This is a FILE FORMAT, not a shell: never quoted, never
#+shell-dependent, no comment lines (diagnostics go to stderr).
FUNCTION generateGST(home STRING) RETURNS fglpkgutils.TStringArr
  DEFINE p TEnvPlan
  DEFINE scopes TEnvScopeArr
  DEFINE lines fglpkgutils.TStringArr
  DEFINE localRoot STRING
  CALL runPlan(home, TRUE, FALSE, FALSE) RETURNING p, scopes
  IF scopes.getLength() > 0 THEN
    LET localRoot = scopes[1].root
  END IF
  CALL renderGST(p, localRoot) RETURNING lines
  LET modWarnings = finalWarnings(p)
  RETURN lines
END FUNCTION

#+one --webcomponent flag per installed component for gwabuildtool;
#+local project components first, then global, deduplicated by name
FUNCTION generateGWA(home STRING) RETURNS fglpkgutils.TStringArr
  DEFINE lines fglpkgutils.TStringArr
  DEFINE seen DICTIONARY OF BOOLEAN
  DEFINE i INT
  VAR globalWC = fglpkgutils.webcomponentsDir(home)
  VAR localWC = os.Path.fullPath(os.Path.join(".fglpkg", "webcomponents"))
  IF localWC != globalWC THEN
    VAR localDirs = listSubdirs(localWC)
    FOR i = 1 TO localDirs.getLength()
      VAR name = os.Path.baseName(localDirs[i])
      IF NOT seen.contains(name) THEN
        LET seen[name] = TRUE
        LET lines[lines.getLength() + 1] =
            SFMT("--webcomponent %1", localDirs[i])
      END IF
    END FOR
  END IF
  VAR globalDirs = listSubdirs(globalWC)
  FOR i = 1 TO globalDirs.getLength()
    VAR gname = os.Path.baseName(globalDirs[i])
    IF NOT seen.contains(gname) THEN
      LET seen[gname] = TRUE
      LET lines[lines.getLength() + 1] =
          SFMT("--webcomponent %1", globalDirs[i])
    END IF
  END FOR
  RETURN lines
END FUNCTION

#+the fglpkg-managed value for every variable env manages, keyed by
#+variable name, over the same scopes `fglpkg env` uses by default.
#+Values are raw — no export prefix, not merged with the inherited
#+value, absent variables omitted, and NEVER SHELL-QUOTED: these feed
#+the child process environment in `fglpkg bdl`, where no shell is
#+involved. Callers merge with mergeEnvVar and apply the keys in
#+rawEnvOrder().
FUNCTION rawEnv(home STRING) RETURNS fglpkgutils.TStringDict
  DEFINE p TEnvPlan
  DEFINE scopes TEnvScopeArr
  DEFINE out fglpkgutils.TStringDict
  DEFINE vi INT
  CALL runPlan(home, TRUE, TRUE, TRUE) RETURNING p, scopes
  VAR sep = pathSeparator()
  CALL rawSet(out, C_VAR_LD, p.ldpath, sep)
  CALL rawSet(out, C_VAR_CLASS, p.classpath, sep)
  VAR order = assetVarOrder()
  FOR vi = 1 TO order.getLength()
    IF p.assets.contains(order[vi]) THEN
      CALL rawSet(out, order[vi], p.assets[order[vi]], sep)
    END IF
  END FOR
  CALL rawSet(out, C_VAR_PROFILE, p.profiles, sep)
  CALL checkValueLengths(p, sep)
  LET modWarnings = finalWarnings(p)
  RETURN out
END FUNCTION

#+the order in which callers should apply rawEnv's keys when building a
#+child-process environment (Go RawEnvOrder)
FUNCTION rawEnvOrder() RETURNS fglpkgutils.TStringArr
  DEFINE arr fglpkgutils.TStringArr
  LET arr[1] = C_VAR_LD
  LET arr[2] = C_VAR_CLASS
  LET arr[3] = C_VAR_RESOURCE
  LET arr[4] = C_VAR_DB
  LET arr[5] = C_VAR_IMAGE
  LET arr[6] = C_VAR_PROFILE
  RETURN arr
END FUNCTION

#+the raw FGLLDPATH value (no export prefix, never shell-quoted — see
#+rawEnv); used for programmatically setting the environment (fglpkg bdl)
FUNCTION buildFGLLDPATH(home STRING) RETURNS STRING
  DEFINE p TEnvPlan
  DEFINE scopes TEnvScopeArr
  CALL runPlan(home, TRUE, TRUE, TRUE) RETURNING p, scopes
  LET modWarnings = finalWarnings(p)
  RETURN fglpkgutils.joinArr(p.ldpath, pathSeparator())
END FUNCTION

#+the raw CLASSPATH value (no export prefix, never shell-quoted)
FUNCTION buildJavaClasspath(home STRING) RETURNS STRING
  DEFINE p TEnvPlan
  DEFINE scopes TEnvScopeArr
  CALL runPlan(home, TRUE, TRUE, TRUE) RETURNING p, scopes
  LET modWarnings = finalWarnings(p)
  RETURN fglpkgutils.joinArr(p.classpath, pathSeparator())
END FUNCTION

#+the diagnostics accumulated by the most recent generate*/rawEnv/
#+build* call: basename collisions between installed packages, unusable
#+`profile` declarations, over-long values, shell representation limits
FUNCTION envWarnings() RETURNS fglpkgutils.TStringArr
  RETURN modWarnings
END FUNCTION

#+prepends value to existing using the OS path separator
FUNCTION mergeEnvVar(fglpkgValue STRING, existingValue STRING) RETURNS STRING
  IF fglpkgValue IS NULL OR fglpkgValue.getLength() == 0 THEN
    RETURN existingValue
  END IF
  IF existingValue IS NULL OR existingValue.getLength() == 0 THEN
    RETURN fglpkgValue
  END IF
  RETURN fglpkgValue || pathSeparator() || existingValue
END FUNCTION

#+the separator the GENERO RUNTIME expects inside a value: fglrun and
#+fglcomp split FGLLDPATH/FGLPROFILE on ";" on Windows and ":" elsewhere,
#+whichever shell set them — a platform property, independent of --shell
#+(Git Bash on Windows configures a Windows fglrun and still needs ";")
FUNCTION pathSeparator() RETURNS STRING
  RETURN IIF(fglpkgutils.isWin(), ";", ":")
END FUNCTION

--─── pipeline ────────────────────────────────────────────────────────────────

#+resolves the entry points' shell argument lazily: empty means
#+defaultShell(), so callers that predate --shell render what they
#+always rendered (Go Generator.targetShell)
PRIVATE FUNCTION targetShell(shellName STRING) RETURNS STRING
  IF shellName IS NULL OR shellName.getLength() == 0 THEN
    RETURN shell.defaultShell()
  END IF
  RETURN shellName
END FUNCTION

#+the single pipeline behind every output mode: scan the requested
#+scopes once, plan the values (Go Generator.run)
PRIVATE FUNCTION runPlan(home STRING, includeLocal BOOLEAN,
    includeGlobal BOOLEAN, includeWorkspace BOOLEAN)
    RETURNS(TEnvPlan, TEnvScopeArr)
  DEFINE p TEnvPlan
  DEFINE scopes TEnvScopeArr
  CALL modWarnings.clear()
  CALL scanCache.clear()
  LET scopes = buildScopes(home, includeLocal, includeGlobal)
  CALL buildPlan(p, scopes, includeWorkspace)
  RETURN p, scopes
END FUNCTION

#+the ordered scopes for one output mode. The local scope is dropped
#+when both scopes are requested and the local .fglpkg resolves to the
#+same directory as the global home; a local-only mode keeps its scope
#+unconditionally, since there is nothing to duplicate.
PRIVATE FUNCTION buildScopes(home STRING, includeLocal BOOLEAN,
    includeGlobal BOOLEAN) RETURNS TEnvScopeArr
  DEFINE out TEnvScopeArr
  DEFINE n INT
  IF includeLocal THEN
    VAR localRoot = os.Path.fullPath(".fglpkg")
    IF localRoot IS NOT NULL THEN
      IF NOT includeGlobal
          OR os.Path.join(localRoot, "packages")
              != fglpkgutils.packagesDir(home) THEN
        LET n = out.getLength() + 1
        LET out[n].name = "local"
        LET out[n].root = localRoot
        LET out[n].packagesDir = os.Path.join(localRoot, "packages")
        LET out[n].mergedDir = os.Path.join(localRoot, "merged")
        LET out[n].jarsDir = os.Path.join(localRoot, "jars")
        LET out[n].wcDir = os.Path.join(localRoot, "webcomponents")
      END IF
    END IF
  END IF
  IF includeGlobal THEN
    LET n = out.getLength() + 1
    LET out[n].name = "global"
    LET out[n].root = home
    LET out[n].packagesDir = fglpkgutils.packagesDir(home)
    LET out[n].mergedDir = os.Path.join(home, "merged")
    LET out[n].jarsDir = fglpkgutils.jarsDir(home)
    LET out[n].wcDir = fglpkgutils.webcomponentsDir(home)
  END IF
  RETURN out
END FUNCTION

#+harvests every scope in precedence order (Go Generator.buildPlan)
PRIVATE FUNCTION buildPlan(p TEnvPlan INOUT, scopes TEnvScopeArr,
    includeWorkspace BOOLEAN)
  DEFINE ws workspace.TWorkspace
  DEFINE ok BOOLEAN
  DEFINE err STRING
  DEFINE sc TStoreScan
  DEFINE si, wi, ei, vi, di INT

  --workspace member source dirs come first — local development resolves
  --against the working tree without an install; they contribute to
  --FGLLDPATH only (a member is a SOURCE tree, its compiled resources
  --land wherever its build puts them)
  IF includeWorkspace THEN
    VAR wsRoot = workspace.findRoot(".")
    IF wsRoot IS NOT NULL THEN
      CALL workspace.load(wsRoot) RETURNING ok, ws, err
      IF ok THEN
        VAR wsEntries = workspace.fglldpathEntries(ws)
        FOR wi = 1 TO wsEntries.getLength()
          CALL addPath(p, C_VAR_LD, wsEntries[wi])
        END FOR
      END IF
    END IF
  END IF

  FOR si = 1 TO scopes.getLength()
    VAR mergedActive = isNonEmptyDir(scopes[si].mergedDir)
    IF mergedActive THEN
      --one namespace-correct entry instead of one raw store dir per
      --package: what makes IMPORT FGL <ns>.<mod> resolve regardless of
      --the store dir's name (GIS-358)
      CALL addPath(p, C_VAR_LD, scopes[si].mergedDir)
    END IF

    --CLASSPATH carries one anchor jar per jars dir, never the
    --individual jars. The anchor is REFERENCED here, never written:
    --install/update/remove keep it current (classpath.sync), while
    --env/bdl are read->stdout commands — env is typically eval'd from
    --shell profiles, so a disk write here would race concurrent shells
    --and fail on a read-only global home.
    VAR anchor = classpath.anchorPath(scopes[si].jarsDir)
    IF anchor IS NOT NULL THEN
      CALL addPath(p, C_VAR_CLASS, anchor)
    ELSE
      IF classpath.hasDependencyJars(scopes[si].jarsDir) THEN
        CALL planWarn(p, SFMT(
            "%1 holds JAR dependencies but no %2; run 'fglpkg install' to regenerate the classpath anchor.",
            scopes[si].jarsDir, classpath.ANCHOR_NAME))
      END IF
    END IF

    --FGLIMAGEPATH points at the PARENT of webcomponents/ (i.e.
    --.fglpkg/), because Genero's direct-mode loader searches
    --"<fglimagepath-dir>/webcomponents/<COMPONENTTYPE>/...". Emitting
    --it before any packaged image dir keeps the historical ordering.
    IF isNonEmptyDir(scopes[si].wcDir) THEN
      VAR wcParent = os.Path.dirName(scopes[si].wcDir)
      LET p.wcParents[p.wcParents.getLength() + 1] = wcParent
      CALL addPath(p, C_VAR_IMAGE, wcParent)
    END IF

    VAR pkgs = listSubdirs(scopes[si].packagesDir) --scope not installed: empty
    FOR ei = 1 TO pkgs.getLength()
      VAR pkgDir = pkgs[ei]
      CALL scanStore(pkgDir, scopes[si].mergedDir) RETURNING sc

      --drop the per-package store dir from FGLLDPATH only when the
      --merged root is active AND fully covers this package's importable
      --modules; a materialized package still shipping an un-merged .42m
      --keeps its store entry so that module resolves as before
      IF NOT (mergedActive AND sc.covered) THEN
        CALL addPath(p, C_VAR_LD, pkgDir)
      END IF

      --assets are harvested from EVERY store dir, including one just
      --dropped from FGLLDPATH: that drop is a .42m-only judgement — the
      --merged root holds no forms, schemas or images, so the store dir
      --remains the only place they exist
      VAR order = assetVarOrder()
      FOR vi = 1 TO order.getLength()
        VAR v = order[vi]
        IF sc.assetDirs.contains(v) THEN
          FOR di = 1 TO sc.assetDirs[v].getLength()
            VAR adir = sc.assetDirs[v][di]
            CALL addPath(p, v, adir)
            CALL claim(p, v, scopes[si].name, sc.pkg, adir,
                sc.assets[v || "\n" || adir])
          END FOR
        END IF
      END FOR

      --FGLPROFILE accumulates in the OPPOSITE order to everything
      --above, and the inversion is load-bearing — do not "tidy" this
      --into an append. The search-path variables are first-match-wins,
      --so the highest-precedence entry must come first. FGLPROFILE is
      --not a search path: the runtime loads every listed file in order
      --and merges them, so for a duplicated entry key the LAST file
      --loaded wins — highest precedence has to come LAST. Prepending
      --each package's block as it is discovered reverses the scope/
      --lexical walk exactly: local-a, local-b, global-a, global-b
      --accumulates to [global-b, global-a, local-b, local-a], so the
      --locally installed copy overrides the global one. The block is
      --prepended whole, preserving the author's intra-package order.
      CALL prependProfiles(p, sc.profiles)

      FOR wi = 1 TO sc.warnings.getLength()
        CALL planWarn(p, sc.warnings[wi])
      END FOR
    END FOR
  END FOR
END FUNCTION

#+prepends a package's profile block (whole) before the accumulated list
PRIVATE FUNCTION prependProfiles(p TEnvPlan INOUT,
    block fglpkgutils.TStringArr)
  DEFINE merged fglpkgutils.TStringArr
  DEFINE i INT
  IF block.getLength() == 0 THEN
    RETURN
  END IF
  FOR i = 1 TO block.getLength()
    LET merged[merged.getLength() + 1] = block[i]
  END FOR
  FOR i = 1 TO p.profiles.getLength()
    LET merged[merged.getLength() + 1] = p.profiles[i]
  END FOR
  CALL merged.copyTo(p.profiles)
END FUNCTION

#+the plan's diagnostics with the overflow tail appended
PRIVATE FUNCTION finalWarnings(p TEnvPlan) RETURNS fglpkgutils.TStringArr
  DEFINE out fglpkgutils.TStringArr
  DEFINE i INT
  FOR i = 1 TO p.warnings.getLength()
    LET out[i] = p.warnings[i]
  END FOR
  IF p.dropped > 0 THEN
    LET out[out.getLength() + 1] = SFMT(
        "… and %1 more environment warning(s) suppressed.", p.dropped)
  END IF
  RETURN out
END FUNCTION

--─── scanning ────────────────────────────────────────────────────────────────

#+walks pkgDir once, classifying every file by extension and recording
#+the .42m merged-root coverage verdict FGLLDPATH needs (Go scanner.scan;
#+cached per run in scanCache).
#+
#+The `covered` verdict (GIS-346/358): a package is covered — its store
#+dir droppable from FGLLDPATH — only when it is materialized (manifest
#+records >=1 generoPackages namespace) AND every importable .42m it
#+ships is present in the merged root. A legacy/flat package, an
#+unreadable manifest, or a package still shipping an un-merged
#+importable module is NOT covered. Declared program modules run by path
#+and never force the store dir to be kept.
#+
#+A scan never fails: a corrupt installed manifest degrades to "no
#+profiles, keeps its FGLLDPATH entry, resources still harvested".
PRIVATE FUNCTION scanStore(pkgDir STRING, mergedDir STRING)
    RETURNS TStoreScan
  DEFINE sc TStoreScan
  DEFINE m manifest.TManifest
  DEFINE ok, hasNamespaces, sawUncovered BOOLEAN
  DEFINE err, nm STRING
  DEFINE progFull, progBase DICTIONARY OF BOOLEAN
  VAR key = pkgDir || "\n" || mergedDir
  IF scanCache.contains(key) THEN
    LET sc = scanCache[key]
    RETURN sc
  END IF
  LET sc.pkg = os.Path.baseName(pkgDir)
  LET sc.dir = pkgDir
  LET hasNamespaces = FALSE
  CALL manifest.load(pkgDir) RETURNING ok, m, err
  IF ok THEN
    LET hasNamespaces = (m.generoPackages.getLength() > 0)
    LET nm = m.name
    IF nm.trimWhiteSpace().getLength() > 0 THEN
      LET sc.pkg = m.name
    END IF
    CALL programSets(m.programs) RETURNING progFull, progBase
  END IF
  LET sawUncovered = scanWalk(pkgDir, pkgDir, mergedDir, hasNamespaces,
      progFull, progBase, sc, FALSE)
  LET sc.covered = hasNamespaces AND NOT sawUncovered
  IF ok THEN
    CALL resolveProfiles(pkgDir, sc.pkg, m.profile, sc)
  END IF
  LET scanCache[key] = sc
  RETURN sc
END FUNCTION

#+recursive store walk in lexical (byte) order, mirroring Go's
#+filepath.WalkDir: .42m files feed the coverage verdict, other files
#+land in the assets maps by extension with their DIRECTORY recorded
PRIVATE FUNCTION scanWalk(
    pkgDir STRING, dir STRING, mergedDir STRING, hasNamespaces BOOLEAN,
    progFull DICTIONARY OF BOOLEAN, progBase DICTIONARY OF BOOLEAN,
    sc TStoreScan INOUT, sawUncovered BOOLEAN)
    RETURNS BOOLEAN
  DEFINE entries fglpkgutils.TStringArr
  DEFINE i INT
  LET entries = listEntries(dir)
  FOR i = 1 TO entries.getLength()
    VAR name = entries[i]
    VAR full = os.Path.join(dir, name)
    IF os.Path.isDirectory(full) THEN
      --skip dot-directories below the store root (VCS metadata, editor
      --state); the root itself lives under .fglpkg and is never listed
      --here, so it cannot be caught by its own name
      IF NOT fglpkgutils.startsWith(name, ".") THEN
        LET sawUncovered = scanWalk(pkgDir, full, mergedDir,
            hasNamespaces, progFull, progBase, sc, sawUncovered)
      END IF
      CONTINUE FOR
    END IF
    IF fglpkgutils.endsWith(name, ".42m") THEN
      IF hasNamespaces AND NOT sawUncovered THEN
        VAR rel = storeRel(pkgDir, full)
        IF NOT isProgramModule(rel, progFull, progBase) THEN
          --out-of-namespace programs are never on FGLLDPATH
          IF NOT os.Path.exists(os.Path.join(mergedDir, rel)) THEN
            LET sawUncovered = TRUE
          END IF
        END IF
      END IF
      CONTINUE FOR
    END IF
    VAR v = assetVarFor(extLower(name))
    IF v IS NULL THEN
      CONTINUE FOR
    END IF
    VAR akey = v || "\n" || dir
    IF NOT sc.assets.contains(akey) THEN
      LET sc.assetDirs[v][sc.assetDirs[v].getLength() + 1] = dir
    END IF
    LET sc.assets[akey][sc.assets[akey].getLength() + 1] = name
  END FOR
  RETURN sawUncovered
END FUNCTION

#+the store-relative forward-slash path of full (which lies under pkgDir)
PRIVATE FUNCTION storeRel(pkgDir STRING, full STRING) RETURNS STRING
  DEFINE rel STRING
  LET rel = full.subString(pkgDir.getLength() + 2, full.getLength())
  RETURN fglpkgutils.backslash2slash(rel)
END FUNCTION

#+the file name's extension including the dot, lowercased (Go
#+filepath.Ext + strings.ToLower); NULL when the name has no dot
PRIVATE FUNCTION extLower(name STRING) RETURNS STRING
  DEFINE ext STRING
  VAR idx = fglpkgutils.lastIndexOf(name, ".")
  IF idx == 0 THEN
    RETURN NULL
  END IF
  LET ext = name.subString(idx, name.getLength())
  RETURN ext.toLowerCase()
END FUNCTION

#+maps a lowercased file extension to the search-path variable whose
#+value must contain the file's DIRECTORY (Go assetExtensions). The
#+three lists are transcribed from the Genero 6.00 reference manual:
#+FGLRESOURCEPATH per c_fgl_EnvVariables_FGLRESOURCEPATH (closed list of
#+exactly eight entries), FGLDBPATH per c_fgl_DatabaseSchema_017
#+(.val/.att are legacy but still resolved), FGLIMAGEPATH per
#+c_fgl_images_resource_spec (+ .jpeg/.tif beside the manual's
#+four-letter spellings, and .ttf for image-to-font-glyph mappings).
PRIVATE FUNCTION assetVarFor(extension STRING) RETURNS STRING
  CASE extension
    --FGLRESOURCEPATH — "program resource files"
    WHEN ".42f" --compiled form
      RETURN C_VAR_RESOURCE
    WHEN ".iem" --compiled message file (fglmkmsg; OPTIONS HELP FILE)
      RETURN C_VAR_RESOURCE
    WHEN ".4ad" --action defaults
      RETURN C_VAR_RESOURCE
    WHEN ".4st" --presentation style
      RETURN C_VAR_RESOURCE
    WHEN ".4sm" --start menu
      RETURN C_VAR_RESOURCE
    WHEN ".4tb" --toolbar
      RETURN C_VAR_RESOURCE
    WHEN ".4tm" --topmenu
      RETURN C_VAR_RESOURCE
    WHEN ".42s" --compiled localized strings
      RETURN C_VAR_RESOURCE
    --FGLDBPATH — a database schema is three files, side by side
    WHEN ".sch" --column definitions
      RETURN C_VAR_DB
    WHEN ".val" --column validation rules (legacy)
      RETURN C_VAR_DB
    WHEN ".att" --column video attributes (legacy)
      RETURN C_VAR_DB
    --FGLIMAGEPATH — supported image file formats
    WHEN ".png"
      RETURN C_VAR_IMAGE
    WHEN ".jpg"
      RETURN C_VAR_IMAGE
    WHEN ".jpeg"
      RETURN C_VAR_IMAGE
    WHEN ".gif"
      RETURN C_VAR_IMAGE
    WHEN ".svg"
      RETURN C_VAR_IMAGE
    WHEN ".bmp"
      RETURN C_VAR_IMAGE
    WHEN ".ico"
      RETURN C_VAR_IMAGE
    WHEN ".tiff"
      RETURN C_VAR_IMAGE
    WHEN ".tif"
      RETURN C_VAR_IMAGE
    WHEN ".ttf" --TrueType fonts are image resources (glyph mapping)
      RETURN C_VAR_IMAGE
  END CASE
  RETURN NULL
END FUNCTION

#+fixes the emission order of the scanned directory variables so output
#+is byte-stable across runs (Go assetVarOrder)
PRIVATE FUNCTION assetVarOrder() RETURNS fglpkgutils.TStringArr
  DEFINE arr fglpkgutils.TStringArr
  LET arr[1] = C_VAR_RESOURCE
  LET arr[2] = C_VAR_DB
  LET arr[3] = C_VAR_IMAGE
  RETURN arr
END FUNCTION

#+lookup sets of a manifest's program module identifiers in both
#+full-relative and basename forms, tolerating a trailing .42m — so env
#+and materialize agree on which modules are out-of-namespace (Go
#+programMatcher)
PRIVATE FUNCTION programSets(programs fglpkgutils.TStringArr)
    RETURNS(DICTIONARY OF BOOLEAN, DICTIONARY OF BOOLEAN)
  DEFINE full, base DICTIONARY OF BOOLEAN
  DEFINE pr STRING
  DEFINE i INT
  FOR i = 1 TO programs.getLength()
    LET pr = programs[i]
    LET pr = pr.trimWhiteSpace()
    LET pr = fglpkgutils.backslash2slash(pr)
    IF fglpkgutils.endsWith(pr, ".42m") THEN
      LET pr = pr.subString(1, pr.getLength() - 4)
    END IF
    IF pr IS NULL THEN
      CONTINUE FOR
    END IF
    LET full[pr] = TRUE
    LET base[slashBase(pr)] = TRUE
  END FOR
  RETURN full, base
END FUNCTION

#+reports whether a store-relative .42m path (slash form) is a declared
#+program module — matched by full path or by basename
PRIVATE FUNCTION isProgramModule(relSlash STRING,
    progFull DICTIONARY OF BOOLEAN, progBase DICTIONARY OF BOOLEAN)
    RETURNS BOOLEAN
  DEFINE modFull STRING
  LET modFull = relSlash
  IF fglpkgutils.endsWith(modFull, ".42m") THEN
    LET modFull = modFull.subString(1, modFull.getLength() - 4)
  END IF
  IF progFull.contains(modFull) THEN
    RETURN TRUE
  END IF
  RETURN progBase.contains(slashBase(modFull))
END FUNCTION

#+the last forward-slash segment (Go path.Base for our slash-form paths)
PRIVATE FUNCTION slashBase(p STRING) RETURNS STRING
  VAR idx = fglpkgutils.lastIndexOf(p, "/")
  IF idx == 0 THEN
    RETURN p
  END IF
  RETURN p.subString(idx + 1, p.getLength())
END FUNCTION

#+turns a manifest's declared `profile` entries into absolute file
#+paths, dropping any that escape the store dir (defence against a
#+hostile or hand-edited installed manifest) or that are not present on
#+disk; problems land in sc.warnings (Go resolveProfiles)
PRIVATE FUNCTION resolveProfiles(pkgDir STRING, pkg STRING,
    declared fglpkgutils.TStringArr, sc TStoreScan INOUT)
  DEFINE i INT
  DEFINE trimmed, clean, full, ddPrefix STRING
  LET ddPrefix = ".." || IIF(fglpkgutils.isWin(), "\\", "/")
  FOR i = 1 TO declared.getLength()
    LET trimmed = declared[i]
    LET trimmed = trimmed.trimWhiteSpace()
    IF fglpkgutils.isWin() THEN
      LET trimmed = fglpkgutils.replace(trimmed, "/", "\\")
    END IF
    --absoluteness is invariant under cleaning, so the check can precede
    --it (Go cleans first; same verdict for every absolute input)
    IF fglpkgutils.isAbsolutePath(trimmed) THEN
      LET sc.warnings[sc.warnings.getLength() + 1] = SFMT(
          "FGLPROFILE: package \"%1\" declares profile \"%2\", which escapes the package directory; ignoring it.",
          pkg, declared[i])
      CONTINUE FOR
    END IF
    LET clean = cleanRelEntry(trimmed)
    IF clean == "." THEN
      CONTINUE FOR
    END IF
    IF clean == ".." OR fglpkgutils.startsWith(clean, ddPrefix) THEN
      LET sc.warnings[sc.warnings.getLength() + 1] = SFMT(
          "FGLPROFILE: package \"%1\" declares profile \"%2\", which escapes the package directory; ignoring it.",
          pkg, declared[i])
      CONTINUE FOR
    END IF
    LET full = os.Path.join(pkgDir, clean)
    IF NOT os.Path.exists(full) OR os.Path.isDirectory(full) THEN
      LET sc.warnings[sc.warnings.getLength() + 1] = SFMT(
          "FGLPROFILE: package \"%1\" declares profile \"%2\", but no such file is installed at %3; ignoring it.",
          pkg, declared[i], full)
      CONTINUE FOR
    END IF
    LET sc.profiles[sc.profiles.getLength() + 1] = full
  END FOR
END FUNCTION

#+lexical filepath.Clean over a RELATIVE OS-separator path: drops empty
#+and "." segments, resolves ".." against kept segments, keeps leading
#+".."s; "" cleans to "."
PRIVATE FUNCTION cleanRelEntry(p STRING) RETURNS STRING
  DEFINE segs, kept fglpkgutils.TStringArr
  DEFINE i INT
  VAR sepc = IIF(fglpkgutils.isWin(), "\\", "/")
  LET segs = fglpkgutils.splitOnChar(p, sepc)
  FOR i = 1 TO segs.getLength()
    IF segs[i] IS NULL OR segs[i] == "." THEN
      CONTINUE FOR
    END IF
    IF segs[i] == ".." THEN
      IF kept.getLength() > 0 AND kept[kept.getLength()] != ".." THEN
        CALL kept.deleteElement(kept.getLength())
      ELSE
        LET kept[kept.getLength() + 1] = ".."
      END IF
      CONTINUE FOR
    END IF
    LET kept[kept.getLength() + 1] = segs[i]
  END FOR
  IF kept.getLength() == 0 THEN
    RETURN "."
  END IF
  RETURN fglpkgutils.joinArr(kept, sepc)
END FUNCTION

#+reports whether dir exists and contains at least one entry
PRIVATE FUNCTION isNonEmptyDir(dir STRING) RETURNS BOOLEAN
  DEFINE entry STRING
  DEFINE found BOOLEAN
  LET found = FALSE
  IF NOT os.Path.isDirectory(dir) THEN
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
    LET found = TRUE
    EXIT WHILE
  END WHILE
  IF h > 0 THEN
    CALL os.Path.dirClose(h)
  END IF
  RETURN found
END FUNCTION

--─── planning ────────────────────────────────────────────────────────────────

#+records one diagnostic, counting instead of appending past the cap
PRIVATE FUNCTION planWarn(p TEnvPlan INOUT, msg STRING)
  IF p.warnings.getLength() >= C_MAX_WARNINGS THEN
    LET p.dropped = p.dropped + 1
    RETURN
  END IF
  LET p.warnings[p.warnings.getLength() + 1] = msg
END FUNCTION

#+appends dir to v's value unless it is already there. A path appearing
#+twice is not a collision — the first insertion keeps its position, and
#+since local scopes are visited before global ones, a local directory
#+always outranks its global twin. (Go re-cleans with filepath.Clean;
#+every path handed in here is built from os.Path canonical absolute
#+roots, so it is already clean — mirroring the old module, which never
#+re-cleaned either.)
PRIVATE FUNCTION addPath(p TEnvPlan INOUT, v STRING, dir STRING)
  IF dir IS NULL OR dir.getLength() == 0 THEN
    RETURN
  END IF
  VAR key = v || "\n" || dir
  IF p.seen.contains(key) THEN
    RETURN
  END IF
  LET p.seen[key] = TRUE
  CASE v
    WHEN C_VAR_LD
      LET p.ldpath[p.ldpath.getLength() + 1] = dir
    WHEN C_VAR_CLASS
      LET p.classpath[p.classpath.getLength() + 1] = dir
    OTHERWISE
      LET p.assets[v][p.assets[v].getLength() + 1] = dir
  END CASE
END FUNCTION

#+registers the basenames a package contributes to v from dir, warning
#+when a different package already put the same basename on that
#+variable. Basenames are compared exactly, not case-folded: Genero
#+resolves them case-sensitively on Unix, so lowercasing would invent
#+collisions there.
PRIVATE FUNCTION claim(p TEnvPlan INOUT, v STRING, scopeName STRING,
    pkg STRING, dir STRING, basenames fglpkgutils.TStringArr)
  DEFINE i INT
  FOR i = 1 TO basenames.getLength()
    VAR bname = basenames[i]
    VAR okey = v || "\n" || bname
    IF NOT p.owners.contains(okey) THEN
      LET p.owners[okey].scope = scopeName
      LET p.owners[okey].pkg = pkg
      LET p.owners[okey].dir = dir
      CONTINUE FOR
    END IF
    IF p.owners[okey].dir == dir THEN
      CONTINUE FOR --same directory reached twice; addPath deduped it
    END IF
    IF p.owners[okey].pkg == pkg AND p.owners[okey].scope != scopeName THEN
      --the same package installed both locally and globally is
      --precedence, not a clash — the rule that already governs PACKAGE
      --namespaces across scopes
      CONTINUE FOR
    END IF
    IF p.owners[okey].pkg == pkg THEN
      CALL planWarn(p, SFMT(
          "%1: package \"%2\" ships \"%3\" in two directories, %4 and %5; the first is searched first and the second is unreachable.",
          v, pkg, bname, p.owners[okey].dir, dir))
      CONTINUE FOR
    END IF
    CALL planWarn(p, SFMT(
        "%1: \"%2\" is shipped by both \"%3\" (%4) and \"%5\" (%6).\n  These variables are searched by basename, first match wins: the copy in\n  %7 will be used and %8's is shadowed.\n  Rename one of the two files, or set %9 yourself to pick a winner.",
        v, bname, p.owners[okey].pkg, p.owners[okey].scope, pkg,
        scopeName, p.owners[okey].dir, pkg, v))
  END FOR
END FUNCTION

--─── rendering ───────────────────────────────────────────────────────────────

#+emits prepending assignment statements plus the GAS hint comment, in
#+the canonical variable order, in the syntax of the target shell. A
#+variable with no value is skipped entirely, except FGLLDPATH when
#+alwaysLD is set (the historical behaviour of the default mode).
PRIVATE FUNCTION renderShell(p TEnvPlan INOUT, sh STRING,
    alwaysLD BOOLEAN) RETURNS fglpkgutils.TStringArr
  DEFINE lines fglpkgutils.TStringArr
  DEFINE vi INT
  VAR sep = pathSeparator()
  VAR ld = fglpkgutils.joinArr(p.ldpath, sep)
  IF ld.getLength() > 0 OR alwaysLD THEN
    CALL emitShell(p, lines, sh, C_VAR_LD, ld, sep)
  END IF
  VAR cp = fglpkgutils.joinArr(p.classpath, sep)
  IF cp.getLength() > 0 THEN
    CALL emitShell(p, lines, sh, C_VAR_CLASS, cp, sep)
  END IF
  VAR order = assetVarOrder()
  FOR vi = 1 TO order.getLength()
    VAR v = order[vi]
    VAR value = joinAsset(p, v, sep)
    IF value.getLength() == 0 THEN
      CONTINUE FOR
    END IF
    CALL emitShell(p, lines, sh, v, value, sep)
    --the GAS hint describes webcomponent directories, so it belongs to
    --FGLIMAGEPATH only when webcomponents are what put it there
    IF v == C_VAR_IMAGE AND p.wcParents.getLength() > 0 THEN
      LET lines[lines.getLength() + 1] = gasHintComment(sh, sep, p.wcParents)
    END IF
  END FOR
  VAR prof = fglpkgutils.joinArr(p.profiles, sep)
  IF prof.getLength() > 0 THEN
    CALL emitShell(p, lines, sh, C_VAR_PROFILE, prof, sep)
  END IF
  --deliberately the UNQUOTED join: the platform's environment-block
  --limit applies to the value the OS stores, not to the statement text
  CALL checkValueLengths(p, sep)
  RETURN lines
END FUNCTION

#+records any shell-specific representation problem, then appends the
#+statement — emitted either way: a variable silently missing is worse
#+than one the shell complains about
PRIVATE FUNCTION emitShell(p TEnvPlan INOUT, lines fglpkgutils.TStringArr,
    sh STRING, v STRING, value STRING, sep STRING)
  DEFINE i INT
  VAR limits = shell.shellLimitWarnings(sh, v, value)
  FOR i = 1 TO limits.getLength()
    CALL planWarn(p, limits[i])
  END FOR
  LET lines[lines.getLength() + 1] = shell.prependLine(sh, v, value, sep)
END FUNCTION

#+the joined value of one scanned directory variable ("" when absent)
PRIVATE FUNCTION joinAsset(p TEnvPlan, v STRING, sep STRING) RETURNS STRING
  IF NOT p.assets.contains(v) THEN
    RETURN ""
  END IF
  RETURN fglpkgutils.joinArr(p.assets[v], sep)
END FUNCTION

#+emits Genero Studio "VAR=a;b;$(VAR)" assignments: ";" always, forward
#+slashes, $(ProjectDir)-relative paths. No comment lines — GST output
#+is a strict VAR=value list Genero Studio parses. Paths outside the
#+local scope have no $(ProjectDir) representation and are dropped.
PRIVATE FUNCTION renderGST(p TEnvPlan INOUT, localRoot STRING)
    RETURNS fglpkgutils.TStringArr
  DEFINE lines fglpkgutils.TStringArr
  DEFINE vi INT
  CALL emitGST(lines, C_VAR_LD, p.ldpath, localRoot)
  CALL emitGST(lines, C_VAR_CLASS, p.classpath, localRoot)
  VAR order = assetVarOrder()
  FOR vi = 1 TO order.getLength()
    IF p.assets.contains(order[vi]) THEN
      CALL emitGST(lines, order[vi], p.assets[order[vi]], localRoot)
    END IF
  END FOR
  CALL emitGST(lines, C_VAR_PROFILE, p.profiles, localRoot)
  CALL checkValueLengths(p, ";")
  RETURN lines
END FUNCTION

PRIVATE FUNCTION emitGST(lines fglpkgutils.TStringArr, v STRING,
    paths fglpkgutils.TStringArr, localRoot STRING)
  DEFINE parts fglpkgutils.TStringArr
  DEFINE tpl STRING
  DEFINE ok BOOLEAN
  DEFINE i INT
  FOR i = 1 TO paths.getLength()
    CALL gstPath(localRoot, paths[i]) RETURNING tpl, ok
    IF ok THEN
      LET parts[parts.getLength() + 1] = tpl
    END IF
  END FOR
  IF parts.getLength() > 0 THEN
    LET lines[lines.getLength() + 1] =
        SFMT("%1=%2;$(%1)", v, fglpkgutils.joinArr(parts, ";"))
  END IF
END FUNCTION

#+rewrites an absolute path under the local scope root into its
#+$(ProjectDir)/.fglpkg/... template form, reporting FALSE when the path
#+lies outside that root
PRIVATE FUNCTION gstPath(localRoot STRING, abspath STRING)
    RETURNS(STRING, BOOLEAN)
  CONSTANT c_prefix = "$(ProjectDir)/.fglpkg"
  DEFINE rel STRING
  IF localRoot IS NULL OR localRoot.getLength() == 0 THEN
    RETURN NULL, FALSE
  END IF
  IF abspath == localRoot THEN
    RETURN c_prefix, TRUE
  END IF
  VAR sepc = IIF(fglpkgutils.isWin(), "\\", "/")
  IF fglpkgutils.startsWith(abspath, localRoot || sepc) THEN
    LET rel = abspath.subString(localRoot.getLength() + 2,
        abspath.getLength())
    RETURN c_prefix || "/" || fglpkgutils.backslash2slash(rel), TRUE
  END IF
  RETURN NULL, FALSE
END FUNCTION

#+a shell-comment line telling the user what to add to their .xcf's
#+<WEB_COMPONENT_DIRECTORY> for the installed webcomponents (fglpkg
#+cannot edit .xcf files). Derived from the webcomponents parents
#+specifically, NOT from the whole FGLIMAGEPATH value, and NOT quoted:
#+this is a comment for a human to copy into an .xcf.
PRIVATE FUNCTION gasHintComment(sh STRING, sep STRING,
    wcParents fglpkgutils.TStringArr) RETURNS STRING
  DEFINE wcDirs fglpkgutils.TStringArr
  DEFINE i INT
  FOR i = 1 TO wcParents.getLength()
    --wcParents holds the PARENT of webcomponents/ — for GAS, point at
    --webcomponents/ directly
    LET wcDirs[i] = os.Path.join(wcParents[i], "webcomponents")
  END FOR
  RETURN SFMT("%1For GAS: add to your .xcf's <WEB_COMPONENT_DIRECTORY>: %2",
      shell.commentPrefix(sh), fglpkgutils.joinArr(wcDirs, sep))
END FUNCTION

#+warns once per variable whose rendered value is long enough to risk
#+the platform environment-block limit
PRIVATE FUNCTION checkValueLengths(p TEnvPlan INOUT, sep STRING)
  DEFINE vi INT
  CALL checkOneLength(p, C_VAR_LD, p.ldpath, sep)
  CALL checkOneLength(p, C_VAR_CLASS, p.classpath, sep)
  VAR order = assetVarOrder()
  FOR vi = 1 TO order.getLength()
    IF p.assets.contains(order[vi]) THEN
      CALL checkOneLength(p, order[vi], p.assets[order[vi]], sep)
    END IF
  END FOR
  CALL checkOneLength(p, C_VAR_PROFILE, p.profiles, sep)
END FUNCTION

PRIVATE FUNCTION checkOneLength(p TEnvPlan INOUT, v STRING,
    parts fglpkgutils.TStringArr, sep STRING)
  DEFINE n INT
  VAR joined = fglpkgutils.joinArr(parts, sep)
  --byte length (Go len()), not character count
  LET n = joined.getMultibyteLength()
  IF n > C_MAX_VALUE_LEN THEN
    CALL planWarn(p, SFMT(
        "%1: the generated value is %2 characters across %3 entries, which may exceed the platform's environment size limit.",
        v, n, parts.getLength()))
  END IF
END FUNCTION

#+stores the joined value in the raw dictionary, omitting empty values
PRIVATE FUNCTION rawSet(out fglpkgutils.TStringDict, v STRING,
    parts fglpkgutils.TStringArr, sep STRING)
  VAR joined = fglpkgutils.joinArr(parts, sep)
  IF joined.getLength() > 0 THEN
    LET out[v] = joined
  END IF
END FUNCTION

--─── directory scanning (sorted byte-wise, like Go os.ReadDir) ──────────────

#+all entries of a directory (sorted), empty when it doesn't exist
FUNCTION listEntries(dir STRING) RETURNS fglpkgutils.TStringArr
  DEFINE arr fglpkgutils.TStringArr
  DEFINE entry STRING
  IF NOT os.Path.exists(dir) THEN
    RETURN arr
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
    LET arr[arr.getLength() + 1] = entry
  END WHILE
  IF h > 0 THEN
    CALL os.Path.dirClose(h)
  END IF
  CALL fglpkgutils.sortStringArray(arr)
  RETURN arr
END FUNCTION

#+absolute paths of a directory's subdirectories (sorted)
FUNCTION listSubdirs(dir STRING) RETURNS fglpkgutils.TStringArr
  DEFINE arr fglpkgutils.TStringArr
  DEFINE i INT
  VAR entries = listEntries(dir)
  FOR i = 1 TO entries.getLength()
    VAR full = os.Path.join(dir, entries[i])
    IF os.Path.isDirectory(full) THEN
      LET arr[arr.getLength() + 1] = full
    END IF
  END FOR
  RETURN arr
END FUNCTION
