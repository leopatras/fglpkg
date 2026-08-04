#+ tests for shell.4gl — port of internal/env/shell_test.go
OPTIONS SHORT CIRCUIT
IMPORT FGL testutils
IMPORT FGL fglpkg.fglpkgutils
IMPORT FGL fglpkg.shell
&include "testassert.inc"

MAIN
  CALL testParseShell()
  CALL testDefaultShellAndValues()
  CALL testCommentPrefix()
  CALL testNeedsQuote()
  CALL testQuoteFunctions()
  CALL testLegacyFormatsUnchanged()
  CALL testPrependLine()
  CALL testPrependLineEmbedsValueOnce()
  CALL testShellLimitWarnings()
  TSUMMARY()
END MAIN

#+resolves every alias case-insensitively, trims, rejects the rest
FUNCTION testParseShell()
  DEFINE sh STRING
  DEFINE ok BOOLEAN
  CALL shell.parseShell("sh") RETURNING sh, ok
  TEQ(sh, "sh")
  TOK(ok)
  CALL shell.parseShell("bash") RETURNING sh, ok
  TEQ(sh, "sh")
  TOK(ok)
  CALL shell.parseShell("zsh") RETURNING sh, ok
  TEQ(sh, "sh")
  TOK(ok)
  CALL shell.parseShell("powershell") RETURNING sh, ok
  TEQ(sh, "powershell")
  TOK(ok)
  CALL shell.parseShell("pwsh") RETURNING sh, ok
  TEQ(sh, "powershell")
  TOK(ok)
  CALL shell.parseShell("cmd") RETURNING sh, ok
  TEQ(sh, "cmd")
  TOK(ok)
  CALL shell.parseShell("CMD") RETURNING sh, ok
  TEQ(sh, "cmd")
  TOK(ok)
  CALL shell.parseShell("PowerShell") RETURNING sh, ok
  TEQ(sh, "powershell")
  TOK(ok)
  CALL shell.parseShell("  sh  ") RETURNING sh, ok
  TEQ(sh, "sh")
  TOK(ok)
  CALL shell.parseShell("tcsh") RETURNING sh, ok
  TEQ(sh, NULL)
  TOK(NOT ok)
  --completion supports fish; the emitter does not
  CALL shell.parseShell("fish") RETURNING sh, ok
  TEQ(sh, NULL)
  TOK(NOT ok)
  CALL shell.parseShell("") RETURNING sh, ok
  TEQ(sh, NULL)
  TOK(NOT ok)
END FUNCTION

FUNCTION testDefaultShellAndValues()
  DEFINE want STRING
  LET want = IIF(fglpkgutils.isWin(), "cmd", "sh")
  TEQ(shell.defaultShell(), want)
  TEQ(shell.shellValues(), "sh (aliases bash, zsh), powershell (alias pwsh), cmd")
END FUNCTION

FUNCTION testCommentPrefix()
  TEQ(shell.commentPrefix("sh"), "# ")
  TEQ(shell.commentPrefix("powershell"), "# ")
  TEQ(shell.commentPrefix("cmd"), "REM ")
END FUNCTION

