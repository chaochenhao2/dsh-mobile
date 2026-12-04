/**
 * Guard the archived-set source.
 *
 * Archival is a registry-global set. `workspace.sessionIds` lists the Sessions a
 * workspace owns and deliberately keeps archived ones, so reading it as the
 * archive list marks nearly every Session archived — which is exactly the bug
 * this check exists to prevent.
 */

const fs = require('node:fs')

const path = 'dsh-mobile-bridge/bridge.js'
const source = fs.readFileSync(path, 'utf8')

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

// Extract the function body so the assertions read the real implementation.
const start = source.indexOf('function archivedSessionIds(')
if (start < 0) throw new Error('archivedSessionIds not found')
const bodyStart = source.indexOf('{', start)
let depth = 0
let end = -1
for (let index = bodyStart; index < source.length; index += 1) {
  if (source[index] === '{') depth += 1
  else if (source[index] === '}') {
    depth -= 1
    if (depth === 0) { end = index + 1; break }
  }
}
const body = source.slice(start, end)

console.log('archived source:')
check('reads the registry archive set', /registry\.archivedSessionIds/.test(body))
check('does not treat workspace membership as archival', !/workspace\.sessionIds/.test(body))
check('does not iterate workspaces', !/registry\.list\(\)/.test(body))
check('returns a Set', /new Set\(/.test(body))

console.log('delegation flag:')
check('subagent detected from origin', /origin === 'subagent'/.test(source))
check('subagent falls back to parent link', /parentSessionId/.test(source))

console.log(failures === 0 ? '\narchive source verified' : `\n${failures} failure(s)`)
process.exitCode = failures === 0 ? 0 : 1
