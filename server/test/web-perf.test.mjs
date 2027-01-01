import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createHash, randomBytes } from 'node:crypto'
import { readFile } from 'node:fs/promises'
import vm from 'node:vm'

const appSource = await readFile(new URL('../dist/web/app.js', import.meta.url), 'utf8')

function loadWebHelpers(extra = {}) {
  const ctx = {
    document: { querySelector: () => null, addEventListener: () => {} },
    location: { search: '', pathname: '/', origin: 'http://127.0.0.1' },
    URLSearchParams,
    URL,
    Blob,
    ReadableStream,
    AbortController,
    AbortSignal,
    DOMException,
    Intl,
    Uint8Array,
    Int32Array,
    Uint32Array,
    ArrayBuffer,
    Math,
    Promise,
    Error,
    setTimeout,
    clearTimeout,
    fetch: () => new Promise(() => {}),
    addEventListener: () => {},
    ...extra,
  }
  return vm.runInNewContext(appSource + '\n;({ Sha256, sha256Blob })', ctx)
}

const { Sha256, sha256Blob } = loadWebHelpers()
const nodeSha256 = (buf) => createHash('sha256').update(buf).digest('hex')

test('pure-TS Sha256 matches FIPS 180-4 & Node crypto across boundary lengths', () => {
  const vectors = [
    ['empty', Buffer.alloc(0)],
    ['1-byte', Buffer.from('a')],
    ['abc (NIST)', Buffer.from('abc')],
    ['55-byte (single-block max)', randomBytes(55)],
    ['56-byte (padding spill boundary)', randomBytes(56)],
    ['63-byte', randomBytes(63)],
    ['64-byte (exact block)', randomBytes(64)],
    ['65-byte', randomBytes(65)],
    ['119-byte', randomBytes(119)],
    ['120-byte (2nd block spill)', randomBytes(120)],
    ['128-byte (2 exact blocks)', randomBytes(128)],
    ['1 MiB random', randomBytes(1024 * 1024)],
  ]
  for (const [name, buf] of vectors) {
    const h = new Sha256()
    h.update(new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength))
    assert.equal(h.digestHex(), nodeSha256(buf), 'single-shot mismatch for ' + name)
  }
  // Known NIST SHA-256 test vectors
  const hEmpty = new Sha256()
  assert.equal(hEmpty.digestHex(), 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855')
  const hAbc = new Sha256()
  hAbc.update(new TextEncoder().encode('abc'))
  assert.equal(hAbc.digestHex(), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad')
})

test('incremental Sha256 matches across arbitrary uneven chunk splits', () => {
  const data = randomBytes(50000)
  const expected = nodeSha256(data)
  for (const step of [1, 7, 13, 63, 64, 65, 1021, 4096]) {
    const h = new Sha256()
    for (let off = 0; off < data.length; off += step) {
      h.update(data.subarray(off, Math.min(off + step, data.length)))
    }
    assert.equal(h.digestHex(), expected, 'chunked mismatch for step=' + step)
  }
})

test('sha256Blob matches Node crypto for both BYOB stream and slice fallback paths', async () => {
  // 4 MiB + 1 byte crosses both the 1 MiB BYOB buffer and the 4 MiB fallback chunk boundary.
  const payload = randomBytes(4 * 1024 * 1024 + 1)
  const expected = nodeSha256(payload)
  const progress = []
  const blob = new Blob([payload])
  assert.equal(await sha256Blob(blob, undefined, (pct) => progress.push(pct)), expected)
  assert.equal(progress.at(-1), 100)

  // Empty blob
  assert.equal(
    await sha256Blob(new Blob([])),
    'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
  )

  // Force slice fallback (simulating a browser without BYOB ReadableStream support)
  const fallbackBlob = {
    size: payload.length,
    stream() {
      return {
        getReader() {
          throw new TypeError('BYOB not supported')
        },
      }
    },
    slice(start, end) {
      return blob.slice(start, end)
    },
  }
  const fallbackProgress = []
  assert.equal(
    await sha256Blob(fallbackBlob, undefined, (pct) => fallbackProgress.push(pct)),
    expected,
  )
  assert.equal(fallbackProgress.at(-1), 100)

  // AbortSignal cancellation rejects immediately
  const controller = new AbortController()
  controller.abort()
  await assert.rejects(sha256Blob(blob, controller.signal), { name: 'AbortError' })
})

test('sha256Blob uses crypto.subtle <= 32 MiB and falls back cleanly when Worker errors or is unavailable', async () => {
  const payload = randomBytes(2 * 1024 * 1024 + 17)
  const expected = nodeSha256(payload)
  const blob = new Blob([payload])

  // 1. Native crypto.subtle path for <= 32 MiB
  let subtleCalled = 0
  const wrappedCrypto = {
    subtle: {
      digest(algo, data) {
        subtleCalled++
        return globalThis.crypto.subtle.digest(algo, data)
      },
    },
  }
  const { sha256Blob: sha256WithSubtle } = loadWebHelpers({ crypto: wrappedCrypto })
  const pcts = []
  assert.equal(await sha256WithSubtle(blob, undefined, (pct) => pcts.push(pct)), expected)
  assert.equal(subtleCalled, 1)
  assert.equal(pcts.at(-1), 100)

  // 2. Worker error triggers automatic fallback to yielding main-thread hasher without freezing timers
  let workerConstructed = 0
  let workerTerminated = 0
  class FailingWorker {
    constructor() {
      workerConstructed++
    }
    postMessage() {
      queueMicrotask(() => this.onerror?.(new Error('worker script blocked')))
    }
    terminate() {
      workerTerminated++
    }
  }
  const { sha256Blob: sha256WithFailingWorker } = loadWebHelpers({ Worker: FailingWorker })
  let timerTicks = 0
  const interval = setInterval(() => {
    timerTicks++
  }, 1)
  try {
    assert.equal(await sha256WithFailingWorker(blob), expected)
  } finally {
    clearInterval(interval)
  }
  assert.equal(workerConstructed, 1)
  assert.equal(workerTerminated, 1)
  assert.ok(timerTicks >= 1, 'Yielding fallback must let event-loop timers fire between chunks')
})
