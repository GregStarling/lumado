import { fixture } from './fixture.mjs'
const server = await fixture({
  portOverride: Number(process.env.LUMADO_DEMO_PORT),
  s3: !!process.env.LUMADO_TEST_S3,
})
console.log(
  'Disposable local Lumado server. Open ' +
    server.origin +
    ' to set up an admin. Use Ctrl+C to discard demo data.',
)
process.once('SIGTERM', server.close)
process.once('SIGINT', server.close)
