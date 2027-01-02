;(() => {
  'use strict'
  const SHA256_K = new Int32Array([
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
  ])
  class Sha256 {
    private h0 = 0x6a09e667 | 0
    private h1 = 0xbb67ae85 | 0
    private h2 = 0x3c6ef372 | 0
    private h3 = 0xa54ff53a | 0
    private h4 = 0x510e527f | 0
    private h5 = 0x9b05688c | 0
    private h6 = 0x1f83d9ab | 0
    private h7 = 0x5be0cd19 | 0
    private readonly w = new Int32Array(64)
    private readonly buf = new Uint8Array(64)
    private bufLen = 0
    private totalBytes = 0
    private compress(block: Uint8Array, off: number) {
      const w = this.w
      for (let i = 0; i < 16; i++) {
        const j = off + (i << 2)
        w[i] = (block[j] << 24) | (block[j + 1] << 16) | (block[j + 2] << 8) | block[j + 3]
      }
      for (let i = 16; i < 64; i++) {
        const x = w[i - 15],
          y = w[i - 2]
        const s0 = ((x >>> 7) | (x << 25)) ^ ((x >>> 18) | (x << 14)) ^ (x >>> 3)
        const s1 = ((y >>> 17) | (y << 15)) ^ ((y >>> 19) | (y << 13)) ^ (y >>> 10)
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) | 0
      }
      let a = this.h0,
        b = this.h1,
        c = this.h2,
        d = this.h3,
        e = this.h4,
        f = this.h5,
        g = this.h6,
        h = this.h7
      for (let i = 0; i < 64; i++) {
        const S1 = ((e >>> 6) | (e << 26)) ^ ((e >>> 11) | (e << 21)) ^ ((e >>> 25) | (e << 7))
        const ch = (e & f) ^ (~e & g)
        const t1 = (h + S1 + ch + SHA256_K[i] + w[i]) | 0
        const S0 = ((a >>> 2) | (a << 30)) ^ ((a >>> 13) | (a << 19)) ^ ((a >>> 22) | (a << 10))
        const maj = (a & b) ^ (a & c) ^ (b & c)
        const t2 = (S0 + maj) | 0
        h = g
        g = f
        f = e
        e = (d + t1) | 0
        d = c
        c = b
        b = a
        a = (t1 + t2) | 0
      }
      this.h0 = (this.h0 + a) | 0
      this.h1 = (this.h1 + b) | 0
      this.h2 = (this.h2 + c) | 0
      this.h3 = (this.h3 + d) | 0
      this.h4 = (this.h4 + e) | 0
      this.h5 = (this.h5 + f) | 0
      this.h6 = (this.h6 + g) | 0
      this.h7 = (this.h7 + h) | 0
    }
    update(chunk: Uint8Array) {
      const len = chunk.length
      if (!len) return
      this.totalBytes += len
      let pos = 0
      if (this.bufLen > 0) {
        const take = Math.min(64 - this.bufLen, len)
        this.buf.set(chunk.subarray(0, take), this.bufLen)
        this.bufLen += take
        pos = take
        if (this.bufLen === 64) {
          this.compress(this.buf, 0)
          this.bufLen = 0
        }
      }
      for (; pos + 64 <= len; pos += 64) this.compress(chunk, pos)
      if (pos < len) {
        this.buf.set(chunk.subarray(pos), 0)
        this.bufLen = len - pos
      }
    }
    digestHex() {
      const bitLenHi = Math.floor(this.totalBytes / 0x20000000) >>> 0
      const bitLenLo = (this.totalBytes << 3) >>> 0
      this.buf[this.bufLen++] = 0x80
      if (this.bufLen > 56) {
        this.buf.fill(0, this.bufLen, 64)
        this.compress(this.buf, 0)
        this.bufLen = 0
      }
      this.buf.fill(0, this.bufLen, 56)
      this.buf[56] = (bitLenHi >>> 24) & 0xff
      this.buf[57] = (bitLenHi >>> 16) & 0xff
      this.buf[58] = (bitLenHi >>> 8) & 0xff
      this.buf[59] = bitLenHi & 0xff
      this.buf[60] = (bitLenLo >>> 24) & 0xff
      this.buf[61] = (bitLenLo >>> 16) & 0xff
      this.buf[62] = (bitLenLo >>> 8) & 0xff
      this.buf[63] = bitLenLo & 0xff
      this.compress(this.buf, 0)
      const hex = (n: number) => (n >>> 0).toString(16).padStart(8, '0')
      return (
        hex(this.h0) +
        hex(this.h1) +
        hex(this.h2) +
        hex(this.h3) +
        hex(this.h4) +
        hex(this.h5) +
        hex(this.h6) +
        hex(this.h7)
      )
    }
  }

  const STREAM_BUF_BYTES = 1024 * 1024
  const SLICE_CHUNK_BYTES = 4 * 1024 * 1024
  const scope = self as unknown as {
    onmessage: ((ev: MessageEvent) => void) | null
    postMessage(message: unknown): void
  }

  async function hashBlob(file: Blob) {
    const hasher = new Sha256()
    const total = file.size
    let lastPct = -1
    const emitProgress = (read: number) => {
      if (total <= 0) return
      const pct = Math.min(100, Math.round((read / total) * 100))
      if (pct !== lastPct) {
        lastPct = pct
        scope.postMessage({ type: 'progress', pct })
      }
    }
    if (typeof file.stream === 'function') {
      let reader: ReadableStreamBYOBReader | null = null
      try {
        reader = file.stream().getReader({ mode: 'byob' })
      } catch {
        reader = null
      }
      if (reader) {
        let read = 0
        try {
          let buf = new ArrayBuffer(Math.min(Math.max(total, 1), STREAM_BUF_BYTES))
          while (true) {
            const { done, value } = await reader.read(new Uint8Array(buf))
            if (done) break
            hasher.update(value)
            read += value.byteLength
            buf = value.buffer
            emitProgress(read)
          }
          return hasher.digestHex()
        } catch (err) {
          await reader.cancel().catch(() => {})
          throw err
        } finally {
          reader.releaseLock()
        }
      }
    }
    for (let offset = 0; offset < total; offset += SLICE_CHUNK_BYTES) {
      const end = Math.min(offset + SLICE_CHUNK_BYTES, total)
      const buf = await file.slice(offset, end).arrayBuffer()
      hasher.update(new Uint8Array(buf))
      emitProgress(end)
    }
    return hasher.digestHex()
  }

  scope.onmessage = async (ev: MessageEvent) => {
    try {
      const file = ev.data?.file as Blob | undefined
      if (!file) throw new Error('Missing file to hash.')
      const hex = await hashBlob(file)
      scope.postMessage({ type: 'done', hex })
    } catch (err: any) {
      scope.postMessage({ type: 'error', message: err?.message || 'Could not hash file.' })
    }
  }
})()
