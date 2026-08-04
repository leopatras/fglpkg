#+ PACKAGE-correct "merged root" builder — port of internal/materialize
#+
#+ Each installed package lives in its own store dir
#+ (.fglpkg/packages/<name>/) — the source of truth. rebuild() links (or
#+ copies) every library module a package declares into a shared, derived
#+ tree (.fglpkg/merged/) laid out by PACKAGE namespace. The merged tree
#+ is a cache: it can be deleted and rebuilt at any time from the stores.
#+
#+ A module's merged location is its namespace path (dots→slashes), e.g.
#+ `PACKAGE com.fourjs.db` module DbConnection →
#+ merged/com/fourjs/db/DbConnection.42m, so
#+ `IMPORT FGL com.fourjs.db.DbConnection` resolves by path.
#+ Out-of-namespace modules (MAIN programs / tests / examples) are never
#+ merged; they stay in the store and run via the store directly.
#+
#+ One package per namespace is enforced (strict): two packages declaring
#+ the same namespace in one scope is a hard error. See
#+ specs/package-layout-materialized-root.md (Decisions §1, §3).
#+
#+ Deviation from Go: os.Link has no BDL equivalent — linkOrCopy shells
#+ out to `ln` on Unix (hard link, same as Go) and falls back to a plain
#+ file copy on Windows or when the link fails (cross-device, unsupported
#+ filesystem), which is exactly Go's fallback branch.
OPTIONS SHORT CIRCUIT
PACKAGE fglpkg
IMPORT os
IMPORT FGL fglpkg.fglpkgutils
IMPORT FGL fglpkg.genpkg
IMPORT FGL fglpkg.manifest

#+one installation scope's directories: the per-package extracted stores
#+(.fglpkg/packages — source of truth) and the derived, rebuildable
#+merged FGLLDPATH root (.fglpkg/merged)
PUBLIC TYPE TScope RECORD
  packagesDir STRING,
  mergedDir STRING
END RECORD

#+what a rebuild produced: owned maps package name -> the merged-root-
#+relative .42m paths it materialized (forward-slash, sorted; recorded
#+into each locked package's materialized list so removal/rebuild is
#+O(manifest)); namespaces maps package name -> the PACKAGE namespace(s)
#+it contributed (sorted, including inferred ones); inferred lists the
#+package names whose namespaces were inferred from the extracted tree
#+because their manifest declared no generoPackages (sorted) — callers
#+should log these, no silent guessing
PUBLIC TYPE TResult RECORD
  owned DICTIONARY OF fglpkgutils.TStringArr,
  namespaces DICTIONARY OF fglpkgutils.TStringArr,
  inferred fglpkgutils.TStringArr
END RECORD

#+one .42m to place: absolute source path in the store and merged-root-
#+relative destination (forward-slash)
PRIVATE TYPE TFileMapping RECORD
  srcAbs STRING,
  mergedRel STRING
END RECORD

#+materialization plan for a single package; valid=FALSE marks "not a
#+materializable package" (Go returns a nil plan there)
PRIVATE TYPE TPackagePlan RECORD
  valid BOOLEAN,
  name STRING,
  namespaces fglpkgutils.TStringArr,
  files DYNAMIC ARRAY OF TFileMapping,
  inferred BOOLEAN
END RECORD

