import { test } from 'node:test'
import assert from 'node:assert/strict'
import { fixture } from './fixture.mjs'
import { randomUUID, createHash } from 'node:crypto'
import { execFileSync } from 'node:child_process'
import { readdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { setTimeout as wait } from 'node:timers/promises'
import sharp from 'sharp'

const checksum = (b) => createHash('sha256').update(b).digest('hex')
const png = await sharp({ create: { width: 108, height: 72, channels: 4, background: '#ffc419' } })
  .png()
  .toBuffer()
for (const s3 of process.env.LUMADO_TEST_S3 ? [false, true] : [false]) {
  test('PostgreSQL + ' + (s3 ? 'S3' : 'disk'), async (t) => {
    const { origin, root, close } = await fixture({ s3 })
    t.after(close)
    const api = origin + '/api/v1'
    let auth = {}
    async function request(path, { headers = auth, body, method = body ? 'POST' : 'GET', status } = {}) {
      const encoded = !!body && !(body instanceof FormData)
      const res = await fetch(api + path, {
        method,
        headers: { ...headers, ...(encoded ? { 'content-type': 'application/json' } : {}) },
        body: encoded ? JSON.stringify(body) : body,
      })
      const data = res.status === 204 ? {} : await res.json()
      if (status) assert.equal(res.status, status, path + ' ' + JSON.stringify(data))
      else assert.ok(res.ok, path + ' ' + res.status + ' ' + JSON.stringify(data))
      return { ...data, cookie: res.headers.get('set-cookie')?.split(';')[0] }
    }
    async function upload(
      bytes = png,
      type = 'image/png',
      name = 'sample.png',
      key = randomUUID(),
      path = '/items',
      opts = {},
    ) {
      const form = new FormData()
      form.append('file', new Blob([bytes], { type }), name)
      form.append('sha256', checksum(bytes))
      for (const [k, v] of Object.entries(opts)) form.append(k, v)
      return (await request(path, { body: form, headers: { ...auth, 'idempotency-key': key } })).item
    }
    async function ready(id, version) {
      for (let n = 0; n < 120; n++) {
        const row = await request('/items/' + id + (version ? '?version=' + version : ''))
        if (row.status === 'ready') return row
        assert.notEqual(row.status, 'failed', JSON.stringify(row.media_version))
        await wait(150)
      }
      throw Error('Processing timed out')
    }
    const first = { email: 'admin@example.com', display_name: 'Harper', password: randomUUID() }
    const guest = { ...first, email: 'guest@example.com' }
    let cookie, csrf, pat
    await t.test('setup, registration, sessions and revocable tokens', async () => {
      assert.equal((await fetch(origin + '/')).url, origin + '/setup')
      assert.equal((await request('/auth/status')).setup_required, true)
      const session = await request('/auth/setup', { body: first, status: 201 })
      cookie = session.cookie
      csrf = session.csrf
      await request('/auth/setup', { body: first, status: 403 })
      await request('/auth/register', { body: guest, status: 403 })
      await request('/auth/tokens', { body: { name: 'Mac' }, headers: { cookie }, status: 403 })
      auth = { cookie, 'X-CSRF-Token': csrf }
      const invite = await request('/auth/invites', { body: {} })
      const invite_token = new URL(invite.invite_url).searchParams.get('invite')
      await request('/auth/register', { headers: {}, body: { ...guest, invite_token }, status: 201 })
      await request('/auth/register', {
        headers: {},
        body: { ...guest, email: 'third@example.com', invite_token },
        status: 403,
      })
      pat = await request('/auth/tokens', { body: { name: 'Mac' } })
      auth = { Authorization: 'Bearer ' + pat.token }
      assert.equal((await request('/auth/status')).user.is_admin, true)
    })
    await t.test(
      'idempotent image upload, worker, signed media, version-bound feedback and access changes',
      async () => {
        const key = randomUUID()
        const started = performance.now()
        const [a, duplicate] = await Promise.all([
          upload(png, undefined, undefined, key),
          upload(png, undefined, undefined, key),
        ])
        const id = a.id,
          path = '/items/' + id,
          share = '/share/' + a.short_code
        assert.equal(duplicate.id, id)
        const linkElapsed = Math.round(performance.now() - started)
        assert.equal((await upload(png, undefined, undefined, key)).id, id)
        const image = await ready(id)
        console.log(
          'Local sample, two concurrent idempotent PNG submissions (108x72). Responses ' +
            linkElapsed +
            ' ms, processed ' +
            Math.round(performance.now() - started) +
            ' ms including polling.',
        )
        assert.equal(image.width, 108)
        assert.equal(image.height, 72)
        const publicItem = await request(share, { headers: {} })
        const bytes = Buffer.from(await (await fetch(publicItem.media_url)).arrayBuffer())
        assert.equal((await sharp(bytes).metadata()).width, 108)
        assert.equal((await fetch(publicItem.thumb_url)).headers.get('content-type'), 'image/webp')
        assert.match(await (await fetch(a.share_url)).text(), /og:title/)
        await request(path + '/comments', { body: { body: 'hello' }, headers: {}, status: 401 })
        const note = await request(path + '/comments', { body: { body: 'New draft' } })
        await request(path + '/comments', { body: { body: 'Looks good', parent_id: note.id } })
        await request(path + '/comments/' + note.id, { body: { resolved: true }, method: 'PATCH' })
        const update = await upload(png, undefined, undefined, randomUUID(), path + '/versions')
        assert.equal(update.short_code, a.short_code)
        assert.equal(update.version_no, 2)
        assert.equal((await ready(id, 2)).current_version, 2)
        assert.equal((await request(path + '/comments')).comments.length, 0)
        assert.equal((await request(path + '/comments?version=1')).comments.length, 2)
        const row = await ready(id)
        const change = (body, version = row.version_lock, status = 200) =>
          request(path, { body, method: 'PATCH', headers: { ...auth, 'If-Match': String(version) }, status })
        const password = randomUUID()
        const locked = await change({ visibility: 'password', password })
        await change({ title: 'stale' }, row.version_lock, 409)
        assert.doesNotMatch(await (await fetch(a.share_url)).text(), /og:title/)
        await request(share, { headers: {}, status: 401 })
        const unlocked = await request(share + '/unlock', { body: { password }, headers: {} })
        assert.equal((await request(share, { headers: { cookie: unlocked.cookie } })).title, row.title)
        const priv = await change({ visibility: 'private' }, locked.version_lock)
        await request(share, { headers: {}, status: 401 })
        await change({ expires_at: '2000-01-01T00:00:00Z' }, priv.version_lock)
        await request(share, { headers: {}, status: 410 })
        assert.equal((await fetch(a.share_url)).status, 410)
        const ownerTile = (await request('/items')).items.find((i) => i.id === id)
        assert.equal((await fetch(ownerTile.thumbnail)).status, 200)
        await request(path, { method: 'DELETE', status: 204 })
        await request(share, { headers: {}, status: 404 })
        assert.equal((await fetch(publicItem.media_url)).status, 404)
      },
    )
    await t.test(
      'GIF animation survives export, thumbnail is still, and mislabeled media fails closed',
      async () => {
        const gif = join(root, 'blink.gif')
        execFileSync('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=d=1:s=100x70:r=5', gif])
        const capture = await upload(await readFile(gif), 'image/gif', 'blink.gif')
        const item = await ready(capture.id)
        const original = await sharp(
          Buffer.from(await (await fetch(item.media_url)).arrayBuffer()),
        ).metadata()
        assert.equal(original.pages, 5)
        const thumb = await sharp(Buffer.from(await (await fetch(item.thumb_url)).arrayBuffer())).metadata()
        assert.equal(thumb.pages || 1, 1)
        const mislabeled = await upload(png, 'video/mp4', 'bad.mp4')
        let data
        for (let n = 0; n < 50; n++) {
          data = await request('/items/' + mislabeled.id)
          if (data.status === 'failed') break
          await wait(150)
        }
        assert.equal(data.status, 'failed')
        assert.equal(data.media_url, null)
      },
    )
    await t.test('failed replacements preserve current media, URLs and discussion', async () => {
      const first = await upload(),
        id = first.id,
        path = '/items/' + id,
        share = '/share/' + first.short_code
      await ready(id)
      const original = await request(share, { headers: {} })
      await request(path + '/comments', { body: { body: 'Keep me' } })
      const broken = png.subarray(0, 52),
        key = randomUUID()
      const replace = () => upload(broken, undefined, undefined, key, path + '/versions')
      const submitted = await replace()
      assert.equal(submitted.current_version, 1)
      assert.equal(submitted.version_no, 2)
      assert.equal(submitted.status, 'processing')
      for (let n = 0; n < 100; n++) {
        const v = await request(path + '?version=2')
        if (v.status === 'failed') break
        await wait(150)
      }
      const replay = await replace()
      assert.equal(replay.version_no, 2)
      assert.equal(replay.status, 'failed')
      assert.equal((await request(share, { headers: {} })).version_no, 1)
      assert.equal((await fetch(original.media_url)).status, 200)
      assert.equal((await request(path + '/comments', { headers: {} })).comments[0].body, 'Keep me')
      const next = await upload(png, undefined, undefined, randomUUID(), path + '/versions')
      assert.equal(next.version_no, 3)
      await ready(id, 3)
      assert.equal((await request(share, { headers: {} })).version_no, 3)
      assert.equal((await request(path + '/comments?version=1')).comments.length, 1)
    })
    await t.test('20-second default GIF stays animated past 100 MP cumulative pixels', async () => {
      const gif = join(root, 'default.gif')
      execFileSync('ffmpeg', [
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'color=blue:d=20:s=800x450:r=15',
        '-vf',
        'drawbox=x=40:y=40:w=20:h=20:c=red:t=fill:enable=lt(mod(t\\,1)\\,0.5)',
        gif,
      ])
      const item = await upload(await readFile(gif), 'image/gif', 'default.gif')
      const readyGif = await ready(item.id)
      assert.equal(readyGif.width, 800)
      assert.equal(readyGif.height, 450)
      assert.ok(readyGif.duration_ms >= 19900)
      const meta = await sharp(Buffer.from(await (await fetch(readyGif.media_url)).arrayBuffer())).metadata()
      assert.ok(meta.pages >= 2)
      assert.equal(meta.exif, undefined)
    })
    await t.test('unrendered files are isolated attachments', async () => {
      const item = await upload(Buffer.from('<svg></svg>'), 'image/svg+xml', 'diagram.svg')
      const f = await ready(item.id)
      assert.equal(f.type, 'file')
      const response = await fetch(f.media_url)
      assert.match(response.headers.get('content-disposition'), /^attachment/)
      assert.match(response.headers.get('content-security-policy'), /sandbox/)
      assert.equal(response.headers.get('x-content-type-options'), 'nosniff')
      assert.notEqual(new URL(response.url).origin, origin)
    })
    await t.test(
      'interrupted multipart video, SHA-256, retry, poster, playback ranges, comments, analytics',
      async () => {
        const name = join(root, 'demo.mp4')
        execFileSync('ffmpeg', [
          '-v',
          'error',
          '-f',
          'lavfi',
          '-i',
          'testsrc2=d=2:s=160x96:r=20',
          '-f',
          'lavfi',
          '-i',
          'sine=duration=2',
          '-threads',
          '2',
          '-c:v',
          'libx264',
          '-c:a',
          'aac',
          name,
        ])
        const clip = await readFile(name)
        const free = Buffer.alloc(16 * 1024 * 1024)
        free.writeUInt32BE(free.length)
        free.write('free', 4)
        const bytes = Buffer.concat([clip, free])
        const headers = { ...auth, 'Idempotency-Key': randomUUID() }
        const init = {
          headers,
          body: {
            filename: 'demo.mp4',
            title: 'Navigation',
            mime_type: 'video/mp4',
            size_bytes: bytes.length,
          },
        }
        const start = await request('/uploads', init)
        assert.equal((await request('/uploads', init)).upload_id, start.upload_id)
        const path = '/uploads/' + start.upload_id
        const parts = []
        async function put(part) {
          const offset = (part.part_number - 1) * start.part_size
          const response = await fetch(part.url, {
            method: 'PUT',
            headers: s3 ? {} : auth,
            body: bytes.subarray(offset, offset + start.part_size),
          })
          assert.equal(response.status, 200, await response.text())
          parts.push({ part_number: part.part_number, etag: response.headers.get('etag') })
        }
        await put(start.parts[0])
        const resume = await request(path)
        assert.deepEqual(resume.completed_parts, [1])
        assert.deepEqual(resume.completed_part_etags[0].etag, parts[0].etag)
        for (const part of resume.next_parts) await put(part)
        await request(path + '/complete', { headers, body: { parts, sha256: '0'.repeat(64) }, status: 422 })
        const submission = { headers, body: { parts, sha256: checksum(bytes) } }
        const { item } = await request(path + '/complete', submission)
        assert.equal((await request(path + '/complete', submission)).item.id, item.id)
        const v = await ready(item.id)
        assert.equal(v.width, 160)
        assert.equal((await fetch(v.poster_url)).headers.get('content-type'), 'image/jpeg')
        assert.equal((await fetch(v.thumb_url)).headers.get('content-type'), 'image/webp')
        const videoCard = (await request('/items')).items.find((x) => x.id === item.id)
        assert.equal(videoCard.thumb_key, undefined)
        assert.match(videoCard.thumbnail, /\/thumb\?/)
        assert.equal((await fetch(videoCard.thumbnail)).headers.get('content-type'), 'image/webp')
        const range = await fetch(v.media_url, { headers: { Range: 'bytes=4-7' } })
        assert.equal(range.status, 206)
        assert.equal(await range.text(), 'ftyp')
        const notes = '/items/' + item.id + '/comments'
        await request(notes, { body: { body: 'Pause here', timestamp_ms: 1200 } })
        assert.equal((await request(notes)).comments[0].timestamp_ms, 1200)
        const events = '/share/' + item.short_code + '/events'
        const body = { session_id: 'test', event_type: 'started' }
        await request(events, { body, headers: { 'user-agent': 'Slackbot-LinkExpanding' } })
        await request(events, { body, headers: {} })
        await request(events, { body, headers: {} })
        await request(events, {
          body: { ...body, event_type: 'ended', watch_ms: 2000, completion_pct: 100 },
          headers: {},
        })
        const metrics = await request('/items/' + item.id + '/analytics')
        assert.equal(metrics.total_views, 2)
        assert.equal(metrics.unique_views, 1)
        assert.equal(metrics.recent_views[0].watch_ms, 2000)
      },
    )
    await t.test(
      'video remux strips metadata and subtitles, fallback handles odd dims/non-AAC, corrupt video cleans temp',
      async () => {
        // 1. Metadata + subtitle-laden H.264/AAC MP4 (remux fast-path)
        const srt = join(root, 'sub.srt')
        await writeFile(srt, '1\n00:00:00,000 --> 00:00:01,000\nHidden subtitle\n')
        const metaMp4 = join(root, 'meta-sub.mp4')
        execFileSync('ffmpeg', [
          '-v',
          'error',
          '-f',
          'lavfi',
          '-i',
          'testsrc2=d=2:s=320x180:r=24',
          '-f',
          'lavfi',
          '-i',
          'sine=duration=2',
          '-i',
          srt,
          '-map',
          '0:v:0',
          '-map',
          '1:a:0',
          '-map',
          '2:s:0',
          '-c:v',
          'libx264',
          '-pix_fmt',
          'yuv420p',
          '-c:a',
          'aac',
          '-c:s',
          'mov_text',
          '-metadata',
          'title=SecretTitle',
          '-metadata',
          'comment=GPS37.77',
          metaMp4,
        ])
        const remuxUpload = await upload(await readFile(metaMp4), 'video/mp4', 'meta-sub.mp4')
        const remuxReady = await ready(remuxUpload.id)
        const remuxOut = join(root, 'remux-out.mp4')
        await writeFile(remuxOut, Buffer.from(await (await fetch(remuxReady.media_url)).arrayBuffer()))
        const remuxProbe = JSON.parse(
          execFileSync('ffprobe', [
            '-v',
            'error',
            '-show_entries',
            'stream=codec_type,codec_name,pix_fmt:format_tags',
            '-of',
            'json',
            remuxOut,
          ]).toString(),
        )
        assert.equal(
          remuxProbe.streams.some((s) => s.codec_type === 'subtitle'),
          false,
        )
        assert.equal(remuxProbe.format?.tags?.title, undefined)
        assert.equal(remuxProbe.format?.tags?.comment, undefined)
        const thumbMeta = await sharp(
          Buffer.from(await (await fetch(remuxReady.thumb_url)).arrayBuffer()),
        ).metadata()
        assert.equal(thumbMeta.format, 'webp')
        assert.ok((thumbMeta.width || 0) <= 400)

        // 2. Incompatible stream (odd 161x91 yuv444p + MP3 audio + metadata) falls back to libx264/aac
        const oddMp4 = join(root, 'odd-mp3.mp4')
        execFileSync('ffmpeg', [
          '-v',
          'error',
          '-f',
          'lavfi',
          '-i',
          'testsrc2=d=1:s=162x92:r=20',
          '-f',
          'lavfi',
          '-i',
          'sine=duration=1',
          '-vf',
          'format=yuv444p,crop=161:91:0:0',
          '-c:v',
          'libx264',
          '-pix_fmt',
          'yuv444p',
          '-c:a',
          'libmp3lame',
          '-metadata',
          'title=OddSecret',
          oddMp4,
        ])
        const oddUpload = await upload(await readFile(oddMp4), 'video/mp4', 'odd-mp3.mp4')
        const oddReady = await ready(oddUpload.id)
        const oddOut = join(root, 'odd-out.mp4')
        await writeFile(oddOut, Buffer.from(await (await fetch(oddReady.media_url)).arrayBuffer()))
        const oddProbe = JSON.parse(
          execFileSync('ffprobe', [
            '-v',
            'error',
            '-show_entries',
            'stream=codec_type,codec_name,pix_fmt,width,height:format_tags',
            '-of',
            'json',
            oddOut,
          ]).toString(),
        )
        const oddVideo = oddProbe.streams.find((s) => s.codec_type === 'video')
        const oddAudio = oddProbe.streams.find((s) => s.codec_type === 'audio')
        assert.equal(oddVideo.codec_name, 'h264')
        assert.equal(oddVideo.pix_fmt, 'yuv420p')
        assert.equal(oddVideo.width % 2, 0)
        assert.equal(oddVideo.height % 2, 0)
        assert.equal(oddAudio.codec_name, 'aac')
        assert.equal(oddProbe.format?.tags?.title, undefined)

        // 2b. Selective video copy + audio transcode: H.264 + PCM (.mov) and H.264 + Opus (.mkv)
        const selectiveCases = [
          {
            file: join(root, 'quicktime-pcm.mov'),
            mime: 'video/quicktime',
            name: 'quicktime-pcm.mov',
            audioArgs: ['-c:a', 'pcm_s16le'],
          },
          {
            file: join(root, 'obs-opus.mkv'),
            mime: 'video/x-matroska',
            name: 'obs-opus.mkv',
            audioArgs: ['-c:a', 'libopus', '-b:a', '96k'],
          },
        ]
        for (const sc of selectiveCases) {
          execFileSync('ffmpeg', [
            '-v',
            'error',
            '-f',
            'lavfi',
            '-i',
            'testsrc2=d=2:s=320x180:r=24',
            '-f',
            'lavfi',
            '-i',
            'sine=frequency=440:sample_rate=48000:duration=2',
            '-c:v',
            'libx264',
            '-pix_fmt',
            'yuv420p',
            '-profile:v',
            'high',
            ...sc.audioArgs,
            '-metadata',
            'title=SelectiveSecret',
            '-metadata',
            'comment=PrivateLoc',
            sc.file,
          ])
          const uploaded = await upload(await readFile(sc.file), sc.mime, sc.name)
          const done = await ready(uploaded.id)
          const outPath = sc.file + '.out.mp4'
          const outBytes = Buffer.from(await (await fetch(done.media_url)).arrayBuffer())
          await writeFile(outPath, outBytes)
          const probe = JSON.parse(
            execFileSync('ffprobe', [
              '-v',
              'error',
              '-show_entries',
              'stream=codec_type,codec_name,codec_tag_string,pix_fmt,profile,width,height:format_tags',
              '-of',
              'json',
              outPath,
            ]).toString(),
          )
          const outV = probe.streams.find((s) => s.codec_type === 'video')
          const outA = probe.streams.find((s) => s.codec_type === 'audio')
          assert.equal(outV.codec_name, 'h264', sc.name)
          assert.equal(outV.codec_tag_string, 'avc1', sc.name)
          assert.equal(outV.pix_fmt, 'yuv420p', sc.name)
          assert.equal(outV.width, 320, sc.name)
          assert.equal(outV.height, 180, sc.name)
          assert.equal(outA.codec_name, 'aac', sc.name)
          assert.equal(outA.profile, 'LC', sc.name)
          assert.equal(probe.format?.tags?.title, undefined, sc.name)
          assert.equal(probe.format?.tags?.comment, undefined, sc.name)
          const moovIdx = outBytes.indexOf(Buffer.from('moov'))
          const mdatIdx = outBytes.indexOf(Buffer.from('mdat'))
          assert.ok(moovIdx > 0 && mdatIdx > moovIdx, `${sc.name}: moov should precede mdat`)
        }

        // 3. Corrupt / truncated video fails cleanly and leaves zero job-* temp directories
        const truncated = (await readFile(metaMp4)).subarray(0, 2048)
        const badUpload = await upload(truncated, 'video/mp4', 'corrupt.mp4')
        let failedRow
        for (let n = 0; n < 80; n++) {
          failedRow = await request('/items/' + badUpload.id)
          if (failedRow.status === 'failed') break
          await wait(150)
        }
        assert.equal(failedRow.status, 'failed')
        const leftover = (await readdir(join(root, 'tmp'))).filter((f) => f.startsWith('job-'))
        assert.deepEqual(leftover, [])
      },
    )
    await request('/auth/tokens/' + pat.id, {
      headers: { cookie, 'X-CSRF-Token': csrf },
      method: 'DELETE',
      status: 204,
    })
    await request('/items', { status: 401 })
  })
}
