/**
 * Verify the Session action and background helpers against mocked services.
 *
 * Each helper delegates to a service that owns the operation, so the test drives
 * the real functions with stand-ins and checks both the call that was made and
 * the result shape the phone expects. A missing service must report null rather
 * than throw, because a composition may not include that feature.
 */

const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')

const BRIDGE = path.join(__dirname, '..', 'dsh-mobile-bridge', 'bridge.js')
const source = fs.readFileSync(BRIDGE, 'utf8')

/**
 * Cut a top-level function out of the plugin source, keeping `async`.
 * @param name - the function name.
 * @returns its source text.
 */
function take(name) {
  const start = source.search(new RegExp(`(?:async )?function ${name}\\(`))
  if (start < 0) throw new Error(`missing ${name}`)
  const bodyStart = source.indexOf('{', start)
  let depth = 0
  for (let index = bodyStart; index < source.length; index += 1) {
    if (source[index] === '{') depth += 1
    else if (source[index] === '}') {
      depth -= 1
      if (depth === 0) return source.slice(start, index + 1)
    }
  }
  throw new Error(`unterminated ${name}`)
}

const harness = `
${take('sessionAction')}
${take('pinnedSessionIds')}
${take('jobList')}
module.exports = { sessionAction, pinnedSessionIds, jobList }
`

const harnessPath = path.join(os.tmpdir(), `dsh-actions-${process.pid}.cjs`)
fs.writeFileSync(harnessPath, harness, 'utf8')
const api = require(harnessPath)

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

/**
 * Build a context exposing the given services by name.
 * @param services - map of service key to value.
 * @returns a plugin context stand-in.
 */
function makeContext(services) {
  return {
    logger: { warn() {}, info() {} },
    get: (name) => services[name],
  }
}

;(async () => {
  console.log('archive:')
  {
    const calls = []
    const registry = {
      archiveSession: async (id, options) => { calls.push(['archive', id, options]) },
      unarchiveSession: async (id) => { calls.push(['unarchive', id]) },
    }
    const ctx = makeContext({ workspaceRegistry: registry })
    const result = await api.sessionAction(ctx, {}, 'session-1', 'archive')
    check('archive reports archived', result?.archived === true)
    check('archive stops running work', calls[0][2]?.stopActivity === true)

    const undone = await api.sessionAction(ctx, {}, 'session-1', 'unarchive')
    check('unarchive reports not archived', undone?.archived === false)
    check('unarchive called the registry', calls[1][0] === 'unarchive')
  }

  console.log('pin:')
  {
    const calls = []
    const ctx = makeContext({
      workspaceRegistry: {
        pinSession: async (id) => { calls.push(['pin', id]) },
        unpinSession: async (id) => { calls.push(['unpin', id]) },
      },
    })
    const pinned = await api.sessionAction(ctx, {}, 's1', 'pin')
    check('pin reports pinned', pinned?.pinned === true)
    const unpinned = await api.sessionAction(ctx, {}, 's1', 'unpin')
    check('unpin reports not pinned', unpinned?.pinned === false)
    check('both registry calls made', calls.length === 2)
  }

  console.log('fork:')
  {
    const ctx = makeContext({})
    const controller = {
      fork: async (request) => ({ sessionId: `fork-of-${request.sessionId}` }),
    }
    const result = await api.sessionAction(ctx, controller, 's1', 'fork')
    check('fork returns the new id', result?.sessionId === 'fork-of-s1', `got ${result?.sessionId}`)
  }

  console.log('degradation:')
  {
    const ctx = makeContext({})
    check('archive without a registry returns null',
      (await api.sessionAction(ctx, {}, 's1', 'archive')) === null)
    check('unknown action returns null',
      (await api.sessionAction(ctx, {}, 's1', 'explode')) === null)
    check('no registry means nothing pinned', api.pinnedSessionIds(ctx).size === 0)
    check('no jobs service means an empty list', api.jobList(ctx).length === 0)
  }

  console.log('pinned ids:')
  {
    const ctx = makeContext({
      workspaceRegistry: { pinnedSessionIds: ['a', 'b'] },
    })
    const ids = api.pinnedSessionIds(ctx)
    check('pinned ids read', ids.has('a') && ids.has('b') && ids.size === 2)
  }

  console.log('jobs:')
  {
    const ctx = makeContext({
      jobs: {
        list: () => [
          { id: 'j1', kind: 'bash', status: 'running', startedAt: 1, description: 'run' },
          { id: 'j2' },
        ],
      },
    })
    const jobs = api.jobList(ctx)
    check('jobs listed', jobs.length === 2)
    check('fields preserved', jobs[0].kind === 'bash' && jobs[0].status === 'running')
    check('missing fields become null', jobs[1].kind === null && jobs[1].status === null)
  }
})()
  .catch((error) => {
    failures += 1
    console.log(`  FAIL unexpected error — ${error?.message ?? error}`)
  })
  .finally(() => {
    fs.rmSync(harnessPath, { force: true })
    console.log(failures === 0 ? '\nsession actions verified' : `\n${failures} failure(s)`)
    process.exitCode = failures === 0 ? 0 : 1
  })
