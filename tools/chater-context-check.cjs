/**
 * Verify what the companion receives from the bridge.
 *
 * Two separate things must hold, and they are easy to conflate: the record of
 * what tools did is kept in full, and the companion's own toolset is empty.
 * Dropping the record would leave nothing specific to talk about; keeping the
 * ability would let a companion promise work it cannot do.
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
// The clipper and its limits are lifted along with the function that uses them;
// without them the extracted source cannot run.
fs.writeFileSync(
  harnessPath,
  [
    take('clampForCompanion'),
    'const COMPANION_TOOL_ARGUMENT_CHARS = 600',
    'const COMPANION_TOOL_RESULT_CHARS = 2000',
    'const COMPANION_SHRUNK_RESULT_CHARS = 400',
    'const COMPANION_SHRUNK_ARGUMENT_CHARS = 160',
    'const COMPANION_TOTAL_CHARS = 380 * 1024',
    take('companionEntrySize'),
    take('applyCompanionBudget'),
    take('contextForCompanion'),
    'module.exports = { contextForCompanion, clampForCompanion }',
  ].join('\n')
)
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

console.log('the record is kept in full:')
{
  const result = contextForCompanion([
    { role: 'user', text: 'run the tests' },
    {
      role: 'tool',
      tool: {
        name: 'bash',
        arguments: '{"command":"npm test"}',
        status: 'done',
        result: 'Tests pass, 42 assertions',
      },
    },
    { role: 'assistant', text: 'Tests pass.' },
  ])
  const entry = result.entries.find((candidate) => candidate.role === 'tool')
  check('the call is present', entry !== undefined)
  check('the name survives', entry?.name === 'bash')
  check('the arguments survive', entry?.arguments === '{"command":"npm test"}')
  check('the result survives', entry?.result === 'Tests pass, 42 assertions')
  check('the status survives', entry?.status === 'done')
  check('nothing was dropped', result.stats.droppedToolCalls === 0)
  check('the call is counted', result.stats.toolCalls === 1)
  check('user and assistant survive', result.stats.messages === 2)
}

console.log('a failed call keeps its reason:')
{
  const result = contextForCompanion([
    {
      role: 'tool',
      tool: { name: 'read', arguments: '{}', status: 'error', result: 'ENOENT', reason: 'not-found' },
    },
  ])
  const entry = result.entries.find((candidate) => candidate.role === 'tool')
  check('the error result survives', entry?.result === 'ENOENT')
  check('the reason survives', entry?.reason === 'not-found')
  check('the status is error', entry?.status === 'error')
}

console.log('running calls:')
{
  const result = contextForCompanion([
    { role: 'tool', tool: { name: 'bash', arguments: '{}', status: 'running', result: null } },
    { role: 'tool', tool: { name: 'grep', arguments: '{}', status: 'done', result: 'x' } },
  ])
  check('two calls are present', result.entries.filter((entry) => entry.role === 'tool').length === 2)
  check('running count reported', result.stats.runningTools === 1)
  check('a running call reports no result', result.entries[0].result === '')
  check('a finished call is still listed', result.entries[1].status === 'done')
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
  ])
  check('empty messages skipped', result.stats.messages === 0)
  check('notice kept', result.entries.some((entry) => entry.role === 'notice'))
}

console.log('robustness:')
{
  check('empty input is safe', contextForCompanion([]).entries.length === 0)
  check('null node is skipped', contextForCompanion([null, undefined]).entries.length === 0)
  check('missing tool object is safe', contextForCompanion([{ role: 'tool' }]).stats.toolCalls === 1)
  check('partial tool object yields empty strings',
    contextForCompanion([{ role: 'tool' }]).entries[0].arguments === '')
}

fs.rmSync(harnessPath, { force: true })
console.log(failures === 0 ? '\ncompanion context verified' : `\n${failures} failure(s)`)
process.exitCode = failures === 0 ? 0 : 1
