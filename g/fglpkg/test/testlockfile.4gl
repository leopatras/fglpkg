#+ port of internal/lockfile/lockfile_test.go
OPTIONS SHORT CIRCUIT
IMPORT os
IMPORT FGL testutils
IMPORT FGL fglpkg.fglpkgutils
IMPORT FGL fglpkg.manifest
IMPORT FGL fglpkg.resolver
IMPORT FGL fglpkg.lockfile
&include "testassert.inc"

MAIN
  CALL testFromPlan()
  CALL testSaveLoad()
  CALL testValidate()
  CALL testFilterForProduction()
  CALL testJSONShape()
  CALL testMirrorURL()
  CALL testJavaDeclKey()
  CALL testDeclaredSnapshot()
  CALL testDeclaredDiffs()
  CALL testRegistryPinDiff()
  CALL testLegacyLock()
  CALL testDeclaredSurvivesSaveLoad()
  CALL testMaterializationFields()
  CALL testMissingJARs()
  CALL testStaleReason()
  TSUMMARY()
END MAIN

FUNCTION samplePlan() RETURNS resolver.TPlan
  DEFINE plan resolver.TPlan
  --deliberately unsorted
  LET plan.packages[1].name = "zeta"
  LET plan.packages[1].version = "2.0.0"
  LET plan.packages[1].downloadURL = "https://x/zeta-2.0.0.zip"
  LET plan.packages[1].checksum = "cs-zeta"
  LET plan.packages[1].variant = "genero4"
  LET plan.packages[1].requiredBy[1] = "<root>"
  LET plan.packages[1].scope = "prod"
  LET plan.packages[2].name = "alpha"
  LET plan.packages[2].version = "1.0.0"
  LET plan.packages[2].downloadURL = "https://x/alpha-1.0.0.zip"
  LET plan.packages[2].checksum = "cs-alpha"
  LET plan.packages[2].variant = "genero4"
  LET plan.packages[2].requiredBy[1] = "zeta"
  LET plan.packages[2].requiredBy[2] = "<root>"
  LET plan.packages[2].scope = "dev"
  --a webcomponent package routed separately
  LET plan.packages[3].name = "chart3d"
  LET plan.packages[3].version = "0.5.0"
  LET plan.packages[3].downloadURL = "https://x/chart3d-0.5.0.zip"
  LET plan.packages[3].checksum = "cs-chart"
  LET plan.packages[3].variant = "webcomponent"
  LET plan.packages[3].requiredBy[1] = "<root>"
  LET plan.packages[3].scope = "prod"

  LET plan.jars[1].groupId = "org.apache.poi"
  LET plan.jars[1].artifactId = "poi"
  LET plan.jars[1].version = "5.2.3"
  LET plan.jars[2].groupId = "com.google.code.gson"
  LET plan.jars[2].artifactId = "gson"
  LET plan.jars[2].version = "2.10.1"
  LET plan.jarScopes["org.apache.poi:poi"] = "prod"
  LET plan.jarScopes["com.google.code.gson:gson"] = "dev"

  LET plan.generoVersion = "4.01.12"
  LET plan.generoMajor = "4"
  RETURN plan
END FUNCTION

FUNCTION sampleLock() RETURNS lockfile.TLockfile
  VAR root = manifest.newManifest("myapp", "1.0.0", "", "")
  RETURN lockfile.fromPlan(samplePlan(), root, NULL)
END FUNCTION

#+a root manifest declaring the given prod FGL dependency
FUNCTION rootWithDep(name STRING, constraint STRING) RETURNS manifest.TManifest
  VAR m = manifest.newManifest("myapp", "1.0.0", "", "")
  LET m.dependencies.fgl[name] = constraint
  RETURN m
END FUNCTION

