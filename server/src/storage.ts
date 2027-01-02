import {
  S3Client,
  GetObjectCommand,
  PutObjectCommand,
  CopyObjectCommand,
  UploadPartCopyCommand,
  CreateMultipartUploadCommand,
  UploadPartCommand,
  ListPartsCommand,
  CompleteMultipartUploadCommand,
  AbortMultipartUploadCommand,
  DeleteObjectCommand,
} from '@aws-sdk/client-s3'
import { getSignedUrl } from '@aws-sdk/s3-request-presigner'
import { NodeHttpHandler } from '@smithy/node-http-handler'
import { createReadStream, createWriteStream } from 'node:fs'
import { mkdir, copyFile, rm, stat, rename, open } from 'node:fs/promises'
import { pipeline } from 'node:stream/promises'
import { Readable } from 'node:stream'
import { createHash, randomUUID } from 'node:crypto'
import { dirname, join, resolve, sep } from 'node:path'
import { tmpdir } from 'node:os'
import { appURL, check, driver, need } from './core.js'

export const root = resolve(process.env.LOCAL_STORAGE_PATH || 'data/media')
export const stage = resolve(
  process.env.LUMADO_TMP || (driver === 'local' ? join(root, '.tmp') : join(tmpdir(), 'lumado-processing')),
)
const internalTmp = resolve(root, '.tmp')
const stageInsideRoot = stage.startsWith(root + sep)
function isInside(parent: string, target: string) {
  return target === parent || target.startsWith(parent + sep)
}

export function envMs(name: string, fallback: number): number {
  const n = Number(process.env[name])
  return Number.isSafeInteger(n) && n > 0 ? n : fallback
}

export function createS3RequestHandler(opts?: { connectionTimeout?: number; socketTimeout?: number }) {
  return new NodeHttpHandler({
    connectionTimeout: opts?.connectionTimeout ?? envMs('S3_CONNECT_TIMEOUT_MS', 10_000),
    socketTimeout: opts?.socketTimeout ?? envMs('S3_SOCKET_TIMEOUT_MS', 30_000),
    httpAgent: { keepAlive: true, maxSockets: 128 },
    httpsAgent: { keepAlive: true, maxSockets: 128 },
  })
}

const s3 =
  driver === 's3'
    ? new S3Client({
        endpoint: need('S3_ENDPOINT'),
        region: need('S3_REGION'),
        forcePathStyle: true,
        credentials: { accessKeyId: need('S3_ACCESS_KEY_ID'), secretAccessKey: need('S3_SECRET_ACCESS_KEY') },
        requestChecksumCalculation: 'WHEN_REQUIRED',
        requestHandler: createS3RequestHandler(),
      })
    : null
const Bucket = s3 ? need('S3_BUCKET') : ''

export const pathFor = (key: string) => join(root, key)

export function localPath(key: string): string | null {
  if (s3) return null
  const full = resolve(root, key)
  if (!full.startsWith(root + sep)) return null
  if (isInside(internalTmp, full) || (stageInsideRoot && isInside(stage, full))) return null
  return full
}

export async function put(key: string, path: string, opts?: { move?: boolean; signal?: AbortSignal }) {
  if (s3) {
    await s3.send(
      new PutObjectCommand({
        Bucket,
        Key: key,
        Body: createReadStream(path),
        ContentLength: (await stat(path)).size,
      }),
      opts?.signal ? { abortSignal: opts.signal } : undefined,
    )
    if (opts?.move) await rm(path, { force: true })
    return
  }
  const dest = pathFor(key)
  await mkdir(dirname(dest), { recursive: true })
  if (opts?.move) {
    try {
      await rename(path, dest)
      return
    } catch (e: any) {
      if (e?.code !== 'EXDEV') throw e
    }
  }
  const tmp = dest + '.tmp-' + randomUUID()
  try {
    await copyFile(path, tmp)
    await rename(tmp, dest)
  } finally {
    await rm(tmp, { force: true })
  }
  if (opts?.move) await rm(path, { force: true })
}

export async function stream(key: string, range?: { start: number; end: number }, signal?: AbortSignal) {
  if (!s3) {
    const file = localPath(key)
    check(file, 404, 'NOT_FOUND')
    return createReadStream(file, range)
  }
  const data = await s3.send(
    new GetObjectCommand({
      Bucket,
      Key: key,
      Range: range ? 'bytes=' + range.start + '-' + range.end : undefined,
    }),
    signal ? { abortSignal: signal } : undefined,
  )
  return data.Body as Readable
}

