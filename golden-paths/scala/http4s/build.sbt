ThisBuild / scalaVersion := "3.3.4"

name := "golden-scala-http4s"

val http4sVersion = "0.23.38"   // owner-approved 2026-11-29 (B263)
val circeVersion = "0.14.17"
val otelVersion = "1.68.0"

libraryDependencies ++= Seq(
  "org.http4s" %% "http4s-ember-server" % http4sVersion,
  "org.http4s" %% "http4s-dsl" % http4sVersion,
  // C2: circe decoders for the typed body, through http4s-circe
  "org.http4s" %% "http4s-circe" % http4sVersion,
  "io.circe" %% "circe-generic" % circeVersion,
  "io.circe" %% "circe-parser" % circeVersion,
  "io.prometheus" % "simpleclient" % "0.16.0",
  "io.prometheus" % "simpleclient_common" % "0.16.0",
  // C11: server spans from a small middleware on the OpenTelemetry Java SDK, sent over OTLP/HTTP
  "io.opentelemetry" % "opentelemetry-sdk" % otelVersion,
  "io.opentelemetry" % "opentelemetry-exporter-otlp" % otelVersion,
  "ch.qos.logback" % "logback-classic" % "1.5.6" % Runtime,
  "org.scalameta" %% "munit" % "1.0.2" % Test,
  "org.typelevel" %% "munit-cats-effect" % "2.0.0" % Test
)

// The integration tier's clients, for the shared Java adapters (lab.weyland.golden.shared, compiled from
// src/main/java): Provided, so they are on the compile and test classpaths but not in the staged app (the image). A
// service that sets GOLDEN_DATABASE_URL moves the ones it uses to the default scope.
libraryDependencies ++= Seq(
  "org.postgresql" % "postgresql" % "42.7.14",
  "io.lettuce" % "lettuce-core" % "6.9.0.RELEASE",
  "org.apache.kafka" % "kafka-clients" % "4.3.2",
  "software.amazon.awssdk" % "s3" % "2.59.1",
  "software.amazon.awssdk" % "url-connection-client" % "2.59.1"
).map(_ % Provided)

enablePlugins(JavaAppPackaging)

Compile / mainClass := Some("golden.Main")

// The deliberate-fail test lives in a *Deliberate* class; a normal run excludes it and the lane
// self-check (`sbt -Dselfcheck=true test`) runs ONLY it. Name-based, but fail-closed: dropping the
// "Deliberate" marker makes it run in the NORMAL lane, which is loud, not silent.
// The integration tier (integration-jvm CI step) runs ONLY the *IT suites, against real backends:
// `sbt -Dintegration=true test`. The normal run never does.
Test / testOptions := Seq(Tests.Filter { name =>
  if (sys.props.get("selfcheck").contains("true")) name.contains("Deliberate")
  else if (sys.props.get("integration").contains("true")) name.endsWith("IT")
  else !name.contains("Deliberate") && !name.endsWith("IT")
})
// The IT suites share real backends: run them one at a time.
Test / parallelExecution := !sys.props.get("integration").contains("true")
