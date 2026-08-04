#+ acme-strutils — PACKAGE com.acme.util, module Strings. Together with
#+ acme-dblib this shows two independently installed packages assembling
#+ into ONE merged tree (merged/com/acme/{db,util}/...), served by a
#+ single FGLLDPATH entry instead of one entry per package.
PACKAGE com.acme.util

PUBLIC FUNCTION tag(msg STRING) RETURNS STRING
  RETURN "com.acme.util.Strings.tag(): " || msg
END FUNCTION
