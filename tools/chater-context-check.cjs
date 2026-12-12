/**
 * Verify what the companion receives from the bridge.
 *
 * The companion is told it cannot act, so the material it gets must not contain
 * tool payloads — handing it output it cannot reproduce invites invention. What
 * it must keep is the fact that something is still running, because that is the
 * one thing a companion can say that the person cannot already see.
 */

const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')

const BRIDGE = path.join(__dirname, '..', 'dsh-mobile-bridge', 'bridge.js')
const source = fs.readFileSync(BRIDGE, 'utf8')

/**
 * Cut a top-level function out of the plugin source.
 * @param name - the function name.
 * @returns its source text.
 */
function take(name) {
  const start = source.search(new RegExp(`function ${name}\\(`))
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

const harnessPath = path.join(os.tmpdir(), `dsh-companion-${process.pid}.cjs`)
fs.writeFileSync(harnessPath, `${take('contextForCompanion')}\nmodule.exports = { contextForCompanion }\n`)
const { contextForCompanion } = require(harnessPath)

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

console.log('tool removal:')
{
  const result = contextForCompanion([
    { role: 'user', text: 'run the tests' },
    {
      role: 'tool',
      tool: { name: 'bash', arguments: '{"command":"npm test"}', status: 'done', result: 'SECRET OUTPUT' },
    },
    { role: 'assistant', text: 'Tests pass.' },
  ])
  const serialized = JSON.stringify(result.entries)
  check('tool result is gone', !serialized.includes('SECRET OUTPUT'))
  check('tool arguments are gone', !serialized.includes('npm test'))
  check('the call is counted', result.stats.toolCalls === 1 && result.stats.droppedToolCalls === 1)
  check('user and assistant survive', result.stats.messages === 2)
}

console.log('running tools:')
{
  const result = contextForCompanion([
    { role: 'user', text: 'go' },
    { role: 'tool', tool: { name: 'bash', arguments: '{}', status: 'running', result: null } },
  ])
  check('running count reported', result.stats.runningTools === 1)
  const entry = result.entries.find((candidate) => candidate.role === 'tool')
  check('running call keeps its name', entry?.name === 'bash')
  check('running call says it is still running', entry?.status === 'still running')
  check('a finished call is not listed', contextForCompanion([
    { role: 'tool', tool: { name: 'bash', status: 'done', result: 'x' } },
  ]).entries.length === 0)
}

console.log('live message:')
{
  const result = contextForCompanion([
    { role: 'assistant', text: 'I am halfway through', reasoning: 'thinking', streaming: true },
  ])
  const entry = result.entries[0]
  check('partial text is kept', entry.text === 'I am halfway through')
  check('partial is flagged', entry.partial === true)
  check('reasoning is kept', entry.reasoning === 'thinking')
  check('a committed message is not partial', contextForCompanion([
    { role: 'assistant', text: 'done', streaming: false },
  ]).entries[0].partial === false)
}

console.log('skipping empties:')
{
  const result = contextForCompanion([
    { role: 'notice', text: 'context injected' },
    { role: 'assistant', text: '', reasoning: '' },
    { role: 'user', text: '' },
    { role: 'tool', tool: { name: 'x', status: 'done', result: 'y' } },
  ])
  check('empty messages skipped', result.stats.messages === 0)
  check('notice kept', result.entries.some((entry) => entry.role === 'notice'))
  check('tool not turned into a message', !result.entries.some((entry) => entry.role === 'tool'))
}

console.log('robustness:')
{
  check('empty input is safe', contextForCompanion([]).entries.length === 0)
  check('null node is skipped', contextForCompanion([null, undefined]).entries.length === 0)
  check('missing tool object is safe', contextForCompanion([{ role: 'tool' }]).stats.toolCalls === 1)
}

fs.rmSync(harnessPath, { force: true })
console.log(failures === 0 ? '\ncompanion context verified' : `\n${failures} failure(s)`)
process.exitCode = failures === 0 ? 0 : 1
