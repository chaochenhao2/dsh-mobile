/**
 * Verify the model catalog adapter.
 *
 * The picker answered 500 because the adapter asked the Session service for a
 * method that lives on `modelController`. Two things must now hold: the adapter
 * resolves the right service, and it always returns a shape the app can decode
 * even when that service is missing.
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

const harnessPath = path.join(os.tmpdir(), `dsh-catalog-${process.pid}.cjs`)
fs.writeFileSync(harnessPath, `${take('modelCatalogFor')}\nmodule.exports = { modelCatalogFor }\n`)
const { modelCatalogFor } = require(harnessPath)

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
 * Build a fake plugin context.
 * @param services - what `ctx.get` should return.
 * @returns the fake context.
 */
function fakeContext(services) {
  return {
    get: (name) => services[name],
    logger: { warn: () => {} },
  }
}

/**
 * Assert the payload decodes as the app expects.
 * @param payload - the adapter result.
 * @returns whether every required key is present and typed.
 */
function decodable(payload) {
  const selection = payload.default
  return selection !== null
    && typeof selection === 'object'
    && typeof selection.provider === 'string'
    && typeof selection.model === 'string'
    && (selection.reasoningEffort === null || typeof selection.reasoningEffort === 'string')
    && Array.isArray(payload.groups)
    && Array.isArray(payload.failures)
}

async function main() {
  console.log('the right service is used:')
  {
    check('the adapter reads modelController', /ctx\.get\('modelController'\)/.test(take('modelCatalogFor')))
    check('the adapter does not read sessionController', !/sessionController/.test(take('modelCatalogFor')))
    check('no stale modelCatalog call', !source.includes('controller.modelCatalog()'))
  }

  console.log('a missing service degrades:')
  {
    const payload = await modelCatalogFor(fakeContext({}))
    check('it does not throw', true)
    check('the shape is decodable', decodable(payload), JSON.stringify(payload))
    check('groups are empty', payload.groups.length === 0)
    check('failures are empty', payload.failures.length === 0)
  }

  console.log('a service without catalog degrades:')
  {
    const payload = await modelCatalogFor(fakeContext({ modelController: {} }))
    check('it does not throw', true)
    check('the shape is decodable', decodable(payload))
  }

  console.log('a live catalog is adapted:')
  {
    const payload = await modelCatalogFor(fakeContext({
      modelController: {
        catalog: async () => ({
          default: { provider: 'deepseek', model: 'chat', reasoningEffort: 'high' },
          routableProviders: ['deepseek'],
          groups: [{
            id: 'deepseek',
            name: 'DeepSeek',
            models: [{
              id: 'chat',
              name: 'DeepSeek Chat',
              description: 'fast',
              reasoning: {
                efforts: [{ id: 'high', name: 'High', description: 'slower' }],
                defaultEffort: 'high',
              },
            }],
          }],
          failures: [{ id: 'other', name: 'Other', message: 'offline' }],
        }),
      },
    }))
    check('the shape is decodable', decodable(payload))
    check('the provider is carried', payload.groups[0].provider === 'deepseek')
    check('the provider name is carried', payload.groups[0].providerName === 'DeepSeek')
    check('the row key is qualified', payload.groups[0].models[0].key === 'deepseek/chat')
    check('reasoning efforts survive', payload.groups[0].models[0].reasoning.efforts.length === 1)
    check('the default survives', payload.default.model === 'chat')
    check('failures survive', payload.failures.length === 1)
  }

  console.log('a catalog with no default still decodes:')
  {
    const payload = await modelCatalogFor(fakeContext({
      modelController: { catalog: async () => ({ groups: [], failures: [] }) },
    }))
    check('the shape is decodable', decodable(payload), JSON.stringify(payload.default))
    check('an absent default becomes empty strings',
      payload.default.provider === '' && payload.default.model === '')
  }

  console.log('a model with no reasoning is marked absent:')
  {
    const payload = await modelCatalogFor(fakeContext({
      modelController: {
        catalog: async () => ({
          default: { provider: 'p', model: 'm' },
          groups: [{ id: 'p', name: 'P', models: [{ id: 'm', name: 'M' }] }],
          failures: [],
        }),
      },
    }))
    check('reasoning is null rather than an empty object',
      payload.groups[0].models[0].reasoning === null)
  }

  fs.rmSync(harnessPath, { force: true })
}

main().then(() => {
  console.log(failures === 0 ? '\nmodel catalog adapter verified' : `\n${failures} failure(s)`)
  process.exitCode = failures === 0 ? 0 : 1
}).catch((error) => {
  console.error(error)
  process.exitCode = 1
})
