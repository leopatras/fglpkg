#+ shell syntax selection and value quoting for the `fglpkg env` renderers
#+ port of internal/env/shell.go
#+
#+ Two properties are easy to conflate, and keeping them apart is what
#+ makes this module correct:
#+
#+ - The SHELL is a property of whoever will EXECUTE the emitted line.
#+   Git Bash on Windows wants "sh" even though the platform is Windows;
#+   pwsh on Linux wants "powershell". It is chosen by --shell, with
#+   defaultShell() as the fallback.
#+ - The path SEPARATOR is a property of the Genero runtime that will
#+   PARSE the value: fglrun/fglcomp split FGLLDPATH and FGLPROFILE on
#+   ";" on Windows and ":" elsewhere, whatever shell set them. It stays
#+   platform-derived in env.pathSeparator() and is threaded into the
#+   emitters as an argument.
#+
#+ Two rules govern quoting:
#+ 1. QUOTE ONLY WHEN NEEDED. This output has shipped unquoted since the
#+    first release; a value made only of inert characters is emitted
#+    byte-for-byte as it always was.
#+ 2. ALLOWLIST, NEVER DENYLIST. A denylist is wrong by default for every
#+    character nobody thought of; an allowlist is at worst over-cautious,
#+    and over-cautious means correctly quoted.
#+
#+ Shells are identified by plain STRING values ("sh"/"powershell"/"cmd",
#+ the SHELL_* constants) — the 4GL stand-in for Go's Shell string type.
OPTIONS SHORT CIRCUIT
PACKAGE fglpkg
IMPORT FGL fglpkg.fglpkgutils

PUBLIC CONSTANT SHELL_SH = "sh" --POSIX: sh, bash, zsh, dash, Git Bash
PUBLIC CONSTANT SHELL_POWERSHELL = "powershell" --Windows PowerShell 5.1 / pwsh 7+
PUBLIC CONSTANT SHELL_CMD = "cmd" --cmd.exe and .bat files

#+the ASCII characters no shell we emit for treats specially inside an
#+assignment value; everything absent from the allowlist gets quoted
PRIVATE CONSTANT C_INERT_EVERYWHERE =
    "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz/._-:+,=@"

#+characters cmd.exe leaves alone inside a SET value but a POSIX shell
#+does not: \ (Windows path separator, sh's escape), ; (Windows PATH
#+separator — in EVERY multi-entry value — and sh's command separator),
#+~ (8.3 short names; bash tilde expansion), $ # ' [ ] { } (ordinary
#+text to cmd, special or awkward to a POSIX shell)
PRIVATE CONSTANT C_INERT_IN_CMD = "\\;~$#'[]{}"

#+the accepted --shell values for CLI error messages and help text;
#+kept beside parseShell so the message cannot drift from the set
#+actually accepted
FUNCTION shellValues() RETURNS STRING
  RETURN "sh (aliases bash, zsh), powershell (alias pwsh), cmd"
END FUNCTION

#+resolves a --shell value, case-insensitively, over the alias map
#+(users type the shell they are sitting in, not the family it belongs
#+to). Reports FALSE rather than an error so the caller can name the
#+flag in the message.
FUNCTION parseShell(s STRING) RETURNS(STRING, BOOLEAN)
  DEFINE t STRING
  LET t = s.trimWhiteSpace()
  LET t = t.toLowerCase()
  CASE t
    WHEN "sh"
      RETURN SHELL_SH, TRUE
    WHEN "bash"
      RETURN SHELL_SH, TRUE
    WHEN "zsh"
      RETURN SHELL_SH, TRUE
    WHEN "powershell"
      RETURN SHELL_POWERSHELL, TRUE
    WHEN "pwsh"
      RETURN SHELL_POWERSHELL, TRUE
    WHEN "cmd"
      RETURN SHELL_CMD, TRUE
  END CASE
  RETURN NULL, FALSE
END FUNCTION

#+the shell assumed when --shell is absent: cmd on Windows, sh
#+everywhere else — platform-derived on purpose, so --shell is purely
#+additive and changes nothing for anyone who does not pass it
FUNCTION defaultShell() RETURNS STRING
  RETURN IIF(fglpkgutils.isWin(), SHELL_CMD, SHELL_SH)
