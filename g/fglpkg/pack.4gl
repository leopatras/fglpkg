#+ building the publishable package zip
#+ port of buildPackageZip and helpers from internal/cli/{cli,pack}.go
#+ the zip is staged in a temp tree and created with the external zip tool
OPTIONS SHORT CIRCUIT
PACKAGE fglpkg
IMPORT os
IMPORT FGL fglpkg.fglpkgutils
IMPORT FGL fglpkg.genpkg
IMPORT FGL fglpkg.glob
IMPORT FGL fglpkg.ignore
IMPORT FGL fglpkg.checksum
IMPORT FGL fglpkg.manifest
&include "myassert.inc"

PUBLIC TYPE TPackEntry RECORD
  name STRING, --in-zip path (forward slashes)
  size BIGINT
END RECORD

PUBLIC TYPE TPackResult RECORD
  zipPath STRING, --temp file holding the built zip (caller moves/deletes)
  checksum STRING,
  size BIGINT,
  entries DYNAMIC ARRAY OF TPackEntry --sorted by name
END RECORD

--one collected file: where it is on disk and where it goes in the zip
PRIVATE TYPE TFileMapping RECORD
  diskPath STRING,
  zipPath STRING
END RECORD

PRIVATE TYPE TFileMappings DYNAMIC ARRAY OF TFileMapping

#+the registry variant tag for a package: "webcomponent" for pure-WC
#+packages, "genero<major>" otherwise
FUNCTION artifactVariant(m manifest.TManifest, generoMajor STRING)
    RETURNS STRING
  IF manifest.hasWebcomponents(m) AND NOT manifest.hasBDLContent(m) THEN
    RETURN "webcomponent"
  END IF
  RETURN SFMT("genero%1", generoMajor)
END FUNCTION

FUNCTION artifactFilename(name STRING, version STRING, variant STRING)
    RETURNS STRING
  RETURN SFMT("%1-%2-%3.zip", name, version, variant)
END FUNCTION

FUNCTION variantDescription(variant STRING) RETURNS STRING
  IF variant == "webcomponent" THEN
    RETURN "webcomponent variant"
  END IF
  IF fglpkgutils.startsWith(variant, "genero") THEN
    RETURN SFMT("Genero %1 variant", variant.subString(7, variant.getLength()))
  END IF
  RETURN SFMT("%1 variant", variant)
END FUNCTION

