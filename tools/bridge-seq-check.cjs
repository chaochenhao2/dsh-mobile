/**
 * Exercise contextForCompanion against realistic nodes.
 *
 * The check scripts assert that the field is written; this runs the real
 * function to confirm it comes out populated, and that the identity survives the
 * transition that matters: a tool call that was running and has now finished
 * keeps its seq, so the app can tell "same call, new result" from "another call".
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

const harnessPath = path.join(os.tmpdir(), `dsh-seq-${process.pid}.cjs`)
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
const { contextForCompanion, clampForCompanion } = require(harnessPath)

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

console.log('seq is carried from the transcript:')
{
  const nodes = [
    { role: 'user', seq: 3, text: '跑一下构建' },
    { role: 'tool', seq: 4, tool: { name: 'bash', arguments: '{"cmd":"npm run build"}', status: 'running', result: '' } },
    { role: 'assistant', seq: null, text: '正在跑', streaming: true },
  ]
  const { entries, stats } = contextForCompanion(nodes)
  check('every entry has the field', entries.every((entry) => 'seq' in entry))
  check('the user message keeps its event', entries[0].seq === 3)
  check('the tool keeps its event', entries[1].seq === 4)
  check('the live message has no event yet', entries[1 + 1].seq === null)
  check('the live message is flagged partial', entries[2].partial === true)
  check('the tool is counted as running', stats.runningTools === 1)
}

console.log('a finished tool keeps its identity:')
{
  // Same call, before and after its result arrives.
  const running = contextForCompanion([
    { role: 'tool', seq: 7, tool: { name: 'bash', arguments: 'ls', status: 'running', result: '' } },
  ]).entries[0]
  const done = contextForCompanion([
    { role: 'tool', seq: 7, tool: { name: 'bash', arguments: 'ls', status: 'done', result: 'a.txt' } },
  ]).entries[0]
  check('the event is unchanged', running.seq === done.seq)
  check('the result arrived', done.result === 'a.txt' && running.result === '')
  check('the status moved', running.status === 'running' && done.status === 'done')
  check('nothing is counted as running now',
    contextForCompanion([
      { role: 'tool', seq: 7, tool: { name: 'bash', arguments: 'ls', status: 'done', result: 'a.txt' } },
    ]).stats.runningTools === 0)
}

console.log('empty and odd nodes do not produce entries:')
{
  check('an empty message is skipped', contextForCompanion([{ role: 'user', seq: 1, text: '' }]).entries.length === 0)
  check('a missing seq becomes null',
    contextForCompanion([{ role: 'user', text: 'hi' }]).entries[0].seq === null)
  check('nothing at all is safe', contextForCompanion([]).entries.length === 0)
  check('the tool record is kept in full',
    contextForCompanion([
      { role: 'tool', seq: 9, tool: { name: 'bash', arguments: '{"cmd":"x"}', status: 'failed', result: '', reason: '退出码 1' } },
    ]).entries[0].reason === '退出码 1')
}

console.log('long tool output is clamped:')
{
  // One real Session carried 774 KB of context with a single 13.8k-character
  // tool result. The companion re-sends all of it before every question, so
  // unbounded output is paid on each send and stalled the phone.
  const huge = 'x'.repeat(20000)
  const { entries } = contextForCompanion([
    { role: 'tool', seq: 1, tool: { name: 'bash', arguments: '{"cmd":"cat log"}', status: 'done', result: huge } },
  ])
  const entry = entries[0]
  check('the result is cut down', entry.result.length < 2100, `got ${entry.result.length}`)
  check('it is marked truncated', entry.truncated === true)
  check('the cut says how much went', /省略 \d+ 字/.test(entry.result))
  check('short output is left alone', clampForCompanion('abc', 100).truncated === false)
  check('short output is unchanged', clampForCompanion('abc', 100).text === 'abc')
}

fs.unlinkSync(harnessPath)

console.log(failures === 0 ? '\nseq verified' : `\n${failures} failure(s)`)
process.exitCode = failures === 0 ? 0 : 1
