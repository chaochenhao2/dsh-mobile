/**
 * Cross-check the Chater types across files.
 *
 * Three files were written against each other's interfaces, so a renamed method
 * or a changed signature compiles nowhere but is invisible to a structural
 * check. This reads the actual declarations and compares them to the call sites.
 */

const fs = require('node:fs')
const path = require('node:path')

const root = path.join(__dirname, '..', 'DshMobile', 'DshMobile')
const files = {
  context: path.join(root, 'Model', 'ChaterContext.swift'),
  store: path.join(root, 'Model', 'ChaterStore.swift'),
  client: path.join(root, 'Model', 'ChaterClient.swift'),
  provider: path.join(root, 'Model', 'ProviderStore.swift'),
  view: path.join(root, 'View', 'ChaterView.swift'),
  providersView: path.join(root, 'View', 'ProvidersView.swift'),
  chatView: path.join(root, 'View', 'ChatView.swift'),
  composer: path.join(root, 'View', 'ChaterComposer.swift'),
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

const read = (key) => fs.readFileSync(files[key], 'utf8')

console.log('declarations:')
{
  const context = read('context')
  const store = read('store')
  const client = read('client')
  const provider = read('provider')

  check('ChaterContext has systemPrompt', /var systemPrompt: String/.test(context))
  check('ChaterContext has transcriptBlock', /var transcriptBlock: String/.test(context))
  check('ChaterContext has displayTitle', /var displayTitle: String/.test(context))
  check('ChaterStats has statusLine', /var statusLine: String/.test(context))
  check('ChaterStats has messageCount', /var messageCount: Int/.test(context))
  check('ChaterStats has toolCount', /var toolCount: Int/.test(context))
  check('ChaterStats has runningCount', /var runningCount: Int/.test(context))
  check('ChaterEntry keeps arguments', /let arguments: String\?/.test(context))
  check('ChaterEntry keeps result', /let result: String\?/.test(context))
  check('ChaterEntry keeps reason', /let reason: String\?/.test(context))
  check('ChaterEntry has statusLabel', /var statusLabel: String/.test(context))

  check('ChaterStore has open', /func open\(sessionId: String, title: String\)/.test(store))
  check('ChaterStore has append', /func append\(_ message: ChaterMessage\)/.test(store))
  check('ChaterStore has appendToLastAssistant', /func appendToLastAssistant\(_ delta: String\)/.test(store))
  check('ChaterStore has clear', /func clear\(\)/.test(store))
  check('ChaterStore has isEmpty', /var isEmpty: Bool/.test(store))

  check('ChaterClient init takes provider and model',
    /init\(provider: APIProvider, model: String\)/.test(client))
  check('ChaterClient stream signature',
    /func stream\(messages: \[ChaterWireMessage\], onDelta: @escaping \(String\) -> Void\) async throws/.test(client))
  check('ChaterClient has fetchModels', /static func fetchModels\(provider: APIProvider\) async throws -> \[String\]/.test(client))
  check('ChaterClient has composeURL', /static func composeURL\(base: String, path: String\) -> URL\?/.test(client))

  check('ProviderStore is shared', /static let shared = ProviderStore\(\)/.test(provider))
  check('ProviderStore has selectedProvider()', /func selectedProvider\(\) -> APIProvider\?/.test(provider))
  check('ProviderStore has keyIsUsable', /func keyIsUsable\(\) -> Bool/.test(provider))
  check('APIProvider has baseURL', /var baseURL: String/.test(provider))
  check('APIProvider has apiKey', /var apiKey: String/.test(provider))
  check('APIProvider has normalizedBaseURL', /var normalizedBaseURL: String/.test(provider))
}

console.log('call sites:')
{
  const view = read('view')
  const chatView = read('chatView')
  const providersView = read('providersView')

  check('ChaterView takes the five arguments',
    /sessionID: String/.test(view) && /sessionTitle: String/.test(view)
      && /api: BridgeAPI/.test(view) && /providers: ProviderStore/.test(view)
      && /store: ChaterStore/.test(view))

  check('ChatView passes the five arguments',
    /ChaterView\(/.test(chatView) && /sessionID: sessionID/.test(chatView)
      && /sessionTitle: title/.test(chatView) && /api: BridgeAPI\(endpoint: endpoint\)/.test(chatView)
      && /providers: providers/.test(chatView) && /store: chaterStore/.test(chatView))

  check('ChatView declares providers from the shared store',
    /ProviderStore\.shared/.test(chatView))
  check('ChatView declares a ChaterStore', /StateObject private var chaterStore = ChaterStore\(\)/.test(chatView))
  check('ChatView keeps sessionID', /private let sessionID: String/.test(chatView))
  // The transport is built once in `init` and held, not rebuilt inside the
  // sheet's closure: that closure re-runs on every redraw of this screen, and a
  // fresh value each time destabilised the companion's view identity, which
  // replaced its text field mid-composition and swallowed typed characters.
  check('ChatView builds the transport once and holds it',
    /private let companionAPI: BridgeAPI/.test(chatView))
  // Only the sheet's slice is inspected: `init` still builds one for the
  // Session transport itself, which is correct and must not trip this.
  const sheetSlice = chatView.slice(chatView.indexOf('.sheet(isPresented: $showsChater)'))
  check('the sheet receives the held transport, not a freshly built one',
    /api: companionAPI/.test(sheetSlice) && !/api: BridgeAPI\(endpoint:/.test(sheetSlice))

  check('ChaterView reads the context through the bridge',
    /chaterContext\(sessionID:/.test(view))
  check('ChaterView presents ProvidersView', /ProvidersView\(\)/.test(view))
  check('ProvidersView is constructible with no arguments', /struct ProvidersView: View/.test(providersView))
  check('ProvidersView has an empty init or defaults',
    /init\(\)/.test(providersView) || /private var store = ProviderStore\.shared/.test(providersView))

  // The input field lives in its own view. Built inline, it was re-created on
  // every streamed chunk of a reply, which discarded whatever the keyboard was
  // still composing — the reported "characters get swallowed while typing".
  const composer = read('composer')
  check('the input field is its own view', /struct ChaterComposer: View/.test(composer))
  check('the companion embeds that view rather than a bare TextField',
    /ChaterComposer\(/.test(view) && !/TextField\(/.test(view))
  check('the composer owns the field focus binding',
    /@FocusState\.Binding var isFocused/.test(composer) && /\.focused\(\$isFocused\)/.test(composer))
}

console.log('no stale names:')
{
  const view = read('view')
  const client = read('client')
  check('no ProviderError left anywhere', !read('provider').includes('ProviderError'))
  check('client does not declare fetchModels twice',
    (client.match(/static func fetchModels/g) ?? []).length === 1)
  check('ChaterView does not construct ChaterClient without a model',
    !/ChaterClient\(provider:\s*\w+\)/.test(view))
}

console.log('no tools offered:')
{
  const client = read('client')
  // The provider request must not carry a tool definition, or the companion
  // could be handed an action it then believes it can take.
  check('the request body has no tools key',
    !/"tools"\s*:/.test(client) && !/tool_choice/.test(client))
  const context = read('context')
  check('the prompt says the toolset is empty',
    /工具列表是空的/.test(context))
  check('the prompt says the record is readable',
    /能看到.*工具调用的完整记录/.test(context))
}

console.log('ios 16:')
{
  const view = read('view')
  const providersView = read('providersView')
  check('no navigationDestination(item:) in ChaterView',
    !/navigationDestination\(item:/.test(view))
  check('no navigationDestination(item:) in ProvidersView',
    !/navigationDestination\(item:/.test(providersView))
  const twoArg = /onChange\(of:[^)]*\)\s*\{\s*[^,)]*,\s*[^)]* in/.test(view)
  check('no two-parameter onChange in ChaterView', !twoArg)
}

const streamingStore = read('store')
const streamingView = read('view')

check('streaming does not write to storage on every token',
  /func appendToLastAssistant[\s\S]{0,700}?schedulePersist\(\)/.test(streamingStore) &&
  !/func appendToLastAssistant[\s\S]{0,700}?\bsaveNow\(\)/.test(streamingStore))
check('writes are coalesced through a work item',
  /persistWorkItem/.test(streamingStore) && /DispatchWorkItem/.test(streamingStore))
check('ending a reply flushes what was buffered',
  /func finishStreaming[\s\S]{0,400}?store\.flush\(\)/.test(streamingView))
check('stopping also flushes',
  /func stopStreaming[\s\S]{0,300}?store\.flush\(\)/.test(streamingView))
check('scrolling is coalesced rather than run per token',
  /scheduleScrollToBottom/.test(streamingView) && /pendingScroll\?\.cancel\(\)/.test(streamingView))
check('scrolling follows length, not the whole string',
  /messages\.last\?\.text\.count/.test(streamingView))

console.log(failures === 0 ? '\nchater wiring verified' : `\n${failures} failure(s)`)
process.exitCode = failures === 0 ? 0 : 1
