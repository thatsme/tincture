# Mustang, the Factur-X and ZUGFeRD validator (Apache-2.0), in a container of
# its own: a Java runtime and the released command line, both pinned.
#
#     docker compose -f scripts/compose.yaml build mustang
#
# scripts/facturx_check.exs builds and runs it.
FROM eclipse-temurin:21-jre-alpine@sha256:5d7689f47d670aca766b9503a70bccc2d73b4eb9221ae8f714ae958313c4ce70

ADD --chmod=644 \
  --checksum=sha256:731ec37f62048202ca28b0d05c4e66ec96363acd547ae0c39fec1d979a83bb70 \
  https://github.com/ZUGFeRD/mustangproject/releases/download/core-2.27.0/Mustang-CLI-2.27.0.jar \
  /mustang.jar

RUN adduser -D mustang && mkdir /work && chown mustang /work
USER mustang
WORKDIR /work

ENTRYPOINT ["java", "-Xmx1G", "-jar", "/mustang.jar", "--action", "validate", "--fail-on-warnings", "--source"]
