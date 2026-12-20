import assert from 'node:assert/strict'
import test from 'node:test'
import { evaluate, pinnedToolchain } from '../check-rust-env.mjs'

const tool = (name, output, required = true) => ({ name, output, required })
const complete = [
  tool('rustc', 'rustc 1.96.0 (ac68faa20 2026-05-25)'),
  tool('cargo', 'cargo 1.96.0 (30a34c682 2026-05-25)'),
  tool('rustfmt', 'rustfmt 1.9.0-stable'),
  tool('clippy', 'clippy 0.1.96'),
  tool('cmake', null, false),
]

test('reads the pinned channel from rust-toolchain.toml', () => {
  assert.equal(pinnedToolchain('[toolchain]\nchannel = "1.96.0"\ncomponents = ["clippy"]\n'), '1.96.0')
  assert.equal(pinnedToolchain('[toolchain]\n'), null)
  assert.equal(pinnedToolchain(undefined), null)
})

test('is ready when only optional tools are absent', () => {
  assert.deepEqual(evaluate(complete, null), { ready: true, missing: [], mismatch: null })
  assert.equal(evaluate(complete, '1.96.0').ready, true)
  assert.equal(evaluate(complete, 'stable').ready, true)
})

test('is not ready when a required tool is missing', () => {
  const tools = complete.map(item => (item.name === 'clippy' ? tool('clippy', null) : item))
  assert.deepEqual(evaluate(tools, null), { ready: false, missing: ['clippy'], mismatch: null })
})

test('is not ready when rustc differs from the pinned version', () => {
  assert.deepEqual(evaluate(complete, '1.95.0'), {
    ready: false,
    missing: [],
    mismatch: { pinned: '1.95.0', installed: '1.96.0' },
  })
})
