// Deep contract v2, integration tier (Scala/http4s): the shared Java adapters (lab.weyland.golden.shared) against REAL
// Postgres, Valkey, Redpanda and MinIO, in munit: the same cases as the shared JUnit ItemsBackendsIT, which this path
// skips (.golden-shared) because it runs munit. Named *IT: only `sbt -Dintegration=true test` (the integration-jvm CI
// step) runs it. A missing backend setting FAILS the run: an unchecked backend is never "passed".
package golden

import lab.weyland.golden.shared.*
import munit.FunSuite
import org.apache.kafka.clients.consumer.{ConsumerConfig, KafkaConsumer}
import org.apache.kafka.common.serialization.StringDeserializer

import java.nio.charset.StandardCharsets
import java.time.Duration
import java.util.{Properties, UUID}
import scala.jdk.CollectionConverters.*

class ItemsBackendsIT extends FunSuite:
  private val env = sys.env
  private val Required = List(
    "GOLDEN_DATABASE_URL",
    "GOLDEN_VALKEY_URL",
    "GOLDEN_KAFKA_BOOTSTRAP",
    "GOLDEN_S3_ENDPOINT",
    "GOLDEN_S3_ACCESS_KEY",
    "GOLDEN_S3_SECRET_KEY"
  )

  override def beforeAll(): Unit =
    val missing = Required.filter(k => env.getOrElse(k, "").isBlank)
    if missing.nonEmpty then
      throw IllegalStateException(
        s"integration tier: backend settings missing ${missing.mkString(", ")}; refusing to run"
      )

  private def postgres() = PostgresItemStore(env("GOLDEN_DATABASE_URL"))

  test("postgres stores items across a reopen") {
    val store = postgres()
    store.open()
    val made =
      try
        val m = store.create("pg-item", List("x").asJava)
        assertEquals(store.get(m.id).get, m)
        assert(store.list(1000, 0).contains(m))
        m
      finally store.close()
    val reopened = postgres()
    reopened.open()
    try assertEquals(reopened.get(made.id).get, made)
    finally reopened.close()
  }

  test("valkey serves the second read") {
    val store = CachedItemStore(postgres(), env("GOLDEN_VALKEY_URL"))
    store.open()
    try
      val made = store.create("cached", List("a", "b").asJava)
      assertEquals(store.get(made.id).get, made)
      assertEquals(store.hits, 0) // first read: Postgres, then cached
      assertEquals(store.get(made.id).get, made)
      assertEquals(store.hits, 1) // second read: Valkey
    finally store.close()
  }

  test("redpanda receives item.created") {
    val topic = s"items-${UUID.randomUUID().toString.take(8)}"
    val store = EventingItemStore(postgres(), env("GOLDEN_KAFKA_BOOTSTRAP"), topic)
    store.open()
    val made =
      try store.create("evented", List.empty[String].asJava)
      finally store.close()
    val props = Properties()
    props.put(ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG, env("GOLDEN_KAFKA_BOOTSTRAP"))
    props.put(ConsumerConfig.GROUP_ID_CONFIG, topic)
    props.put(ConsumerConfig.AUTO_OFFSET_RESET_CONFIG, "earliest")
    val consumer = KafkaConsumer[String, String](props, StringDeserializer(), StringDeserializer())
    try
      consumer.subscribe(List(topic).asJava)
      val value = Iterator
        .range(0, 30)
        .map(_ => consumer.poll(Duration.ofSeconds(1)).asScala.map(_.value).headOption)
        .collectFirst { case Some(v) => v }
      assertEquals(value, Some(s"""{"type":"item.created","item":${made.toJson}}"""), "no item.created event arrived")
    finally consumer.close()
  }

  test("minio stores and returns an attachment") {
    val att = AttachmentStore(
      env("GOLDEN_S3_ENDPOINT"),
      env.getOrElse("GOLDEN_S3_BUCKET", "golden-items"),
      env("GOLDEN_S3_ACCESS_KEY"),
      env("GOLDEN_S3_SECRET_KEY"),
      env.getOrElse("GOLDEN_S3_REGION", "us-east-1")
    )
    try
      att.ensureBucket()
      att.put(7, "attachment-bytes".getBytes(StandardCharsets.UTF_8))
      assertEquals(String(att.get(7), StandardCharsets.UTF_8), "attachment-bytes")
    finally att.close()
  }

  test("the composed store comes from env") {
    assert(Backends.fromEnv(env.asJava).isInstanceOf[EventingItemStore])
    assert(Backends.fromEnv(Map.empty[String, String].asJava).isInstanceOf[InMemoryItemStore])
  }
