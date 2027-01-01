import { test } from 'node:test'
import assert from 'node:assert/strict'
import EmbeddedPostgres from 'embedded-postgres'
import pg from 'pg'
import { createServer } from 'node:net'
import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { execFile, spawn } from 'node:child_process'
import { promisify } from 'node:util'
import { once } from 'node:events'
import { randomBytes, randomUUID } from 'node:crypto'
import { setTimeout as wait } from 'node:timers/promises'

const execFileAsync = promisify(execFile)

async function freePort() {
  const s = createServer().listen(0, '127.0.0.1')
  await once(s, 'listening')
  const p = s.address().port
  await new Promise((r) => s.close(r))
  return p
}

async function startServer({ root, dbUrl, extraEnv = {} }) {
  const web = await freePort()
  const origin = 'http://127.0.0.1:' + web
  const env = {
    PATH: process.env.PATH,
    LANG: 'en_US.UTF-8',
    HOME: root,
    APP_ORIGIN: origin,
    CONTENT_ORIGIN: 'http://localhost:' + web,
    PORT: String(web),
    ROLE: 'web',
    TRUST_PROXY_HOPS: '1',
    APP_SECRET: randomBytes(32).toString('hex'),
    LUMADO_TMP: join(root, 'tmp'),
    LOCAL_STORAGE_PATH: join(root, 'files'),
    DATABASE_URL: dbUrl,
    ...extraEnv,
  }
  const child = spawn(process.execPath, ['dist/index.js'], {
    env,
    stdio: ['ignore', 'pipe', 'pipe'],
  })
  let stderr = ''
  child.stderr.on('data', (d) => (stderr += d.toString()))
  async function stop() {
    if (child.exitCode === null && !child.signalCode) {
      const done = once(child, 'exit')
      child.kill('SIGTERM')
      await done
    }
  }
  try {
    for (let i = 0; i < 120; i++) {
      if (child.exitCode !== null) throw Error('Server exited during startup: ' + stderr)
      if (
        await fetch(origin + '/health').then(
          (r) => r.ok,
          () => false,
        )
      ) {
        return { origin, stop }
      }
      await wait(100)
    }
    throw Error('Timeout starting Lumado: ' + stderr)
  } catch (e) {
    await stop()
    throw e
  }
}

test('PG_POOL_MAX parsing and clamping handles valid, missing, and invalid values', async () => {
  const cases = [
    [undefined, 20],
    ['', 20],
    ['   ', 20],
    ['abc', 20],
    ['NaN', 20],
    ['Infinity', 20],
    ['-Infinity', 20],
    ['12.5', 20],
    ['-10', 5],
    ['0', 5],
    ['1', 5],
    ['4', 5],
    ['5', 5],
    ['20', 20],
    [' 32 ', 32],
    ['100', 100],
    ['101', 100],
    ['999999', 100],
  ]

  const script = `
    import { parsePoolMax, poolMax, db } from './dist/core.js'
    const cases = JSON.parse(process.env.CASES)
    const results = cases.map(([raw]) => parsePoolMax(raw === null ? undefined : raw))
    console.log(JSON.stringify({ results, poolMax, dbMax: db.options.max }))
    await db.end()
  `
  const baseEnv = {
    PATH: process.env.PATH,
    APP_ORIGIN: 'http://127.0.0.1:8080',
    CONTENT_ORIGIN: 'http://localhost:8080',
    APP_SECRET: '0'.repeat(64),
    DATABASE_URL: 'postgres://postgres:test@127.0.0.1:5432/postgres',
    CASES: JSON.stringify(cases.map(([raw, expected]) => [raw ?? null, expected])),
  }

  const { stdout: defaultOut } = await execFileAsync(
    process.execPath,
    ['--input-type=module', '-e', script],
    { env: baseEnv },
  )
  const parsed = JSON.parse(defaultOut)
  for (let i = 0; i < cases.length; i++) {
    assert.equal(parsed.results[i], cases[i][1], `parsePoolMax(${JSON.stringify(cases[i][0])})`)
  }
  assert.equal(parsed.poolMax, 20)
  assert.equal(parsed.dbMax, 20)

  // Verify live env var clamping on pool instantiation
  for (const [envVal, expected] of [
    ['invalid', 20],
    ['2', 5],
    ['45', 45],
    ['500', 100],
  ]) {
    const { stdout } = await execFileAsync(process.execPath, ['--input-type=module', '-e', script], {
      env: { ...baseEnv, PG_POOL_MAX: envVal },
    })
    const out = JSON.parse(stdout)
    assert.equal(out.poolMax, expected, `PG_POOL_MAX=${envVal} poolMax`)
    assert.equal(out.dbMax, expected, `PG_POOL_MAX=${envVal} db.options.max`)
  }
})

