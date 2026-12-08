# Golden path Scala / http4s. Multi-stage: sbt stage -> JRE run. buildkit -> registry.weyland.lab/golden-scala-http4s.
FROM sbtscala/scala-sbt:eclipse-temurin-21.0.12_8_1.13.0_3.8.4@sha256:eafe9c4c5934377cdf98e4ac6fe4f4b5d7e7dea6377fc9bc423a66c20adbdca0 AS build
WORKDIR /app
COPY . .
RUN sbt -batch stage
# Fail the build if an integration client (Provided) was staged: they never ship in the image.
RUN if ls target/universal/stage/lib | grep -E '^(org\.postgresql\.postgresql|io\.lettuce\.lettuce-core|org\.apache\.kafka\.kafka-clients|software\.amazon\.awssdk\.s3)-[0-9]'; then \
      echo "integration client staged into lib/ (they are Provided)" >&2; exit 1; fi
# The v2 smoke (shared, JDK-only) compiled on its own, so the JRE image can run it beside the app (.smoke).
RUN javac -d smoke src/main/java/lab/weyland/golden/shared/V2Smoke.java
FROM eclipse-temurin:21.0.13_9-jre@sha256:ca73b4d3961703d6d7830a4361f49ef0478f8f28b39defc07bb72f4cc7f834f6
WORKDIR /app
# bash: the native-packager launcher is a bash script
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin appuser \
 && apt-get update && apt-get install -y --no-install-recommends bash && rm -rf /var/lib/apt/lists/*
COPY --from=build /app/target/universal/stage /app
COPY --from=build /app/smoke /app/smoke
RUN chmod +x /app/bin/*
USER 10001
EXPOSE 8080
CMD ["/app/bin/golden-scala-http4s"]
