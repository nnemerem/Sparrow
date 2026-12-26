import { createHash } from 'node:crypto';
import { createReadStream, createWriteStream } from 'node:fs';
import { stat } from 'node:fs/promises';
import { pipeline, Transform } from 'node:stream';
import { promisify } from 'node:util';
import {
  S3Client,
  PutObjectCommand,
  GetObjectCommand,
  HeadObjectCommand,
  HeadBucketCommand,
  DeleteObjectCommand,
} from '@aws-sdk/client-s3';
import { getSignedUrl } from '@aws-sdk/s3-request-presigner';

const pipe = promisify(pipeline);

export function createR2Storage(config) {
  const client = new S3Client({
    region: 'auto',
    endpoint: config.r2Endpoint,
    forcePathStyle: true,
    credentials: {
      accessKeyId: config.r2AccessKeyId,
      secretAccessKey: config.r2SecretAccessKey,
    },
    // Recent AWS SDKs otherwise add flexible checksums that some R2 operations
    // do not support. TLS and SHA-256 metadata still provide integrity checks.
    requestChecksumCalculation: 'WHEN_REQUIRED',
    responseChecksumValidation: 'WHEN_REQUIRED',
  });
  const Bucket = config.r2Bucket;

  return Object.freeze({
    async presignUpload(key, contentType, expiresIn) {
      const command = new PutObjectCommand({ Bucket, Key: key, ContentType: contentType });
      return getSignedUrl(client, command, { expiresIn });
    },

    async presignDownload(key, expiresIn, downloadName = null) {
      const command = new GetObjectCommand({
        Bucket,
        Key: key,
        ...(downloadName ? {
          ResponseContentDisposition: `attachment; filename="${downloadName.replace(/["\r\n]/g, '_')}"`,
        } : {}),
      });
      return getSignedUrl(client, command, { expiresIn });
    },

    async head(key) {
      const result = await client.send(new HeadObjectCommand({ Bucket, Key: key }));
      return { byteSize: Number(result.ContentLength ?? 0), contentType: result.ContentType };
    },

    async headBucket() {
      await client.send(new HeadBucketCommand({ Bucket }));
    },

    async downloadToFile(key, destination, maxBytes) {
      const head = await this.head(key);
      if (head.byteSize < 1 || head.byteSize > maxBytes) {
        const error = new Error('Stored object exceeds the configured audio size limit.');
        error.code = 'audio_too_large';
        throw error;
      }
      const result = await client.send(new GetObjectCommand({ Bucket, Key: key }));
      if (!result.Body) throw new Error('R2 returned an empty response body.');
      const hash = createHash('sha256');
      let total = 0;
      const meter = new Transform({
        transform(chunk, _encoding, callback) {
          total += chunk.length;
          if (total > maxBytes) {
            callback(Object.assign(new Error('Audio exceeds the size limit.'), { code: 'audio_too_large' }));
            return;
          }
          hash.update(chunk);
          callback(null, chunk);
        },
      });
      await pipe(result.Body, meter, createWriteStream(destination, { flags: 'wx' }));
      const actual = await stat(destination);
      if (actual.size !== head.byteSize || total !== head.byteSize) {
        throw new Error('Stored object changed while it was being downloaded.');
      }
      return { byteSize: total, sha256: hash.digest('hex') };
    },

    async uploadFile(key, source, contentType) {
      const { size } = await stat(source);
      await client.send(new PutObjectCommand({
        Bucket,
        Key: key,
        Body: createReadStream(source),
        ContentLength: size,
        ContentType: contentType,
      }));
      return size;
    },

    async delete(key) {
      await client.send(new DeleteObjectCommand({ Bucket, Key: key }));
    },
  });
}
