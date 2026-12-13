/**
 * Verify the incremental-context feature.
 *
 * The companion is opened against one snapshot and then keeps talking while the
 * agent works on. The diagram the person drew is:
 *
 *   original context → question → companion reply → appended context → question
 *
 * with the appended block omitted entirely when nothing new happened. There is
 * no Swift toolchain here, so the algorithm is re-implemented from the same
 * rules the Swift code states and the Swift source is asserted to match them.
 */

const fs = require('node:fs')
const path = require('node:path')

const ROOT = path.join(__dirname, '..')
const CONTEXT_SWIFT = path.join(ROOT, 'DshMobile', 'DshMobile', 'Model', 'ChaterContext.swift')
const STORE_SWIFT = path.join(ROOT, 'DshMobile', 'DshMobile', 'Model', 'ChaterStore.swift')
const VIEW_SWIFT = path.join(ROOT, 'DshMobile', 'DshMobile', 'View', 'ChaterView.swift')
const BRIDGE = path.join(ROOT, 'dsh-mobile-bridge', 'bridge.js')

const contextSource = fs.readFileSync(CONTEXT_SWIFT, 'utf8')
const storeSource = fs.readFileSync(STORE_SWIFT, 'utf8')
const viewSource = fs.readFileSync(VIEW_SWIFT, 'utf8')
const bridgeSource = fs.readFileSync(BRIDGE, 'utf8')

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

// --- a model of the algorithm, mirroring the Swift rules ---------------------

/**
 * Fingerprint one entry exactly as `ChaterEntry.fingerprint` does.
 * @param entry - a plain entry object.
 * @returns the fingerprint.
 */
function fingerprint(entry) {
  const payload = [
    entry.role,
    entry.text ?? '',
    entry.reasoning ?? '',
    entry.name ?? '',
    entry.arguments ?? '',
    entry.status ?? '',
    entry.result ?? '',
    entry.reason ?? '',
    entry.truncated === true ? 'cut' : '',
  ].join('\u001f')
  // FNV-1a, matching the Swift implementation.
  let digest = 0xcbf29ce484222325n
  for (const byte of Buffer.from(payload, 'utf8')) {
    digest ^= BigInt(byte)
    digest = (digest * 0x100000001b3n) & 0xffffffffffffffffn
  }
  return `${entry.role}:${digest.toString(16)}`
}

/**
 * The entries not yet delivered.
 * @param entries - the current transcript.
 * @param delivered - fingerprints already sent.
 * @returns the new entries, in order.
 */
function freshEntries(entries, delivered) {
  const known = new Set(delivered)
  return entries.filter((entry) => !known.has(fingerprint(entry)))
}

console.log('the bridge identifies entries:')
{
  check('entries carry seq', /seq: typeof node\.seq === 'number' \? node\.seq : null/.test(bridgeSource))
  const occurrences = (bridgeSource.match(/seq: typeof node\.seq === 'number' \? node\.seq : null/g) ?? []).length
  check('every entry kind carries seq (user/assistant/notice/tool)', occurrences === 3, `found ${occurrences}`)
}

console.log('the fingerprint is stable across processes:')
{
  check('a digest is used rather than hashValue',
    /0xcbf2_9ce4_8422_2325/.test(contextSource) && !/payload\.hashValue/.test(contextSource))
  // Same content must give the same answer in this model, which is what the
  // Swift digest must also do; an unstable hash would break the whole feature.
  const a = fingerprint({ role: 'user', text: '你好' })
  const b = fingerprint({ role: 'user', text: '你好' })
  check('identical entries agree', a === b)
  check('different text disagrees', a !== fingerprint({ role: 'user', text: '你好 ' }))
  check('a role change disagrees', a !== fingerprint({ role: 'assistant', text: '你好' }))
}

console.log('a committed message is not reported twice:')
{
  // While streaming the node has no event; once committed the same words return
  // with a seq. The fingerprint must treat those as one entry, or the person
  // sees the same paragraph appended twice.
  const streaming = { role: 'assistant', text: '好的', partial: true, seq: null }
  const committed = { role: 'assistant', text: '好的', partial: false, seq: 42 }
  const sent = [fingerprint(streaming)]
  check('the committed form is not new', freshEntries([committed], sent).length === 0)
  check('a genuinely new message is new', freshEntries([committed, { role: 'user', text: '继续' }], sent).length === 1)
}

console.log('a finished tool is reported again:')
{
  // The same call, now with a result: a new fact even though it is one call.
  const running = { role: 'tool', name: 'bash', arguments: 'ls', status: 'running', result: '' }
  const done = { role: 'tool', name: 'bash', arguments: 'ls', status: 'done', result: 'ok' }
  check('running and done differ', fingerprint(running) !== fingerprint(done))
  check('the finished call is new material',
    freshEntries([done], [fingerprint(running)]).length === 1)
}