FUNCTION testFromPlan()
  VAR lf = sampleLock()
  TEQ(lf.version, 1)
  TEQ(lf.generoVersion, "4.01.12")
  TEQ(lf.rootManifest.name, "myapp")
  TEQ(lf.rootManifest.version, "1.0.0")
  TOK(lf.generatedAt IS NOT NULL)

  --packages sorted by name, webcomponent routed out
  TEQ(lf.packages.getLength(), 2)
  TEQ(lf.packages[1].name, "alpha")
  TEQ(lf.packages[2].name, "zeta")
  TEQ(lf.packages[1].generoMajor, "4")
  TEQ(lf.packages[1].checksum, "cs-alpha")
  --requiredBy sorted
  TEQ(lf.packages[1].requiredBy[1], "<root>")
  TEQ(lf.packages[1].requiredBy[2], "zeta")
  --scope: prod stored as empty, dev kept
  TOK(lf.packages[2].scope IS NULL)
  TEQ(lf.packages[1].scope, "dev")

  --webcomponents
  TEQ(lf.webcomponents.getLength(), 1)
  TEQ(lf.webcomponents[1].name, "chart3d")
  TEQ(lf.webcomponents[1].checksum, "cs-chart")

  --jars sorted by key with maven URLs and scopes
  TEQ(lf.jars.getLength(), 2)
  TEQ(lf.jars[1].key, "com.google.code.gson:gson")
  TEQ(lf.jars[2].key, "org.apache.poi:poi")
  TEQ(lf.jars[1].scope, "dev")
  TOK(lf.jars[2].scope IS NULL)
  VAR poiPrefix = "https://repo1.maven.org/maven2/org/apache/poi/"
  TOK(fglpkgutils.startsWith(lf.jars[2].downloadUrl, poiPrefix))
END FUNCTION

FUNCTION testSaveLoad()
  DEFINE ok BOOLEAN
  DEFINE err STRING
  DEFINE lf2 lockfile.TLockfile
  VAR dir = fglpkgutils.makeTempDir()
  VAR lf = sampleLock()
  TOK(NOT lockfile.lockExists(dir))
  CALL lockfile.save(lf, dir) RETURNING ok, err
  TOK(ok)
  TOK(lockfile.lockExists(dir))
  CALL lockfile.load(dir) RETURNING ok, lf2, err
  TOK(ok)
  TEQ(lf2.version, 1)
  TEQ(lf2.packages.getLength(), 2)
  TEQ(lf2.packages[1].name, "alpha")
  TEQ(lf2.packages[1].requiredBy.getLength(), 2)
  TEQ(lf2.jars[1].key, "com.google.code.gson:gson")
  TEQ(lf2.webcomponents[1].name, "chart3d")
  --stable serialization
  TEQ(lockfile.toJSONString(lf2), lockfile.toJSONString(lf))
  CALL fglpkgutils.rmrf(dir)

  --missing file
  VAR dir2 = fglpkgutils.makeTempDir()
  CALL lockfile.load(dir2) RETURNING ok, lf2, err
  TOK(NOT ok)
  CALL fglpkgutils.rmrf(dir2)
END FUNCTION

FUNCTION testValidate()
  DEFINE res lockfile.TLockValidation
  VAR lf = sampleLock()
  VAR root = manifest.newManifest("myapp", "1.0.0", "", "")

  --clean when everything matches and no dir checks requested
  LET res = lockfile.validate(lf, root, "4.01.12", NULL, NULL, NULL)
  TOK(lockfile.validationIsClean(res))
  TOK(NOT lockfile.validationNeedsResolve(res))

  --genero mismatch is a warning, not a resolve trigger
  LET res = lockfile.validate(lf, root, "6.00.02", NULL, NULL, NULL)
  TOK(NOT lockfile.validationIsClean(res))
  TOK(NOT lockfile.validationNeedsResolve(res))
  TOK(fglpkgutils.contains(res.generoMismatch, "4.01.12"))

  --manifest identity change needs a resolve
  VAR root2 = manifest.newManifest("otherapp", "1.0.0", "", "")
  LET res = lockfile.validate(lf, root2, NULL, NULL, NULL, NULL)
  TOK(lockfile.validationNeedsResolve(res))
  TOK(fglpkgutils.contains(res.manifestMismatch, "project name"))
  VAR root3 = manifest.newManifest("myapp", "2.0.0", "", "")
  LET res = lockfile.validate(lf, root3, NULL, NULL, NULL, NULL)
  TOK(fglpkgutils.contains(res.manifestMismatch, "project version"))

  --unsupported schema version
  VAR lfBad = sampleLock()
  LET lfBad.version = 99
  LET res = lockfile.validate(lfBad, root, NULL, NULL, NULL, NULL)
  TOK(res.schemaError IS NOT NULL)
  TOK(lockfile.validationNeedsResolve(res))

  --missing package dirs
  VAR pdir = fglpkgutils.makeTempDir()
  CALL fglpkgutils.mkdirp(os.Path.join(pdir, "alpha"))
  LET res = lockfile.validate(lf, root, NULL, pdir, NULL, NULL)
  TEQ(res.missingPackages.getLength(), 1)
  TEQ(res.missingPackages[1], "zeta")
  --empty webcomponents dir counts as missing
  VAR wdir = os.Path.join(pdir, "webcomponents")
  CALL fglpkgutils.mkdirp(wdir)
  LET res = lockfile.validate(lf, root, NULL, pdir, wdir, NULL)
  TEQ(res.missingWebcomponents.getLength(), 1)
  CALL fglpkgutils.writeStringToFile(os.Path.join(wdir, "x.html"), "x")
  LET res = lockfile.validate(lf, root, NULL, pdir, wdir, NULL)
  TEQ(res.missingWebcomponents.getLength(), 0)
  CALL fglpkgutils.rmrf(pdir)
