<?php
// Publishes item.created to Kafka (Redpanda) after each create, through the rdkafka extension (librdkafka); an
// undelivered event is an error on that request, never silent. B266.
declare(strict_types=1);

namespace Golden\Backends;

use Golden\Item;
use Golden\ItemStore;

final class EventingItemStore implements ItemStore
{
    private const TIMEOUT_MS = 15000;

    private ?\RdKafka\Producer $producer = null;
    private ?\RdKafka\ProducerTopic $topicHandle = null;
    private ?string $deliveryError = null;

    public function __construct(private readonly ItemStore $inner, private readonly string $bootstrap,
        private readonly string $topic)
    {
    }

    public function open(): void
    {
        $this->inner->open();
        $conf = new \RdKafka\Conf();
        $conf->set('bootstrap.servers', $this->bootstrap);
        $conf->set('acks', 'all');
        $conf->set('message.timeout.ms', (string) self::TIMEOUT_MS);
        $conf->setDrMsgCb(function (\RdKafka\Producer $kafka, \RdKafka\Message $message): void {
            if ($message->err !== RD_KAFKA_RESP_ERR_NO_ERROR) {
                $this->deliveryError = $message->errstr();
            }
        });
        $this->producer = new \RdKafka\Producer($conf);
        $this->topicHandle = $this->producer->newTopic($this->topic);
    }

    public function close(): void
    {
        $this->producer?->flush(self::TIMEOUT_MS);
        $this->producer = null;
        $this->topicHandle = null;
        $this->inner->close();
    }

    public function get(int $id): ?Item
    {
        return $this->inner->get($id);
    }

    public function list(int $limit, int $offset): array
    {
        return $this->inner->list($limit, $offset);
    }

    public function create(string $name, array $tags): Item
    {
        $made = $this->inner->create($name, $tags);
        $producer = $this->producer ?? throw new \RuntimeException('kafka: not open');
        $this->deliveryError = null;
        $payload = json_encode(['type' => 'item.created', 'item' => $made], JSON_THROW_ON_ERROR);
        $this->topicHandle?->produce(RD_KAFKA_PARTITION_UA, 0, $payload, (string) $made->id);
        $flushed = $producer->flush(self::TIMEOUT_MS);
        if ($flushed !== RD_KAFKA_RESP_ERR_NO_ERROR || $this->deliveryError !== null) {
            throw new \RuntimeException(sprintf('item.created for %d was not delivered: %s', $made->id,
                $this->deliveryError ?? rd_kafka_err2str($flushed)));
        }
        return $made;
    }
}
