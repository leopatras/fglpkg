#+ tests for materialize.4gl — port of internal/materialize/materialize_test.go
OPTIONS SHORT CIRCUIT
IMPORT os
IMPORT FGL testutils
IMPORT FGL fglpkg.fglpkgutils
IMPORT FGL fglpkg.materialize
&include "testassert.inc"

MAIN
  CALL testRebuildTwoDistinctNamespaces()
  CALL testRebuildNamespaceClash()
  CALL testRebuildIdempotent()
  CALL testRebuildRemovesStaleEntries()
  CALL testRebuildInferenceFallback()
  CALL testRebuildNestedNamespacesNoClash()
  CALL testRebuildEmptyPackagesDir()
  TSUMMARY()
END MAIN

#+fresh scope rooted at a temp dir with packages/ + merged/
FUNCTION newScope() RETURNS materialize.TScope
  DEFINE scope materialize.TScope
  VAR root = fglpkgutils.makeTempDir()
  LET scope.packagesDir = os.Path.join(root, "packages")
  LET scope.mergedDir = os.Path.join(root, "merged")
  RETURN scope
END FUNCTION

#+writes a package store dir <packagesDir>/<name>/ with the given
#+manifest JSON; files added separately via writePkgFile
FUNCTION writePkg(scope materialize.TScope, name STRING, manifestJSON STRING)
  VAR pkgDir = os.Path.join(scope.packagesDir, name)
  CALL fglpkgutils.mkdirp(pkgDir)
  CALL fglpkgutils.writeStringToFile(
      os.Path.join(pkgDir, "fglpkg.json"), manifestJSON)
END FUNCTION

FUNCTION writePkgFile(
    scope materialize.TScope, name STRING, rel STRING, content STRING)
  VAR full = os.Path.join(os.Path.join(scope.packagesDir, name), rel)
  CALL fglpkgutils.mkdirp(os.Path.dirName(full))
  CALL fglpkgutils.writeStringToFile(full, content)
END FUNCTION

FUNCTION mergedExists(scope materialize.TScope, rel STRING) RETURNS BOOLEAN
  RETURN os.Path.exists(os.Path.join(scope.mergedDir, rel))
END FUNCTION

FUNCTION mergedContent(scope materialize.TScope, rel STRING) RETURNS STRING
  RETURN fglpkgutils.readTextFile(os.Path.join(scope.mergedDir, rel))
END FUNCTION

#+happy path: two packages with distinct namespaces materialize into one
#+merged root; the out-of-namespace program is excluded
FUNCTION testRebuildTwoDistinctNamespaces()
  DEFINE res materialize.TResult
  DEFINE err STRING
  VAR scope = newScope()
  CALL writePkg(scope, "dbconnection",
      '{ "name": "dbconnection", "version": "1.0.0",\n  "generoPackages": ["com.fourjs.db"],\n  "programs": ["test/TestConnection"],\n  "dependencies": { "fgl": {} } }')
  CALL writePkgFile(scope, "dbconnection", "com/fourjs/db/DbConnection.42m", "DB")
  CALL writePkgFile(scope, "dbconnection", "com/fourjs/db/Query.42m", "QUERY")
  CALL writePkgFile(scope, "dbconnection", "test/TestConnection.42m", "PROGRAM")
  CALL writePkg(scope, "strutils",
      '{ "name": "strutils", "version": "1.0.0",\n  "generoPackages": ["org.util"],\n  "dependencies": { "fgl": {} } }')
  CALL writePkgFile(scope, "strutils", "org/util/Strings.42m", "STR")

  CALL materialize.rebuild(scope) RETURNING res, err
  TEQ(err, NULL)
  TOK(mergedExists(scope, "com/fourjs/db/DbConnection.42m"))
  TOK(mergedExists(scope, "com/fourjs/db/Query.42m"))
  TOK(mergedExists(scope, "org/util/Strings.42m"))
  TOK(NOT mergedExists(scope, "test/TestConnection.42m"))
  TEQ(mergedContent(scope, "com/fourjs/db/DbConnection.42m"), "DB")
  TEQ(res.owned["dbconnection"].getLength(), 2)
  TEQ(res.owned["dbconnection"][1], "com/fourjs/db/DbConnection.42m")
  TEQ(res.owned["dbconnection"][2], "com/fourjs/db/Query.42m")
  TEQ(res.owned["strutils"].getLength(), 1)
  TEQ(res.owned["strutils"][1], "org/util/Strings.42m")
  TEQ(res.namespaces["dbconnection"].getLength(), 1)
  TEQ(res.namespaces["dbconnection"][1], "com.fourjs.db")
  TEQ(res.inferred.getLength(), 0)