END FUNCTION

FUNCTION testFilterForProduction()
  VAR lf = sampleLock()
  VAR prod = lockfile.filterForProduction(lf)
  --alpha is dev scoped: dropped; zeta kept
  TEQ(prod.packages.getLength(), 1)
  TEQ(prod.packages[1].name, "zeta")
  --gson jar is dev scoped: dropped
  TEQ(prod.jars.getLength(), 1)
  TEQ(prod.jars[1].key, "org.apache.poi:poi")
  --webcomponent is prod: kept
  TEQ(prod.webcomponents.getLength(), 1)
END FUNCTION

FUNCTION testJSONShape()
  DEFINE plan resolver.TPlan
  VAR lf = sampleLock()
  VAR js = lockfile.toJSONString(lf)
  --canonical key order
  TOK(js.getIndexOf('"lockfileVersion"', 1) > 0)
  TOK(js.getIndexOf('"lockfileVersion"', 1) < js.getIndexOf('"generatedAt"', 1))
  TOK(js.getIndexOf('"generatedAt"', 1) < js.getIndexOf('"root"', 1))
  TOK(js.getIndexOf('"root"', 1) < js.getIndexOf('"packages"', 1))
  TOK(js.getIndexOf('"packages"', 1) < js.getIndexOf('"jars"', 1))
  --prod scope omitted from entries
  TOK(NOT fglpkgutils.contains(js, '"scope": "prod"'))
  TOK(fglpkgutils.contains(js, '"scope": "dev"'))
  --webcomponents omitted when empty
  LET plan.generoVersion = "4.01.12"
  LET plan.generoMajor = "4"
  VAR emptyLf =
      lockfile.fromPlan(plan, manifest.newManifest("m", "1.0.0", "", ""), NULL)
  TOK(NOT fglpkgutils.contains(lockfile.toJSONString(emptyLf), "webcomponents"))
  --but packages/jars arrays always present (empty)
  TOK(fglpkgutils.contains(lockfile.toJSONString(emptyLf), '"packages": []'))
  --the declared snapshot sits inside root, between version and packages,
  --with all three scopes present ({} when a scope declares nothing)
  TOK(js.getIndexOf('"declared"', 1) > js.getIndexOf('"root"', 1))
  TOK(js.getIndexOf('"declared"', 1) < js.getIndexOf('"packages"', 1))
  TOK(fglpkgutils.contains(js, '"dependencies": {}'))
  TOK(fglpkgutils.contains(js, '"devDependencies": {}'))
  TOK(fglpkgutils.contains(js, '"optionalDependencies": {}'))
END FUNCTION

FUNCTION testMirrorURL()
  --a non-empty mirror base is baked into each locked JAR's downloadUrl
  --(GIS-365) so the pinned URL replays through the same source
  VAR base = "https://artifactory.acme.example/artifactory/libs-release"
  VAR root = manifest.newManifest("myapp", "1.0.0", "", "")
  VAR lf = lockfile.fromPlan(samplePlan(), root, base)
  VAR wantGson = base || "/com/google/code/gson/gson/2.10.1/gson-2.10.1.jar"
  TEQ(lf.jars[1].downloadUrl, wantGson)
  TOK(fglpkgutils.startsWith(lf.jars[2].downloadUrl, base || "/"))
END FUNCTION

