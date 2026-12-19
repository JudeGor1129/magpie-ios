import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

const source = readFileSync('CoreBridge/overlay/catalog.js', 'utf8')
const queue = []
const notices = []
const requests = []
const visits = []
const pages = new Map()
const window = {
  webkit: {messageHandlers:{magpieCatalog:{postMessage:value => notices.push(JSON.parse(value))}}},
  addEventListener() {}
}
const load = runInNewContext(source + '\nload', {
  window, pages, AbortController,
  setTimeout(fn, ms) {
    const task = {fn,ms}
    queue.push(task)
    return task
  },
  clearTimeout(task) {
    const at = queue.indexOf(task)
    if (at >= 0) queue.splice(at,1)
  },
  api(path,body,headers,signal) {
    assert.equal(path,'plugin-pages?catalog=1')
    return new Promise((resolve,reject) => requests.push({resolve,reject,signal}))
  },
  titled:entry => entry.title,
  applyPages(entries) {
    pages.clear()
    for (const item of entries) pages.set(item.key,item)
  },
  applyPanels(entries) { assert.ok(Array.isArray(entries)) },
  show:key => { visits.push(key) }
})
const entry = {key:'plugin-one',url:'/one',title:'示例'}
const payload = {version:1,pages:[entry],panels:[],incomplete:false}
const first = load()
const second = load()
assert.equal(requests[0].signal.aborted,true)
requests[1].resolve(payload)
await second
requests[0].resolve({...payload,pages:[]})
await first
assert.equal(window.magpieCatalogSize(),1)
assert.equal(notices.length,1)
assert.ok(await window.magpieOpenPage(entry.key))
assert.equal(await window.magpieOpenPage('providers'),false)
const malformed = load()
requests.at(-1).resolve({...payload,pages:[entry,entry]})
assert.equal(await malformed,false)
assert.equal(window.magpieCatalogSize(),-1)
assert.deepEqual(notices.at(-1),{unavailable:true})
assert.equal(await window.magpieOpenPage(entry.key),false)
assert.ok(pages.has(entry.key))
for (const delay of [900,4000]) {
  assert.equal(queue.length,1)
  const next = queue.shift()
  assert.equal(next.ms,delay)
  const retry = next.fn()
  const deadline = queue.shift()
  assert.equal(deadline.ms,10000)
  deadline.fn()
  assert.ok(requests.at(-1).signal.aborted)
  requests.at(-1).reject(new Error('offline'))
  await retry
}
assert.equal(queue.length,0)
const partial = load()
requests.at(-1).resolve({...payload,incomplete:true})
await partial
assert.equal(window.magpieCatalogSize(),-2)
assert.ok(await window.magpieOpenPage(entry.key))
const recovered = load()
requests.at(-1).resolve({...payload,pages:[]})
await recovered
assert.equal(queue.length,0)
assert.equal(window.magpieCatalogSize(),0)
assert.equal(await window.magpieOpenPage(entry.key),false)
assert.deepEqual(visits,[entry.key,entry.key])
assert.deepEqual(notices.at(-1),{items:[],incomplete:false})