export async function peek(key: string, maxBytes = 65536, signal?: AbortSignal): Promise<Buffer> {
  if (maxBytes <= 0) return Buffer.alloc(0)
  if (!s3) {
    const file = localPath(key)
    check(file, 404, 'NOT_FOUND')
    const fh = await open(file, 'r')
    try {
      const len = Math.min(maxBytes, (await fh.stat()).size)
      if (len === 0) return Buffer.alloc(0)
      const buf = Buffer.allocUnsafe(len)
      let offset = 0
      while (offset < len) {
        signal?.throwIfAborted()
        const { bytesRead } = await fh.read(buf, offset, len - offset, offset)
        if (bytesRead === 0) break
        offset += bytesRead
      }
      return buf.subarray(0, offset)
    } finally {
      await fh.close()
    }
  }
  try {
    const body = await stream(key, { start: 0, end: maxBytes - 1 }, signal)
    if (!body) return Buffer.alloc(0)
    const chunks: Buffer[] = []
    let total = 0
    for await (const chunk of body) {
      signal?.throwIfAborted()
      const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk)
      if (total + buf.length > maxBytes) {
        if (total < maxBytes) {
          chunks.push(buf.subarray(0, maxBytes - total))
          total = maxBytes
        }
        body.on('error', () => {})
        body.destroy()
        break
      }
      chunks.push(buf)
      total += buf.length
    }
    return Buffer.concat(chunks, total)
  } catch (e: any) {
    if (e?.name === 'InvalidRange' || e?.$metadata?.httpStatusCode === 416) return Buffer.alloc(0)
    throw e
  }
}

export async function load(key: string, path: string, signal?: AbortSignal) {
  await pipeline(
    await stream(key, undefined, signal),
    createWriteStream(path),
    signal ? { signal } : undefined,
  )
}

export async function checksum(path: string) {
  const hash = createHash('sha256')
  for await (const chunk of createReadStream(path)) hash.update(chunk)
  return hash.digest('hex')
}

export async function start(key: string) {
  if (s3) return (await s3.send(new CreateMultipartUploadCommand({ Bucket, Key: key }))).UploadId
  await mkdir(pathFor(key), { recursive: true })
}

export const sizeOfPart = (upload: any, num: number) =>
  Math.min(upload.part_size, Number(upload.size_bytes) - (num - 1) * upload.part_size)

export const PART_URL_TTL_SECONDS = 3600

export async function partUrl(upload: any, n: number) {
  if (!s3) return appURL.origin + '/api/v1/uploads/' + upload.id + '/parts/' + n
  return getSignedUrl(
    s3,
    new UploadPartCommand({
      Bucket,
      Key: upload.storage_key,
      UploadId: upload.s3_upload_id,
      PartNumber: n,
      ContentLength: sizeOfPart(upload, n),
    }),
    { expiresIn: PART_URL_TTL_SECONDS },
  )
}

export async function list(upload: any) {
  if (!s3) return
  try {
    const result = await s3.send(
      new ListPartsCommand({
        Bucket,
        Key: upload.storage_key,
        UploadId: upload.s3_upload_id,
        MaxParts: 1000,
      }),
    )
    return (result.Parts || []).map((p) => ({
      part_number: p.PartNumber!,
      etag: p.ETag!,
      size_bytes: p.Size!,
    }))
  } catch (e: any) {
    if (e.name !== 'NoSuchUpload') throw e
    // A completed S3 object may outlive an interrupted final database transaction.
    return null
  }
}

export async function completeMultipart(upload: any, parts: any[] | null) {
  if (!s3 || !parts) return
  try {
    await s3.send(
      new CompleteMultipartUploadCommand({
        Bucket,
        Key: upload.storage_key,
        UploadId: upload.s3_upload_id,
        MultipartUpload: { Parts: parts.map((p) => ({ PartNumber: p.part_number, ETag: p.etag })) },
      }),
    )
  } catch (e: any) {
    if (e.name !== 'NoSuchUpload') throw e
  }
}

export async function hashObject(key: string) {
  const body = await stream(key)
  const hash = createHash('sha256')
  let size = 0
  for await (const chunk of body) {
    size += chunk.length
    hash.update(chunk)
  }
  return { sha256: hash.digest('hex'), size }
}

export const DEFAULT_MAX_SINGLE_COPY_BYTES = 5 * 1024 * 1024 * 1024 - 1
export const DEFAULT_MULTIPART_COPY_PART_BYTES = 64 * 1024 * 1024
const envPositiveInt = (name: string) => {
  const n = Number(process.env[name])
  return Number.isSafeInteger(n) && n > 0 ? n : undefined
}

