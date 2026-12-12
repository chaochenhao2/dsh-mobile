const fs = require('node:fs')
const s = fs.readFileSync('dsh-mobile-bridge/bridge.js', 'utf8')
const lines = s.split('\n')
const out = []
lines.forEach((line, index) => {
  const match = line.match(/\/api\/[A-Za-z0-9_/:.\-]*/g)
  if (match) out.push(`${index + 1}: ${line.trim().slice(0, 120)}`)
})
console.log(`lines with /api/: ${out.length}`)
out.slice(0, 60).forEach((line) => console.log('  ' + line))
