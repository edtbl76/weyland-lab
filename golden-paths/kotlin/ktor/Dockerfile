# Golden path Kotlin / Ktor. Multi-stage: gradle shadowJar -> JRE run. buildkit -> registry.weyland.lab/golden-kotlin-ktor.
FROM gradle:8.10-jdk21 AS build
WORKDIR /home/gradle/src
COPY --chown=gradle:gradle . .
RUN gradle shadowJar --no-daemon -q
# Fail the build if an integration client (compile-only) was shaded into the jar: they never ship in the image.
RUN if [ -n "$(jar tf build/libs/*-all.jar | grep -E '^(org/postgresql/|io/lettuce/|org/apache/kafka/|software/amazon/awssdk/services/s3/)')" ]; then \
      echo "integration client shaded into the jar (they are compileOnly)" >&2; exit 1; fi
# The v2 smoke (shared, JDK-only) compiled on its own, so the JRE image can run it beside the app (.smoke).
RUN javac -d smoke src/main/java/lab/weyland/golden/shared/V2Smoke.java
FROM eclipse-temurin:21-jre
WORKDIR /app
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin appuser
COPY --from=build /home/gradle/src/build/libs/*-all.jar app.jar
COPY --from=build /home/gradle/src/smoke ./smoke
USER 10001
EXPOSE 8080
CMD ["java", "-jar", "app.jar"]