END FUNCTION

#+the target shell's line-comment marker (cmd's REM is a command rather
#+than a marker, but it is inert for the hint text we emit)
FUNCTION commentPrefix(sh STRING) RETURNS STRING
  RETURN IIF(sh == SHELL_CMD, "REM ", "# ")
END FUNCTION

#+reports whether value must be quoted to survive sh. PowerShell output
#+is always quoted (no shipped unquoted form to stay byte-compatible
#+with); otherwise an allowlist scan: any ASCII character outside the
#+inert set quotes, a printable non-ASCII character is inert (no shell
#+metacharacter lives outside ASCII, so an i18n path keeps today's
#+bytes), and non-ASCII control or space characters (NBSP, U+2028) are
#+quoted — they are invisible in a diff, and parsing around them varies
#+by shell and locale.
FUNCTION needsQuote(sh STRING, value STRING) RETURNS BOOLEAN
  DEFINE inert STRING
  DEFINE chars fglpkgutils.TStringArr
  DEFINE i, cp INT
  IF sh == SHELL_POWERSHELL THEN
    RETURN TRUE
  END IF
  LET inert = C_INERT_EVERYWHERE
  IF sh == SHELL_CMD THEN
    LET inert = C_INERT_EVERYWHERE || C_INERT_IN_CMD
  END IF
  --explodeChars + ORD(): correct code points under CHAR length
  --semantics (the fglpkg launcher and test Makefile force
  --FGL_LENGTH_SEMANTICS=CHAR), mirroring Go's rune iteration
  LET chars = fglpkgutils.explodeChars(value)
  FOR i = 1 TO chars.getLength()
    LET cp = ORD(chars[i])
    IF cp < 128 THEN
      IF inert.getIndexOf(chars[i], 1) == 0 THEN
        RETURN TRUE
      END IF
    ELSE
      IF isControlOrSpaceCP(cp) THEN
        RETURN TRUE
      END IF
    END IF
  END FOR
  RETURN FALSE
END FUNCTION

#+Go's unicode.IsControl/IsSpace over the non-ASCII code points that can
#+realistically appear in a path: C1 controls (U+0080-U+009F, including
#+NEL U+0085), and the Unicode space characters beyond ASCII — NBSP
#+U+00A0, OGHAM U+1680, the U+2000-U+200A quad/thin spaces, LINE/PARA
#+separators U+2028/U+2029, NNBSP U+202F, MMSP U+205F, IDEOGRAPHIC
#+space U+3000. Called only for cp >= 128 (ASCII goes through the
#+allowlist).
PRIVATE FUNCTION isControlOrSpaceCP(cp INT) RETURNS BOOLEAN
  IF cp <= 159 THEN --0x80..0x9F: C1 control characters
    RETURN TRUE
  END IF
  IF cp == 160 OR cp == 5760 THEN --U+00A0 NBSP, U+1680 OGHAM SPACE MARK
    RETURN TRUE
  END IF
  IF cp >= 8192 AND cp <= 8202 THEN --U+2000..U+200A
    RETURN TRUE
  END IF
  IF cp == 8232 OR cp == 8233 THEN --U+2028, U+2029
    RETURN TRUE
  END IF
  IF cp == 8239 OR cp == 8287 THEN --U+202F, U+205F
    RETURN TRUE
  END IF
  RETURN cp == 12288 --U+3000 IDEOGRAPHIC SPACE
END FUNCTION

#+wraps value in single quotes — the only POSIX quoting that is fully
#+literal (no expansion, no escape processing, no word splitting). A
#+single quote cannot appear inside such a string, so each one is
#+spliced out of the quoted run and back in escaped:
#+  /opt/it's  ->  '/opt/it'\''s'
FUNCTION quotePOSIX(value STRING) RETURNS STRING
  RETURN SFMT("'%1'", fglpkgutils.replace(value, "'", "'\\''"))
END FUNCTION

#+wraps value in a single-quoted (literal) PowerShell string, where $,
#+backtick, %, " and \ are all inert, doubling any embedded single
#+quote — PowerShell's own escape for it:
#+  C:\it's  ->  'C:\it''s'
FUNCTION quotePowerShell(value STRING) RETURNS STRING
  RETURN SFMT("'%1'", fglpkgutils.replace(value, "'", "''"))
