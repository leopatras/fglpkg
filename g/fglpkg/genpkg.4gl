#+ Genero PACKAGE declaration parsing — port of internal/genpkg/genpkg.go
#+
#+ Small lexical helper used by pack/publish to record each shipped
#+ library module's namespace (its `generoPackages`) so the consumer can
#+ materialize a PACKAGE-correct merged FGLLDPATH root without re-reading
#+ source or guessing from directory shape.
#+ See specs/package-layout-materialized-root.md (Decisions §1).
OPTIONS SHORT CIRCUIT
PACKAGE fglpkg
IMPORT FGL fglpkg.fglpkgutils

#+returns the namespace declared by a Genero source module, e.g.
#+"com.fourjs.db" for `PACKAGE com.fourjs.db`, and ok=FALSE when the
#+module declares no PACKAGE (a MAIN program / flat module).
#+
#+The PACKAGE instruction, when present, is the first lexical token of a
#+module — it may be preceded only by blank lines and comments (`#`,
#+`--`, or `{ … }` block comments). If the first meaningful token is
#+anything other than PACKAGE (IMPORT, SCHEMA, MAIN, FUNCTION, …), the
#+module is not a namespaced library and ok is FALSE. Matching is
#+case-insensitive because BDL keywords are.
#+
#+Scans a decoded character array (explodeChars) instead of walking the
#+string with getCharAt: the input is a whole source file, where a
#+getCharAt loop is O(n^2) and silently corrupts multi-byte UTF-8
#+comment text under BYTE semantics (see g/BENCHMARKS.md).
FUNCTION parsePackageDecl(src STRING) RETURNS(STRING, BOOLEAN)
  DEFINE kw, ns STRING
  DEFINE i INT
  VAR chars = fglpkgutils.explodeChars(src)
  VAR n = chars.getLength()
  LET i = skipTrivia(chars, 1)
  IF i > n THEN
    RETURN "", FALSE
  END IF
  --read the first identifier token — the leading keyword
  VAR sb = base.StringBuffer.create()
  WHILE i <= n AND isIdentChar(chars[i])
    CALL sb.append(chars[i])
    LET i = i + 1
  END WHILE
  LET kw = sb.toString()
  IF kw IS NULL OR NOT kw.equalsIgnoreCase("PACKAGE") THEN
    RETURN "", FALSE
  END IF
  --skip whitespace/comments between PACKAGE and the namespace, then
  --match the dotted identifier
  LET i = skipTrivia(chars, i)
  LET ns = matchNamespace(chars, i)
  IF ns.getLength() == 0 THEN
    RETURN "", FALSE
  END IF
  RETURN ns, TRUE
END FUNCTION

#+converts a dotted namespace to its FGLLDPATH-relative directory path,
#+e.g. "com.fourjs.db" -> "com/fourjs/db"
FUNCTION namespacePath(ns STRING) RETURNS STRING
  RETURN fglpkgutils.replace(ns, ".", "/")
END FUNCTION

#+advances past whitespace and comments starting at index i of the
#+decoded character array, returning the index of the next meaningful
#+(code) character. Handles the three BDL comment forms: `#` and `--`
#+line comments and `{ … }` block comments (an unterminated block
#+comment consumes everything to EOF, like the Go original).
PRIVATE FUNCTION skipTrivia(chars fglpkgutils.TStringArr, i INT)
    RETURNS INT
  DEFINE c STRING
  VAR n = chars.getLength()
  WHILE i <= n
    LET c = chars[i]
    CASE
      WHEN isSpaceChar(c)
        LET i = i + 1
      WHEN c == "#"
        WHILE i <= n AND chars[i] != "\n"
          LET i = i + 1
        END WHILE
      WHEN c == "-" AND i + 1 <= n AND chars[i + 1] == "-"
        WHILE i <= n AND chars[i] != "\n"
          LET i = i + 1
        END WHILE
      WHEN c == "{"
        LET i = i + 1
        WHILE i <= n AND chars[i] != "}"
          LET i = i + 1
        END WHILE
        IF i <= n THEN
          LET i = i + 1 --consume the closing '}'
        END IF
      OTHERWISE
        RETURN i
    END CASE
  END WHILE
  RETURN i
END FUNCTION

#+matches the dotted-identifier namespace grammar anchored at index i —
#+`[A-Za-z_][A-Za-z0-9_]*` segments separated by dots — returning the
#+longest valid prefix like Go's nsPattern.FindString: a '.' not
#+followed by a segment-start character is not consumed, so
#+"com.acme." and "com.acme.4gl" both yield "com.acme".
#+Returns "" (NULL) when nothing matches.
PRIVATE FUNCTION matchNamespace(chars fglpkgutils.TStringArr, i INT)
    RETURNS STRING
  VAR n = chars.getLength()
  IF i > n OR NOT isIdentStart(chars[i]) THEN
    RETURN ""
  END IF
  VAR sb = base.StringBuffer.create()
  WHILE TRUE
    --chars[i] is the segment's already validated start character
    CALL sb.append(chars[i])
    LET i = i + 1
    WHILE i <= n AND isIdentChar(chars[i])
      CALL sb.append(chars[i])
      LET i = i + 1
    END WHILE
    IF i < n AND chars[i] == "." AND isIdentStart(chars[i + 1]) THEN
      CALL sb.append(".")
      LET i = i + 1
    ELSE
      EXIT WHILE
    END IF
  END WHILE
  RETURN sb.toString()
END FUNCTION

#+reports whether c is whitespace: space, tab, CR, LF, FF, VT — the
#+same set as the Go original. ORD() based: string range comparisons
#+would use locale collation, not code points (and ORD of a decoded
#+character is its Unicode code point under CHAR semantics, the mode
#+the fglpkg launcher forces — see g/BENCHMARKS.md)
PRIVATE FUNCTION isSpaceChar(c STRING) RETURNS BOOLEAN
  DEFINE o INT
  LET o = ORD(c)
  RETURN o == 32 OR o == 9 OR o == 13 OR o == 10 OR o == 12 OR o == 11
END FUNCTION

#+reports whether c may appear within a BDL identifier ([A-Za-z0-9_],
#+ASCII only, like the Go original's byte test)
PRIVATE FUNCTION isIdentChar(c STRING) RETURNS BOOLEAN
  DEFINE o INT
  LET o = ORD(c)
  RETURN o == 95 --underscore
      OR (o >= 97 AND o <= 122) --a-z
      OR (o >= 65 AND o <= 90) --A-Z
      OR (o >= 48 AND o <= 57) --0-9
END FUNCTION

#+reports whether c may start an identifier / namespace segment
#+([A-Za-z_] — no digits, mirroring the nsPattern segment grammar)
PRIVATE FUNCTION isIdentStart(c STRING) RETURNS BOOLEAN
  DEFINE o INT
  LET o = ORD(c)
  RETURN o == 95 OR (o >= 97 AND o <= 122) OR (o >= 65 AND o <= 90)
END FUNCTION
