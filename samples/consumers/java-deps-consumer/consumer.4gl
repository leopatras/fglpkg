#+ consumer project java-deps-consumer -- demonstrates fglpkg's existing
#+ Java dependency support: jackson-core + jackson-databind (sharing
#+ groupId com.fasterxml.jackson.core, installing under a shared
#+ com/fasterxml/jackson/core root in .fglpkg/jars/) and guava (an
#+ entirely unrelated groupId, com.google.guava). Mirrors the Maven
#+ mvn-sample/mvn-sample2 demos discussed for GIS-384: same dependency
#+ set, same "write JSON, parse it back, then build an unrelated
#+ immutable list" shape.
IMPORT JAVA com.fasterxml.jackson.core.JsonFactory
IMPORT JAVA com.fasterxml.jackson.core.JsonGenerator
IMPORT JAVA com.fasterxml.jackson.databind.ObjectMapper
IMPORT JAVA com.fasterxml.jackson.databind.JsonNode
IMPORT JAVA java.io.StringWriter
IMPORT JAVA com.google.common.collect.ImmutableList
IMPORT JAVA com.google.common.base.Joiner
IMPORT os

MAIN
  DEFINE factory JsonFactory
  DEFINE writer StringWriter
  DEFINE generator JsonGenerator
  DEFINE json STRING
  DEFINE mapper ObjectMapper
  DEFINE parsed JsonNode
  DEFINE items ImmutableList
  DEFINE joined STRING
  DISPLAY "pwd:",os.Path.pwd()
  --switch to a tmpDir to check if CLASSPATH is a stable reference
  --even if we are not relative to the source/run dir
  VAR tmpDir=os.Path.makeTempName()
  IF NOT os.Path.mkdir(tmpDir) THEN
    DISPLAY "can't mkdir:",tmpDir
    EXIT PROGRAM 1
  END IF
  IF NOT os.Path.chDir(tmpDir) THEN
    DISPLAY "can't chdir to:",tmpDir
    EXIT PROGRAM 1
  END IF
  DISPLAY "pwd2:",os.Path.pwd()

  -- jackson-core: build JSON by hand with a low-level streaming generator
  LET factory = JsonFactory.create()
  LET writer = StringWriter.create()
  LET generator = factory.createGenerator(writer)
  CALL generator.writeStartObject()
  CALL generator.writeStringField("company", "fourjs")
  CALL generator.writeStringField("product", "Genero")
  CALL generator.writeNumberField("year", 2026)
  CALL generator.writeEndObject()
  CALL generator.close()
  LET json = writer.toString()
  DISPLAY "Written by jackson-core:    ", json

  -- jackson-databind: parse that same JSON back via the tree model
  LET mapper = ObjectMapper.create()
  LET parsed = mapper.readTree(json)
  DISPLAY SFMT("Parsed by jackson-databind: company=%1 product=%2 year=%3",
      parsed.get("company").asText(), parsed.get("product").asText(),
      parsed.get("year").asInt())

  -- guava: immutable list + joiner, from an entirely unrelated groupId
  LET items = ImmutableList.of("fourjs", "genero", "jackson", "guava")
  LET joined = Joiner.on(", ").join(items)
  DISPLAY "Built by guava:             ", joined
END MAIN