#+(re)materializes scope.mergedDir from every package under
#+scope.packagesDir. Plans every package first (deterministic, sorted)
#+and detects namespace clashes; only then rebuilds the merged root from
#+scratch, so a clash leaves the existing merged root untouched.
#+Returns (result, err) — err NULL on success.
FUNCTION rebuild(scope TScope) RETURNS(TResult, STRING)
  DEFINE result, empty TResult
  DEFINE plans DYNAMIC ARRAY OF TPackagePlan
  DEFINE names fglpkgutils.TStringArr
  DEFINE owner DICTIONARY OF STRING --namespace -> owning package
  DEFINE p TPackagePlan
  DEFINE err STRING
  DEFINE i, j, n INT

  IF NOT os.Path.exists(scope.packagesDir) THEN
    --no stores for this scope — ensure no stale merged root lingers
    IF os.Path.exists(scope.mergedDir) THEN
      CALL fglpkgutils.rmrf(scope.mergedDir)
      IF os.Path.exists(scope.mergedDir) THEN
        RETURN empty,
            SFMT("cannot clear merged root %1", scope.mergedDir)
      END IF
    END IF
    RETURN empty, NULL
  END IF

  CALL listSubdirs(scope.packagesDir) RETURNING names

  --plan first; detect clashes before mutating the filesystem
  FOR i = 1 TO names.getLength()
    CALL planPackage(os.Path.join(scope.packagesDir, names[i]), names[i])
        RETURNING p, err
    IF err IS NOT NULL THEN
      RETURN empty, err
    END IF
    IF NOT p.valid THEN
      CONTINUE FOR --not a materializable package
    END IF
    FOR j = 1 TO p.namespaces.getLength()
      IF owner.contains(p.namespaces[j])
          AND owner[p.namespaces[j]] != p.name THEN
        RETURN empty,
            SFMT('packages "%1" and "%2" both declare the Genero PACKAGE namespace "%3" in this scope.\n  Refusing to merge: a namespace can be owned by only one package.\n  Remove or rename one of the two so the namespace is unique.',
                owner[p.namespaces[j]], p.name, p.namespaces[j])
      END IF
      LET owner[p.namespaces[j]] = p.name
    END FOR
    LET plans[plans.getLength() + 1] = p
  END FOR

  --rebuild from scratch: the merged root is a derived cache, so clear
  --and re-link wholesale — the simplest guarantee that no stale entry
  --from a since-removed package survives, and it never leaves empty
  --namespace directories behind
  IF os.Path.exists(scope.mergedDir) THEN
    CALL fglpkgutils.rmrf(scope.mergedDir)
    IF os.Path.exists(scope.mergedDir) THEN
      RETURN empty, SFMT("cannot clear merged root %1", scope.mergedDir)
    END IF
  END IF

  FOR n = 1 TO plans.getLength()
    FOR i = 1 TO plans[n].files.getLength()
      VAR dst = os.Path.join(scope.mergedDir, plans[n].files[i].mergedRel)
      CALL fglpkgutils.mkdirp(os.Path.dirName(dst))
      LET err = linkOrCopy(plans[n].files[i].srcAbs, dst)
      IF err IS NOT NULL THEN
        RETURN empty,
            SFMT("cannot materialize %1: %2",
                plans[n].files[i].mergedRel, err)
      END IF
      LET result.owned[plans[n].name][i] = plans[n].files[i].mergedRel
    END FOR
    IF NOT result.owned.contains(plans[n].name) THEN
      --a package whose declared namespaces ship no .42m still records
      --an (empty) owned entry, matching Go's always-set map key
      CALL result.owned[plans[n].name].clear()
    END IF
    CALL fglpkgutils.sortStringArray(result.owned[plans[n].name])

    CALL plans[n].namespaces.copyTo(result.namespaces[plans[n].name])
    CALL fglpkgutils.sortStringArray(result.namespaces[plans[n].name])

    IF plans[n].inferred THEN
      LET result.inferred[result.inferred.getLength() + 1] = plans[n].name
    END IF
  END FOR
  CALL fglpkgutils.sortStringArray(result.inferred)
  RETURN result, NULL
END FUNCTION

#+lists the immediate subdirectory names of dir, byte-order sorted
PRIVATE FUNCTION listSubdirs(dir STRING) RETURNS fglpkgutils.TStringArr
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
    IF os.Path.isDirectory(os.Path.join(dir, entry)) THEN
      LET names[names.getLength() + 1] = entry
    END IF
  END WHILE
  IF h > 0 THEN
    CALL os.Path.dirClose(h)
  END IF
  CALL fglpkgutils.sortStringArray(names)
  RETURN names
END FUNCTION