#+builds the publishable zip for the manifest in the current directory;
#+the result's zipPath is a temp file the caller moves or deletes
FUNCTION buildPackageZip(m manifest.TManifest)
    RETURNS(BOOLEAN, TPackResult, STRING)
  DEFINE res, empty TPackResult
  DEFINE files TFileMappings
  DEFINE added DICTIONARY OF BOOLEAN
  DEFINE profileArchivePaths fglpkgutils.TStringArr
  DEFINE err STRING
  DEFINE i INT

  VAR rules = ignore.loadIgnore(".")

  --mixed packages run BOTH walkers: BDL files at project-relative paths,
  --webcomponents at <COMPONENTTYPE>/<file> (webcomponents/ prefix stripped)
  IF manifest.hasBDLContent(m) OR NOT manifest.hasWebcomponents(m) THEN
    LET err = collectBDLFiles(m, rules, added, files)
    IF err IS NOT NULL THEN
      RETURN FALSE, empty, err
    END IF
  END IF
  IF manifest.hasWebcomponents(m) THEN
    LET err = collectWebcomponentFiles(m, rules, added, files)
    IF err IS NOT NULL THEN
      RETURN FALSE, empty, err
    END IF
  END IF
  LET err = collectDocFiles(m, rules, added, files)
  IF err IS NOT NULL THEN
    RETURN FALSE, empty, err
  END IF

  --declared `profile` files are ALWAYS shipped, even when the `files`
  --globs don't match them and even when .fglpkgignore would exclude
  --them — the same rule as `bin`, for the same reason: a declared
  --profile that never reaches the archive is a silently broken package
  LET err = stageProfileFiles(m, added, files, profileArchivePaths)
  IF err IS NOT NULL THEN
    RETURN FALSE, empty, err
  END IF

  --stage the tree and create the zip with the external tool
  VAR staging = fglpkgutils.makeTempDir()
  FOR i = 1 TO files.getLength()
    VAR target = os.Path.join(staging, files[i].zipPath)
    CALL fglpkgutils.mkdirp(os.Path.dirName(target))
    IF NOT os.Path.copy(files[i].diskPath, target) THEN
      CALL fglpkgutils.rmrf(staging)
      RETURN FALSE, empty,
          SFMT("cannot add %1 to zip", files[i].diskPath)
    END IF
  END FOR
  --always include a publish-safe manifest (no devDependencies); the
  --shipped copy carries the staged profile paths and the PACKAGE
  --namespace set (generoPackages, GIS-346 Phase 1) so the consumer can
  --materialize a namespace-correct merged root without re-reading source
  IF NOT added.contains(manifest.MANIFEST_FILENAME) THEN
    VAR pub = manifest.publishCopy(m)
    CALL pub.profile.clear()
    FOR i = 1 TO profileArchivePaths.getLength()
      LET pub.profile[i] = profileArchivePaths[i]
    END FOR
    CALL recordGeneroPackages(pub, files, m.programs)
    CALL fglpkgutils.writeStringToFile(
        os.Path.join(staging, manifest.MANIFEST_FILENAME),
        manifest.toJSONString(pub) || "\n")
  END IF

  VAR zipPath = fglpkgutils.makeTempName() || ".zip"
  VAR code = 0
  RUN SFMT("cd %1 && zip -r -X -q %2 .",
      fglpkgutils.quote(staging), fglpkgutils.quote(zipPath))
      RETURNING code
  IF code THEN
    CALL fglpkgutils.rmrf(staging)
    RETURN FALSE, empty, "cannot build package zip (is 'zip' installed?)"
  END IF

  LET res.zipPath = zipPath
  LET res.checksum = checksum.sha256File(zipPath)
  LET res.size = os.Path.size(zipPath)
  LET res.entries = listStagedEntries(staging)
  CALL fglpkgutils.rmrf(staging)
  RETURN TRUE, res, NULL
END FUNCTION

#+the zip entry list (name + size) from the staging tree, sorted by name
PRIVATE FUNCTION listStagedEntries(staging STRING)
    RETURNS DYNAMIC ARRAY OF TPackEntry
  DEFINE entries DYNAMIC ARRAY OF TPackEntry
  DEFINE i INT
  VAR names = glob.collectFiles(staging)
  FOR i = 1 TO names.getLength()
    LET entries[i].name = names[i]
    LET entries[i].size = os.Path.size(os.Path.join(staging, names[i]))
  END FOR
  RETURN entries
END FUNCTION

#+matches a manifest `files` pattern against a source file during the pack
#+walk (port of filesPatternMatch in internal/cli/cli.go, GIS-275):
#+ - a pattern WITHOUT "/" (e.g. "*.42m") matches the file's basename at any
#+   depth under root -- the historical behaviour
#+ - a pattern CONTAINING "/" (e.g. "a/*.4gl", "com/**/*.42m") is path-scoped:
#+   it matches relToRoot, with "**" spanning directory levels and "*"
#+   confined to one segment; a leading "/" is accepted and ignored
FUNCTION filesPatternMatch(
    pattern STRING, base STRING, relToRoot STRING) RETURNS BOOLEAN
  VAR slashPattern = fglpkgutils.backslash2slash(pattern)
  IF NOT fglpkgutils.contains(slashPattern, "/") THEN
    RETURN glob.pathMatch(pattern, base)
  END IF
  VAR anchored = slashPattern
  IF fglpkgutils.startsWith(anchored, "/") THEN
    LET anchored = anchored.subString(2, anchored.getLength())
  END IF
  RETURN glob.matchGlob(anchored, relToRoot)
END FUNCTION