END FUNCTION

#+two packages declaring the same namespace is a hard error naming both,
#+and the pre-existing merged root is left intact
FUNCTION testRebuildNamespaceClash()
  DEFINE res materialize.TResult
  DEFINE err STRING
  VAR scope = newScope()
  CALL writePkg(scope, "alpha",
      '{ "name": "alpha", "version": "1.0.0",\n  "generoPackages": ["com.dup"],\n  "dependencies": { "fgl": {} } }')
  CALL writePkgFile(scope, "alpha", "com/dup/A.42m", "A")
  CALL writePkg(scope, "beta",
      '{ "name": "beta", "version": "1.0.0",\n  "generoPackages": ["com.dup"],\n  "dependencies": { "fgl": {} } }')
  CALL writePkgFile(scope, "beta", "com/dup/B.42m", "B")

  CALL materialize.rebuild(scope) RETURNING res, err
  TOK(err IS NOT NULL)
  --alpha is planned before beta (sorted), so A=alpha, B=beta
  VAR expected =
      'packages "alpha" and "beta" both declare the Genero PACKAGE namespace "com.dup" in this scope.\n  Refusing to merge: a namespace can be owned by only one package.\n  Remove or rename one of the two so the namespace is unique.'
  TEQ(err, expected)
  --the merged root must not have been created/mutated by a failed rebuild
  TOK(NOT os.Path.exists(scope.mergedDir))
END FUNCTION

#+running twice yields the same result and a valid tree
FUNCTION testRebuildIdempotent()
  DEFINE first, second materialize.TResult
  DEFINE err STRING
  VAR scope = newScope()
  CALL writePkg(scope, "dbconnection",
      '{ "name": "dbconnection", "version": "1.0.0",\n  "generoPackages": ["com.fourjs.db"],\n  "dependencies": { "fgl": {} } }')
  CALL writePkgFile(scope, "dbconnection", "com/fourjs/db/DbConnection.42m", "DB")

  CALL materialize.rebuild(scope) RETURNING first, err
  TEQ(err, NULL)
  CALL materialize.rebuild(scope) RETURNING second, err
  TEQ(err, NULL)
  VAR firstLen = first.owned["dbconnection"].getLength()
  TEQ(firstLen, second.owned["dbconnection"].getLength())
  TEQ(second.owned["dbconnection"][1], "com/fourjs/db/DbConnection.42m")
  TOK(mergedExists(scope, "com/fourjs/db/DbConnection.42m"))
END FUNCTION

#+a package removed from the store disappears from the merged root on
#+the next rebuild
FUNCTION testRebuildRemovesStaleEntries()
  DEFINE res materialize.TResult
  DEFINE err STRING
  VAR scope = newScope()
  CALL writePkg(scope, "keep",
      '{ "name": "keep", "version": "1.0.0",\n  "generoPackages": ["com.keep"],\n  "dependencies": { "fgl": {} } }')
  CALL writePkgFile(scope, "keep", "com/keep/K.42m", "K")
  CALL writePkg(scope, "drop",
      '{ "name": "drop", "version": "1.0.0",\n  "generoPackages": ["com.drop"],\n  "dependencies": { "fgl": {} } }')
  CALL writePkgFile(scope, "drop", "com/drop/D.42m", "D")

  CALL materialize.rebuild(scope) RETURNING res, err
  TEQ(err, NULL)
  TOK(mergedExists(scope, "com/drop/D.42m"))

  CALL fglpkgutils.rmrf(os.Path.join(scope.packagesDir, "drop"))
  CALL materialize.rebuild(scope) RETURNING res, err
  TEQ(err, NULL)
  TOK(NOT mergedExists(scope, "com/drop/D.42m"))
  TOK(mergedExists(scope, "com/keep/K.42m"))
  TOK(NOT res.owned.contains("drop"))