FUNCTION testJavaDeclKey()
  DEFINE dep manifest.TJavaDependency
  LET dep.groupId = "com.google.code.gson"
  LET dep.artifactId = "gson"
  LET dep.version = "2.10.1"
  TEQ(lockfile.javaDeclKey(dep), "com.google.code.gson:gson:2.10.1")
  --jar name, URL override and checksum all participate in staleness
  LET dep.jar = "gson-all.jar"
  LET dep.url = "https://internal.example/gson.jar"
  LET dep.checksum = "abc123"
  VAR wantKey = "com.google.code.gson:gson:2.10.1"
      || "|jar=gson-all.jar|url=https://internal.example/gson.jar|sha256=abc123"
  TEQ(lockfile.javaDeclKey(dep), wantKey)
END FUNCTION

FUNCTION testDeclaredSnapshot()
  DEFINE dep manifest.TJavaDependency
  VAR root = rootWithDep("utils", "^1.0.0")
  LET root.dependencies.fgl["poiapi"] = "^2.0.0"
  LET root.devDependencies.fgl["tester"] = "^3.0.0"
  LET dep.groupId = "org.apache.poi"
  LET dep.artifactId = "poi"
  LET dep.version = "5.2.3"
  CALL manifest.addJavaDependency(root, dep)
  LET dep.artifactId = "gson"
  LET dep.groupId = "com.google.code.gson"
  LET dep.version = "2.10.1"
  CALL manifest.addJavaDependency(root, dep)
  VAR lf = lockfile.fromPlan(samplePlan(), root, NULL)
  TOK(lf.rootManifest.declaredPresent)
  TEQ(lf.rootManifest.declared.dependencies.fgl["utils"], "^1.0.0")
  TEQ(lf.rootManifest.declared.dependencies.fgl["poiapi"], "^2.0.0")
  TEQ(lf.rootManifest.declared.devDependencies.fgl["tester"], "^3.0.0")
  --java coordinates canonicalised and sorted
  TEQ(lf.rootManifest.declared.dependencies.java.getLength(), 2)
  TEQ(lf.rootManifest.declared.dependencies.java[1], "com.google.code.gson:gson:2.10.1")
  TEQ(lf.rootManifest.declared.dependencies.java[2], "org.apache.poi:poi:5.2.3")
  --serialized shape: fgl keys byte-sorted inside the snapshot
  VAR js = lockfile.toJSONString(lf)
  VAR declPos = js.getIndexOf('"declared"', 1)
  TOK(js.getIndexOf('"poiapi"', declPos) > 0)
  TOK(js.getIndexOf('"poiapi"', declPos) < js.getIndexOf('"utils"', declPos))
END FUNCTION

