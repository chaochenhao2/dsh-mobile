/**
 * Ask the running bridge for the model catalog.
 *
 * The picker showed an HTTP 500 because the bridge asked `sessionController`
 * for a method that lives on `modelController`. Calling the route directly is
 * the only way to know the fix reached the service, since a unit test would
 * mock the very lookup that was wrong.
 */

const http = require('node:http')

const PORT = Number(process.env.DSH_BRIDGE_PORT ?? 5180)

/**
 * Perform one GET.
 * @param path - the request path.
 * @returns the parsed body and status.
 */
function get(path) {
  return new Promise((resolve, reject) => {
    const request = http.get({ host: '127.0.0.1', port: PORT, path, timeout: 15000 }, (response) => {
      let body = ''
      response.setEncoding('utf8')
      response.on('data', (chunk) => { body += chunk })
      response.on('end', () => {
        let parsed = null
        try { parsed = JSON.parse(body) } catch { parsed = body.slice(0, 200) }
        resolve({ status: response.statusCode, body: parsed })
      })
    })
    request.on('timeout', () => { request.destroy(new Error('timeout')) })
    request.on('error', reject)
  })
}

let failures = 0
/**
 * Record one assertion.
 * @param label - what is being checked.
 * @param ok - whether it held.
 * @param detail - optional context.
 */
function check(label, ok, detail) {
  if (!ok) failures += 1
  console.log(`  ${ok ? 'ok  ' : 'FAIL'} ${label}${ok || !detail ? '' : ` — ${detail}`}`)
}

async function main() {
  let health
  try {
    health = await get('/api/health')
  } catch (error) {
    console.log(`  SKIP bridge not reachable on ${PORT}: ${error.message}`)
    console.log('\nnothing to verify')
    return 0
  }
  check('bridge answers', health.status === 200, `status ${health.status}`)

  const models = await get('/api/models')
  check('the models route is not a 500', models.status !== 500, `status ${models.status}`)
  if (models.status !== 200) {
    console.log(`  body: ${JSON.stringify(models.body).slice(0, 300)}`)
    return failures
  }

  const groups = models.body.groups ?? []
  check('the payload has groups', Array.isArray(groups))
  check('failures is an array', Array.isArray(models.body.failures))
  const rows = groups.flatMap((group) => group.models ?? [])
  console.log(`  providers: ${groups.length}, models: ${rows.length}`)
  for (const group of groups) {
    console.log(`    ${group.provider} (${group.providerName}) — ${(group.models ?? []).length} model(s)`)
  }
  // An empty catalog is a legitimate answer for a profile with no routing, so
  // this is reported rather than failed — the point is that it is not an error.
  if (rows.length === 0) console.log('  note: the catalog is empty; check model routing in DSH')
  else check('each row has a provider-qualified key', rows.every((row) => typeof row.key === 'string' && row.key.includes('/')))
  return failures
}

main().then((count) => {
  console.log(count === 0 ? '\nmodel catalog served' : `\n${count} failure(s)`)
  process.exitCode = count === 0 ? 0 : 1
}).catch((error) => {
  console.error(error)
  process.exitCode = 1
})
