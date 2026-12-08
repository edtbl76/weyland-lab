# Golden path Clojure / compojure. Multi-stage: lein uberjar -> JRE run. buildkit -> registry.weyland.lab/golden-clojure-compojure.
FROM clojure:temurin-21-lein-2.13.1-bookworm@sha256:a48e3d1c74c1a095871e8ad8c8add021d76122ce413c1da40ca1b81adc3bb7fc AS build
WORKDIR /app
COPY project.clj ./
RUN lein deps
COPY src src
RUN lein uberjar
# Fail the build if an integration client (the :provided profile) went into the uberjar: they never ship in the image.
RUN if [ -n "$(jar tf target/golden-compojure-standalone.jar | grep -E '^(org/postgresql/|io/lettuce/|org/apache/kafka/|software/amazon/awssdk/services/s3/)')" ]; then \
      echo "integration client packaged into the uberjar (they are :provided)" >&2; exit 1; fi
# The v2 smoke (shared, JDK-only) compiled on its own, so the JRE image can run it beside the app (.smoke).
RUN javac -d smoke src/main/java/lab/weyland/golden/shared/V2Smoke.java
FROM eclipse-temurin:21.0.13_9-jre@sha256:ca73b4d3961703d6d7830a4361f49ef0478f8f28b39defc07bb72f4cc7f834f6
WORKDIR /app
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin appuser
COPY --from=build /app/target/golden-compojure-standalone.jar app.jar
COPY --from=build /app/smoke ./smoke
USER 10001
EXPOSE 8080
CMD ["java", "-jar", "app.jar"]
