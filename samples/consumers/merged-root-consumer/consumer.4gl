#+ sample-merged-root-consumer — demonstrates the GIS-346 materialized
#+ merged root. The two namespaced imports below resolve through the ONE
#+ .fglpkg/merged FGLLDPATH entry (not through per-package store dirs);
#+ the flat legacy import still resolves through its package's retained
#+ store dir. Run `make where` to watch fglcomp resolve each of them.
IMPORT FGL com.acme.db.Connection
IMPORT FGL com.acme.util.Strings
IMPORT FGL Report

MAIN
  DISPLAY "== merged-root consumer (GIS-346) =="
  CALL Connection.connect()
  DISPLAY Strings.tag("two namespaces, one merged FGLLDPATH entry")
  CALL Report.summary()
END MAIN
