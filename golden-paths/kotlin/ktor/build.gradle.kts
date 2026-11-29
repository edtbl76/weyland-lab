// Golden path — Kotlin / Ktor (B160; deep contract v2, B263). Versions: owner-approved 2026-11-29 (Ktor 3, Kotlin 2.4).
plugins {
    kotlin("jvm") version "2.4.21"
    kotlin("plugin.serialization") version "2.4.21"
    application
    id("com.github.johnrengelman.shadow") version "8.1.1"
    id("org.jlleitschuh.gradle.ktlint") version "12.1.1"
}

repositories { mavenCentral() }

val ktorVersion = "3.6.1"
val otelVersion = "1.68.0"

dependencies {
    implementation("io.ktor:ktor-server-core-jvm:$ktorVersion")
    implementation("io.ktor:ktor-server-netty-jvm:$ktorVersion")
    implementation("io.ktor:ktor-server-content-negotiation-jvm:$ktorVersion")
    implementation("io.ktor:ktor-serialization-kotlinx-json-jvm:$ktorVersion")
    // C2 RequestValidation, C3 StatusPages, C4 CallId (X-Request-ID)
    implementation("io.ktor:ktor-server-request-validation-jvm:$ktorVersion")
    implementation("io.ktor:ktor-server-status-pages-jvm:$ktorVersion")
    implementation("io.ktor:ktor-server-call-id-jvm:$ktorVersion")
    // C5 + the minimal contract's /metrics (matched to Ktor 3's micrometer-core)
    implementation("io.micrometer:micrometer-registry-prometheus:1.17.2")
    implementation("ch.qos.logback:logback-classic:1.5.6")
    // C11: server spans (the Ktor instrumentation) sent over OTLP/HTTP, only when OTEL_EXPORTER_OTLP_ENDPOINT is set
    implementation("io.opentelemetry.instrumentation:opentelemetry-ktor-3.0:2.33.1-alpha")
    implementation("io.opentelemetry:opentelemetry-sdk:$otelVersion")
    implementation("io.opentelemetry:opentelemetry-exporter-otlp:$otelVersion")

    // The integration tier's clients, for the shared Java adapters (lab.weyland.golden.shared): compile-only, so they
    // are not in the image; the tests get them. A service that sets GOLDEN_DATABASE_URL moves the ones it uses to
    // implementation.
    val clients =
        listOf(
            "org.postgresql:postgresql:42.7.14",
            "io.lettuce:lettuce-core:6.9.0.RELEASE",
            "org.apache.kafka:kafka-clients:4.3.2",
            "software.amazon.awssdk:s3:2.59.1",
            "software.amazon.awssdk:url-connection-client:2.59.1",
        )
    clients.forEach {
        compileOnly(it)
        testImplementation(it)
    }

    testImplementation("io.ktor:ktor-server-test-host-jvm:$ktorVersion")
    testImplementation(kotlin("test-junit5"))
    testImplementation("org.junit.jupiter:junit-jupiter:5.10.3")
}

application { mainClass.set("golden.ApplicationKt") }

kotlin { jvmToolchain(21) }

// The unit lane: the deliberate-fail test carries the JUnit `selfcheck` tag (a normal run excludes it; `gradle test
// -Pselfcheck` runs ONLY it), and the *IT integration tests never run here.
tasks.test {
    useJUnitPlatform {
        if (project.hasProperty("selfcheck")) includeTags("selfcheck") else excludeTags("selfcheck")
    }
    exclude("**/*IT.class")
}

// The integration tier (the integration-jvm CI step): only the *IT tests, against real backends.
val integrationTest by tasks.registering(Test::class) {
    description = "The *IT tests against real backends (GOLDEN_* settings)."
    group = "verification"
    testClassesDirs = sourceSets.test.get().output.classesDirs
    classpath = sourceSets.test.get().runtimeClasspath
    useJUnitPlatform()
    include("**/*IT.class")
}
