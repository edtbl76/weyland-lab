// GENERATED from golden-paths-shared/java/src/main/java/lab/weyland/golden/shared/EventingItemStore.java by scripts/sync-golden-shared.sh: edit the source, not this copy.
package lab.weyland.golden.shared;

import java.util.List;
import java.util.Optional;
import java.util.Properties;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.common.serialization.StringSerializer;

/**
 * Publishes {@code item.created} to Kafka (Redpanda) after each create; the write is the inner store's (kafka-clients,
 * B263). acks=all and a bounded wait: an undelivered event is an error on this request, never silent.
 *
 * <p>SOURCE: golden-paths-shared/java/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
 */
public final class EventingItemStore implements ItemStore {
    private final ItemStore inner;
    private final String bootstrap;
    private final String topic;
    private KafkaProducer<String, String> producer;

    public EventingItemStore(ItemStore inner, String bootstrap, String topic) {
        this.inner = inner;
        this.bootstrap = bootstrap;
        this.topic = topic;
    }

    @Override
    public void open() {
        inner.open();
        Properties props = new Properties();
        props.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, bootstrap);
        props.put(ProducerConfig.ACKS_CONFIG, "all");
        props.put(ProducerConfig.DELIVERY_TIMEOUT_MS_CONFIG, 10_000);
        props.put(ProducerConfig.REQUEST_TIMEOUT_MS_CONFIG, 5_000);
        props.put(ProducerConfig.MAX_BLOCK_MS_CONFIG, 10_000);
        producer = new KafkaProducer<>(props, new StringSerializer(), new StringSerializer());
    }

    @Override
    public void close() {
        if (producer != null) {
            producer.close(java.time.Duration.ofSeconds(10));
        }
        inner.close();
    }

    @Override
    public Item create(String name, List<String> tags) {
        Item created = inner.create(name, tags);
        String event = "{\"type\":\"item.created\",\"item\":" + created.toJson() + "}";
        try {
            producer.send(new ProducerRecord<>(topic, String.valueOf(created.id()), event)).get(15, TimeUnit.SECONDS);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new IllegalStateException("item.created for " + created.id() + " was interrupted", e);
        } catch (ExecutionException | TimeoutException e) {
            throw new IllegalStateException("item.created for " + created.id() + " was not delivered: " + e.getMessage(), e);
        }
        return created;
    }

    @Override
    public Optional<Item> get(long id) {
        return inner.get(id);
    }

    @Override
    public List<Item> list(int limit, int offset) {
        return inner.list(limit, offset);
    }
}
