/**
 * Verify the app's ZIP central-directory reader against real archives.
 *
 * The reader is reimplemented here from the Swift source's contract (same field
 * offsets, same EOCD scan) and checked against archives produced by the bridge's
 * actual writer, `collectToDisk`. That writer used to be a standalone `buildZip`
 * helper taking an in-memory list; when downloads moved to streaming it was
 * folded into `collectToDisk`, which appends to a temp file and reads through the
 * workspace files service. So the harness below extracts that real function and
 * drives it with a stub service, rather than re-building archives with a copy of
 * the format — a copy would keep passing even if the writer drifted.
 *
 * Runs offline; no model calls.
 */

const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')

// --- The bridge's writer, extracted from the plugin source -----------------

const BRIDGE = path.join(__dirname, '..', 'dsh-mobile-bridge', 'bridge.js')
const source = fs.readFileSync(BRIDGE, 'utf8')

/**
 * Slice one top-level function or constant initializer out of the bridge source.
 *
 * Balanced-brace scanning is used rather than a parser: the bridge is plain ESM
 * and these helpers contain no brace-like text inside strings. A declaration
 * initialised by an immediately-invoked arrow function keeps its trailing `)()`
 * by consuming any closing brackets that follow the balanced body.
 * @param marker - the exact source text the declaration starts with.
 * @returns the declaration's source text.
 */
function sliceDeclaration(marker) {
  const from = source.indexOf(marker)
  if (from < 0) throw new Error(`bridge.js no longer contains: ${marker}`)
  const braceStart = source.indexOf('{', from)
  let depth = 0
  for (let i = braceStart; i < source.length; i += 1) {
    if (source[i] === '{') depth += 1
    else if (source[i] === '}') {
      depth -= 1
      if (depth === 0) {
        let end = i + 1
        while (end < source.length && (source[end] === ')' || source[end] === '(')) end += 1
        return source.slice(from, end)
      }
    }
  }
  throw new Error(`unterminated declaration: ${marker}`)
}

const harness = [
  "const { createWriteStream, mkdirSync, unlinkSync } = require('node:fs')",
  "const { tmpdir } = require('node:os')",
  "const { join, basename } = require('node:path')",
  "const { randomUUID } = require('node:crypto')",
  'const platformIsWindows = () => process.platform === \'win32\'',
  sliceDeclaration('const CRC_TABLE'),
  sliceDeclaration('function crc32'),
  sliceDeclaration('function baseName'),
  sliceDeclaration('function absolutize'),
  sliceDeclaration('function isAbsolutePath'),
  sliceDeclaration('function joinPath'),
  sliceDeclaration('const MAX_ARCHIVE_DEPTH'),
  sliceDeclaration('async function collectToDisk'),
  'module.exports = { collectToDisk }',
].join('\n')

const modulePath = path.join(os.tmpdir(), `dsh-apzip-${process.pid}.cjs`)
fs.writeFileSync(modulePath, `${harness}\n`, 'utf8')
const { collectToDisk } = require(modulePath)

/**
 * Build a ZIP with the bridge's real writer.
 *
 * The writer walks the workspace through the files service, so this stub answers
 * `list` for directories and `readBytes` for files, keyed by the absolute path
 * the writer asks for.
 * @param build - receives the service and returns the selection to archive.
 * @returns the archive bytes.
 */
async function buildArchive(build) {
  const tree = new Map()
  const service = {
    /** @param scope - unused by the stub. @param absolute - path asked for. */
    async list(scope, absolute) {
      const node = tree.get(absolute)
      if (!node || !node.directory) throw new Error('not a directory')
      return { path: absolute, entries: node.children.map((child) => ({ name: child })) }
    },
    /** @param scope - unused by the stub. @param absolute - path asked for. */
    async readBytes(scope, absolute) {
      const node = tree.get(absolute)
      if (!node || node.directory) throw new Error('not a file')
      return { data: node.data }
    },
  }
  const scope = { workspaceRoot: '/work' }
  const selection = build(tree, scope)
  const result = await collectToDisk(
    { logger: { warn() {} } },
    service,
    scope,
    selection,
    new AbortController().signal,
  )
  try {
    return fs.readFileSync(result.path)
  } finally {
    result.cleanup()
  }
}

// --- The Swift reader's algorithm, mirrored ---------------------------------

/**
 * Mirror of ArchiveReader.listMembers: scan backwards for EOCD, then walk the
 * central directory reading name, compressed and uncompressed sizes.
 * @param buffer - the archive bytes.
 * @returns member paths and sizes, or null when the archive is unreadable.
 */