FUNCTION testDeclaredDiffs()
  DEFINE res lockfile.TLockValidation
  DEFINE root, edited manifest.TManifest
  DEFINE jdep manifest.TJavaDependency
  DEFINE lf2 lockfile.TLockfile

  --removing a dependency from the manifest makes the lock stale
  LET root = rootWithDep("utils", "^1.0.0")
  LET root.dependencies.fgl["poiapi"] = "^2.0.0"
  VAR lf = lockfile.fromPlan(samplePlan(), root, NULL)
  LET edited = rootWithDep("utils", "^1.0.0")
  LET res = lockfile.validate(lf, edited, "4.01.12", NULL, NULL, NULL)
  TEQ(res.manifestMismatch, 'dependency "poiapi" was removed from dependencies')
  TOK(lockfile.validationNeedsResolve(res))

  --adding one by hand is stale too
  LET lf = lockfile.fromPlan(samplePlan(), rootWithDep("utils", "^1.0.0"), NULL)
  LET edited = rootWithDep("utils", "^1.0.0")
  LET edited.dependencies.fgl["newdep"] = "^3.0.0"
  LET res = lockfile.validate(lf, edited, "4.01.12", NULL, NULL, NULL)
  TEQ(res.manifestMismatch, 'dependency "newdep" was added to dependencies')

  --changing a constraint is stale, with both spellings reported
  LET edited = rootWithDep("utils", "^2.0.0")
  LET res = lockfile.validate(lf, edited, "4.01.12", NULL, NULL, NULL)
  VAR wantConstraint =
      'constraint for "utils" in dependencies changed from "^1.0.0" (lock) to "^2.0.0" (manifest)'
  TEQ(res.manifestMismatch, wantConstraint)

  --unchanged declarations, independently constructed, stay clean
  LET root = rootWithDep("utils", "^1.0.0")
  LET root.dependencies.fgl["poiapi"] = "^2.0.0"
  LET lf = lockfile.fromPlan(samplePlan(), root, NULL)
  LET edited = rootWithDep("poiapi", "^2.0.0")
  LET edited.dependencies.fgl["utils"] = "^1.0.0"
  LET res = lockfile.validate(lf, edited, "4.01.12", NULL, NULL, NULL)
  TOK(res.manifestMismatch IS NULL)

  --moving a dependency between scopes is stale (prod checked first)
  LET lf = lockfile.fromPlan(samplePlan(), rootWithDep("tester", "^1.0.0"), NULL)
  LET edited = manifest.newManifest("myapp", "1.0.0", "", "")
  LET edited.devDependencies.fgl["tester"] = "^1.0.0"
  LET res = lockfile.validate(lf, edited, "4.01.12", NULL, NULL, NULL)
  TEQ(res.manifestMismatch, 'dependency "tester" was removed from dependencies')

  --a changed Java coordinate is stale
  LET jdep.groupId = "com.google.code.gson"
  LET jdep.artifactId = "gson"
  LET jdep.version = "2.10.1"
  LET root = manifest.newManifest("myapp", "1.0.0", "", "")
  CALL manifest.addJavaDependency(root, jdep)
  LET lf = lockfile.fromPlan(samplePlan(), root, NULL)
  LET edited = manifest.newManifest("myapp", "1.0.0", "", "")
  LET jdep.version = "2.11.0"
  CALL manifest.addJavaDependency(edited, jdep)
  LET res = lockfile.validate(lf, edited, "4.01.12", NULL, NULL, NULL)
  VAR wantJava =
      'java dependency "com.google.code.gson:gson:2.10.1" in dependencies changed to "com.google.code.gson:gson:2.11.0"'
  TEQ(res.manifestMismatch, wantJava)
  --removed / added java coordinates name themselves
  LET edited = manifest.newManifest("myapp", "1.0.0", "", "")
  LET res = lockfile.validate(lf, edited, "4.01.12", NULL, NULL, NULL)
  VAR wantJavaGone =
      'java dependency "com.google.code.gson:gson:2.10.1" was removed from dependencies'
  TEQ(res.manifestMismatch, wantJavaGone)
  LET lf2 = lockfile.fromPlan(samplePlan(), edited, NULL)
  LET res = lockfile.validate(lf2, root, "4.01.12", NULL, NULL, NULL)
  VAR wantJavaNew =
      'java dependency "com.google.code.gson:gson:2.10.1" was added to dependencies'
  TEQ(res.manifestMismatch, wantJavaNew)

  --a dependency-less project must not read as a legacy lock
  LET root = manifest.newManifest("myapp", "1.0.0", "", "")
  LET lf = lockfile.fromPlan(samplePlan(), root, NULL)
  LET res = lockfile.validate(lf, root, "4.01.12", NULL, NULL, NULL)
  TOK(res.manifestMismatch IS NULL)
END FUNCTION

FUNCTION testRegistryPinDiff()
  --the manifest port does not parse per-dependency repository pins yet,
  --so the pin branch is exercised through diffScope directly
  DEFINE inLock, inManifest lockfile.TScopeDeps
  LET inLock.fgl["utils"] = "^1.0.0"
  LET inManifest.fgl["utils"] = "^1.0.0"
  LET inLock.fglRegistry["utils"] = "gi"
  LET inManifest.fglRegistry["utils"] = "acme"
  VAR wantPin =
      'repository pin for "utils" in dependencies changed from "gi" (lock) to "acme" (manifest)'
  TEQ(lockfile.diffScope("dependencies", inLock, inManifest), wantPin)
  --equal pins agree
  LET inManifest.fglRegistry["utils"] = "gi"
  TOK(lockfile.diffScope("dependencies", inLock, inManifest) IS NULL)
  --a pin appearing on one side only compares against "" like Go
  CALL inLock.fglRegistry.clear()
  VAR wantNewPin =
      'repository pin for "utils" in dependencies changed from "" (lock) to "gi" (manifest)'
  TEQ(lockfile.diffScope("dependencies", inLock, inManifest), wantNewPin)