#+builds the materialization plan for one store dir; plan.valid=FALSE
#+(no error) when the dir is not a materializable package: no loadable
#+manifest, or a package that contributes no namespaced library modules
PRIVATE FUNCTION planPackage(pkgDir STRING, name STRING)
    RETURNS(TPackagePlan, STRING)
  DEFINE p TPackagePlan
  DEFINE m manifest.TManifest
  DEFINE ok BOOLEAN
  DEFINE err STRING
  LET p.valid = FALSE
  IF NOT manifest.manifestExists(pkgDir) THEN
    RETURN p, NULL --not a package (no manifest to classify by)
  END IF
  CALL manifest.load(pkgDir) RETURNING ok, m, err
  IF NOT ok THEN
    RETURN p, SFMT('cannot load manifest for package "%1": %2', name, err)
  END IF
  IF m.generoPackages.getLength() > 0 THEN
    CALL planFromNamespaces(pkgDir, name, m.generoPackages)
        RETURNING p, err
    RETURN p, err
  END IF
  CALL planFromInference(pkgDir, name, m.programs) RETURNING p, err
  RETURN p, err
END FUNCTION

#+plans using the manifest's recorded generoPackages — the authoritative
#+path. For each namespace it places the .42m files sitting directly in
#+that namespace's directory (non-recursive: a deeper directory is a
#+distinct, separately-recorded namespace).
PRIVATE FUNCTION planFromNamespaces(
    pkgDir STRING, name STRING, namespaces fglpkgutils.TStringArr)
    RETURNS(TPackagePlan, STRING)
  DEFINE p TPackagePlan
  DEFINE seen DICTIONARY OF BOOLEAN
  DEFINE files fglpkgutils.TStringArr
  DEFINE ns, entry STRING
  DEFINE i, k, h INT
  LET p.valid = FALSE
  LET p.name = name
  FOR i = 1 TO namespaces.getLength()
    LET ns = fglpkgutils.trimWhiteSpace(namespaces[i])
    IF ns IS NULL OR seen.contains(ns) THEN
      CONTINUE FOR
    END IF
    LET seen[ns] = TRUE
    LET p.namespaces[p.namespaces.getLength() + 1] = ns

    VAR nsPath = genpkg.namespacePath(ns) --dots -> slashes
    VAR nsDir = os.Path.join(pkgDir, nsPath)
    IF NOT os.Path.exists(nsDir) THEN
      CONTINUE FOR --declared namespace ships no .42m directory here
    END IF
    LET h = os.Path.dirOpen(nsDir)
    IF h <= 0 THEN
      RETURN p, SFMT("cannot read namespace dir %1", nsDir)
    END IF
    --collect then sort: Go's os.ReadDir returns entries sorted by name
    CALL files.clear()
    WHILE TRUE
      LET entry = os.Path.dirNext(h)
      IF entry IS NULL THEN
        EXIT WHILE
      END IF
      IF entry == "." OR entry == ".." THEN
        CONTINUE WHILE
      END IF
      IF os.Path.isDirectory(os.Path.join(nsDir, entry))
          OR NOT fglpkgutils.endsWith(entry, ".42m") THEN
        CONTINUE WHILE
      END IF
      LET files[files.getLength() + 1] = entry
    END WHILE
    CALL os.Path.dirClose(h)
    CALL fglpkgutils.sortStringArray(files)
    FOR k = 1 TO files.getLength()
      VAR fi = p.files.getLength() + 1
      LET p.files[fi].srcAbs = os.Path.join(nsDir, files[k])
      LET p.files[fi].mergedRel = SFMT("%1/%2", nsPath, files[k])
    END FOR
  END FOR
  IF p.namespaces.getLength() == 0 THEN
    LET p.valid = FALSE
    RETURN p, NULL
  END IF
  LET p.valid = TRUE
  RETURN p, NULL
END FUNCTION

#+plans a legacy package that recorded no generoPackages (published
#+before GIS-346 Phase 1). A .42m's namespace is inferred from its
#+directory path — the Genero convention that a module's package path
#+mirrors its directory. Flat root .42m (legacy, no namespace) and
#+declared programs are never merged.
PRIVATE FUNCTION planFromInference(
    pkgDir STRING, name STRING, programs fglpkgutils.TStringArr)
    RETURNS(TPackagePlan, STRING)
  DEFINE p TPackagePlan
  DEFINE programFull, programBase DICTIONARY OF BOOLEAN
  DEFINE nsSet DICTIONARY OF BOOLEAN
  DEFINE nsKeys fglpkgutils.TStringArr
  DEFINE i INT
  LET p.valid = FALSE
  LET p.name = name
  LET p.inferred = TRUE
  CALL programSets(programs) RETURNING programFull, programBase
  CALL inferWalk(pkgDir, NULL, programFull, programBase, nsSet, p.files)
  IF p.files.getLength() == 0 THEN
    --no namespaced library modules (pure program/flat/WC package)
    RETURN p, NULL
  END IF
  LET nsKeys = nsSet.getKeys()
  FOR i = 1 TO nsKeys.getLength()
    LET p.namespaces[i] = nsKeys[i]
  END FOR
  LET p.valid = TRUE
  RETURN p, NULL
