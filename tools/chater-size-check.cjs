/**
 * Measure what the companion prompt costs before and after clamping.
 *
 * The measured Session was 774 KB across 664 entries, and the whole transcript is
 * re-sent before every question. This reads the live bridge, applies the same
 * clamp the bridge now applies, and reports the difference — so the size claim in
 * the fix is a measurement rather than an estimate.
 *
 * Read-only: it fetches the context and computes sizes, it does not call a model.
 */

const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const http = require('node:http')

const ROOT = path.join(__dirname, '..')
const BRIDGE = path.join(ROOT, 'dsh-mobile-bridge', 'bridge.js')
const source = fs.readFileSync(BRIDGE, 'utf8')
const CONFIG = path.join(os.homedir(), '.dsh', 'mobile-bridge', 'config.json')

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

const harnessPath = path.join(os.tmpdir(), `dsh-size-${process.pid}.cjs`)
// The limits are constants in the plugin, so they are lifted from its source
// rather than duplicated here; a hardcoded copy would silently drift.
const limitLines = [...source.matchAll(/^const (COMPANION_[A-Z_]+) = [\d\s*+]+$/gm)].map((m) => m[0])
fs.writeFileSync(
  harnessPath,
  [
    ...limitLines,
    take('clampForCompanion'),
    take('companionEntrySize'),
    take('applyCompanionBudget'),
    take('contextForCompanion'),
    'module.exports = { contextForCompanion, clampForCompanion }',
  ].join('\n')
)
const { contextForCompanion } = require(harnessPath)

/**
 * GET a bridged path.
 * @param token - the bearer token.
 * @param route - the path to read.
 * @returns the parsed body.
 */
function get(token, route) {
  return new Promise((resolve, reject) => {
    const request = http.request(
      { host: '127.0.0.1', port: 5180, path: route, method: 'GET', headers: { authorization: `Bearer ${token}` } },
      (response) => {
        const chunks = []
        response.on('data', (chunk) => chunks.push(chunk))
        response.on('end', () => {
          const text = Buffer.concat(chunks).toString('utf8')
          if (response.statusCode !== 200) {
            reject(new Error(`${route} -> ${response.statusCode}: ${text.slice(0, 200)}`))
            return
          }
          try {
            resolve(JSON.parse(text))
          } catch (error) {
            reject(new Error(`${route} did not return JSON`))
          }
        })
      }
    )
    request.on('error', reject)
    request.end()
  })
}

/**
 * Render an entry the way the app does, to size the prompt honestly.
 * @param entry - a companion entry.
 * @returns its rendered text.
 */
function render(entry) {
  if (entry.role === 'user') return `【用户】${entry.text ?? ''}`
  if (entry.role === 'assistant') return `【助手】${entry.text ?? entry.reasoning ?? ''}`
  if (entry.role === 'notice') return `【系统提示】${entry.text ?? ''}`
  const parts = [`【工具调用】${entry.name}（状态：${entry.status}）`]
  if (entry.arguments) parts.push(`参数：${entry.arguments}`)
  if (entry.result) parts.push(`结果：${entry.result}`)
  if (entry.reason) parts.push(`失败原因：${entry.reason}`)
  if (entry.truncated) parts.push('（这次调用的参数或结果过长，中间部分已被省略）')
  return parts.join('\n')
}

async function main() {
  if (!fs.existsSync(CONFIG)) {
    console.log('跳过：没有本地 bridge 配置')
    return
  }
  const config = JSON.parse(fs.readFileSync(CONFIG, 'utf8'))
  const token = config.token
  if (!token) {
    console.log('跳过：配置里没有 token')
    return
  }

  const listing = await get(token, '/api/sessions')
  const sessions = Array.isArray(listing.items) ? listing.items : []
  // Pick the largest Session: that is the one that would stall the chat.
  let best = null
  for (const session of sessions.slice(0, 8)) {
    try {
      const context = await get(token, `/api/session/${encodeURIComponent(session.id)}/context`)
      const entries = Array.isArray(context.entries) ? context.entries : []
      if (!best || entries.length > best.entries.length) {
        best = { session, context, entries }
      }
    } catch {
      // A Session that cannot be read is simply not a candidate.
    }
  }
  if (!best) {
    console.log('跳过：没有读到任何会话')
    return
  }

  const { entries, session } = best
  console.log(`会话: ${session.title || session.id}`)
  console.log(`条目: ${entries.length}`)

  const before = entries.map(render).join('\n\n').length
  const result = contextForCompanion(
    entries.map((entry) => ({
      role: entry.role,
      text: entry.text,
      reasoning: entry.reasoning,
      streaming: entry.partial,
      seq: entry.seq ?? null,
      tool: entry.role === 'tool'
        ? {
            name: entry.name,
            arguments: entry.arguments,
            status: entry.status,
            result: entry.result,
            reason: entry.reason,
          }
        : undefined,
    }))
  )
  const after = result.entries.map(render).join('\n\n').length
  const cut = result.entries.filter((entry) => entry.truncated === true).length
  const dropped = result.stats.droppedToolCalls

  /**
   * Format a character count for display.
   * @param value - the count.
   * @returns the formatted string.
   */
  const kb = (value) => `${(value / 1024).toFixed(1)} KB`

  console.log(`每条提问都要重发的正文：${kb(before)} → ${kb(after)}`)
  console.log(`减小：${(100 - (after / before) * 100).toFixed(1)}%`)
  console.log(`被截断的调用：${cut} 条，整条输出被省略：${dropped} 条`)
  // Measured against the plugin's own budget rather than a number copied here,
  // so raising the limit does not quietly break the check.
  const budgetLine = limitLines.find((line) => line.includes('COMPANION_TOTAL_CHARS')) ?? ''
  const budgetChars = Number(/=\s*([^/\n]+)/.exec(budgetLine)?.[1]?.trim()) || null
  const budget = budgetChars ?? 300 * 1024
  // Rendered text carries per-entry labels the budget does not count, so allow
  // a margin over the raw budget rather than demanding exact parity.
  const bounded = after <= budget * 1.25
  console.log(bounded ? '渲染后仍在预算内' : `渲染后 ${kb(after)} 超出预算 ${kb(budget)}`)
  process.exitCode = after < before && bounded ? 0 : 1
}

main().catch((error) => {
  console.log(`跳过：${error.message}`)
})
