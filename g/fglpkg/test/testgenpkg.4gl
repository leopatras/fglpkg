#+ port of internal/genpkg/genpkg_test.go
OPTIONS SHORT CIRCUIT
IMPORT FGL testutils
IMPORT FGL fglpkg.genpkg
&include "testassert.inc"

MAIN
  CALL testParsePackageDecl()
  CALL testParsePackageDeclExtras()
  CALL testNamespacePath()
  TSUMMARY()
END MAIN

FUNCTION checkDecl(src STRING, wantNS STRING, wantOK BOOLEAN)
  DEFINE ns STRING
  DEFINE ok BOOLEAN
  CALL genpkg.parsePackageDecl(src) RETURNING ns, ok
  VAR gotDesc = SFMT("parsePackageDecl(%1) -> ns='%2' ok=%3", src, ns, ok)
  VAR wantDesc = SFMT("parsePackageDecl(%1) -> ns='%2' ok=%3",
      src, wantNS, wantOK)
  TEQ(gotDesc, wantDesc)
END FUNCTION

FUNCTION testParsePackageDecl()
  --bare declaration on line 1
  CALL checkDecl("PACKAGE com.fourjs.db\n", "com.fourjs.db", TRUE)
  --PackageB shape: PACKAGE then hash comments
  CALL checkDecl("PACKAGE com.fourjs.db\n\n# DbConnection — a small library\n# usage ...\nFUNCTION connect()\n",
      "com.fourjs.db", TRUE)
  --leading hash comments before PACKAGE
  CALL checkDecl("# license header\n# more\n\nPACKAGE org.example.util\n",
      "org.example.util", TRUE)
  --leading dash-dash comments
  CALL checkDecl("-- a comment\n-- another\nPACKAGE a.b\n", "a.b", TRUE)
  --brace block comment before PACKAGE
  CALL checkDecl("{ this is a\n  multi-line block comment }\nPACKAGE x.y.z\n",
      "x.y.z", TRUE)
  --block comment then PACKAGE on the same line
  CALL checkDecl("{ header } PACKAGE single.seg\n", "single.seg", TRUE)
  --single-segment namespace
  CALL checkDecl("PACKAGE hello\n", "hello", TRUE)
  --lowercase keyword (case-insensitive)
  CALL checkDecl("package Com.Fourjs.Db\n", "Com.Fourjs.Db", TRUE)
  --leading whitespace/tabs
  CALL checkDecl("   \t PACKAGE  spaced.ns  \n", "spaced.ns", TRUE)
  --underscores and digits in segments
  CALL checkDecl("PACKAGE a_1.b2c._d\n", "a_1.b2c._d", TRUE)
  --no PACKAGE: MAIN program
  CALL checkDecl("# a program\nMAIN\n  DISPLAY \"hi\"\nEND MAIN\n", "", FALSE)
  --no PACKAGE: IMPORT first
  CALL checkDecl("IMPORT FGL com.fourjs.db.DbConnection\nFUNCTION foo() END FUNCTION\n",
      "", FALSE)
  --empty source
  CALL checkDecl("", "", FALSE)
  --only comments
  CALL checkDecl("# nothing but\n-- comments here\n{ and a block }\n",
      "", FALSE)
  --identifier that merely starts with PACKAGE is not the keyword
  CALL checkDecl("PACKAGES com.x\n", "", FALSE)
  --PACKAGE keyword but no namespace token
  CALL checkDecl("PACKAGE\n", "", FALSE)
END FUNCTION

#+cases beyond the Go test file, asserting behavior the Go
#+implementation exhibits (longest-prefix nsPattern match, unterminated
#+block comments, multi-byte comment content)
FUNCTION testParsePackageDeclExtras()
  --trailing dot is not part of the namespace (longest valid prefix)
  CALL checkDecl("PACKAGE com.acme.\n", "com.acme", TRUE)
  --a segment may not start with a digit: match stops before ".4gl"
  CALL checkDecl("PACKAGE com.acme.4gl\n", "com.acme", TRUE)
  --trailing same-line comment after the namespace
  CALL checkDecl("PACKAGE a.b -- trailing comment\n", "a.b", TRUE)
  --no trailing newline
  CALL checkDecl("PACKAGE a.b", "a.b", TRUE)
  --unterminated block comment consumes everything to EOF
  CALL checkDecl("{ never closed\nPACKAGE x.y\n", "", FALSE)
  --multi-byte comment text must not derail the scanner
  CALL checkDecl("# café — naïve ✓\n{ smörgåsbord }\nPACKAGE utf.check\n",
      "utf.check", TRUE)
  --non-ASCII namespace start is not an identifier
  CALL checkDecl("PACKAGE ütf.check\n", "", FALSE)
END FUNCTION

FUNCTION checkNsPath(ns STRING, want STRING)
  VAR got = genpkg.namespacePath(ns)
  VAR gotDesc = SFMT("namespacePath('%1') -> '%2'", ns, got)
  VAR wantDesc = SFMT("namespacePath('%1') -> '%2'", ns, want)
  TEQ(gotDesc, wantDesc)
END FUNCTION

FUNCTION testNamespacePath()
  CALL checkNsPath("com.fourjs.db", "com/fourjs/db")
  CALL checkNsPath("hello", "hello")
  CALL checkNsPath("a.b.c.d", "a/b/c/d")
  CALL checkNsPath("", "")
END FUNCTION