END FUNCTION

#+a legacy package with no generoPackages infers namespaces from the
#+tree; flat root .42m and declared programs are excluded, and the
#+package is reported as inferred
FUNCTION testRebuildInferenceFallback()
  DEFINE res materialize.TResult
  DEFINE err STRING
  VAR scope = newScope()
  CALL writePkg(scope, "legacy",
      '{ "name": "legacy", "version": "1.0.0",\n  "programs": ["test/TestConnection"],\n  "dependencies": { "fgl": {} } }')
  CALL writePkgFile(scope, "legacy", "com/acme/lib/Helper.42m", "HELPER")
  CALL writePkgFile(scope, "legacy", "test/TestConnection.42m", "PROG")
  CALL writePkgFile(scope, "legacy", "Root.42m", "ROOT")

  CALL materialize.rebuild(scope) RETURNING res, err
  TEQ(err, NULL)
  TOK(mergedExists(scope, "com/acme/lib/Helper.42m"))
  TOK(NOT mergedExists(scope, "test/TestConnection.42m"))
  TOK(NOT mergedExists(scope, "Root.42m"))
  TEQ(res.namespaces["legacy"].getLength(), 1)
  TEQ(res.namespaces["legacy"][1], "com.acme.lib")
  TEQ(res.inferred.getLength(), 1)
  TEQ(res.inferred[1], "legacy")
END FUNCTION

#+a parent namespace in one package and a child namespace in another are
#+distinct — no clash, no filesystem overlap
FUNCTION testRebuildNestedNamespacesNoClash()
  DEFINE res materialize.TResult
  DEFINE err STRING
  VAR scope = newScope()
  CALL writePkg(scope, "core",
      '{ "name": "core", "version": "1.0.0",\n  "generoPackages": ["com.fourjs.db"],\n  "dependencies": { "fgl": {} } }')
  CALL writePkgFile(scope, "core", "com/fourjs/db/Core.42m", "CORE")
  CALL writePkg(scope, "plugins",
      '{ "name": "plugins", "version": "1.0.0",\n  "generoPackages": ["com.fourjs.db.plugins"],\n  "dependencies": { "fgl": {} } }')
  CALL writePkgFile(scope, "plugins", "com/fourjs/db/plugins/Plug.42m", "PLUG")

  CALL materialize.rebuild(scope) RETURNING res, err
  TEQ(err, NULL)
  TOK(mergedExists(scope, "com/fourjs/db/Core.42m"))
  TOK(mergedExists(scope, "com/fourjs/db/plugins/Plug.42m"))
  --core owns only the parent module, not the child package's file
  TEQ(res.owned["core"].getLength(), 1)
  TEQ(res.owned["core"][1], "com/fourjs/db/Core.42m")
  TEQ(res.owned["plugins"].getLength(), 1)
  TEQ(res.owned["plugins"][1], "com/fourjs/db/plugins/Plug.42m")
END FUNCTION

#+a missing packages dir is not an error; any stale merged root is cleared
FUNCTION testRebuildEmptyPackagesDir()
  DEFINE res materialize.TResult
  DEFINE err STRING
  VAR scope = newScope()
  --pre-seed a stale merged root to confirm it is cleared
  CALL fglpkgutils.mkdirp(os.Path.join(scope.mergedDir, "stale"))
  CALL materialize.rebuild(scope) RETURNING res, err
  TEQ(err, NULL)
  VAR keys = res.owned.getKeys()
  TEQ(keys.getLength(), 0)
  TOK(NOT os.Path.exists(scope.mergedDir))
END FUNCTION
