# sample-java-deps-consumer — demonstrates fglpkg's Java dependency
# support: jackson-core + jackson-databind (+ its own jackson-annotations
# dependency, declared explicitly since fglpkg does no transitive Java
# resolution) sharing groupId com.fasterxml.jackson.core, and guava on
# an unrelated groupId com.google.guava. Mirrors the Maven
# copy-dependencies/build-classpath samples discussed for GIS-384.
#
# Requires a working Java Interface setup (JAVA_HOME set, JNI-enabled
# JRE/JDK) -- see the Genero "How to set up Java" doc.
#
#   make install   fglpkg install (fetch the 4 declared JARs)
#   make run       eval "$(fglpkg env)" then compile + run consumer.4gl
#   make clean     removes the compiled .42m AND everything fglpkg
#                  install wrote (.fglpkg/, fglpkg.lock)

#FGLPKG ?= fglpkg
FGLPKG ?= $(CURDIR)/../../../bin/fglpkg-go

.PHONY: install run clean

install:
	$(FGLPKG) install

run: install
	eval "$$($(FGLPKG) env)" && fglcomp -M consumer.4gl && cd /tmp && fglrun $(CURDIR)/consumer.42m
echo: 
	echo "env:$$($(FGLPKG) env)"

clean:
	rm -f consumer.42m
	rm -rf .fglpkg
	rm -f fglpkg.lock
