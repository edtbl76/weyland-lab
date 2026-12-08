# Golden path Java / Micronaut. Multi-stage: maven build -> JRE run (JVM mode). buildkit -> registry.weyland.lab/golden-java-micronaut.
FROM maven:3.9.16-eclipse-temurin-21@sha256:99e61abcff91a9b1333463bd8451fb18495d6eba9250ac66a338b518f8278320 AS build
WORKDIR /app
COPY pom.xml openapi.properties ./
RUN mvn -B -q dependency:go-offline 2>/dev/null || true
COPY src ./src
RUN mvn -B -q -DskipTests package && cp target/golden-java-micronaut-*.jar app.jar
# Fail the build if an integration client (a provided dependency) was shaded into the jar: they never ship in the image.
RUN if [ -n "$(jar tf app.jar | grep -E '^(org/postgresql/|io/lettuce/|org/apache/kafka/|software/amazon/awssdk/services/s3/)')" ]; then \
      echo "integration client shaded into app.jar (they are provided scope)" >&2; exit 1; fi
# The v2 smoke (shared, JDK-only) compiled on its own, so the JRE image can run it beside the app (.smoke).
RUN javac -d smoke src/main/java/lab/weyland/golden/shared/V2Smoke.java
FROM eclipse-temurin:21.0.13_9-jre@sha256:ca73b4d3961703d6d7830a4361f49ef0478f8f28b39defc07bb72f4cc7f834f6
WORKDIR /app
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin appuser
COPY --from=build /app/app.jar ./
COPY --from=build /app/smoke ./smoke
USER 10001
EXPOSE 8080
CMD ["java", "-jar", "app.jar"]
