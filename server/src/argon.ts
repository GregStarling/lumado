import argon from 'argon2'

const poolSize = Number(process.env.UV_THREADPOOL_SIZE) || 4
const envLimit = Number(process.env.ARGON2_CONCURRENCY)
// Cap concurrent Argon2 operations so libuv's default 4-thread fs/crypto pool is never starved.
export const maxArgonConcurrency =
  Number.isInteger(envLimit) && envLimit >= 1 ? envLimit : Math.max(1, Math.min(2, Math.floor(poolSize / 2)))

let active = 0
const queue: Array<() => void> = []

async function runIsolated<T>(fn: () => Promise<T>): Promise<T> {
  if (active >= maxArgonConcurrency) {
    await new Promise<void>((resolve) => queue.push(resolve))
  }
  active++
  try {
    return await fn()
  } finally {
    active--
    const next = queue.shift()
    if (next) next()
  }
}

export function hashPassword(plain: string): Promise<string> {
  return runIsolated(() => argon.hash(plain))
}

export function verifyPassword(hash: string, plain: string): Promise<boolean> {
  return runIsolated(() => argon.verify(hash, plain))
}
