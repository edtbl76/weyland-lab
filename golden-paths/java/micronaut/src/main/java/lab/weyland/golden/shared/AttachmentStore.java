// GENERATED from golden-paths-shared/java/src/main/java/lab/weyland/golden/shared/AttachmentStore.java by scripts/sync-golden-shared.sh: edit the source, not this copy.
package lab.weyland.golden.shared;

import java.net.URI;
import software.amazon.awssdk.auth.credentials.AwsBasicCredentials;
import software.amazon.awssdk.auth.credentials.StaticCredentialsProvider;
import software.amazon.awssdk.core.sync.RequestBody;
import software.amazon.awssdk.http.urlconnection.UrlConnectionHttpClient;
import software.amazon.awssdk.regions.Region;
import software.amazon.awssdk.services.s3.S3Client;

/**
 * An item's attachment in S3 (MinIO), keyed by item id (AWS SDK v2, B263). The endpoint, bucket, keys and region are
 * config (GOLDEN_S3_*), never a literal. Path-style addressing: MinIO serves buckets by path, not by subdomain.
 *
 * <p>SOURCE: golden-paths-shared/java/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
 */
public final class AttachmentStore implements AutoCloseable {
    private final String bucket;
    private final S3Client s3;

    public AttachmentStore(String endpoint, String bucket, String accessKey, String secretKey, String region) {
        this.bucket = bucket;
        this.s3 = S3Client.builder()
                .endpointOverride(URI.create(endpoint))
                .region(Region.of(region))
                .forcePathStyle(true)
                .credentialsProvider(StaticCredentialsProvider.create(AwsBasicCredentials.create(accessKey, secretKey)))
                .httpClient(UrlConnectionHttpClient.create())
                .build();
    }

    public void ensureBucket() {
        boolean exists = s3.listBuckets().buckets().stream().anyMatch(b -> b.name().equals(bucket));
        if (!exists) {
            s3.createBucket(b -> b.bucket(bucket));
        }
    }

    public void put(long id, byte[] data) {
        s3.putObject(b -> b.bucket(bucket).key("items/" + id), RequestBody.fromBytes(data));
    }

    public byte[] get(long id) {
        return s3.getObjectAsBytes(b -> b.bucket(bucket).key("items/" + id)).asByteArray();
    }

    @Override
    public void close() {
        s3.close();
    }
}