test('v1/v2 migration, record_view_event races & edge cases, and idx_jobs_running plan', async (t) => {
  const root = await mkdtemp(join(tmpdir(), 'lumado-viral-test-'))
  const pgPort = await freePort()
  const password = randomBytes(16).toString('hex')
  const embedded = new EmbeddedPostgres({
    databaseDir: join(root, 'db'),
    user: 'postgres',
    password,
    port: pgPort,
    persistent: false,
    initdbFlags: ['--no-sync'],
    postgresFlags: ['-h', '127.0.0.1'],
    authMethod: 'scram-sha-256',
    onLog: () => {},
    autoRehydrateSymlinks: true,
  })
  const dbUrl = `postgres://postgres:${password}@127.0.0.1:${pgPort}/postgres`
  let pool

  t.after(async () => {
    if (pool) await pool.end()
    await embedded.stop()
    await rm(root, { recursive: true, force: true })
  })

  await embedded.initialise()
  await embedded.start()
  pool = new pg.Pool({ connectionString: dbUrl, max: 5 })

  await t.test('migrates existing v1 and v2 databases seamlessly', async () => {
    // Build a genuine legacy v1 database (without idx_jobs_running and without record_view_event)
    const fullSchema = await readFile(new URL('../schema.sql', import.meta.url), 'utf8')
    const legacyV1Schema = fullSchema
      .replace(/CREATE INDEX IF NOT EXISTS idx_jobs_running[^;]*;\s*/g, '')
      .replace(/CREATE OR REPLACE FUNCTION record_view_event[\s\S]*?\$\$;\s*/g, '')

    await pool.query('CREATE TABLE lumado_schema(version int primary key)')
    await pool.query(legacyV1Schema)
    await pool.query('INSERT INTO lumado_schema VALUES (1)')

    assert.equal(
      (await pool.query("SELECT 1 FROM pg_indexes WHERE indexname = 'idx_jobs_running'")).rowCount,
      0,
    )
    assert.equal((await pool.query("SELECT 1 FROM pg_proc WHERE proname = 'record_view_event'")).rowCount, 0)

    // Boot server against legacy v1 DB -> migrate() must install both cleanly
    const srv1 = await startServer({ root, dbUrl })
    await srv1.stop()

    const idxRes = await pool.query("SELECT indexdef FROM pg_indexes WHERE indexname = 'idx_jobs_running'")
    assert.equal(idxRes.rowCount, 1)
    assert.match(idxRes.rows[0].indexdef, /WHERE \(state = 'running'::text\)/)

    const fnRes = await pool.query("SELECT provolatile FROM pg_proc WHERE proname = 'record_view_event'")
    assert.equal(fnRes.rowCount, 1)
    assert.equal(fnRes.rows[0].provolatile, 'v') // MUST be VOLATILE for READ COMMITTED snapshot visibility

    // Simulate an existing v2 DB with missing index and stale/stubbed function
    await pool.query('INSERT INTO lumado_schema VALUES (2)')
    await pool.query('DROP INDEX idx_jobs_running')
    await pool.query(`
      CREATE OR REPLACE FUNCTION record_view_event(
        p_item_id UUID, p_viewer_id UUID, p_session_id TEXT, p_ip_hash TEXT,
        p_device_type TEXT, p_started BOOLEAN, p_watch_ms INTEGER DEFAULT 0, p_completion_pct INTEGER DEFAULT 0
      ) RETURNS VOID LANGUAGE plpgsql AS $$ BEGIN NULL; END; $$
    `)

    const srv2 = await startServer({ root, dbUrl })
    await srv2.stop()

    assert.equal(
      (await pool.query("SELECT 1 FROM pg_indexes WHERE indexname = 'idx_jobs_running'")).rowCount,
      1,
    )
    const src = (await pool.query("SELECT prosrc FROM pg_proc WHERE proname = 'record_view_event'")).rows[0]
      .prosrc
    assert.match(src, /pg_advisory_xact_lock/)
    assert.match(src, /INSERT INTO view_events/)
  })

  // Seed owner + items for event tests
  const ownerId = randomUUID()
  await pool.query(
    `INSERT INTO users (id, email, display_name, password_hash, is_admin)
     VALUES ($1, 'owner@example.com', 'Owner', 'hash', true)`,
    [ownerId],
  )
  async function makeItem(shortCode, opts = {}) {
    const id = randomUUID()
    await pool.query(
      `INSERT INTO items (id, owner_id, short_code, type, title, status, visibility, deleted_at)
       VALUES ($1, $2, $3, 'video', 'Test Video', 'ready', $4, $5)`,
      [id, ownerId, shortCode, opts.visibility || 'public', opts.deletedAt || null],
    )
    return id
  }

  const srv = await startServer({ root, dbUrl, extraEnv: { PG_POOL_MAX: '5' } })
  t.after(srv.stop)

  const postEvent = (code, body, headers = {}, query = '') =>
    fetch(`${srv.origin}/api/v1/share/${code}/events${query}`, {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        'user-agent': 'Mozilla/5.0 LumadoTest',
        ...headers,
      },
      body: JSON.stringify(body),
    })

  await t.test(
    '20-way concurrent identical-session started race yields exact total_views=20, unique_views=1',
    async () => {
      const code = 'RaceTest01'
      const itemId = await makeItem(code)
      const responses = await Promise.all(
        Array.from({ length: 20 }, (_, i) =>
          postEvent(
            code,
            { event_type: 'started', session_id: 'same-session-race' },
            { 'x-forwarded-for': `10.1.0.${i + 1}` },
          ),
        ),
      )
      for (const r of responses) assert.equal(r.status, 204)

      const counts = (await pool.query('SELECT total_views, unique_views FROM items WHERE id = $1', [itemId]))
        .rows[0]
      assert.equal(Number(counts.total_views), 20)
      assert.equal(Number(counts.unique_views), 1)
      const eventRows = Number(
        (await pool.query('SELECT count(*) FROM view_events WHERE item_id = $1', [itemId])).rows[0].count,
      )
      assert.equal(eventRows, 20)
    },
  )

  await t.test(
    'edge cases: out-of-order completion_pct, missing/expired session, bots, invalid payloads, deleted items',
    async () => {
      const code = 'EdgeCase01'
      const itemId = await makeItem(code)

      // 1. Out-of-order heartbeat/ended completion_pct & watch_ms stay monotonically non-decreasing
      assert.equal((await postEvent(code, { event_type: 'started', session_id: 'mono-1' })).status, 204)
      assert.equal(
        (
          await postEvent(code, {
            event_type: 'heartbeat',
            session_id: 'mono-1',
            watch_ms: 8000,
            completion_pct: 80,
          })
        ).status,
        204,
      )
      assert.equal(
        (
          await postEvent(code, {
            event_type: 'heartbeat',
            session_id: 'mono-1',
            watch_ms: 3000,
            completion_pct: 30,
          })
        ).status,
        204,
      )
      assert.equal(
        (
          await postEvent(code, {
            event_type: 'ended',
            session_id: 'mono-1',
            watch_ms: 5000,
            completion_pct: 60,
          })
        ).status,
        204,
      )
      const monoRow = (
        await pool.query(
          'SELECT watch_ms, completion_pct, device_type FROM view_events WHERE item_id=$1 AND session_id=$2',
          [itemId, 'mono-1'],
        )
      ).rows[0]
      assert.equal(monoRow.watch_ms, 8000)
      assert.equal(monoRow.completion_pct, 80)
      assert.equal(monoRow.device_type, 'desktop')

      // 2. Mobile device detection
      assert.equal(
        (
          await postEvent(
            code,
            { event_type: 'started', session_id: 'mob-1' },
            { 'user-agent': 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) Mobile/15E148' },
          )
        ).status,
        204,
      )
      const mobRow = (
        await pool.query('SELECT device_type FROM view_events WHERE item_id=$1 AND session_id=$2', [
          itemId,
          'mob-1',
        ])
      ).rows[0]
      assert.equal(mobRow.device_type, 'mobile')

      // 3. Heartbeat/ended without prior started is a clean 204 no-op
      assert.equal(
        (
          await postEvent(code, {
            event_type: 'heartbeat',
            session_id: 'never-started',
            watch_ms: 1000,
            completion_pct: 25,
          })
        ).status,
        204,
      )
      assert.equal(
        (
          await postEvent(code, {
            event_type: 'ended',
            session_id: 'never-started',
            watch_ms: 2000,
            completion_pct: 100,
          })
        ).status,
        204,
      )
      assert.equal(
        Number(
          (
            await pool.query(
              "SELECT count(*) FROM view_events WHERE item_id=$1 AND session_id='never-started'",
              [itemId],
            )
          ).rows[0].count,
        ),
        0,
      )

      // 4. Expired session (> 30 min) counts as a new unique view on next started
      await pool.query(
        "UPDATE view_events SET updated_at = now() - interval '31 minutes' WHERE item_id=$1 AND session_id='mono-1'",
        [itemId],
      )
      assert.equal(
        (
          await postEvent(code, {
            event_type: 'heartbeat',
            session_id: 'mono-1',
            watch_ms: 9999,
            completion_pct: 99,
          })
        ).status,
        204,
      )
      assert.equal(
        (
          await pool.query(
            "SELECT completion_pct FROM view_events WHERE item_id=$1 AND session_id='mono-1'",
            [itemId],
          )
        ).rows[0].completion_pct,
        80,
      )
      assert.equal((await postEvent(code, { event_type: 'started', session_id: 'mono-1' })).status, 204)
      const afterExpiry = (
        await pool.query('SELECT total_views, unique_views FROM items WHERE id=$1', [itemId])
      ).rows[0]
      assert.equal(Number(afterExpiry.total_views), 3) // mono-1 (initial), mob-1, mono-1 (after expiry)
      assert.equal(Number(afterExpiry.unique_views), 3)

      // 5. Bots and preview=1 are ignored cleanly
      assert.equal(
        (
          await postEvent(
            code,
            { event_type: 'started', session_id: 'bot-1' },
            { 'user-agent': 'Slackbot-LinkExpanding' },
          )
        ).status,
        204,
      )
      assert.equal(
        (await postEvent(code, { event_type: 'started', session_id: 'prev-1' }, {}, '?preview=1')).status,
        204,
      )
      const afterBots = (
        await pool.query('SELECT total_views, unique_views FROM items WHERE id=$1', [itemId])
      ).rows[0]
      assert.equal(Number(afterBots.total_views), 3)
      assert.equal(Number(afterBots.unique_views), 3)

      // 6. Invalid payloads return 400
      for (const badBody of [
        { event_type: 'clicked', session_id: 's1' },
        { event_type: '', session_id: 's1' },
        { session_id: 's1' },
        { event_type: 'started', session_id: '' },
        { event_type: 'started', session_id: '   ' },
        { event_type: 'started', session_id: 'x'.repeat(129) },
        { event_type: 'started', session_id: 'bad\0null' },
        { event_type: 'heartbeat', session_id: 's1', completion_pct: 101 },
        { event_type: 'heartbeat', session_id: 's1', completion_pct: -1 },
        { event_type: 'heartbeat', session_id: 's1', watch_ms: -5 },
        { event_type: 'heartbeat', session_id: 's1', watch_ms: 2147483648 },
      ]) {
        const r = await postEvent(code, badBody, { 'x-forwarded-for': '10.2.0.1' })
        assert.equal(r.status, 400, `Expected 400 for ${JSON.stringify(badBody)}`)
      }

      // 7. Nonexistent & soft-deleted items return 404
      assert.equal((await postEvent('NoSuchCode', { event_type: 'started', session_id: 's1' })).status, 404)
      const delCode = 'Deleted001'
      await makeItem(delCode, { deletedAt: new Date() })
      assert.equal((await postEvent(delCode, { event_type: 'started', session_id: 's1' })).status, 404)

      // 8. Direct SQL call with nonexistent item_id: started raises FK 23503, heartbeat is a no-op
      const missingUuid = randomUUID()
      await assert.rejects(
        pool.query("SELECT record_view_event($1, NULL, 's', 'h', 'desktop', true, 0, 0)", [missingUuid]),
        { code: '23503' },
      )
      await pool.query("SELECT record_view_event($1, NULL, 's', 'h', 'desktop', false, 500, 50)", [
        missingUuid,
      ])

      // 9. Aborted client requests during a burst on constrained PG_POOL_MAX=5 do not leak connections
      const aborts = Array.from({ length: 15 }, (_, i) => {
        const ac = new AbortController()
        setTimeout(() => ac.abort(), 1)
        return fetch(`${srv.origin}/api/v1/share/${code}/events`, {
          method: 'POST',
          headers: {
            'content-type': 'application/json',
            'x-forwarded-for': `10.3.0.${i + 1}`,
          },
          body: JSON.stringify({ event_type: 'started', session_id: `abort-${i}` }),
          signal: ac.signal,
        }).catch(() => null)
      })
      await Promise.all(aborts)
      const health = await fetch(`${srv.origin}/health`)
      assert.equal(health.status, 200)
      assert.equal(
        (
          await postEvent(
            code,
            { event_type: 'started', session_id: 'post-abort-ok' },
            { 'x-forwarded-for': '10.3.0.99' },
          )
        ).status,
        204,
      )
    },
  )

  await t.test('idx_jobs_running prevents Seq Scan over 50k historical done jobs', async () => {
    await pool.query(
      `INSERT INTO jobs (kind, payload, state, attempts, created_at, updated_at)
       SELECT 'process_media', jsonb_build_object('mediaId', gen_random_uuid()), 'done', 1,
              now() - interval '30 days' + (g * interval '1 second'),
              now() - interval '30 days' + (g * interval '1 second')
       FROM generate_series(1, 50000) AS g`,
    )
    await pool.query(
      `INSERT INTO jobs (kind, payload, state, attempts, updated_at)
       VALUES ('process_media', '{"mediaId":"stale"}'::jsonb, 'running', 1, now() - interval '20 minutes'),
              ('process_media', '{"mediaId":"fresh"}'::jsonb, 'running', 1, now())`,
    )
    await pool.query('VACUUM ANALYZE jobs')

    const res = await pool.query(`
      EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON)
      SELECT id FROM jobs
      WHERE (state = 'queued' AND run_after <= now())
         OR (state = 'running' AND updated_at < now() - interval '15 minutes')
      ORDER BY run_after, id
      LIMIT 1
    `)
    const plan = res.rows[0]['QUERY PLAN'][0].Plan
    const nodes = []
    function walk(node) {
      nodes.push(node['Index Name'] ? `${node['Node Type']}(${node['Index Name']})` : node['Node Type'])
      for (const child of node.Plans || []) walk(child)
    }
    walk(plan)
    const buffers = (plan['Shared Hit Blocks'] || 0) + (plan['Shared Read Blocks'] || 0)

    assert.ok(nodes.includes('BitmapOr'), `Expected BitmapOr, got: ${nodes.join(' -> ')}`)
    assert.ok(
      nodes.some((n) => n.includes('idx_jobs_poll')),
      `Expected idx_jobs_poll, got: ${nodes.join(' -> ')}`,
    )
    assert.ok(
      nodes.some((n) => n.includes('idx_jobs_running')),
      `Expected idx_jobs_running, got: ${nodes.join(' -> ')}`,
    )
    assert.ok(!nodes.includes('Seq Scan'), `Unexpected Seq Scan: ${nodes.join(' -> ')}`)
    assert.ok(buffers <= 15, `Expected <= 15 buffers, got ${buffers}`)
  })

  await t.test(
    'record_view_event session lookup uses idx_events_session under 20k existing rows',
    async () => {
      const hotItemId = await makeItem('HotItem001')
      await pool.query(
        `INSERT INTO view_events (item_id, session_id, ip_hash, device_type, updated_at)
       SELECT $1, 'hist-sess-' || g, 'hash', 'desktop', now() - interval '2 hours'
       FROM generate_series(1, 20000) AS g`,
        [hotItemId],
      )
      await pool.query('VACUUM ANALYZE view_events')

      const res = await pool.query(
        `EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON)
       SELECT id FROM view_events
       WHERE item_id = $1 AND session_id = $2 AND updated_at > now() - interval '30 minutes'
       ORDER BY id DESC LIMIT 1`,
        [hotItemId, 'hist-sess-99999'],
      )
      const plan = res.rows[0]['QUERY PLAN'][0].Plan
      const nodes = []
      function walk(node) {
        nodes.push(node['Index Name'] ? `${node['Node Type']}(${node['Index Name']})` : node['Node Type'])
        for (const child of node.Plans || []) walk(child)
      }
      walk(plan)
      assert.ok(
        nodes.some((n) => n.includes('idx_events_session')),
        `Expected idx_events_session, got: ${nodes.join(' -> ')}`,
      )
      assert.ok(!nodes.includes('Seq Scan'), `Unexpected Seq Scan: ${nodes.join(' -> ')}`)
    },
  )
})
