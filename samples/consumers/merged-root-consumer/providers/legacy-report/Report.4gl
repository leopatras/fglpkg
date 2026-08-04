#+ legacy-report — a pre-PACKAGE-era package: one flat module at the
#+ archive root, no PACKAGE statement. Nothing of it can be merged (the
#+ merged root is namespace-addressed), so `fglpkg env` keeps this
#+ package's own store dir on FGLLDPATH -- exactly the pre-GIS-346
#+ behaviour, preserved so legacy packages keep resolving.
PUBLIC FUNCTION summary()
  DISPLAY "Report.summary(): legacy flat module, resolved via its retained store dir"
  DISPLAY "  (.fglpkg/packages/legacy-report stays on FGLLDPATH -- no namespace to merge)"
END FUNCTION
