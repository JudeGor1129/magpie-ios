import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { test } from 'node:test'
import { webcrypto } from 'node:crypto'

// Evaluate the generated code, with the APIs missing from iOS 15.0 removed.
const source = new URL('../../build/core/source/internal/gui/assets/', import.meta.url)
const application = readFileSync(new URL('app.js', source), 'utf8')
const runtime = readFileSync(new URL('../../CoreBridge/overlay/mobile_pages_gui.go', import.meta.url), 'utf8')

const confirmation = application.slice(application.indexOf('let confirmationPending ='), application.indexOf('// Settings › Uninstall magpie:'))
test('without dialog.showModal, the confirmation still requires a positive choice', async () => {
  assert.match(confirmation, /function confirmAction/)
  for (const decision of [true, false]) {
    const calls = []
    const result = runInNewContext(confirmation + '\nconfirmAction("Discard?", "Unsaved work", "Discard")', {
      el: (tag) => { assert.equal(tag, 'dialog'); return {} },
      window: { confirm: (message) => { calls.push(message); return decision } },
    })
    assert.equal(await result, decision)
    assert.deepEqual(calls, ['Discard?\n\nUnsaved work'])
  }
})

const shim = runtime.match(/const pageUUID=\(\)=>\{[\s\S]+?\n\}/)?.[0]
test('page runtime uses secure UUID v4 on WebKit without randomUUID', () => {
  assert.ok(shim)
  assert.match(runtime, /randomUUID:pageUUID/)
  const getRandomValues = webcrypto.getRandomValues.bind(webcrypto)
  let entropyCalls = 0
  const oldWebKit = { rand: (n) => { entropyCalls++; return Buffer.from(getRandomValues(new Uint8Array(n))) }, crypto: {} }
  const uuid = runInNewContext(shim + '\npageUUID', oldWebKit)
  const first = uuid()
  const second = uuid()
  assert.match(first, /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/)
  assert.notEqual(second, first)
  assert.equal(entropyCalls, 2)
  const nativeWebKit = { crypto: { randomUUID: () => 'platform' } }
  assert.equal(runInNewContext(shim + '\npageUUID()', nativeWebKit), 'platform')
})
