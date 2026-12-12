/**
 * Prove the scope checker still catches the bug it exists for.
 *
 * A checker that has just been loosened must be shown to still fail on broken
 * input; otherwise "all checks passed" only means "the check stopped looking".
 */

const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const { execFileSync } = require('node:child_process')

const scratch = path.join(os.tmpdir(), `dsh-scope-${process.pid}`)
fs.mkdirSync(scratch, { recursive: true })

/**
 * Run the checker against an inline source.
 * @param name - label for the case.
 * @param body - the JavaScript to check.
 * @returns whether the checker passed.
 */
function passes(name, body) {
  const file = path.join(scratch, `${name}.js`)
  fs.writeFileSync(file, body, 'utf8')
  try {
    execFileSync(process.execPath, [path.join(__dirname, 'settings-scope-check.cjs')], {
      env: { ...process.env, DSH_SCOPE_TARGET: file },
      stdio: 'pipe',
    })
    return true
  } catch {
    return false
  }
}

let failures = 0
/**
 * Record one assertion.
 * @param label - what is being checked.
 * @param ok - whether it held.
 */
function check(label, ok) {
  if (!ok) failures += 1
  console.log(`  ${ok ? 'ok  ' : 'FAIL'} ${label}`)
}

// Must fail: the value is used but never received.
check('a missing parameter is caught', !passes('missing', `
function writer(res, other) {
  return deliver(res, settings)
}
`))

// Must fail: a call that passes the value is not a declaration of it.
check('passing the value is not declaring it', !passes('passed', `
function writer(res) {
  return corsHeaders(settings, origin)
}
`))

// Must fail: origin is used as a bare identifier.
check('a missing origin is caught', !passes('origin', `
function writer(res, settings) {
  return settings.x + origin
}
`))

// Must pass: both are parameters.
check('declared parameters pass', passes('ok', `
function writer(res, settings, origin) {
  return corsHeaders(settings, origin)
}
`))

// Must pass: the watched word appears only in prose.
check('prose in a string is ignored', passes('prose', `
function writer(res, settings, origin) {
  return fail(res, 'Cross-origin access is refused', settings)
}
`))

// Must pass: the same prose split across a ternary's two lines.
check('a string split across a ternary is ignored', passes('ternary', `
function writer(res, settings) {
  return fail(res, settings.auth === 'token'
    ? 'Send the token as a header.'
    : 'Cross-origin access to an open bridge is refused.')
}
`))

// Must pass: a comment mentions the word.
check('a comment is ignored', passes('comment', `
function writer(res, settings) {
  // the origin is checked elsewhere
  return fail(res, settings)
}
`))

fs.rmSync(scratch, { recursive: true, force: true })
console.log(failures === 0 ? '\nscope checker still discriminates' : `\n${failures} failure(s)`)
process.exitCode = failures === 0 ? 0 : 1
