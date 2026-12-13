import assert from 'node:assert/strict'
import test from 'node:test'
import { parseXeSSMaxMultiplier } from '../src/xessCapabilities.ts'

test('XeSS frame generation choices can use the runtime reported total multiplier', () => {
  assert.equal(parseXeSSMaxMultiplier('INFO XeSS frame generation: runtime capabilities max_supported_interpolations=3 max_supported_multiplier=4'), 4)
  assert.equal(parseXeSSMaxMultiplier('XeSS frame generation: runtime capabilities max_supported_interpolations=1'), 2)
  assert.equal(parseXeSSMaxMultiplier('XeSS frame generation: runtime capabilities max_supported_interpolations=0'), 1)
})

test('unrelated, malformed and unsafe XeSS logs do not change launcher capability state', () => {
  assert.equal(parseXeSSMaxMultiplier('XeSS frame generation: runtime rejected generated-frame count'), undefined)
  assert.equal(parseXeSSMaxMultiplier('XeSS frame generation: runtime capabilities max_supported_interpolations=unknown'), undefined)
  assert.equal(parseXeSSMaxMultiplier('XeSS frame generation: runtime capabilities max_supported_interpolations=9007199254740991'), undefined)
})
