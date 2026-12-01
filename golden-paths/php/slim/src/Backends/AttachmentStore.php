<?php
// An item's attachment in S3 (MinIO), keyed by item id (aws-sdk-php). B266.
declare(strict_types=1);

namespace Golden\Backends;

use Aws\S3\Exception\S3Exception;
use Aws\S3\S3Client;

final class AttachmentStore
{
    private readonly S3Client $s3;

    public function __construct(string $endpoint, private readonly string $bucket, string $accessKey, string $secretKey,
        string $region)
    {
        $this->s3 = new S3Client(['endpoint' => $endpoint, 'region' => $region, 'use_path_style_endpoint' => true,
            'credentials' => ['key' => $accessKey, 'secret' => $secretKey]]);
    }

    public function ensureBucket(): void
    {
        try {
            $this->s3->headBucket(['Bucket' => $this->bucket]);
        } catch (S3Exception $e) {
            if ($e->getStatusCode() !== 404) {
                throw $e;
            }
            $this->s3->createBucket(['Bucket' => $this->bucket]);
        }
    }

    public function put(int $id, string $data): void
    {
        $this->s3->putObject(['Bucket' => $this->bucket, 'Key' => "items/$id", 'Body' => $data]);
    }

    public function get(int $id): string
    {
        return (string) $this->s3->getObject(['Bucket' => $this->bucket, 'Key' => "items/$id"])['Body'];
    }
}
