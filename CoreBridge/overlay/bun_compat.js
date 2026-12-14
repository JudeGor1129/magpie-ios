let mobileFetchProxy = ''
const mobileHeaderEntries = value => {
  const out = {}
  if (value instanceof MobileHeaders) return {...value.values}
  if (Array.isArray(value)) {
    for (const pair of value) if (Array.isArray(pair) && pair.length > 1) out[String(pair[0]).toLowerCase()] = String(pair[1])
  } else if (value && typeof value.forEach === 'function') {
    value.forEach((v, k) => { out[String(k).toLowerCase()] = String(v) })
  } else if (value && typeof value === 'object') {
    for (const [k, v] of Object.entries(value)) out[String(k).toLowerCase()] = String(v)
  }
  return out
}
class MobileHeaders {
  constructor(value = {}) { this.values = mobileHeaderEntries(value) }
  get(name) { return this.values[String(name).toLowerCase()] ?? null }
  set(name, value) { this.values[String(name).toLowerCase()] = String(value) }
  has(name) { return Object.prototype.hasOwnProperty.call(this.values, String(name).toLowerCase()) }
  delete(name) { delete this.values[String(name).toLowerCase()] }
  forEach(fn) { for (const [key, value] of Object.entries(this.values)) fn(value, key, this) }
  entries() { return Object.entries(this.values)[Symbol.iterator]() }
  [Symbol.iterator]() { return this.entries() }
}
class MobileResponse {
  constructor(value = {}) {
    this.status = Number(value.status || 200)
    this.statusText = String(value.statusText || '')
    this.url = String(value.url || '')
    this.headers = new MobileHeaders(value.headers)
    this._text = String(value.body || '')
    this.bodyUsed = false
  }
  get ok() { return this.status >= 200 && this.status < 300 }
  async text() { this.bodyUsed = true; return this._text }
  async json() { return JSON.parse(await this.text()) }
  async arrayBuffer() {
    this.bodyUsed = true
    const out = new Uint8Array(this._text.length)
    for (let i = 0; i < this._text.length; i++) out[i] = this._text.charCodeAt(i) & 255
    return out.buffer
  }
  clone() { return new MobileResponse({status:this.status,statusText:this.statusText,url:this.url,headers:this.headers,body:this._text}) }
}
class MobileAbortController {
  constructor() {
    const listeners = new Set()
    this.signal = {aborted:false, addEventListener(name, fn){ if (name === 'abort') listeners.add(fn) }, removeEventListener(name, fn){ listeners.delete(fn) }, throwIfAborted(){ if (this.aborted) throw new Error('aborted') }}
    this.abort = () => { if (this.signal.aborted) return; this.signal.aborted = true; for (const fn of listeners) fn() }
  }
}
const Headers = globalThis.Headers || MobileHeaders
const Response = globalThis.Response || MobileResponse
globalThis.Headers = Headers
globalThis.Response = Response
globalThis.AbortController = globalThis.AbortController || MobileAbortController
globalThis.fetch = async (input, init = {}) => {
  const url = typeof input === 'string' ? input : String(input?.url || input)
  const body = init.body == null ? '' : typeof init.body === 'string' ? init.body : String(init.body)
  const request = {method:String(init.method || 'GET'), headers:mobileHeaderEntries(init.headers), body, proxy:mobileFetchProxy}
  const raw = await mobileIO('fetch', url, JSON.stringify(request))
  if (raw?.error) throw new Error(raw.error)
  return new MobileResponse({...raw, url})
}
const module = { exports: {} }
const schema = (type, more = {}) => {
  const value = {type, ...more}
  Object.defineProperties(value, {
    describe: {value(description) { value.description = description; return value }},
    optional: {value() { value.optionalValue = true; return value }},
    default: {value(defaultValue) { value.defaultValue = defaultValue; value.optionalValue = true; return value }}
  })
  return value
}
const tool = Object.assign(def => def, {schema: {
  string: () => schema('string'), number: () => schema('number'), boolean: () => schema('boolean'),
  enum: values => schema('string', {enum: values}), array: items => schema('array', {items})
}})
const Bun = Object.freeze({
  sleep: ms => new Promise((resolve, reject) => {
    const delay = Number(ms)
    if (!Number.isFinite(delay) || delay < 0 || delay > 30000) {
      reject(new Error('sleep duration invalid'))
      return
    }
    setTimeout(resolve, delay)
  }),
  nanoseconds: () => mobileIO('time'),
  randomUUIDv7: () => mobileIO('uuid7'),
  env: Object.freeze({}),
  escapeHTML: text => String(text).replace(/[&<>"']/g, c => ({'&':'&amp;', '<':'&lt;', '>':'&gt;', '"':'&quot;', "'":'&#x27;'})[c]),
  file: path => ({
    text: async () => mobileIO('read', String(path)),
    json: async () => JSON.parse(mobileIO('read', String(path))),
    exists: async () => mobileIO('exists', String(path))
  }),
  write: async (path, text) => mobileIO('write', String(path), String(text))
})
const crypto = Object.freeze({randomUUID: () => mobileIO('uuid')})
const console = Object.freeze({log(){}, warn(){}, info(){}, error(){}, debug(){}})
const structuredClone = value => value === undefined ? undefined : JSON.parse(JSON.stringify(value))
const require = name => {
  if (name === 'bun') return Bun
  if (name === '@opencode-ai/plugin') return {tool}
  if (name === '@opencode-ai/plugin/bun/node:crypto') return crypto
  if (name === 'node:crypto' || name === 'crypto') return crypto
  throw new Error('iPhone 暂不支持此依赖')
}
;(function(module, exports, require) {
__IOS_BUNDLE__
})(module, module.exports, require)
const api = module.exports
const hook = name => api[name] || api.default?.[name]
const toolTable = Object.create(null)
let context
const signal = Object.freeze({get aborted(){ return mobileIO('cancelled') }, throwIfAborted(){ if (this.aborted) throw new Error('cancelled') }})
const attach = ctx => ({...ctx, signal, report(code, bytes){ mobileIO('report', code, bytes || 0) }})
const paramSchema = args => {
  if (args?.type === 'object') return args
  const properties = {}, required = []
  for (const [name, spec] of Object.entries(args || {})) {
    if (!spec || typeof spec.type !== 'string') throw new Error('不支持的工具参数')
    const field = {type:spec.type}
    for (const key of ['description', 'enum', 'items']) if (Object.prototype.hasOwnProperty.call(spec, key)) field[key] = spec[key]
    if (Object.prototype.hasOwnProperty.call(spec, 'defaultValue')) field.default = spec.defaultValue
    properties[name] = field
    if (!spec.optionalValue) required.push(name)
  }
  return {type:'object', properties, required}
}
async function tools(options) {
  const tools = []
  for (const name of Object.keys(toolTable)) delete toolTable[name]
  const results = [api]
  if (providerHooks.length) {
    results.push(...providerHooks.map(row => row.hooks))
  } else {
    const factories = []
    const seen = new Set()
    const seenFactories = new Set()
    const addFactory = factory => {
      if (!seenFactories.has(factory)) {
        seenFactories.add(factory)
        factories.push(factory)
      }
    }
    const input = {magpie: {option: (_, key) => options[key], options: () => options}}
    const def = api.default
    if (def && typeof def === 'object' && ('server' in def || 'id' in def || 'tui' in def)) {
      if (typeof def.server === 'function') addFactory(def.server)
    } else {
      for (const value of Object.values(api)) {
        if (seen.has(value)) continue
        seen.add(value)
        if (typeof value === 'function') addFactory(value)
        else if (value && typeof value === 'object' && typeof value.server === 'function') addFactory(value.server)
        else if (value && typeof value === 'object') results.push(value)
      }
    }
    for (const factory of factories) results.push(await factory(input, options))
  }
  for (const result of results) {
    for (const [name, def] of Object.entries(result?.tool || {})) {
      if (!/^[\w-]{1,64}$/.test(name) || typeof def?.execute !== 'function' || toolTable[name]) continue
      const schema = paramSchema(def.args)
      tools.push({name, description: String(def.description || ''), schema})
      toolTable[name] = {def, schema}
    }
  }
  return tools
}
let providerHooks = []
let providerConfig = {}
let providerOptions = {}
let providerSpec = ''
const providerFactories = () => {
  const out = [], seen = new Set()
  const add = fn => { if (typeof fn === 'function' && !seen.has(fn)) { seen.add(fn); out.push(fn) } }
  const def = api.default
  if (def && typeof def === 'object' && ('server' in def || 'id' in def || 'tui' in def)) add(def.server)
  else for (const value of Object.values(api)) {
    if (typeof value === 'function') add(value)
    else if (value && typeof value.server === 'function') add(value.server)
  }
  return out
}
const providerClient = payload => ({
  auth: {
    get: async opts => {
      const id = opts?.path?.id ?? opts?.id ?? payload.provider
      return {data:id === payload.provider ? payload.auth : undefined}
    },
    set: async opts => {
      const id = opts?.path?.id ?? opts?.id ?? opts?.providerID
      const body = opts?.body ?? opts?.auth
      const account = id === payload.provider && payload.authAccount ? payload.authAccount : id
      if (typeof id !== 'string' || !body || typeof body !== 'object') throw new Error('auth.set needs an id and record')
      mobileIO('authSet', id, account, JSON.stringify(body))
      return {data:true}
    },
    remove: async () => { throw new Error('iOS bundled provider auth removal is unsupported') },
    lock: async (opts, fn) => typeof fn === 'function' ? fn(payload.auth) : undefined
  },
  config: {get: async () => ({data:providerConfig})},
  tui: {showToast: async () => ({data:true})},
  app: {log: async () => ({data:true})}
})
const providerInput = payload => ({
  client:providerClient(payload),
  project:{},
  directory:providerSpec,
  worktree:providerSpec,
  serverUrl:'http://127.0.0.1',
  $:async () => { throw new Error('iOS bundled provider shell is unsupported') },
  magpie:{option:(_, key) => providerOptions[key], options:() => providerOptions}
})
const providerAuth = id => providerHooks.find(row => row.hooks?.auth?.provider === id)
const providerHook = id => providerHooks.find(row => row.hooks?.provider?.id === id)
const providerMetadata = id => {
  const row = providerAuth(id), auth = row?.hooks?.auth || {}
  const hook = providerHook(id)?.hooks?.provider || {}
  const cfg = providerConfig?.provider?.[id] || {}
  return {id, name:hook.name || cfg.name || id, npm:hook.npm || cfg.npm || '', api:hook.api || cfg.api || '', website:hook.website || cfg.website || '', single:auth.single === true, auth, hook, cfg, spec:row?.spec || providerSpec}
}
async function providerInit(payload = {}) {
  providerSpec = String(payload.spec || '')
  providerOptions = {...(payload.options || {})}
  const initial = payload.config && typeof payload.config === 'object' ? structuredClone(payload.config) : {}
  if (!initial.provider) initial.provider = {}
  providerConfig = initial
  providerHooks = []
  const input = providerInput(payload)
  const def = api.default
  const direct = def && typeof def === 'object' && (def.auth || def.provider) ? [def] : []
  if (direct.length) providerHooks.push({hooks:direct[0],spec:providerSpec})
  for (const factory of providerFactories()) {
    const hooks = await factory(input, providerOptions)
    if (hooks && typeof hooks === 'object') providerHooks.push({hooks,spec:providerSpec})
  }
  for (const row of providerHooks) if (typeof row.hooks.config === 'function') await row.hooks.config(providerConfig)
  return [...new Set(providerHooks.map(row => row.hooks?.auth?.provider).filter(id => typeof id === 'string' && id.length > 0))]
}
const providerMethods = auth => (Array.isArray(auth?.methods) ? auth.methods : []).map(method => ({
  type:String(method?.type || ''), label:String(method?.label || ''), labels:method?.labels,
  placeholder:method?.placeholder, keyless:method?.keyless === true, keyAsked:method?.keyAsked === true
})).filter(method => method.type === 'api' || method.type === 'oauth')
const providerModels = (models, provider) => Object.entries(models || {}).filter(([, model]) => model && model.status !== 'deprecated').map(([key, model]) => {
  const api = typeof model.api === 'object' && model.api ? model.api : {}
  const limit = model.limit || {}
  const capabilities = model.capabilities || {}
  const input = capabilities.input || {}
  const output = capabilities.output || {}
  const modelId = String(model.id || key)
  return {
    id:modelId, name:String(model.name || modelId), npm:api.npm || provider.npm || '', url:api.url || '', apiId:api.id || modelId,
    context:Number(limit.context || 0), input:Number(limit.input || 0), output:Number(limit.output || 0),
    reasoning:capabilities.reasoning === true, image:input.image === true, imageSaid:typeof input.image === 'boolean',
    inputs:Object.keys(input).filter(kind => input[kind] === true), outputs:Object.keys(output).filter(kind => output[kind] === true),
    inputsSaid:Object.keys(input).length > 0, outputsSaid:Object.keys(output).length > 0,
    variants:Object.keys(model.variants || {}), free:model.free === true, cost:model.cost,
    temperature:typeof model.temperature === 'boolean' ? model.temperature : undefined,
    released:model.release_date || '', fast:model.fast === true, tag:typeof model.tag === 'string' ? model.tag : '',
    also:Array.isArray(model.also) ? model.also : [], former:Array.isArray(model.former) ? model.former : []
  }
})
async function providerList(payload = {}) {
  const rows = []
  for (const id of [...new Set(providerHooks.map(row => row.hooks?.auth?.provider).filter(v => typeof v === 'string' && v))]) {
    const provider = providerMetadata(id)
    const methodRows = providerMethods(provider.auth)
    const auth = payload.providerAuths?.[id] || {}
    const account = payload.providerAccounts?.[id] || ''
    const cfg = provider.cfg
    let models = cfg.models || provider.hook.models || {}
    const stopped = Array.isArray(payload.off) && payload.off.includes(id)
    const other = Array.isArray(payload.only) && !payload.only.includes(providerSpec) && !payload.with?.includes(id) && !payload.ask?.includes(id)
    if (typeof models === 'function') models = {}
    if (!stopped && !other && typeof provider.hook.models === 'function') {
      const proxy = payload.proxies?.[id]?.[account] ?? payload.proxies?.[id]?.[''] ?? payload.proxy ?? ''
      mobileFetchProxy = String(proxy || '')
      const got = await provider.hook.models({
        id, name:provider.name, npm:provider.npm, api:provider.api, website:provider.website,
        options:cfg.options || {}, models:cfg.models || {}
      }, {auth, signal, options:cfg.options || {}, ...(Array.isArray(payload.refresh) && payload.refresh.includes(id) ? {refresh:true} : {})})
      if (got && typeof got === 'object') models = got
    }
    rows.push({
      id, spec:provider.spec, name:provider.name, npm:provider.npm, api:provider.api, website:provider.website,
      methods:methodRows, single:provider.single, usage:typeof provider.auth.usage === 'function',
      checkin:typeof provider.auth.checkin === 'function', calls:typeof provider.auth.calls === 'function',
      actions:typeof provider.auth.action === 'function', renews:typeof provider.auth.refresh === 'function' && provider.auth.keepAlive !== false,
      rotating:provider.auth.rotating === true, models:providerModels(models, provider)
    })
  }
  return rows
}
async function providerLoad(payload = {}) {
  mobileFetchProxy = String(payload.proxy || '')
  const provider = providerMetadata(payload.provider)
  if (!provider.auth.provider) throw new Error('provider auth hook is unavailable')
  let result = {}
  if (typeof provider.auth.loader === 'function') result = await provider.auth.loader(async () => payload.auth || {}, {id:provider.id, name:provider.name, npm:provider.npm, api:provider.api, website:provider.website}) || {}
  const apiKey = result.apiKey || (payload.auth?.type === 'api' ? payload.auth.key : '') || ''
  const headers = {}
  if (result.headers && typeof result.headers === 'object') for (const [key, value] of Object.entries(result.headers)) headers[key] = String(value)
  return {baseURL:String(result.baseURL || provider.api || ''), apiKey:String(apiKey), headers, fetch:typeof result.fetch === 'function'}
}
async function providerAPIKey(payload = {}) {
  mobileFetchProxy = String(payload.proxy || '')
  const provider = providerMetadata(payload.provider)
  const index = Number(payload.method || 0)
  const method = provider.auth.methods?.[index]
  if (!method || method.type !== 'api') throw new Error('not an API key method')
  if (typeof method.authorize !== 'function') return {type:'success',key:String(payload.key || '')}
  const result = await method.authorize(payload.inputs || {}, {signal})
  if (!result || typeof result !== 'object') return {type:'failed',error:'API key authorization returned no result'}
  return result
}
async function providerInfo(payload = {}) {
  const provider = providerMetadata(payload.provider)
  return {id:provider.id,single:provider.single,methods:providerMethods(provider.auth)}
}
async function providerSetOptions(payload = {}) {
  if (payload.options && typeof payload.options === 'object') Object.assign(providerOptions, payload.options)
  return true
}

export async function mobile(op, payload = {}) {
  if (op === 'providerInit') return providerInit(payload)
  if (op === 'providerOptions') return providerSetOptions(payload)
  if (op === 'providerInfo') return providerInfo(payload)
  if (op === 'providerList') return providerList(payload)
  if (op === 'providerLoad') return providerLoad(payload)
  if (op === 'providerAPIKey') return providerAPIKey(payload)
  if (op === 'describe') return ['onRequest','onResponse','onSignIn'].filter(name => typeof hook(name) === 'function')
  if (op === 'list') return tools(payload.options)
  if (op === 'tool') {
    await tools(payload.options)
    const item = toolTable[payload.name]
    if (!item) throw new Error('工具不可用')
    const {args, agent} = payload
    const {def, schema} = item
    for (const [key, prop] of Object.entries(schema.properties || {})) {
      if (args[key] === undefined && 'default' in prop) args[key] = prop.default
      const value = args[key]
      if (value === undefined && !schema.required?.includes(key)) continue
      if (prop.type === 'array' ? !Array.isArray(value) : prop.type === 'integer' ? !Number.isInteger(value) : prop.type && typeof value !== prop.type) throw new Error('参数类型无效')
      if (prop.enum && !prop.enum.includes(value)) throw new Error('参数值无效')
    }
    const out = await def.execute(args, {agent, abort:signal, metadata(){}, sessionID:'', messageID:''})
    return {text:typeof out === 'string' ? out : typeof out?.output === 'string' ? out.output : JSON.stringify(out)}
  }
  if (op === 'onRequest') {
    if (typeof hook(op) !== 'function') return {skip:true}
    context = attach({...payload.info, options:payload.options, state:{}})
    const body = await hook(op)(payload.body, context)
    return {changed:body !== undefined, body, observe:typeof hook('onResponse') === 'function'}
  }
  if (op === 'onResponse') {
    Object.assign(context, {success:payload.success, request:payload.request})
    await hook(op)(payload.reply, context)
  } else if (typeof hook('onSignIn') === 'function') {
    await hook('onSignIn')(payload.event, attach({options:payload.options}))
  }
  return true
}