function listMembers(buffer) {
  const total = buffer.length
  if (total < 22) return null
  const tailLength = Math.min(total, 65557)
  const tail = buffer.subarray(total - tailLength)

  let eocdIndex = -1
  for (let i = tail.length - 22; i >= 0; i -= 1) {
    if (tail.readUInt32LE(i) === 0x06054b50) { eocdIndex = i; break }
  }
  if (eocdIndex < 0) return null

  const entryCount = tail.readUInt16LE(eocdIndex + 10)
  const directorySize = tail.readUInt32LE(eocdIndex + 12)
  const directoryOffset = tail.readUInt32LE(eocdIndex + 16)
  if (entryCount === 0 || directorySize === 0) return []
  if (directoryOffset + directorySize > total) return null

  const directory = buffer.subarray(directoryOffset, directoryOffset + directorySize)
  const members = []
  let cursor = 0
  for (let index = 0; index < entryCount; index += 1) {
    if (cursor + 46 > directory.length) break
    if (directory.readUInt32LE(cursor) !== 0x02014b50) break
    const compressed = directory.readUInt32LE(cursor + 20)
    const uncompressed = directory.readUInt32LE(cursor + 24)
    const nameLength = directory.readUInt16LE(cursor + 28)
    const extraLength = directory.readUInt16LE(cursor + 30)
    const commentLength = directory.readUInt16LE(cursor + 32)
    const nameStart = cursor + 46
    if (nameStart + nameLength > directory.length) break
    const rawName = directory.subarray(nameStart, nameStart + nameLength).toString('utf8')
    if (rawName && !rawName.endsWith('/')) {
      members.push({ path: rawName, bytes: uncompressed > 0 ? uncompressed : compressed })
    }
    cursor = nameStart + nameLength + extraLength + commentLength
  }
  return members
}

let failures = 0
/**
 * Record one assertion.
 * @param label - what is being checked.
 * @param ok - whether it held.
 * @param detail - optional context for a failure.
 */
function check(label, ok, detail) {
  if (!ok) failures += 1
  console.log(`  ${ok ? 'ok  ' : 'FAIL'} ${label}${ok || !detail ? '' : ` — ${detail}`}`)
}

async function main() {
  try {
    const files = [
      { name: '/work/root/a.txt', data: Buffer.from('hello from the bridge\n') },
      { name: '/work/目录/中文 文件.txt', data: Buffer.from('中文内容测试\n') },
      { name: '/work/root/empty.txt', data: Buffer.alloc(0) },
      { name: '/work/root/blob.bin', data: Buffer.from(Array.from({ length: 4096 }, (_, i) => (i * 37) & 0xff)) },
    ]
    const archive = await buildArchive((tree) => {
      for (const file of files) tree.set(file.name, { directory: false, data: file.data })
      return files.map((file) => file.name)
    })
    const members = listMembers(archive)
    check('archive readable', members !== null)
    check('member count', members?.length === 4, `got ${members?.length}`)

    const byPath = new Map((members ?? []).map((m) => [m.path, m.bytes]))
    check('ascii member listed', byPath.has('a.txt'))
    check('non-ASCII member listed', byPath.has('中文 文件.txt'))
    check('empty member listed', byPath.has('empty.txt'))
    check('ascii size matches', byPath.get('a.txt') === files[0].data.length)
    check('binary size matches', byPath.get('blob.bin') === 4096)
    check('empty size is zero', byPath.get('empty.txt') === 0)

    // A directory in the selection is descended into, and its members keep the
    // nested path rather than being flattened to bare names.
    const withDirectory = await buildArchive((tree) => {
      tree.set('/work/proj/src', { directory: true, children: ['main.ts'] })
      tree.set('/work/proj/README.md', { directory: false, data: Buffer.from('# x\n') })
      tree.set('/work/proj/src/main.ts', { directory: false, data: Buffer.from('export {}\n') })
      return ['/work/proj']
    })
    const nested = listMembers(withDirectory)
    check('nested paths preserved', nested?.every((m) => m.path.includes('/')) === true)

    // A non-ZIP payload must be rejected rather than producing garbage.
    check('random bytes rejected', listMembers(Buffer.from('not an archive at all, definitely not')) === null)
    check('truncated archive rejected', listMembers(archive.subarray(0, 40)) === null)

    // A ZIP comment may follow the EOCD record. The scan walks backwards, so it
    // must skip past padding that does not itself look like a signature.
    const padding = Buffer.from('trailing archive comment padding'.repeat(2))
    const commented = Buffer.concat([archive, padding])
    check('trailing bytes tolerated', listMembers(commented)?.length === 4)
  } finally {
    fs.rmSync(modulePath, { force: true })
  }

  console.log(failures === 0 ? '\nzip reader verified' : `\n${failures} failure(s)`)
  process.exit(failures === 0 ? 0 : 1)
}

main()