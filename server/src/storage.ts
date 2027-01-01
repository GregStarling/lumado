import {
  S3Client,
  GetObjectCommand,
  PutObjectCommand,
  CopyObjectCommand,
  CreateMultipartUploadCommand,
  UploadPartCommand,
  ListPartsCommand,
  CompleteMultipartUploadCommand,
  AbortMultipartUploadCommand,
  DeleteObjectCommand,
} from '@aws-sdk/client-s3'
import { getSignedUrl } from '@aws-sdk/s3-request-presigner'
import { createReadStream, createWriteStream } from 'node:fs'
import { mkdir, copyFile, rm, stat, rename } from 'node:fs/promises'
import { pipeline } from 'node:stream/promises'
import { Readable } from 'node:stream'
import { createHash, randomUUID } from 'node:crypto'
import { dirname, join, resolve } from 'node:path'
import { tmpdir } from 'node:os'
import { appURL, check, driver, need } from './core.js'
export const stage = resolve(process.env.LUMADO_TMP || join(tmpdir(), 'lumado-processing'))
export const root = resolve(process.env.LOCAL_STORAGE_PATH || 'data/media')
const s3 =
  driver === 's3'
    ? new S3Client({
        endpoint: need('S3_ENDPOINT'),
        region: need('S3_REGION'),
        forcePathStyle: true,
        credentials: { accessKeyId: need('S3_ACCESS_KEY_ID'), secretAccessKey: need('S3_SECRET_ACCESS_KEY') },
        requestChecksumCalculation: 'WHEN_REQUIRED',
      })
    : null
const Bucket = s3 ? need('S3_BUCKET') : ''
export const pathFor = (key: string) => join(root, key)
export async function put(key: string, path: string) {
  if (s3) {
    await s3.send(
      new PutObjectCommand({
        Bucket,
        Key: key,
        Body: createReadStream(path),
        ContentLength: (await stat(path)).size,
      }),
    )
    return
  }
  const dest = pathFor(key),
    tmp = dest + '.tmp-' + randomUUID()
  await mkdir(dirname(dest), { recursive: true })
  try {
    await copyFile(path, tmp)
    await rename(tmp, dest)
  } finally {
    await rm(tmp, { force: true })
  }
}
export async function stream(key: string, range?: { start: number; end: number }) {
  if (!s3) return createReadStream(pathFor(key), range)
  const data = await s3.send(
    new GetObjectCommand({
      Bucket,
      Key: key,
      Range: range ? 'bytes=' + range.start + '-' + range.end : undefined,
    }),
  )
  return data.Body as Readable
}
export async function load(key: string, path: string) {
  await pipeline(await stream(key), createWriteStream(path))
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
    { expiresIn: 1800 },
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
export async function copy(sourceKey: string, destKey: string) {
  if (!s3) throw Error('S3 required for copy')
  const CopySource = Bucket + '/' + sourceKey.split('/').map(encodeURIComponent).join('/')
  await s3.send(new CopyObjectCommand({ Bucket, Key: destKey, CopySource }))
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
