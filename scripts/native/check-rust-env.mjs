// Reports whether this machine can build the Rust core. Reads tool versions only; installs nothing.
import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const TOOLS = [
  { name: 'rustc', command: 'rustc', args: ['--version'], required: true },
  { name: 'cargo', command: 'cargo', args: ['--version'], required: true },
  { name: 'rustfmt', command: 'cargo', args: ['fmt', '--version'], required: true },
  { name: 'clippy', command: 'cargo', args: ['clippy', '--version'], required: true },
  { name: 'cmake', command: 'cmake', args: ['--version'], required: false },
  { name: 'targets', command: 'rustup', args: ['target', 'list', '--installed'], required: false },
]

export function pinnedToolchain(text) {
  return text?.match(/^\s*channel\s*=\s*"([^"]+)"/m)?.[1] ?? null
}

// `tools` is TOOLS with an `output` string, or null when the command failed.
export function evaluate(tools, pinned) {
  const missing = tools.filter(tool => tool.required && tool.output === null).map(tool => tool.name)
  const installed = tools.find(tool => tool.name === 'rustc')?.output?.split(' ')[1] ?? null
  // Channel names such as "stable" cannot be compared with a version number.
  const mismatch = pinned && /^\d/.test(pinned) && installed && installed !== pinned ? { pinned, installed } : null
  return { ready: missing.length === 0 && !mismatch, missing, mismatch }
}

function run(command, args) {
  try {
    return execFileSync(command, args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim()
  } catch {
    return null
  }
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const root = path.resolve(import.meta.dirname, '../..')
  const toolchainFile = path.join(root, 'rust-toolchain.toml')
  const pinned = fs.existsSync(toolchainFile) ? pinnedToolchain(fs.readFileSync(toolchainFile, 'utf8')) : null
  const tools = TOOLS.map(tool => ({ ...tool, output: run(tool.command, tool.args) }))
  for (const tool of tools) {
    const state = tool.output === null ? (tool.required ? 'MISSING ' : 'absent  ') : 'ok      '
    const lines = tool.output?.split('\n') ?? []
    const detail = tool.output === null ? (tool.required ? 'required' : 'optional') : tool.name === 'targets' ? lines.join(', ') : lines[0]
    console.log(`${state}${tool.name.padEnd(9)}${detail}`)
  }
  console.log(`pinned   ${pinned ?? 'none (rust-toolchain.toml not present yet)'}`)
  const result = evaluate(tools, pinned)
  if (result.mismatch) console.error(`rustc ${result.mismatch.installed} does not match the pinned ${result.mismatch.pinned}`)
  if (result.missing.length > 0) console.error(`Missing required tools: ${result.missing.join(', ')}. Ask the Product Owner before installing.`)
  console.log(result.ready ? 'Rust environment ready.' : 'Rust environment not ready.')
  process.exit(result.ready ? 0 : 1)
}