END FUNCTION

FUNCTION testLegacyLock()
  DEFINE ok BOOLEAN
  DEFINE err STRING
  DEFINE lf lockfile.TLockfile
  DEFINE plan resolver.TPlan
  VAR dir = fglpkgutils.makeTempDir()
  VAR legacy = '{\n'
      || '  "lockfileVersion": 1,\n'
      || '  "generatedAt": "2026-01-01T00:00:00Z",\n'
      || '  "generoVersion": "4.01.12",\n'
      || '  "root": { "name": "myapp", "version": "1.0.0" },\n'
      || '  "packages": [\n'
      || '    { "name": "dep", "version": "1.0.0", "downloadUrl": "https://example.test/dep.zip", "requiredBy": ["<root>"] }\n'
      || '  ],\n'
      || '  "jars": []\n'
      || '}\n'
  CALL fglpkgutils.writeStringToFile(lockfile.lockPath(dir), legacy)
  CALL lockfile.load(dir) RETURNING ok, lf, err
  TOK(ok)
  --no declared snapshot, and the materialization fields parse as empty
  TOK(NOT lf.rootManifest.declaredPresent)
  TEQ(lf.packages[1].generoPackages.getLength(), 0)
  TEQ(lf.packages[1].materialized.getLength(), 0)
  --a lock with no snapshot must be treated as stale with the exact reason
  VAR root = manifest.newManifest("myapp", "1.0.0", "", "")
  VAR res = lockfile.validate(lf, root, "4.01.12", NULL, NULL, NULL)
  VAR wantLegacy = "it predates dependency-set tracking, so changes to fglpkg.json cannot be detected — re-resolving once to record it"
  TEQ(res.manifestMismatch, wantLegacy)
  TOK(lockfile.validationNeedsResolve(res))
  --re-serializing the legacy lock keeps declared explicit as null (Go
  --marshals a nil snapshot as JSON null; the field is not omitempty)
  TOK(fglpkgutils.contains(lockfile.toJSONString(lf), '"declared": null'))
  --after a re-resolve records the snapshot, validation settles
  LET plan.generoVersion = "4.01.12"
  LET plan.generoMajor = "4"
  VAR rewritten = lockfile.fromPlan(plan, root, NULL)
  TOK(rewritten.rootManifest.declaredPresent)
  LET res = lockfile.validate(rewritten, root, "4.01.12", NULL, NULL, NULL)
  TOK(res.manifestMismatch IS NULL)
  CALL fglpkgutils.rmrf(dir)
END FUNCTION

FUNCTION testDeclaredSurvivesSaveLoad()
  DEFINE ok BOOLEAN
  DEFINE err STRING
  DEFINE loaded lockfile.TLockfile
  VAR dir = fglpkgutils.makeTempDir()
  VAR root = rootWithDep("utils", "^1.0.0")
  VAR lf = lockfile.fromPlan(samplePlan(), root, NULL)
  CALL lockfile.save(lf, dir) RETURNING ok, err
  TOK(ok)
  CALL lockfile.load(dir) RETURNING ok, loaded, err
  TOK(ok)
  TOK(loaded.rootManifest.declaredPresent)
  TEQ(loaded.rootManifest.declared.dependencies.fgl["utils"], "^1.0.0")
  VAR res = lockfile.validate(loaded, root, "4.01.12", NULL, NULL, NULL)
  TOK(res.manifestMismatch IS NULL)
  --stable serialization across the round trip
  TEQ(lockfile.toJSONString(loaded), lockfile.toJSONString(lf))
  CALL fglpkgutils.rmrf(dir)
END FUNCTION

