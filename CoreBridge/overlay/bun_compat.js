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
  const results = [api]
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
export async function mobile(op, payload) {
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