END FUNCTION

#+the one statement that prepends value to key's existing value, so user
#+and system entries are never lost:
#+  sh:         export VAR=value"${VAR:+<sep>$VAR}"
#+  powershell: $env:VAR = 'value' + $(if ($env:VAR) { '<sep>' + $env:VAR })
#+  cmd:        SET "VAR=value<sep>%VAR%"   (unquoted when value is inert)
#+sep is the platform path separator — the same string the value was
#+joined with, passed in rather than looked up so the two can never
#+disagree (the shell and the separator are independent, see the module
#+comment).
FUNCTION prependLine(sh STRING, key STRING, value STRING, sep STRING)
    RETURNS STRING
  CASE sh
    WHEN SHELL_POWERSHELL
      --PowerShell has no ${VAR:+...}, so the conditional suffix is an
      --if-EXPRESSION; $env:X is $null when unset and PowerShell deletes
      --a variable assigned "", so `if ($env:X)` is exactly the
      --unset-or-empty semantics of sh's ${X:+...}. PowerShell 2.0+
      --syntax only (5.1 is the floor): no ??, no ternary, no -join.
      RETURN SFMT("$env:%1 = %2 + $(if ($env:%1) { %3 + $env:%1 })",
          key, quotePowerShell(value), quotePowerShell(sep))
    WHEN SHELL_CMD
      --SET "VAR=value;%VAR%" — the quotes are consumed by SET rather
      --than stored, and they neutralise space, & | < > ^ ( ) and a
      --trailing space. Two things quoting cannot fix, both warned about
      --by shellLimitWarnings: a literal '%' and a literal '"'.
      IF needsQuote(SHELL_CMD, value) THEN
        RETURN SFMT("SET \"%1=%2%3%%%1%%\"", key, value, sep)
      END IF
      RETURN SFMT("SET %1=%2%3%%%1%%", key, value, sep)
    OTHERWISE --SHELL_SH
      --${VAR:+...} expands to the separator plus the old value ONLY
      --when VAR is non-empty, so an unset variable gains no leading
      --separator (a leading ":" means "the current directory" to
      --fglrun)
      IF needsQuote(SHELL_SH, value) THEN
        RETURN SFMT("export %1=%2\"${%1:+%3$%1}\"",
            key, quotePOSIX(value), sep)
      END IF
      RETURN SFMT("export %1=%2\"${%1:+%3$%1}\"", key, value, sep)
  END CASE
END FUNCTION

#+reports what the target shell cannot carry, so a mangled environment
#+is at least a loud one. Returned as strings rather than printed — the
#+env renderers feed them to the plan warnings and the CLI prints them
#+to STDERR (never stdout, which is eval'd). It never suppresses the
#+line: the emitted text is still the user's best copy/paste source.
FUNCTION shellLimitWarnings(sh STRING, key STRING, value STRING)
    RETURNS fglpkgutils.TStringArr
  DEFINE out fglpkgutils.TStringArr
  IF fglpkgutils.contains(value, "\r")
      OR fglpkgutils.contains(value, "\n") THEN
    LET out[out.getLength() + 1] = SFMT(
        "%1: a path contains a line break, so the emitted statement spans lines and any line-oriented consumer (`| Invoke-Expression`, `FOR /F`) will mis-read it. Rename the directory.",
        key)
  END IF
  IF sh == SHELL_CMD THEN
    --%% is a .bat-file escape, not a command-prompt one, so there is no
    --single emitted form that is correct in both — say so rather than
    --picking one and being silently wrong in the other
    IF fglpkgutils.contains(value, "%") THEN
      LET out[out.getLength() + 1] = SFMT(
          "%1: a path contains '%%', which cmd.exe expands and cannot escape at the prompt, so the variable will be set wrong. Use --shell powershell, or rename the directory.",
          key)
    END IF
    IF fglpkgutils.contains(value, "\"") THEN
      LET out[out.getLength() + 1] = SFMT(
          "%1: a path contains '\"', which SET \"VAR=...\" cannot carry, so the variable will be set wrong. Use --shell powershell, or rename the directory.",
          key)
    END IF
  END IF
  RETURN out
END FUNCTION