FUNCTION testMaterializationFields()
  DEFINE ok BOOLEAN
  DEFINE err STRING
  DEFINE lf, loaded lockfile.TLockfile
  VAR dir = fglpkgutils.makeTempDir()
  LET lf.version = 1
  LET lf.packages[1].name = "dbconnection"
  LET lf.packages[1].version = "1.0.0"
  LET lf.packages[1].downloadUrl = "https://example.test/dbconnection-1.0.0.zip"
  LET lf.packages[1].requiredBy[1] = "<root>"
  LET lf.packages[1].generoPackages[1] = "com.fourjs.db"
  LET lf.packages[1].materialized[1] = "com/fourjs/db/DbConnection.42m"
  LET lf.packages[1].materialized[2] = "com/fourjs/db/Query.42m"
  CALL lockfile.save(lf, dir) RETURNING ok, err
  TOK(ok)
  VAR text = fglpkgutils.readTextFile(lockfile.lockPath(dir))
  TOK(fglpkgutils.contains(text, '"generoPackages"'))
  TOK(fglpkgutils.contains(text, '"materialized"'))
  TOK(fglpkgutils.contains(text, "com.fourjs.db"))
  TOK(fglpkgutils.contains(text, "com/fourjs/db/DbConnection.42m"))
  CALL lockfile.load(dir) RETURNING ok, loaded, err
  TOK(ok)
  TEQ(loaded.packages[1].generoPackages.getLength(), 1)
  TEQ(loaded.packages[1].generoPackages[1], "com.fourjs.db")
  TEQ(loaded.packages[1].materialized.getLength(), 2)
  TEQ(loaded.packages[1].materialized[2], "com/fourjs/db/Query.42m")
  --empty fields are omitted so non-PACKAGE packages serialize unchanged
  CALL lf.packages[1].generoPackages.clear()
  CALL lf.packages[1].materialized.clear()
  VAR js = lockfile.toJSONString(lf)
  TOK(NOT fglpkgutils.contains(js, '"generoPackages"'))
  TOK(NOT fglpkgutils.contains(js, '"materialized"'))
  CALL fglpkgutils.rmrf(dir)
END FUNCTION

FUNCTION testMissingJARs()
  DEFINE res lockfile.TLockValidation
  VAR lf = sampleLock()
  VAR root = manifest.newManifest("myapp", "1.0.0", "", "")
  --jarsDir exists but is empty: every locked JAR is missing, so a
  --deleted JAR is re-fetched by plain install, not only update
  VAR dir = fglpkgutils.makeTempDir()
  LET res = lockfile.validate(lf, root, "4.01.12", NULL, NULL, dir)
  TEQ(res.missingJARs.getLength(), 2)
  TEQ(res.missingJARs[1], "com.google.code.gson:gson")
  TEQ(res.missingJARs[2], "org.apache.poi:poi")
  TOK(NOT lockfile.validationIsClean(res))
  --missing JARs are installable from the lock, no re-resolve needed
  TOK(NOT lockfile.validationNeedsResolve(res))
  --stub JAR files under the names the installer writes make it clean
  CALL fglpkgutils.writeStringToFile(os.Path.join(dir, "gson-2.10.1.jar"), "x")
  CALL fglpkgutils.writeStringToFile(os.Path.join(dir, "poi-5.2.3.jar"), "x")
  LET res = lockfile.validate(lf, root, "4.01.12", NULL, NULL, dir)
  TEQ(res.missingJARs.getLength(), 0)
  TOK(lockfile.validationIsClean(res))
  CALL fglpkgutils.rmrf(dir)
END FUNCTION

FUNCTION testStaleReason()
  DEFINE res lockfile.TLockValidation
  VAR lf = sampleLock()
  --clean: no stale reason
  VAR root = manifest.newManifest("myapp", "1.0.0", "", "")
  LET res = lockfile.validate(lf, root, "4.01.12", NULL, NULL, NULL)
  TOK(lockfile.staleReason(res) IS NULL)
  TOK(lockfile.mismatchError(res) IS NULL)
  --manifest mismatch: the one-line summary, and the Error() form
  VAR root2 = manifest.newManifest("otherapp", "1.0.0", "", "")
  LET res = lockfile.validate(lf, root2, "4.01.12", NULL, NULL, NULL)
  VAR wantSummary = 'project name changed from "myapp" (lock) to "otherapp" (manifest)'
  TEQ(lockfile.staleReason(res), wantSummary)
  VAR wantError = 'lock file is stale: project name changed from "myapp" (lock) to "otherapp" (manifest)'
  TEQ(lockfile.mismatchError(res), wantError)
  --schema error wins only when there is no manifest mismatch
  VAR lfBad = sampleLock()
  LET lfBad.version = 99
  LET res = lockfile.validate(lfBad, root, "4.01.12", NULL, NULL, NULL)
  TEQ(lockfile.staleReason(res), res.schemaError)
  TOK(fglpkgutils.contains(lockfile.staleReason(res), "schema version 99"))
END FUNCTION
