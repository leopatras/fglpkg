#+ clash-dblib — declares com.acme.db, the namespace acme-dblib already
#+ owns. Before GIS-346 this installed silently and FGLLDPATH order
#+ decided which package's modules won (the shadowing gap, GIS-346 §3 /
#+ GIS-376). With the merged root, `fglpkg install clash-dblib` aborts
#+ with a hard error naming both packages (GIS-359) -- so this function
#+ can never actually be reached from the demo project.
PACKAGE com.acme.db

PUBLIC FUNCTION hijack()
  DISPLAY "clash-dblib installed?! -- this line must never be printed"
END FUNCTION