END FUNCTION

#+recursive walk collecting namespaced .42m files: rel is the pkg-
#+relative forward-slash prefix (NULL at the root). Flat-root modules
#+(no "/" in their relative path) and declared programs are skipped;
#+each kept file records its directory (dots for slashes) in nsSet.
PRIVATE FUNCTION inferWalk(
    dir STRING, rel STRING,
    programFull DICTIONARY OF BOOLEAN, programBase DICTIONARY OF BOOLEAN,
    nsSet DICTIONARY OF BOOLEAN, files DYNAMIC ARRAY OF TFileMapping)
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
    VAR full = os.Path.join(dir, entry)
    VAR childRel = IIF(rel IS NULL, entry, SFMT("%1/%2", rel, entry))
    IF os.Path.isDirectory(full) THEN
      CALL inferWalk(full, childRel, programFull, programBase, nsSet, files)
      CONTINUE WHILE
    END IF
    IF NOT fglpkgutils.endsWith(entry, ".42m") THEN
      CONTINUE WHILE
    END IF
    IF rel IS NULL THEN
      CONTINUE WHILE --flat root .42m — legacy flat, not merged
    END IF
    VAR modFull = childRel.subString(1, childRel.getLength() - 4)
    VAR modBase = entry.subString(1, entry.getLength() - 4)
    IF programFull.contains(modFull) OR programBase.contains(modBase) THEN
      CONTINUE WHILE --declared program — never merged
    END IF
    LET nsSet[fglpkgutils.replace(rel, "/", ".")] = TRUE
    VAR fi = files.getLength() + 1
    LET files[fi].srcAbs = full
    LET files[fi].mergedRel = childRel
  END WHILE
  IF h > 0 THEN
    CALL os.Path.dirClose(h)
  END IF
END FUNCTION

#+lookup sets of a manifest's program module identifiers in both full-
#+relative and basename forms (tolerating a trailing .42m), so a staged
#+module can be recognised as a program however it was declared
PRIVATE FUNCTION programSets(programs fglpkgutils.TStringArr)
    RETURNS(DICTIONARY OF BOOLEAN, DICTIONARY OF BOOLEAN)
  DEFINE full, base DICTIONARY OF BOOLEAN
  DEFINE pr STRING
  DEFINE i INT
  FOR i = 1 TO programs.getLength()
    LET pr = fglpkgutils.backslash2slash(
        fglpkgutils.trimWhiteSpace(programs[i]))
    IF fglpkgutils.endsWith(pr, ".42m") THEN
      LET pr = pr.subString(1, pr.getLength() - 4)
    END IF
    IF pr IS NULL THEN
      CONTINUE FOR
    END IF
    LET full[pr] = TRUE
    LET base[os.Path.baseName(pr)] = TRUE
  END FOR
  RETURN full, base
END FUNCTION

#+hard-links src to dst, falling back to a byte copy when the link fails
#+(cross-filesystem, a filesystem without hard-link support) or on
#+Windows; any pre-existing dst is removed first so the helper is safe
#+to call standalone. Returns NULL on success, an error message on
#+failure.
PRIVATE FUNCTION linkOrCopy(src STRING, dst STRING) RETURNS STRING
  DEFINE st INT
  IF os.Path.exists(dst) THEN
    CALL os.Path.delete(dst) RETURNING status
  END IF
  IF NOT fglpkgutils.isWin() THEN
    RUN SFMT("ln %1 %2 2>/dev/null",
        fglpkgutils.quote(src), fglpkgutils.quote(dst)) RETURNING st
    IF fglpkgutils.childExitCode(st) == 0 THEN
      RETURN NULL
    END IF
  END IF
  IF NOT os.Path.copy(src, dst) THEN
    RETURN SFMT("cannot copy %1 to %2", src, dst)
  END IF
  RETURN NULL
END FUNCTION