export async function copyObjectS3(
  client: S3Client,
  bucket: string,
  sourceKey: string,
  destKey: string,
  size?: number,
  opts: { maxSingleCopyBytes?: number; partSizeBytes?: number } = {},
) {
  const CopySource = bucket + '/' + sourceKey.split('/').map(encodeURIComponent).join('/')
  const maxSingleCopyBytes = opts.maxSingleCopyBytes ?? DEFAULT_MAX_SINGLE_COPY_BYTES
  if (size === undefined || size <= maxSingleCopyBytes) {
    await client.send(new CopyObjectCommand({ Bucket: bucket, Key: destKey, CopySource }))
    return
  }
  const rawPartSize = opts.partSizeBytes ?? DEFAULT_MULTIPART_COPY_PART_BYTES
  const partSize = Math.max(1, rawPartSize, Math.ceil(size / 10_000))
  const { UploadId } = await client.send(new CreateMultipartUploadCommand({ Bucket: bucket, Key: destKey }))
  if (!UploadId) throw Error('S3 CreateMultipartUpload returned no UploadId')
  try {
    const parts: { PartNumber: number; ETag: string }[] = []
    for (let offset = 0, partNumber = 1; offset < size; offset += partSize, partNumber++) {
      const end = Math.min(offset + partSize - 1, size - 1)
      const res = await client.send(
        new UploadPartCopyCommand({
          Bucket: bucket,
          Key: destKey,
          CopySource,
          CopySourceRange: `bytes=${offset}-${end}`,
          UploadId,
          PartNumber: partNumber,
        }),
      )
      const etag = res.CopyPartResult?.ETag
      if (!etag) throw Error(`S3 UploadPartCopy returned no ETag for part ${partNumber}`)
      parts.push({ PartNumber: partNumber, ETag: etag })
    }
    await client.send(
      new CompleteMultipartUploadCommand({
        Bucket: bucket,
        Key: destKey,
        UploadId,
        MultipartUpload: { Parts: parts },
      }),
    )
  } catch (err) {
    await client
      .send(new AbortMultipartUploadCommand({ Bucket: bucket, Key: destKey, UploadId }))
      .catch(() => {})
    throw err
  }
}

export async function copy(
  sourceKey: string,
  destKey: string,
  size?: number,
  opts?: { maxSingleCopyBytes?: number; partSizeBytes?: number },
) {
  if (!s3) throw Error('S3 required for copy')
  await copyObjectS3(s3, Bucket, sourceKey, destKey, size, {
    maxSingleCopyBytes: opts?.maxSingleCopyBytes ?? envPositiveInt('S3_MAX_SINGLE_COPY_BYTES'),
    partSizeBytes: opts?.partSizeBytes ?? envPositiveInt('S3_MULTIPART_COPY_PART_BYTES'),
  })
}

export async function remove(key: string) {
  if (!s3) {
    await rm(pathFor(key), { force: true })
    return
  }
  try {
    await s3.send(new DeleteObjectCommand({ Bucket, Key: key }))
  } catch (e: any) {
    if (e.name !== 'NoSuchKey') throw e
  }
}

export async function assembleAndHashLocal(upload: any, parts: any[], destTmp: string) {
  check(parts)
  await mkdir(dirname(destTmp), { recursive: true })
  const hash = createHash('sha256')
  let size = 0
  async function* blocks() {
    for (const p of parts) {
      for await (const chunk of createReadStream(pathFor(upload.storage_key + '/' + p.part_number))) {
        size += chunk.length
        hash.update(chunk)
        yield chunk
      }
    }
  }
  await pipeline(Readable.from(blocks()), createWriteStream(destTmp))
  check(size === Number(upload.size_bytes), 422, 'SIZE_MISMATCH')
  return { sha256: hash.digest('hex'), size }
}

export async function commitLocalFile(tmpPath: string, destKey: string) {
  const dest = pathFor(destKey)
  await mkdir(dirname(dest), { recursive: true })
  await rename(tmpPath, dest)
}

export async function assemble(upload: any, parts: any[] | null, path: string) {
  const key = upload.storage_key
  if (s3) {
    await completeMultipart(upload, parts)
    await load(key, path)
  } else {
    check(parts)
    async function* blocks() {
      for (const p of parts!) yield* createReadStream(pathFor(key + '/' + p.part_number))
    }
    await pipeline(Readable.from(blocks()), createWriteStream(path))
  }
  check((await stat(path)).size === Number(upload.size_bytes), 422, 'SIZE_MISMATCH')
}

export async function purge(upload: any) {
  if (!upload.storage_key.startsWith('staging/')) return
  if (!s3) {
    await rm(pathFor(upload.storage_key), { force: true, recursive: true })
    return
  }
  const ops: Promise<unknown>[] = []
  if (upload.s3_upload_id && upload.status !== 'completed') {
    ops.push(
      s3
        .send(
          new AbortMultipartUploadCommand({ Bucket, Key: upload.storage_key, UploadId: upload.s3_upload_id }),
        )
        .catch((e: any) => {
          if (e.name !== 'NoSuchUpload') throw e
        }),
    )
  }
  ops.push(
    s3.send(new DeleteObjectCommand({ Bucket, Key: upload.storage_key })).catch((e: any) => {
      if (e.name !== 'NoSuchKey') throw e
    }),
  )
  await Promise.all(ops)
}