#+the allowlist scan: quote only when needed, allowlist never denylist
FUNCTION testNeedsQuote()
  --sh: inert values
  TOK(NOT shell.needsQuote("sh", "/opt/pkg/merged"))
  TOK(NOT shell.needsQuote("sh", "/a:/b"))
  TOK(NOT shell.needsQuote("sh", ""))
  TOK(NOT shell.needsQuote("sh", "/opt/café")) --printable non-ASCII is inert
  TOK(NOT shell.needsQuote("sh", "0123456789ABCXYZabcxyz/._-:+,=@"))
  --sh: quoting engages
  TOK(shell.needsQuote("sh", "C:\\a")) --backslash is sh's escape
  TOK(shell.needsQuote("sh", "/a;/b")) --semicolon is sh's command separator
  TOK(shell.needsQuote("sh", "/opt/a b"))
  TOK(shell.needsQuote("sh", "/opt/a\tb"))
  TOK(shell.needsQuote("sh", "/opt/a\nb"))
  TOK(shell.needsQuote("sh", "/opt/it's"))
  TOK(shell.needsQuote("sh", "/opt/a%b")) --inert to sh, but not allowlisted
  TOK(shell.needsQuote("sh", "/opt/a&b"))
  TOK(shell.needsQuote("sh", "/opt/a*b?c!d"))
  TOK(shell.needsQuote("sh", "/opt/a`b"))
  TOK(shell.needsQuote("sh", "/opt/a\"b"))
  TOK(shell.needsQuote("sh", "/opt/a$b"))
  TOK(shell.needsQuote("sh", "/opt/a~b"))
  --sh: non-ASCII control/space code points are quoted (literal UTF-8
  --characters; BDL has no unicode escapes — U+2028/U+0085 are covered
  --by the classifier's range checks, not embeddable in source safely)
  TOK(shell.needsQuote("sh", "/opt/a b")) --U+00A0  
  TOK(shell.needsQuote("sh", "/opt/a　b")) --U+3000 IDEOGRAPHIC SPACE
  --cmd: the extra inert set \;~$#'[]{}
  TOK(NOT shell.needsQuote("cmd", "C:\\a\\b"))
  TOK(NOT shell.needsQuote("cmd", "C:\\a;C:\\b"))
  TOK(NOT shell.needsQuote("cmd", "C:\\PROGRA~1"))
  TOK(NOT shell.needsQuote("cmd", ""))
  TOK(NOT shell.needsQuote("cmd", "C:\\it's"))
  TOK(NOT shell.needsQuote("cmd", "C:\\a$#'[]{}b"))
  TOK(NOT shell.needsQuote("cmd", "C:\\café\\日本"))
  TOK(shell.needsQuote("cmd", "C:\\a b"))
  TOK(shell.needsQuote("cmd", "C:\\a&b"))
  TOK(shell.needsQuote("cmd", "C:\\a%b"))
  TOK(shell.needsQuote("cmd", "C:\\a\"b"))
  TOK(shell.needsQuote("cmd", "C:\\a!b"))
  --powershell: always quoted — no shipped unquoted form to preserve
  TOK(shell.needsQuote("powershell", "/opt/pkg"))
  TOK(shell.needsQuote("powershell", ""))
END FUNCTION

FUNCTION testQuoteFunctions()
  TEQ(shell.quotePOSIX("/opt/it's"), "'/opt/it'\\''s'")
  TEQ(shell.quotePOSIX(""), "''")
  TEQ(shell.quotePOSIX("/opt/plain"), "'/opt/plain'")
  TEQ(shell.quotePowerShell("C:\\it's"), "'C:\\it''s'")
  TEQ(shell.quotePowerShell(""), "''")
END FUNCTION

#+the tripwire for the compatibility promise: for a value made only of
#+inert characters, the emitted bytes are exactly what fglpkg emitted
#+before --shell and quoting existed
FUNCTION testLegacyFormatsUnchanged()
  DEFINE got STRING
  LET got = shell.prependLine("sh", "FGLLDPATH", "/opt/pkg/merged", ":")
  TEQ(got, "export FGLLDPATH=/opt/pkg/merged\"${FGLLDPATH:+:$FGLLDPATH}\"")
  LET got = shell.prependLine("sh", "FGLRESOURCEPATH", "/a/forms:/b/forms", ":")
  TEQ(got, "export FGLRESOURCEPATH=/a/forms:/b/forms\"${FGLRESOURCEPATH:+:$FGLRESOURCEPATH}\"")
  --the alwaysLD case: `fglpkg env` emits FGLLDPATH even when empty;
  --needsQuote("") is false, so the empty string falls on the unquoted branch
  LET got = shell.prependLine("sh", "FGLLDPATH", "", ":")
  TEQ(got, "export FGLLDPATH=\"${FGLLDPATH:+:$FGLLDPATH}\"")
  LET got = shell.prependLine("cmd", "FGLLDPATH", "C:\\Users\\you\\.fglpkg\\merged", ";")
  TEQ(got, "SET FGLLDPATH=C:\\Users\\you\\.fglpkg\\merged;%FGLLDPATH%")
  LET got = shell.prependLine("cmd", "CLASSPATH", "C:\\a\\poi.jar;C:\\b\\log4j.jar", ";")
  TEQ(got, "SET CLASSPATH=C:\\a\\poi.jar;C:\\b\\log4j.jar;%CLASSPATH%")
  LET got = shell.prependLine("cmd", "FGLLDPATH", "", ";")
  TEQ(got, "SET FGLLDPATH=;%FGLLDPATH%")
END FUNCTION

#+the exact statement shapes for all three shells (quoting engaged)
FUNCTION testPrependLine()
  DEFINE got STRING
  --sh: Git Bash on Windows — POSIX syntax with a ";" separator; proves
  --the separator is threaded, and that "\" and ";" are not inert for sh
  LET got = shell.prependLine("sh", "FGLIMAGEPATH", "C:\\a\\b;C:\\c\\d", ";")
  TEQ(got, "export FGLIMAGEPATH='C:\\a\\b;C:\\c\\d'\"${FGLIMAGEPATH:+;$FGLIMAGEPATH}\"")
  LET got = shell.prependLine("sh", "FGLIMAGEPATH", "/Users/jane doe/p/.fglpkg", ":")
  TEQ(got, "export FGLIMAGEPATH='/Users/jane doe/p/.fglpkg'\"${FGLIMAGEPATH:+:$FGLIMAGEPATH}\"")
  LET got = shell.prependLine("sh", "FGLIMAGEPATH", "/opt/a ", ":")
  TEQ(got, "export FGLIMAGEPATH='/opt/a '\"${FGLIMAGEPATH:+:$FGLIMAGEPATH}\"")
  --the '\'' splice: close the quoted run, escape one quote, reopen
  LET got = shell.prependLine("sh", "FGLIMAGEPATH", "/opt/it's", ":")
  TEQ(got, "export FGLIMAGEPATH='/opt/it'\\''s'\"${FGLIMAGEPATH:+:$FGLIMAGEPATH}\"")
  LET got = shell.prependLine("sh", "FGLIMAGEPATH", "/opt/a\"b", ":")
  TEQ(got, "export FGLIMAGEPATH='/opt/a\"b'\"${FGLIMAGEPATH:+:$FGLIMAGEPATH}\"")
  LET got = shell.prependLine("sh", "FGLIMAGEPATH", "/opt/$HOME", ":")
  TEQ(got, "export FGLIMAGEPATH='/opt/$HOME'\"${FGLIMAGEPATH:+:$FGLIMAGEPATH}\"")
  LET got = shell.prependLine("sh", "FGLIMAGEPATH", "/opt/café/日本", ":")
  TEQ(got, "export FGLIMAGEPATH=/opt/café/日本\"${FGLIMAGEPATH:+:$FGLIMAGEPATH}\"")
  LET got = shell.prependLine("sh", "FGLIMAGEPATH", "/opt/a b", ":")
  TEQ(got, "export FGLIMAGEPATH='/opt/a b'\"${FGLIMAGEPATH:+:$FGLIMAGEPATH}\"")
  --powershell
  LET got = shell.prependLine("powershell", "FGLIMAGEPATH", "C:\\a\\b", ";")
  TEQ(got, "$env:FGLIMAGEPATH = 'C:\\a\\b' + $(if ($env:FGLIMAGEPATH) { ';' + $env:FGLIMAGEPATH })")
  LET got = shell.prependLine("powershell", "FGLIMAGEPATH", "C:\\it's", ";")
  TEQ(got, "$env:FGLIMAGEPATH = 'C:\\it''s' + $(if ($env:FGLIMAGEPATH) { ';' + $env:FGLIMAGEPATH })")
  LET got = shell.prependLine("powershell", "FGLIMAGEPATH", "C:\\a$x`t%PATH%\"b", ";")
  TEQ(got, "$env:FGLIMAGEPATH = 'C:\\a$x`t%PATH%\"b' + $(if ($env:FGLIMAGEPATH) { ';' + $env:FGLIMAGEPATH })")
  LET got = shell.prependLine("powershell", "FGLIMAGEPATH", "", ";")
  TEQ(got, "$env:FGLIMAGEPATH = '' + $(if ($env:FGLIMAGEPATH) { ';' + $env:FGLIMAGEPATH })")
  LET got = shell.prependLine("powershell", "FGLIMAGEPATH", "/opt/a", ":")
  TEQ(got, "$env:FGLIMAGEPATH = '/opt/a' + $(if ($env:FGLIMAGEPATH) { ':' + $env:FGLIMAGEPATH })")
  --cmd
  LET got = shell.prependLine("cmd", "FGLIMAGEPATH", "C:\\Users\\Jane Doe\\p", ";")
  TEQ(got, "SET \"FGLIMAGEPATH=C:\\Users\\Jane Doe\\p;%FGLIMAGEPATH%\"")
  LET got = shell.prependLine("cmd", "FGLIMAGEPATH", "C:\\a&b(c)^d<e>f|g", ";")
  TEQ(got, "SET \"FGLIMAGEPATH=C:\\a&b(c)^d<e>f|g;%FGLIMAGEPATH%\"")
  LET got = shell.prependLine("cmd", "FGLIMAGEPATH", "C:\\a ", ";")
  TEQ(got, "SET \"FGLIMAGEPATH=C:\\a ;%FGLIMAGEPATH%\"")
  LET got = shell.prependLine("cmd", "FGLIMAGEPATH", "C:\\a!b", ";")
  TEQ(got, "SET \"FGLIMAGEPATH=C:\\a!b;%FGLIMAGEPATH%\"")
  --emitted anyway, with a warning from shellLimitWarnings
  LET got = shell.prependLine("cmd", "FGLIMAGEPATH", "C:\\a%X%b", ";")
  TEQ(got, "SET \"FGLIMAGEPATH=C:\\a%X%b;%FGLIMAGEPATH%\"")
  LET got = shell.prependLine("cmd", "FGLIMAGEPATH", "C:\\café\\日本", ";")
  TEQ(got, "SET FGLIMAGEPATH=C:\\café\\日本;%FGLIMAGEPATH%")
  LET got = shell.prependLine("cmd", "FGLIMAGEPATH", "C:\\PROGRA~1\\fglpkg", ";")
  TEQ(got, "SET FGLIMAGEPATH=C:\\PROGRA~1\\fglpkg;%FGLIMAGEPATH%")
END FUNCTION

#+the value appears exactly once, on exactly one line, in every shell
FUNCTION testPrependLineEmbedsValueOnce()
  DEFINE shells fglpkgutils.TStringArr
  DEFINE i, first INT
  CONSTANT sentinel = "FGLPKGSENTINEL"
  LET shells[1] = "sh"
  LET shells[2] = "powershell"
  LET shells[3] = "cmd"
  FOR i = 1 TO shells.getLength()
    VAR line = shell.prependLine(shells[i], "FGLLDPATH", sentinel, ";")
    LET first = line.getIndexOf(sentinel, 1)
    TOK(first > 0)
    TEQ(line.getIndexOf(sentinel, first + 1), 0)
    TOK(NOT fglpkgutils.contains(line, "\n"))
    TOK(NOT fglpkgutils.contains(line, "\r"))
  END FOR
END FUNCTION

#+the exact warning texts for what a shell cannot carry
FUNCTION testShellLimitWarnings()
  DEFINE w fglpkgutils.TStringArr
  LET w = shell.shellLimitWarnings("sh", "FGLIMAGEPATH", "/opt/a b")
  TEQ(w.getLength(), 0)
  LET w = shell.shellLimitWarnings("sh", "FGLIMAGEPATH", "/opt/it's")
  TEQ(w.getLength(), 0)
  LET w = shell.shellLimitWarnings("powershell", "FGLIMAGEPATH", "C:\\it's")
  TEQ(w.getLength(), 0)
  LET w = shell.shellLimitWarnings("cmd", "FGLIMAGEPATH", "C:\\a b")
  TEQ(w.getLength(), 0)
  --a line break warns for every shell
  LET w = shell.shellLimitWarnings("sh", "FGLIMAGEPATH", "/opt/a\nb")
  TEQ(w.getLength(), 1)
  TEQ(w[1], "FGLIMAGEPATH: a path contains a line break, so the emitted statement spans lines and any line-oriented consumer (`| Invoke-Expression`, `FOR /F`) will mis-read it. Rename the directory.")
  LET w = shell.shellLimitWarnings("cmd", "FGLIMAGEPATH", "C:\\a\rb")
  TEQ(w.getLength(), 1)
  TOK(fglpkgutils.contains(w[1], "line break"))
  --'%' and '"' warn for cmd only
  LET w = shell.shellLimitWarnings("cmd", "FGLIMAGEPATH", "C:\\a%X%b")
  TEQ(w.getLength(), 1)
  TEQ(w[1], "FGLIMAGEPATH: a path contains '%', which cmd.exe expands and cannot escape at the prompt, so the variable will be set wrong. Use --shell powershell, or rename the directory.")
  LET w = shell.shellLimitWarnings("cmd", "FGLIMAGEPATH", "C:\\a\"b")
  TEQ(w.getLength(), 1)
  TEQ(w[1], "FGLIMAGEPATH: a path contains '\"', which SET \"VAR=...\" cannot carry, so the variable will be set wrong. Use --shell powershell, or rename the directory.")
  LET w = shell.shellLimitWarnings("cmd", "FGLIMAGEPATH", "C:\\a%X%\"b")
  TEQ(w.getLength(), 2)
  TOK(fglpkgutils.contains(w[1], "'%'"))
  TOK(fglpkgutils.contains(w[2], "'\"'"))
  LET w = shell.shellLimitWarnings("powershell", "FGLIMAGEPATH", "C:\\a%X%b")
  TEQ(w.getLength(), 0)
  LET w = shell.shellLimitWarnings("powershell", "FGLIMAGEPATH", "C:\\a\"b")
  TEQ(w.getLength(), 0)
END FUNCTION