#+walks the BDL source tree applying the manifest's `files` patterns
#+(default *.42m/*.42f/*.sch, matched against basenames) and includes
#+declared bin scripts (which override .fglpkgignore)
PRIVATE FUNCTION collectBDLFiles(
    m manifest.TManifest, rules ignore.TIgnoreRules,
    added DICTIONARY OF BOOLEAN, files TFileMappings)
    RETURNS STRING
  DEFINE patterns fglpkgutils.TStringArr
  DEFINE i, j INT
  VAR root = m.root
  IF root IS NULL OR root.getLength() == 0 THEN
    LET root = "."
  END IF
  IF m.files.getLength() > 0 THEN
    CALL m.files.copyTo(patterns)
  ELSE
    LET patterns[1] = "*.42m"
    LET patterns[2] = "*.42f"
    LET patterns[3] = "*.sch"
  END IF

  --walk the root tree; paths stay relative to the project directory so
  --the full structure is preserved in the zip
  VAR walked = walkTree(root)
  FOR i = 1 TO walked.getLength()
    VAR relPath = IIF(root == ".", walked[i], SFMT("%1/%2", root, walked[i]))
    VAR base = os.Path.baseName(relPath)
    --walked[i] is already relative to root (walkTree's own recursion base)
    FOR j = 1 TO patterns.getLength()
      IF filesPatternMatch(patterns[j], base, walked[i]) THEN
        IF added.contains(relPath) THEN
          CONTINUE FOR
        END IF
        IF ignore.shouldExclude(rules, relPath, FALSE) THEN
          CONTINUE FOR
        END IF
        LET added[relPath] = TRUE
        LET files[files.getLength() + 1].diskPath = relPath
        LET files[files.getLength()].zipPath = relPath
      END IF
    END FOR
  END FOR

  --bin scripts named in the manifest take precedence over .fglpkgignore
  VAR bins = manifest.binFiles(m)
  FOR i = 1 TO bins.getLength()
    VAR fullPath = fglpkgutils.backslash2slash(os.Path.join(root, bins[i]))
    IF fglpkgutils.startsWith(fullPath, "./") THEN
      LET fullPath = fullPath.subString(3, fullPath.getLength())
    END IF
    IF added.contains(fullPath) THEN
      CONTINUE FOR
    END IF
    IF NOT os.Path.exists(fullPath) THEN
      RETURN SFMT('bin script "%1" not found', bins[i])
    END IF
    IF os.Path.isDirectory(fullPath) THEN
      RETURN SFMT('bin script "%1" is a directory, not a file', bins[i])
    END IF
    LET added[fullPath] = TRUE
    LET files[files.getLength() + 1].diskPath = fullPath
    LET files[files.getLength()].zipPath = fullPath
  END FOR
  RETURN NULL
END FUNCTION

#+adds each declared webcomponents/<COMPONENTTYPE>/ tree with the leading
#+"webcomponents/" stripped; the <COMPONENTTYPE>.html entry point and the
#+directory itself are required
PRIVATE FUNCTION collectWebcomponentFiles(
    m manifest.TManifest, rules ignore.TIgnoreRules,
    added DICTIONARY OF BOOLEAN, files TFileMappings)
    RETURNS STRING
  DEFINE i, j INT
  FOR i = 1 TO m.webcomponents.getLength()
    VAR name = m.webcomponents[i]
    VAR srcDir = SFMT("webcomponents/%1", name)
    IF NOT os.Path.isDirectory(srcDir) THEN
      RETURN SFMT('webcomponent "%1": directory %2/ is missing', name, srcDir)
    END IF
    IF NOT os.Path.exists(SFMT("%1/%2.html", srcDir, name)) THEN
      RETURN SFMT('webcomponent "%1": missing required entry point %2/%3.html',
          name, srcDir, name)
    END IF
    VAR inside = walkTree(srcDir)
    FOR j = 1 TO inside.getLength()
      VAR relPath = SFMT("%1/%2", srcDir, inside[j])
      IF added.contains(relPath) THEN
        CONTINUE FOR
      END IF
      IF ignore.shouldExclude(rules, relPath, FALSE) THEN
        CONTINUE FOR
      END IF
      LET added[relPath] = TRUE
      --in-zip path is <COMPONENTTYPE>/<file>
      LET files[files.getLength() + 1].diskPath = relPath
      LET files[files.getLength()].zipPath = SFMT("%1/%2", name, inside[j])
    END FOR
  END FOR
  RETURN NULL
END FUNCTION

#+adds files matching the manifest's docs globs at project-relative paths
PRIVATE FUNCTION collectDocFiles(
    m manifest.TManifest, rules ignore.TIgnoreRules,
    added DICTIONARY OF BOOLEAN, files TFileMappings)
    RETURNS STRING
  DEFINE i, j INT
  IF m.docs.getLength() == 0 THEN
    RETURN NULL
  END IF
  VAR walked = walkTree(".")
  FOR i = 1 TO walked.getLength()
    VAR relPath = walked[i]
    IF added.contains(relPath) THEN
      CONTINUE FOR
    END IF
    FOR j = 1 TO m.docs.getLength()
      IF glob.matchGlob(m.docs[j], relPath) THEN
        IF NOT ignore.shouldExclude(rules, relPath, FALSE) THEN
          LET added[relPath] = TRUE
          LET files[files.getLength() + 1].diskPath = relPath
          LET files[files.getLength()].zipPath = relPath
        END IF
        EXIT FOR
      END IF
    END FOR
  END FOR
  RETURN NULL
END FUNCTION

#+collects all files below root as sorted project-relative paths, skipping
#+.fglpkg/ directories (the local package cache never ships in a zip);
#+when root is "." paths are plain relative paths without a "./" prefix
PRIVATE FUNCTION walkTree(root STRING) RETURNS fglpkgutils.TStringArr
  DEFINE arr fglpkgutils.TStringArr
  CALL walkTreeInt(root, NULL, arr)
  CALL glob.sortBytewise(arr)
  RETURN arr
END FUNCTION

PRIVATE FUNCTION walkTreeInt(
    dir STRING, rel STRING, arr fglpkgutils.TStringArr)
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
      IF entry == ".fglpkg" THEN
        CONTINUE WHILE --never pack the local package cache
      END IF
      CALL walkTreeInt(full, childRel, arr)
    ELSE
      LET arr[arr.getLength() + 1] = childRel
    END IF
  END WHILE
  IF h > 0 THEN
    CALL os.Path.dirClose(h)
  END IF
END FUNCTION

#+stages each declared `profile` file, resolved against the package
#+root, recording its archive path (declaration order) for the shipped
#+manifest — port of cli.go stageProfileFiles. The port has no
#+importRoot support (documented gap), so the archive path is the
#+root-joined relative path itself.
PRIVATE FUNCTION stageProfileFiles(
    m manifest.TManifest, added DICTIONARY OF BOOLEAN,
    files TFileMappings, outPaths fglpkgutils.TStringArr)
    RETURNS STRING
  DEFINE i INT
  VAR root = m.root
  IF root IS NULL OR root.getLength() == 0 THEN
    LET root = "."
  END IF
  FOR i = 1 TO m.profile.getLength()
    VAR profilePath = m.profile[i]
    VAR fullPath = os.Path.join(root, profilePath)
    IF NOT os.Path.exists(fullPath) THEN
      RETURN SFMT('profile file "%1" not found: stat %2: no such file or directory',
          profilePath, fullPath)
    END IF
    IF os.Path.isDirectory(fullPath) THEN
      RETURN SFMT('profile file "%1" is a directory, not a file', profilePath)
    END IF
    VAR archivePath = fglpkgutils.backslash2slash(fullPath)
    IF fglpkgutils.startsWith(archivePath, "./") THEN
      LET archivePath = archivePath.subString(3, archivePath.getLength())
    END IF
    IF NOT added.contains(archivePath) THEN
      VAR fi = files.getLength() + 1
      LET files[fi].diskPath = fullPath
      LET files[fi].zipPath = archivePath
      LET added[archivePath] = TRUE
    END IF
    LET outPaths[outPaths.getLength() + 1] = archivePath
  END FOR
  RETURN NULL
END FUNCTION

#+computes the PACKAGE namespace set for the staged package and records
#+it on the publish-safe manifest — port of cli.go recordGeneroPackages
#+/ scanGeneroPackages. A shipped library module's namespace is its
#+archive-path directory; a .42m is excluded when it is a declared
#+program (by basename), a flat-root module, or a module whose ADJACENT
#+source .4gl declares no PACKAGE. An author-declared set wins over the
#+computed one (with a drift warning when both are non-empty and differ).
PRIVATE FUNCTION recordGeneroPackages(
    pub manifest.TManifest, files TFileMappings,
    programs fglpkgutils.TStringArr)
  DEFINE programBase, nsSet DICTIONARY OF BOOLEAN
  DEFINE computed, declared fglpkgutils.TStringArr
  DEFINE i INT
  FOR i = 1 TO programs.getLength()
    LET programBase[os.Path.baseName(programs[i]) || ".42m"] = TRUE
  END FOR
  FOR i = 1 TO files.getLength()
    VAR ap = fglpkgutils.backslash2slash(files[i].zipPath)
    IF NOT fglpkgutils.endsWith(ap, ".42m") THEN
      CONTINUE FOR
    END IF
    IF programBase.contains(os.Path.baseName(ap)) THEN
      CONTINUE FOR --declared program — out of namespace, never merged
    END IF
    VAR dir = os.Path.dirName(ap)
    IF dir == "." OR dir IS NULL OR dir == "/" THEN
      CONTINUE FOR --flat-root module — no namespace, not merged
    END IF
    IF sourceDeclaresNoPackage(files[i].diskPath) THEN
      CONTINUE FOR --adjacent source is a flat/MAIN module in a subdir
    END IF
    VAR trimmed = dir
    IF fglpkgutils.startsWith(trimmed, "/") THEN
      LET trimmed = trimmed.subString(2, trimmed.getLength())
    END IF
    LET nsSet[fglpkgutils.replace(trimmed, "/", ".")] = TRUE
  END FOR
  LET computed = nsSet.getKeys()
  CALL fglpkgutils.sortStringArray(computed)

  LET declared = normalizeNamespaceSet(pub.generoPackages)
  IF declared.getLength() > 0 THEN
    CALL declared.copyTo(pub.generoPackages)
    IF computed.getLength() > 0
        AND NOT sameStringArr(declared, computed) THEN
      CALL fglpkgutils.printStderr(SFMT(
          "warning: declared generoPackages [%1] differ from the package layout [%2]; using the declared set",
          fglpkgutils.joinArr(declared, " "),
          fglpkgutils.joinArr(computed, " ")))
    END IF
    RETURN
  END IF
  CALL computed.copyTo(pub.generoPackages)
END FUNCTION

#+whether the module's source .4gl is present beside its .42m AND
#+declares no PACKAGE — i.e. a flat/MAIN module that must not be treated
#+as a namespaced library. When the source is absent (sources under
#+lib/ or src/, compiled into a namespace tree), the directory-derived
#+namespace stands.
PRIVATE FUNCTION sourceDeclaresNoPackage(src42m STRING) RETURNS BOOLEAN
  DEFINE ns STRING
  DEFINE ok BOOLEAN
  VAR gl = src42m.subString(1, src42m.getLength() - 4) || ".4gl"
  IF NOT os.Path.exists(gl) THEN
    RETURN FALSE --no adjacent source — trust the directory layout
  END IF
  CALL genpkg.parsePackageDecl(fglpkgutils.readTextFile(gl))
      RETURNING ns, ok
  RETURN NOT ok
END FUNCTION

#+sorted, deduped copy of an author-declared generoPackages list
PRIVATE FUNCTION normalizeNamespaceSet(in fglpkgutils.TStringArr)
    RETURNS fglpkgutils.TStringArr
  DEFINE seen DICTIONARY OF BOOLEAN
  DEFINE out fglpkgutils.TStringArr
  DEFINE i INT
  FOR i = 1 TO in.getLength()
    VAR s = fglpkgutils.trimWhiteSpace(in[i])
    IF s IS NULL OR seen.contains(s) THEN
      CONTINUE FOR
    END IF
    LET seen[s] = TRUE
    LET out[out.getLength() + 1] = s
  END FOR
  CALL fglpkgutils.sortStringArray(out)
  RETURN out
END FUNCTION

PRIVATE FUNCTION sameStringArr(
    a fglpkgutils.TStringArr, b fglpkgutils.TStringArr) RETURNS BOOLEAN
  DEFINE i INT
  IF a.getLength() != b.getLength() THEN
    RETURN FALSE
  END IF
  FOR i = 1 TO a.getLength()
    IF a[i] != b[i] THEN
      RETURN FALSE
    END IF
  END FOR
  RETURN TRUE
END FUNCTION