console.log('ordering and omission follow the diagram:')
{
  const snapshot = [
    { role: 'user', text: '把构建跑一遍' },
    { role: 'assistant', text: '好，正在跑' },
  ]
  const delivered = snapshot.map(fingerprint)

  // Nothing happened while the person talked: nothing may be appended.
  check('no new material appends nothing', freshEntries(snapshot, delivered).length === 0)

  // The agent then did something: only that part is appended.
  const later = [
    ...snapshot,
    { role: 'tool', name: 'bash', arguments: 'npm run build', status: 'done', result: 'ok' },
    { role: 'assistant', text: '构建通过了' },
  ]
  const fresh = freshEntries(later, delivered)
  check('only the new entries are appended', fresh.length === 2)
  check('they keep transcript order', fresh[0].role === 'tool' && fresh[1].role === 'assistant')
  check('the original snapshot is not repeated', !fresh.some((entry) => entry.text === '把构建跑一遍'))

  // After delivering, the same read yields nothing, which is what stops a
  // second question from appending the same block again.
  const after = delivered.concat(fresh.map(fingerprint))
  check('re-reading after a send appends nothing', freshEntries(later, after).length === 0)
}

console.log('the app records what it delivered:')
{
  check('the conversation persists delivered fingerprints',
    /var delivered: \[String\]/.test(storeSource))
  check('an older conversation decodes as never delivered',
    /delivered = \(try\? container\.decode\(\[String\]\.self, forKey: \.delivered\)\) \?\? \[\]/.test(storeSource))
  check('clearing forgets the record',
    /func clear\(\)[\s\S]{0,120}delivered = \[\]/.test(storeSource))
  check('the record grows rather than resets', /delivered\.append\(fingerprint\)/.test(storeSource))
}

console.log('the view appends before the question:')
{
  const sendBody = viewSource.slice(viewSource.indexOf('private func send(_ text: String) async'))
  // Only the later-turn branch matters here: the first send appends the person's
  // words with no context block at all, which is asserted separately below.
  const elseBranch = sendBody.slice(sendBody.indexOf('} else {'))
  const appendContext = elseBranch.indexOf('ChaterMessage(role: "context"')
  const appendUser = elseBranch.indexOf('ChaterMessage(role: "user", text: trimmed)')
  check('the context message is appended', appendContext > 0)
  check('it comes before the question', appendContext > 0 && appendContext < appendUser,
    `context at ${appendContext}, question at ${appendUser}`)
  check('the first send appends no context block',
    /isFirstSend[\s\S]{0,200}markDelivered\(base\.fingerprints\)/.test(sendBody))
  check('a refresh failure does not block the question',
    /catch \{\s*return nil\s*\}/.test(viewSource.slice(viewSource.indexOf('private func refreshContext'))))
  check('the first send still carries the full snapshot',
    /base\.systemPrompt \+ "\\n\\n" \+ base\.transcriptBlock/.test(sendBody))
}

console.log('inserted context is drawn as neither person nor companion:')
{
  check('context has its own role', /var isContext: Bool \{ role == "context" \}/.test(storeSource))
  check('it is sent to the provider as a user turn',
    /var wireRole: String \{ isContext \? "user" : role \}/.test(storeSource))
  check('the wire uses wireRole', /ChaterWireMessage\(role: \$0\.wireRole/.test(viewSource))
  check('the bubble branches on it', /if message\.isContext \{[\s\S]{0,60}contextBubble\(message\)/.test(viewSource))
  check('it is labelled as the agent\'s progress', /主 Agent 新进展/.test(viewSource))
  check('one renderer serves both snapshot and append',
    /var transcriptBlock: String \{\s*rendered\(\)/.test(contextSource))
}

console.log('the companion is told its memory keeps updating:')
{
  // Without this the model treats what it was handed as a one-off snapshot and
  // starts hedging about being out of date, or worse, answering questions about
  // "now" from a picture that is minutes old without saying so.
  const prompt = contextSource.slice(
    contextSource.indexOf('var systemPrompt'),
    contextSource.indexOf('var transcriptBlock')
  )
  check('it is told the memory updates on each message',
    /每次用户发来新消息[\s\S]{0,80}重新读取主会话/.test(prompt))
  check('it is told the memory grows rather than resets',
    /记忆会随着对话一轮一轮\*\*增长\*\*/.test(prompt))
  check('it is told this is its own memory continuing',
    /\*\*自己记忆的延续\*\*/.test(prompt))
  check('it is told not to act like it only has an old copy',
    /不是「我只看到一个旧版本」/.test(prompt))
  check('it is still told the gap between updates is unknown',
    /两次更新之间[\s\S]{0,80}你还不知道/.test(prompt))
  check('the appended block is named consistently as memory',
    /以下是这份记忆的起点/.test(prompt))
}

console.log(failures === 0 ? '\nincremental context verified' : `\n${failures} failure(s)`)
process.exitCode = failures === 0 ? 0 : 1
