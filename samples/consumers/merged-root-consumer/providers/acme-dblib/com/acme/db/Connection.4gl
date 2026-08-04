#+ acme-dblib — PACKAGE com.acme.db, module Connection.
#+ The fglpkg package NAME (acme-dblib) differs from the namespace on
#+ purpose: pre-GIS-346, `fglpkg env` exposed this package only through
#+ .fglpkg/packages/acme-dblib/, a topdir whose name has nothing to do
#+ with com/acme/db -- the GIS-358 mis-resolution. The merged root fixes
#+ that by hard-linking this module to merged/com/acme/db/Connection.42m.
PACKAGE com.acme.db

PUBLIC FUNCTION connect()
  DISPLAY "com.acme.db.Connection.connect(): resolved via the merged root"
  DISPLAY "  (installed store dir is .fglpkg/packages/acme-dblib -- name != namespace, GIS-358)"
END FUNCTION
