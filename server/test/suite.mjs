import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { setTimeout as wait } from 'node:timers/promises'

// Run checks in their own POSIX process group. The shell can exit before a
// compiler or test worker, so keep the fixtures until the group has stopped.
export async function runSuite(command, args, env, signal) {
  signal.throwIfAborted()
  const suite = spawn(command, args, { detached: true, stdio: 'inherit', env })
  const exit = once(suite, 'exit')
  function sendToGroup(value) {
    if (!suite.pid) return false
    try {
      process.kill(-suite.pid, value)
      return true
    } catch (error) {
      if (error.code === 'ESRCH') return false
      // macOS can briefly return EPERM for a group query as its last
      // process exits. Keep waiting. Never suppress a failed stop signal.
      if (value === 0 && error.code === 'EPERM') return true
      throw error
    }
  }
  async function stop() {
    if (!sendToGroup('SIGTERM')) return
    for (let i = 0; i < 40; i++) {
      await wait(50)
      if (!sendToGroup(0)) return
    }
    sendToGroup('SIGKILL')
  }
  let stopping
  const cancel = () => {
    stopping = stop()
  }
  signal.addEventListener('abort', cancel, { once: true })
  try {
    const [code] = await exit
    await stopping
    signal.throwIfAborted()
    if (code !== 0) throw Error('Integrated checks failed')
  } finally {
    signal.removeEventListener('abort', cancel)
  }
}
