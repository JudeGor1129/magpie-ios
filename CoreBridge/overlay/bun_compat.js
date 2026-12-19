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
  constructor(value = {}, init = {}) {
    if (value == null || typeof value === 'string' || value instanceof ArrayBuffer || ArrayBuffer.isView(value)) value = {...init, body:value == null ? '' : value}
    this.status = Number(value.status || 200)
    this.statusText = String(value.statusText || '')
    this.url = String(value.url || '')
    this.headers = new MobileHeaders(value.headers)
    const body = value.body
    this._bytes = body instanceof ArrayBuffer ? new Uint8Array(body) : ArrayBuffer.isView(body) ? new Uint8Array(body.buffer,body.byteOffset,body.byteLength) : null
    this._base64 = value.bodyBase64 || ''
    this._text = typeof body === 'string' ? body : body == null || this._bytes ? null : String(body)
    this.bodyUsed = false
  }
  get ok() { return this.status >= 200 && this.status < 300 }
  async text() {
    this.bodyUsed = true
    if (this._text != null) return this._text
    const bytes = this._bytes || Buffer.from(this._base64,'base64')
    return typeof TextDecoder === 'function' ? new TextDecoder().decode(bytes) : Buffer.from(bytes).toString()
  }
  async json() { return JSON.parse(await this.text()) }
  async arrayBuffer() {
    this.bodyUsed = true
    const bytes = this._bytes || (this._base64 ? Buffer.from(this._base64,'base64') : mobileUtf8(this._text ?? ''))
    return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength)
  }
  clone() {
    return new MobileResponse({status:this.status,statusText:this.statusText,url:this.url,headers:this.headers,body:this._bytes?.slice() ?? this._text,bodyBase64:this._base64})
  }
}
if (!globalThis.DOMException) globalThis.DOMException = class extends Error {
  constructor(message, name = 'Error') { super(message); this.name = name }
}
const mobileAbortError = () => new DOMException('Operation cancelled','AbortError')
const mobileTimeoutError = () => new DOMException('Operation timed out','TimeoutError')
class MobileAbortSignal {
  constructor(deadline = Infinity, sources = []) {
    this.deadline = deadline
    this.sources = sources
    this.listeners = new Set()
    this.stopped = false
    this.timer = null
    this.check = () => { void this.aborted }
  }
  static timeout(ms) {
    if (!Number.isSafeInteger(ms) || ms < 0 || ms > 2147483647) throw new RangeError('Invalid timeout')
    return new MobileAbortSignal(Date.now() + ms)
  }
  static any(signals) {
    const all = Array.from(signals)
    return new MobileAbortSignal(all.reduce((end, item) => Math.min(end, item.deadline ?? Infinity), Infinity), all)
  }
  static abort(reason) { const item = new MobileAbortSignal(); item.stop(reason); return item }
  get aborted() {
    if (!this.stopped) {
      const source = this.sources.find(item => item.aborted)
      if (source) this.stop(source.reason)
      else if (Date.now() >= this.deadline) this.stop(mobileTimeoutError())
    }
    return this.stopped
  }
  get reason() { return this.aborted ? this.cause : undefined }
  throwIfAborted() { if (this.aborted) throw this.cause }
  addEventListener(name, fn) {
    if (name !== 'abort' || typeof fn !== 'function' || this.aborted) return
    if (!this.listeners.size) {
      for (const source of this.sources) source.addEventListener?.('abort',this.check)
      if (!this.sources.length && Number.isFinite(this.deadline)) this.timer = setTimeout(this.check,Math.max(0,this.deadline-Date.now()))
    }
    this.listeners.add(fn)
  }
  detach() {
    if (this.timer != null) clearTimeout(this.timer)
    this.timer = null
    for (const source of this.sources) source.removeEventListener?.('abort',this.check)
  }
  removeEventListener(name, fn) {
    if (name === 'abort' && this.listeners.delete(fn) && !this.listeners.size) this.detach()
  }
  stop(reason = mobileAbortError()) {
    if (this.stopped) return
    this.stopped = true
    this.cause = reason
    this.detach()
    const event = {type:'abort',target:this}
    for (const fn of this.listeners) fn.call(this,event)
    this.listeners.clear()
    if (typeof this.onabort === 'function') this.onabort(event)
  }
}
class MobileAbortController {
  constructor() { this.signal = new MobileAbortSignal() }
  abort(reason) { this.signal.stop(reason) }
}
class MobileURLSearchParams {
  constructor(value = '') {
    this.pairs = []
    if (typeof value === 'string') {
      const decode = part => decodeURIComponent(part.replace(/\+/g,' '))
      for (const pair of value.replace(/^\?/,'').split('&')) {
        if (!pair) continue
        const split = pair.indexOf('=')
        this.append(decode(split < 0 ? pair : pair.slice(0,split)),split < 0 ? '' : decode(pair.slice(split+1)))
      }
    } else {
      const entries = typeof value[Symbol.iterator] === 'function' ? value : Object.entries(value)
      for (const [name, item] of entries) this.append(name,item)
    }
  }
  get size() { return this.pairs.length }
  append(name,value) { this.pairs.push([String(name),String(value)]) }
  get(name) { return this.pairs.find(pair => pair[0] === String(name))?.[1] ?? null }
  getAll(name) { return this.pairs.filter(pair => pair[0] === String(name)).map(pair => pair[1]) }
  has(name) { return this.get(name) !== null }
  delete(name) { this.pairs = this.pairs.filter(pair => pair[0] !== String(name)) }
  set(name,value) {
    const index = this.pairs.findIndex(pair => pair[0] === String(name))
    if (index < 0) return this.append(name,value)
    this.delete(name)
    this.pairs.splice(index,0,[String(name),String(value)])
  }
  entries() { return this.pairs.map(pair => pair.slice())[Symbol.iterator]() }
  [Symbol.iterator]() { return this.entries() }
  forEach(fn) { for (const [name,value] of this.pairs) fn(value,name,this) }
  toString() {
    const encode = part => encodeURIComponent(part).replace(/%20/g,'+').replace(/[!'()~]/g,c => '%' + c.charCodeAt(0).toString(16).toUpperCase())
    return this.pairs.map(([key,value]) => encode(key)+'='+encode(value)).join('&')
  }
}
class MobileURL {
  constructor(input,base) {
    const parsed = JSON.parse(mobileIO('parseURL',String(input),base == null ? '' : String(base)))
    Object.assign(this,parsed)
    this.hash = parsed.fragment ? '#' + parsed.fragment : ''
    this.search = parsed.query ? '?' + parsed.query : ''
  }
  get href() { return this.prefix + this.search + this.hash }
  get search() { const text = this.searchParams.toString(); return text ? '?' + text : '' }
  set search(input) { this.searchParams = new globalThis.URLSearchParams(String(input)) }
  toString() { return this.href }
  toJSON() { return this.href }
}
globalThis.URLSearchParams = globalThis.URLSearchParams || MobileURLSearchParams
globalThis.URL = globalThis.URL || MobileURL
const Headers = globalThis.Headers || MobileHeaders
const Response = globalThis.Response || MobileResponse
globalThis.Headers = Headers
globalThis.Response = Response
globalThis.AbortController = globalThis.AbortController || MobileAbortController
globalThis.AbortSignal = globalThis.AbortSignal || MobileAbortSignal
if (typeof AbortSignal.timeout !== 'function') AbortSignal.timeout = MobileAbortSignal.timeout
if (typeof AbortSignal.any !== 'function') AbortSignal.any = MobileAbortSignal.any
if (!globalThis.Request) globalThis.Request = class {
  constructor(input, init = {}) {
    this.url = String(input?.url || input)
    this.method = String(init.method || input?.method || 'GET').toUpperCase()
    this.headers = new Headers(init.headers ?? input?.headers)
    this.signal = init.signal ?? input?.signal ?? new AbortController().signal
    this.body = init.body ?? input?.body ?? null
  }
  clone() { return new Request(this) }
  async text() { return this.body == null ? '' : this.body instanceof ArrayBuffer || ArrayBuffer.isView(this.body) ? Buffer.from(this.body).toString() : String(this.body) }
  async json() { return JSON.parse(await this.text()) }
  async arrayBuffer() { return Buffer.from(this.body ?? '').buffer }
}
globalThis.fetch = async (input, init = {}) => {
  const abort = init.signal ?? input?.signal
  if (abort?.aborted) throw abort.reason ?? mobileAbortError()
  const url = typeof input === 'string' ? input : String(input?.url || input)
  const method = String(init.method || input?.method || 'GET')
  const headers = mobileHeaderEntries(input?.headers)
  Object.assign(headers, mobileHeaderEntries(init.headers))
  const value = init.body ?? input?.body ?? null
  let body = '', bodyBase64 = ''
  if (typeof value === 'string') body = value
  else if (value instanceof URLSearchParams) {
    body = value.toString()
    if (!headers['content-type']) headers['content-type'] = 'application/x-www-form-urlencoded;charset=UTF-8'
  }
  else if (value instanceof ArrayBuffer || ArrayBuffer.isView(value)) {
    const bytes = value instanceof ArrayBuffer ? new Uint8Array(value) : new Uint8Array(value.buffer, value.byteOffset, value.byteLength)
    bodyBase64 = mobileIO('base64Encode', mobileHex(bytes), 'base64')
  } else if (value != null) body = String(value)
  const request = {method, headers, body, bodyBase64, proxy:mobileFetchProxy}
  if (Number.isFinite(abort?.deadline)) request.timeoutMs = Math.max(1,Math.ceil(abort.deadline - Date.now()))
  const raw = await mobileIO('fetch', url, JSON.stringify(request))
  if (abort?.aborted) throw abort.reason ?? mobileAbortError()
  if (raw?.timeout) throw mobileTimeoutError()
  if (raw?.error) throw new Error(raw.error)
  return new MobileResponse({...raw, url:raw?.url || url})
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
  serve(config) {
    if (!workerArgs || typeof config?.fetch !== 'function' || config.tls || config.unix || config.websocket) throw new Error('Bun.serve requires a local HTTP worker')
    const server = http.createServer(async (req,res) => {
      let text = ''
      req.on('data',chunk=>{text+=chunk.toString()})
      const request = {
        url:'http://'+req.headers.host+req.url, method:req.method, headers:new Headers(req.headers),
        text:async()=>text, json:async()=>JSON.parse(text)
      }
      const response = await config.fetch(request)
      if (!response || typeof response.text !== 'function') throw new Error('Expected a Response')
      res.statusCode = response.status
      response.headers.forEach((value,name)=>res.setHeader(name,value))
      res.end(await response.text())
    })
    server.listen(config.port ?? 0,config.hostname ?? '127.0.0.1')
    const port = server.address().port
    return {port,hostname:'127.0.0.1',url:new URL('http://127.0.0.1:'+port+'/'),stop:()=>server.close()}
  },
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
    text: async () => mobileFS.readFileSync(String(path), 'utf8'),
    json: async () => JSON.parse(mobileFS.readFileSync(String(path), 'utf8')),
    arrayBuffer: async () => mobileFS.readFileSync(String(path)).buffer,
    bytes: async () => new Uint8Array(mobileFS.readFileSync(String(path))),
    exists: async () => mobileFS.existsSync(String(path))
  }),
  write: async (path, data) => { mobileFS.writeFileSync(String(path), data); return typeof data === 'string' ? Buffer.byteLength(data) : (data?.byteLength ?? 0) }
})
const mobileBufferLimit = 32 << 20
const mobileSize = size => {
  if (!Number.isSafeInteger(size) || size < 0 || size > mobileBufferLimit) throw new RangeError('Invalid buffer length')
  return size
}
const mobileHex = value => Uint8Array.prototype.toHex.call(value)
const mobileEncoder = new TextEncoder()
const mobileUtf8 = value => mobileEncoder.encode(String(value))
const mobileDecoder = new TextDecoder('utf-8', {ignoreBOM:true})
const mobileNormEnc = enc => {
  const s = String(enc || 'utf8').toLowerCase()
  if (s === 'utf-8' || s === 'utf') return 'utf8'
  if (s === 'binary') return 'latin1'
  if (s === 'utf-16le' || s === 'ucs2' || s === 'ucs-2') return 'utf16le'
  return s
}
const mobileInteger = (value, bits, signed) => {
  if (bits === 64) {
    const n = BigInt(value)
    if ((signed ? BigInt.asIntN(64, n) : BigInt.asUintN(64, n)) !== n) throw new RangeError('Integer out of range')
    return n
  }
  const n = Number(value), limit = 2 ** (signed ? bits - 1 : bits)
  if (n < (signed ? -limit : 0) || n >= limit) throw new RangeError('Integer out of range')
  return n
}
class MobileBuffer extends Uint8Array {
  static from(value, encodingOrOffset = 'utf8', length) {
    if (value instanceof MobileBuffer) return new MobileBuffer(value)
    if (value instanceof ArrayBuffer) {
      const off = typeof encodingOrOffset === 'number' ? encodingOrOffset : 0
      const len = typeof length === 'number' ? length : value.byteLength - off
      return new MobileBuffer(new Uint8Array(value, off, len))
    }
    if (ArrayBuffer.isView(value)) return new MobileBuffer(new Uint8Array(value.buffer, value.byteOffset, value.byteLength))
    if (Array.isArray(value)) return new MobileBuffer(value)
    if (typeof value === 'object' && value !== null && value.type === 'Buffer' && Array.isArray(value.data)) return new MobileBuffer(value.data)
    const text = String(value)
    const enc = mobileNormEnc(typeof encodingOrOffset === 'string' ? encodingOrOffset : 'utf8')
    if (enc === 'hex') {
      const even = text.length % 2 ? text.slice(0,-1) : text
      try { return new MobileBuffer(Uint8Array.fromHex(even).buffer) } catch (error) {
        if (!(error instanceof SyntaxError)) throw error
        const n = even.search(/[^0-9a-f]/i)
        return new MobileBuffer(Uint8Array.fromHex(even.slice(0, n - n % 2)).buffer)
      }
    }
    if (enc === 'base64' || enc === 'base64url') {
      const clean = text.replace(/\s+/g, '')
      if (!clean) return new MobileBuffer(0)
      return MobileBuffer.from(mobileIO('base64Decode', clean, enc), 'hex')
    }
    if (enc === 'latin1') {
      const out = new MobileBuffer(text.length)
      for (let i = 0; i < text.length; i++) out[i] = text.charCodeAt(i) & 0xff
      return out
    }
    if (enc === 'ascii') {
      const out = new MobileBuffer(text.length)
      for (let i = 0; i < text.length; i++) out[i] = text.charCodeAt(i) & 0x7f
      return out
    }
    if (enc === 'utf16le') {
      const out = new MobileBuffer(text.length * 2)
      for (let i = 0; i < text.length; i++) {
        const c = text.charCodeAt(i)
        out[i * 2] = c & 0xff
        out[i * 2 + 1] = c >>> 8
      }
      return out
    }
    if (enc !== 'utf8') throw new TypeError('Unknown encoding')
    return new MobileBuffer(mobileUtf8(text).buffer)
  }
  static alloc(size, fill = 0, encoding = 'utf8') {
    const out = new MobileBuffer(mobileSize(size))
    if (fill !== undefined && fill !== 0 && size > 0) {
      if (typeof fill === 'number') out.fill(fill & 255)
      else {
        const pat = MobileBuffer.isBuffer(fill) ? fill : MobileBuffer.from(fill, encoding)
        if (pat.length === 1) out.fill(pat[0])
        else if (pat.length > 1) {
          out.set(pat.subarray(0, size))
          for (let n = pat.length; n < size; n *= 2) out.copyWithin(n, 0, Math.min(n, size - n))
        }
      }
    }
    return out
  }
  static allocUnsafe(size) { return new MobileBuffer(mobileSize(size)) }
  static allocUnsafeSlow(size) { return new MobileBuffer(mobileSize(size)) }
  static concat(values, size) {
    const length = size === undefined ? values.reduce((n, item) => n + item.length, 0) : size
    const out = new MobileBuffer(mobileSize(length))
    let offset = 0
    for (const value of values) {
      if (!(value instanceof Uint8Array)) throw new TypeError('Expected byte array')
      const take = Math.min(length - offset, value.length)
      if (take > 0) out.set(take === value.length ? value : value.subarray(0,take),offset)
      offset += take
    }
    return out
  }
  static isBuffer(value) { return value instanceof MobileBuffer }
  static isEncoding(enc) { return typeof enc === 'string' && enc.length > 0 && ['utf8','hex','base64','base64url','latin1','ascii','utf16le'].includes(mobileNormEnc(enc)) }
  static byteLength(value, encoding = 'utf8') {
    if (ArrayBuffer.isView(value) || value instanceof ArrayBuffer) return value.byteLength
    const text = String(value), enc = mobileNormEnc(encoding)
    if (enc === 'utf16le') return text.length * 2
    if (enc === 'latin1' || enc === 'ascii') return text.length
    if (enc === 'hex') return Math.floor(text.length / 2)
    if (enc === 'base64' || enc === 'base64url') return Math.floor(text.replace(/\s+/g, '').replace(/=+$/, '').length * 3 / 4)
    return mobileUtf8(text).byteLength
  }
  static compare(a, b) {
    const x = a instanceof Uint8Array ? a : MobileBuffer.from(a)
    const y = b instanceof Uint8Array ? b : MobileBuffer.from(b)
    const len = Math.min(x.length, y.length)
    for (let i = 0; i < len; i++) if (x[i] !== y[i]) return x[i] < y[i] ? -1 : 1
    return x.length === y.length ? 0 : x.length < y.length ? -1 : 1
  }
  compare(target, targetStart = 0, targetEnd = target.length, sourceStart = 0, sourceEnd = this.length) {
    return MobileBuffer.compare(this.subarray(sourceStart, sourceEnd), target.subarray(targetStart, targetEnd))
  }
  subarray(start, end) {
    const view = super.subarray(start, end)
    Object.setPrototypeOf(view, MobileBuffer.prototype)
    return view
  }
  slice(start, end) { return this.subarray(start, end) }
  toString(encoding = 'utf8', start = 0, end = this.length) {
    start = Math.max(0, start)
    end = Math.max(0, end)
    const view = (start === 0 && end === this.length) ? this : super.subarray(start, end)
    const enc = mobileNormEnc(encoding)
    if (enc === 'hex') return mobileHex(view)
    if (enc === 'base64' || enc === 'base64url') return view.length ? mobileIO('base64Encode', mobileHex(view), enc) : ''
    if (enc === 'utf8') return mobileDecoder.decode(view)
    if (enc !== 'latin1' && enc !== 'ascii' && enc !== 'utf16le') throw new TypeError('Unknown encoding')
    const wide = enc === 'utf16le', mask = enc === 'ascii' ? 127 : 255
    const length = wide ? view.length - view.length % 2 : view.length
    const parts = [], codes = []
    for (let i = 0; i < length;) {
      codes.length = 0
      const end = Math.min(length, i + 2048)
      while (i < end) {
        const first = view[i++]
        codes.push(wide ? first | (view[i++] << 8) : first & mask)
      }
      parts.push(String.fromCharCode(...codes))
    }
    return parts.join('')
  }
  toJSON() { return {type: 'Buffer', data: Array.from(this)} }
  equals(value) { return value instanceof Uint8Array && this.length === value.length && this.every((byte, index) => byte === value[index]) }
  write(str, offset = 0, length, encoding = 'utf8') {
    if (typeof offset === 'string') { encoding = offset; offset = 0; length = this.length }
    else if (typeof length === 'string') { encoding = length; length = this.length - offset }
    if (!Number.isInteger(offset) || offset < 0 || offset > this.length || length !== undefined && (!Number.isInteger(length) || length < 0)) throw new RangeError('Invalid buffer range')
    const maxLen = Math.min(length === undefined ? this.length - offset : length, this.length - offset)
    if (maxLen <= 0 || offset < 0 || offset >= this.length) return 0
    if (mobileNormEnc(encoding) === 'utf8') return mobileEncoder.encodeInto(String(str), this.subarray(offset, offset + maxLen)).written
    const src = MobileBuffer.from(String(str), encoding)
    let n = Math.min(src.length, maxLen)
    if (mobileNormEnc(encoding) === 'utf16le') n -= n % 2
    this.set(src.subarray(0, n), offset)
    return n
  }
  copy(target, targetStart = 0, sourceStart = 0, sourceEnd = this.length) {
    if (targetStart < 0 || sourceStart < 0 || sourceStart > this.length || sourceEnd < 0) throw new RangeError('Invalid copy range')
    const src = super.subarray(sourceStart, sourceEnd)
    const n = Math.min(src.length, Math.max(0, target.length - targetStart))
    if (n > 0) target.set(src.subarray(0, n), targetStart)
    return n
  }
  indexOf(val, byteOffset = 0, encoding = 'utf8') {
    if (typeof byteOffset === 'string') { encoding = byteOffset; byteOffset = 0 }
    byteOffset = Math.trunc(byteOffset) || 0
    if (byteOffset < 0) byteOffset = Math.max(0, this.length + byteOffset)
    if (typeof val === 'number') return super.indexOf(val & 255, byteOffset)
    const needle = val instanceof Uint8Array ? val : MobileBuffer.from(String(val), encoding)
    if (needle.length === 0) return Math.min(byteOffset, this.length)
    if (needle.length > this.length - byteOffset) return -1
    const last = needle.length - 1
    for (let i = super.indexOf(needle[0], byteOffset); i >= 0 && i + last < this.length; i = super.indexOf(needle[0], i + 1)) {
      if (this[i + last] !== needle[last]) continue
      let j = 1
      while (j < last && this[i + j] === needle[j]) j++
      if (j >= last) return i
    }
    return -1
  }
  includes(val, byteOffset = 0, encoding = 'utf8') { return this.indexOf(val, byteOffset, encoding) !== -1 }
  _dv(off) {
    if (!Number.isInteger(off) || off < 0) throw new RangeError('Invalid buffer offset')
    return new DataView(this.buffer, this.byteOffset, this.byteLength)
  }
  readUInt8(off = 0) { return this._dv(off).getUint8(off) }
  readInt8(off = 0) { return this._dv(off).getInt8(off) }
  readUInt16BE(off = 0) { return this._dv(off).getUint16(off, false) }
  readUInt16LE(off = 0) { return this._dv(off).getUint16(off, true) }
  readInt16BE(off = 0) { return this._dv(off).getInt16(off, false) }
  readInt16LE(off = 0) { return this._dv(off).getInt16(off, true) }
  readUInt32BE(off = 0) { return this._dv(off).getUint32(off, false) }
  readUInt32LE(off = 0) { return this._dv(off).getUint32(off, true) }
  readInt32BE(off = 0) { return this._dv(off).getInt32(off, false) }
  readInt32LE(off = 0) { return this._dv(off).getInt32(off, true) }
  readFloatBE(off = 0) { return this._dv(off).getFloat32(off, false) }
  readFloatLE(off = 0) { return this._dv(off).getFloat32(off, true) }
  readDoubleBE(off = 0) { return this._dv(off).getFloat64(off, false) }
  readDoubleLE(off = 0) { return this._dv(off).getFloat64(off, true) }
  readBigUInt64BE(off = 0) { return this._dv(off).getBigUint64(off, false) }
  readBigUInt64LE(off = 0) { return this._dv(off).getBigUint64(off, true) }
  readBigInt64BE(off = 0) { return this._dv(off).getBigInt64(off, false) }
  readBigInt64LE(off = 0) { return this._dv(off).getBigInt64(off, true) }
  writeUInt8(val, off = 0) { this._dv(off).setUint8(off, mobileInteger(val, 8, false)); return off + 1 }
  writeInt8(val, off = 0) { this._dv(off).setInt8(off, mobileInteger(val, 8, true)); return off + 1 }
  writeUInt16BE(val, off = 0) { this._dv(off).setUint16(off, mobileInteger(val, 16, false), false); return off + 2 }
  writeUInt16LE(val, off = 0) { this._dv(off).setUint16(off, mobileInteger(val, 16, false), true); return off + 2 }
  writeInt16BE(val, off = 0) { this._dv(off).setInt16(off, mobileInteger(val, 16, true), false); return off + 2 }
  writeInt16LE(val, off = 0) { this._dv(off).setInt16(off, mobileInteger(val, 16, true), true); return off + 2 }
  writeUInt32BE(val, off = 0) { this._dv(off).setUint32(off, mobileInteger(val, 32, false), false); return off + 4 }
  writeUInt32LE(val, off = 0) { this._dv(off).setUint32(off, mobileInteger(val, 32, false), true); return off + 4 }
  writeInt32BE(val, off = 0) { this._dv(off).setInt32(off, mobileInteger(val, 32, true), false); return off + 4 }
  writeInt32LE(val, off = 0) { this._dv(off).setInt32(off, mobileInteger(val, 32, true), true); return off + 4 }
  writeFloatBE(val, off = 0) { this._dv(off).setFloat32(off, val, false); return off + 4 }
  writeFloatLE(val, off = 0) { this._dv(off).setFloat32(off, val, true); return off + 4 }
  writeDoubleBE(val, off = 0) { this._dv(off).setFloat64(off, val, false); return off + 8 }
  writeDoubleLE(val, off = 0) { this._dv(off).setFloat64(off, val, true); return off + 8 }
  writeBigUInt64BE(val, off = 0) { this._dv(off).setBigUint64(off, mobileInteger(val, 64, false), false); return off + 8 }
  writeBigUInt64LE(val, off = 0) { this._dv(off).setBigUint64(off, mobileInteger(val, 64, false), true); return off + 8 }
  writeBigInt64BE(val, off = 0) { this._dv(off).setBigInt64(off, mobileInteger(val, 64, true), false); return off + 8 }
  writeBigInt64LE(val, off = 0) { this._dv(off).setBigInt64(off, mobileInteger(val, 64, true), true); return off + 8 }
  readUint8(off = 0) { return this.readUInt8(off) }
  readUint16BE(off = 0) { return this.readUInt16BE(off) }
  readUint16LE(off = 0) { return this.readUInt16LE(off) }
  readUint32BE(off = 0) { return this.readUInt32BE(off) }
  readUint32LE(off = 0) { return this.readUInt32LE(off) }
  writeUint8(v, off = 0) { return this.writeUInt8(v, off) }
  writeUint16BE(v, off = 0) { return this.writeUInt16BE(v, off) }
  writeUint16LE(v, off = 0) { return this.writeUInt16LE(v, off) }
  writeUint32BE(v, off = 0) { return this.writeUInt32BE(v, off) }
  writeUint32LE(v, off = 0) { return this.writeUInt32LE(v, off) }
}
const Buffer = MobileBuffer
globalThis.Buffer = Buffer
const mobileCryptoKeyIDs = new Set()
const mobileToBytes = (value, encoding) => {
  if (value instanceof Uint8Array) return value
  if (value instanceof ArrayBuffer) return new Uint8Array(value)
  if (ArrayBuffer.isView(value)) return new Uint8Array(value.buffer, value.byteOffset, value.byteLength)
  if (!Array.isArray(value) && typeof value !== 'string') throw new TypeError('Expected a string or byte array')
  return Buffer.from(value, encoding || 'utf8')
}
const mobileCryptoHex = (value, limit = 1 << 20) => {
  if (!(value instanceof ArrayBuffer) && !ArrayBuffer.isView(value)) throw new TypeError('Expected a BufferSource')
  if (value.byteLength > limit) throw new RangeError('Crypto input too large')
  return mobileHex(value instanceof ArrayBuffer ? new Uint8Array(value) : new Uint8Array(value.buffer, value.byteOffset, value.byteLength))
}
const mobileCheckTag = (ivBytes, size) => {
  if (!Number.isInteger(size) || size < 12 || size > 16 || ivBytes < 1 || ivBytes > 256 || ivBytes !== 12 && size !== 16) throw new RangeError('Invalid GCM parameters')
}
const mobileWebCrypto = (() => {
  const io = mobileIO
  const stringify = JSON.stringify
  const fromHex = Uint8Array.fromHex
  const keys = new WeakMap()
  const lookup = keys.get.bind(keys)
  const store = keys.set.bind(keys)
  const algName = alg => String(typeof alg === 'string' ? alg : alg?.name || '').toUpperCase()
  const hashName = a => {
    const hash = algName(a).replace('-', '').toLowerCase()
    if (!['sha1','sha256','sha384','sha512'].includes(hash)) throw new Error('Unsupported WebCrypto hash')
    return hash
  }
  const requireKey = (key, name, usage) => {
    const secret = lookup(key)
    if (!secret || secret.name !== name || !secret.usages[usage]) throw new Error('Invalid key or usage')
    return secret
  }
  const mac = (algorithm, key, data, usage) => {
    if (algName(algorithm) !== 'HMAC') throw new Error('Expected HMAC')
    const secret = requireKey(key, 'HMAC', usage)
    if (algorithm.hash !== undefined && hashName(algorithm.hash) !== secret.hash) throw new Error('Invalid HMAC hash')
    return io('hmac', secret.hash, secret.hex, mobileCryptoHex(data))
  }
  const cipher = (action, alg, key, data) => {
    const name = algName(alg)
    const secret = requireKey(key, name, action)
    const ivHex = mobileCryptoHex(alg.iv, 256)
    const gcm = name === 'AES-GCM'
    const algID = 'aes-' + secret.hex.length * 4 + (gcm ? '-gcm' : '-cbc')
    const input = {__proto__:null, action, alg:algID, keyHex:secret.hex, ivHex, dataHex:''}
    if (gcm) {
      const tagLen = alg.tagLength === undefined ? 16 : alg.tagLength / 8
      mobileCheckTag(ivHex.length / 2, tagLen)
      input.tagLen = tagLen
      input.aadHex = alg.additionalData === undefined ? '' : mobileCryptoHex(alg.additionalData)
      if (action === 'decrypt') {
        const hex = mobileCryptoHex(data, (1 << 20) + tagLen)
        if (hex.length < tagLen * 2) throw new Error('Ciphertext too short')
        input.dataHex = hex.slice(0, -2 * tagLen)
        input.tagHex = hex.slice(-2 * tagLen)
      } else input.dataHex = mobileCryptoHex(data)
    } else {
      if (ivHex.length !== 32) throw new Error('Invalid CBC IV')
      input.dataHex = mobileCryptoHex(data)
      input.autoPad = true
    }
    const res = JSON.parse(io('cipher', stringify(input)))
    return fromHex(res.dataHex + (gcm && action === 'encrypt' ? res.tagHex : '')).buffer
  }
  const subtle = Object.freeze({
    async digest(algorithm, data) {
      return fromHex(io('hash', hashName(algorithm), 'hex:' + mobileCryptoHex(data))).buffer
    },
    async importKey(format, keyData, algorithm, extractable, keyUsages) {
      const name = algName(algorithm)
      const allowed = name === 'HMAC' ? ['sign','verify'] : name === 'PBKDF2' ? ['deriveBits'] : name === 'AES-GCM' || name === 'AES-CBC' ? ['encrypt','decrypt'] : []
      const usages = Array.from(keyUsages || [])
      if (format !== 'raw' || !usages.length || usages.some(u => !allowed.includes(u))) throw new Error('Invalid key format, algorithm or usages')
      if (name === 'PBKDF2' && extractable) throw new Error('PBKDF2 keys cannot be exported')
      const hex = mobileCryptoHex(keyData, name === 'PBKDF2' ? 65536 : 1 << 20)
      const length = hex.length * 4
      const alg = {name}
      let hash
      if (name === 'HMAC') {
        hash = hashName(algorithm.hash)
        if (!length || algorithm.length !== undefined && algorithm.length !== length) throw new Error('Invalid HMAC key length')
        alg.hash = Object.freeze({name:hash.toUpperCase().replace('SHA','SHA-')})
        alg.length = length
      } else if (name !== 'PBKDF2') {
        if (![128,192,256].includes(length)) throw new Error('Invalid AES key length')
        alg.length = length
      }
      const key = Object.freeze({type:'secret', extractable:!!extractable, algorithm:Object.freeze(alg), usages:Object.freeze(usages)})
      const permissions = Object.create(null)
      for (const usage of usages) permissions[usage] = true
      store(key, {hex, name, hash, extractable:!!extractable, usages:permissions})
      return key
    },
    async exportKey(format, key) {
      const secret = lookup(key)
      if (format !== 'raw' || !secret?.extractable) throw new Error('Key is not exportable')
      return fromHex(secret.hex).buffer
    },
    async sign(algorithm, key, data) { return fromHex(mac(algorithm, key, data, 'sign')).buffer },
    async verify(algorithm, key, signature, data) {
      const expected = mac(algorithm, key, data, 'verify')
      const actual = mobileCryptoHex(signature)
      return expected.length === actual.length && Boolean(io('timingSafeEqual', expected, actual))
    },
    async encrypt(algorithm, key, data) { return cipher('encrypt', algorithm, key, data) },
    async decrypt(algorithm, key, data) { return cipher('decrypt', algorithm, key, data) },
    async deriveBits(algorithm, baseKey, length) {
      if (algName(algorithm) !== 'PBKDF2' || !Number.isInteger(length) || length <= 0 || length % 8 || !Number.isInteger(algorithm.iterations)) throw new Error('Invalid PBKDF2 parameters')
      const secret = requireKey(baseKey, 'PBKDF2', 'deriveBits')
      return fromHex(io('pbkdf2', secret.hex, mobileCryptoHex(algorithm.salt, 65536), String(algorithm.iterations), hashName(algorithm.hash), String(length / 8))).buffer
    }
  })
  const getRandomValues = arr => {
    if (!ArrayBuffer.isView(arr) || arr instanceof Float32Array || arr instanceof Float64Array || arr instanceof DataView) throw new TypeError('Expected an integer TypedArray')
    if (arr.byteLength > 65536) throw new RangeError('Random value quota exceeded')
    const bytes = new Uint8Array(arr.buffer, arr.byteOffset, arr.byteLength)
    let off = 0
    while (off < bytes.length) {
      const chunk = Math.min(4096, bytes.length - off)
      bytes.set(Buffer.from(mobileIO('randomHex', String(chunk)), 'hex'), off)
      off += chunk
    }
    return arr
  }
  return Object.freeze({subtle, getRandomValues, randomUUID: () => mobileIO('uuid')})
})()
const mobileCryptoParts = () => {
  const parts = []
  let remaining = 1 << 20, done = false
  return {
    add(data, enc) {
      if (done) throw new Error('Already finalized')
      const hex = mobileCryptoHex(mobileToBytes(data, enc), remaining)
      remaining -= hex.length / 2
      if (hex) parts.push(hex)
    },
    finish() {
      if (done) throw new Error('Already finalized')
      done = true
      const hex = parts.join('')
      parts.length = 0
      return hex
    }
  }
}
const mobileCipherStream = (action, algorithm, key, iv, options = {}) => {
  const keyHex = mobileCryptoHex(mobileToBytes(key), 32)
  const ivHex = iv == null ? '' : mobileCryptoHex(mobileToBytes(iv), 256)
  const alg = String(algorithm).toLowerCase()
  if (!crypto.getCiphers().includes(alg) || alg.split('-')[1] !== String(keyHex.length * 4)) throw new Error('Invalid cipher or key length')
  const gcm = alg.endsWith('-gcm')
  const parts = mobileCryptoParts()
  let aadHex = '', tagHex = '', outTag = null, autoPad = true, finalized = false
  const tagLen = options?.authTagLength ?? 16
  if (gcm) mobileCheckTag(ivHex.length / 2, tagLen)
  else if (ivHex.length !== 32) throw new Error('Invalid IV length')
  return {
    setAAD(buf) {
      if (finalized || !gcm) throw new Error('Invalid cipher state')
      aadHex = mobileCryptoHex(mobileToBytes(buf))
      return this
    },
    setAuthTag(buf, enc) {
      if (finalized || !gcm || action !== 'decrypt' || tagHex) throw new Error('Invalid cipher state')
      const hex = mobileCryptoHex(mobileToBytes(buf, enc), 16)
      if (hex.length !== 2 * tagLen) throw new Error('Invalid GCM tag length')
      tagHex = hex
      return this
    },
    getAuthTag() {
      if (!finalized || !outTag) throw new Error('Attempting to get auth tag in unsupported state')
      return outTag
    },
    setAutoPadding(v = true) { autoPad = !!v; return this },
    update(data, inputEncoding, outputEncoding) {
      if (finalized) throw new Error('Cipher already finalized')
      parts.add(data, inputEncoding)
      return outputEncoding ? '' : Buffer.alloc(0)
    },
    final(outputEncoding) {
      if (finalized) throw new Error('Cipher already finalized')
      finalized = true
      const dataHex = parts.finish()
      const res = JSON.parse(mobileIO('cipher', JSON.stringify({
        action, alg, keyHex, ivHex, dataHex, aadHex, tagHex, tagLen, autoPad
      })))
      if (res.tagHex) outTag = Buffer.from(res.tagHex, 'hex')
      const out = Buffer.from(res.dataHex || '', 'hex')
      return outputEncoding ? out.toString(outputEncoding) : out
    }
  }
}
const crypto = Object.freeze({
  constants:Object.freeze({RSA_PKCS1_OAEP_PADDING:4,RSA_NO_PADDING:3}),
  webcrypto: mobileWebCrypto,
  subtle: mobileWebCrypto.subtle,
  getRandomValues: mobileWebCrypto.getRandomValues,
  randomUUID: () => mobileIO('uuid'),
  randomBytes(size, callback) {
    if (!Number.isSafeInteger(size) || size < 0 || size > 1 << 20) throw new RangeError('Invalid randomBytes size')
    const result = Buffer.alloc(size)
    for (let off = 0; off < size; off += 4096) {
      const chunk = Math.min(4096, size - off)
      result.set(Uint8Array.fromHex(mobileIO('randomHex', String(chunk))), off)
    }
    if (typeof callback === 'function') { Promise.resolve().then(() => callback(null, result)); return }
    return result
  },
  randomInt(min, max, callback) {
    if (typeof max === 'function') { callback = max; max = min; min = 0 }
    else if (max === undefined) { max = min; min = 0 }
    const range = max - min
    const space = 2 ** 48
    if (!Number.isSafeInteger(min) || !Number.isSafeInteger(max) || range <= 0 || range >= space) throw new RangeError('Invalid range')
    const limit = space - space % range
    let sample
    do { sample = parseInt(mobileIO('randomHex', '6'), 16) } while (sample >= limit)
    const val = min + sample % range
    if (typeof callback === 'function') { Promise.resolve().then(() => callback(null, val)); return }
    return val
  },
  timingSafeEqual(a, b) {
    const ba = mobileToBytes(a), bb = mobileToBytes(b)
    if (ba.length !== bb.length) throw new RangeError('Input buffers must have the same byte length')
    if (ba.length === 0) return true
    return Boolean(mobileIO('timingSafeEqual', mobileCryptoHex(ba), mobileCryptoHex(bb)))
  },
  createHash(algorithm) {
    const parts = mobileCryptoParts()
    return {
      update(value, encoding) { parts.add(value, encoding); return this },
      digest(encoding) {
        const hex = parts.finish()
        const result = Buffer.from(mobileIO('hash', String(algorithm), 'hex:' + hex), 'hex')
        return encoding ? result.toString(encoding) : result
      }
    }
  },
  createHmac(algorithm, key) {
    const keyHex = mobileCryptoHex(mobileToBytes(key))
    const parts = mobileCryptoParts()
    return {
      update(value, encoding) { parts.add(value, encoding); return this },
      digest(encoding) {
        const hex = parts.finish()
        const result = Buffer.from(mobileIO('hmac', String(algorithm), keyHex, hex), 'hex')
        return encoding ? result.toString(encoding) : result
      }
    }
  },
  createCipheriv(algorithm, key, iv, options) { return mobileCipherStream('encrypt', algorithm, key, iv, options) },
  createDecipheriv(algorithm, key, iv, options) { return mobileCipherStream('decrypt', algorithm, key, iv, options) },
  pbkdf2Sync(password, salt, iterations, keylen, digest = 'sha1') {
    return Buffer.from(mobileIO('pbkdf2', mobileCryptoHex(mobileToBytes(password), 65536), mobileCryptoHex(mobileToBytes(salt), 65536), String(Number(iterations)), String(digest), String(Number(keylen))), 'hex')
  },
  pbkdf2(password, salt, iterations, keylen, digest, callback) {
    if (typeof digest === 'function') { callback = digest; digest = 'sha1' }
    Promise.resolve().then(() => crypto.pbkdf2Sync(password, salt, iterations, keylen, digest)).then(res => callback(null, res), err => callback(err))
  },
  scryptSync(password, salt, keylen, options = {}) {
    const opts = {N: options.N ?? options.cost ?? 16384, r: options.r ?? options.blockSize ?? 8, p: options.p ?? options.parallelization ?? 1, maxmem: options.maxmem ?? (32 << 20)}
    return Buffer.from(mobileIO('scrypt', mobileCryptoHex(mobileToBytes(password), 65536), mobileCryptoHex(mobileToBytes(salt), 65536), String(Number(keylen)), JSON.stringify(opts)), 'hex')
  },
  scrypt(password, salt, keylen, options, callback) {
    if (typeof options === 'function') { callback = options; options = {} }
    Promise.resolve().then(() => crypto.scryptSync(password, salt, keylen, options)).then(res => callback(null, res), err => callback(err))
  },
  getHashes() { return ['md5', 'sha1', 'sha256', 'sha384', 'sha512'] },
  getCiphers() { return ['aes-128-gcm','aes-192-gcm','aes-256-gcm','aes-128-cbc','aes-192-cbc','aes-256-cbc','aes-128-ctr','aes-192-ctr','aes-256-ctr'] },
  generateKeyPairSync(algorithm, options = {}) {
    if (algorithm !== 'rsa' || Number(options.modulusLength || 2048) !== 2048) throw new Error('iOS supports RSA-2048 plugin sign-in keys')
    const pair = JSON.parse(mobileIO('rsaGenerate','2048'))
    mobileCryptoKeyIDs.add(String(pair.id))
    const publicKey = {export(settings = {}) {
      if (settings.type !== 'pkcs1' || settings.format !== 'der') throw new Error('iOS supports PKCS1 DER public keys')
      return Buffer.from(String(pair.public),'hex')
    }}
    return {privateKey:{__mobileRSAKeyID:String(pair.id)},publicKey}
  },
  privateDecrypt(options = {}, ciphertext) {
    const key = options.key?.__mobileRSAKeyID
    if (!key) throw new Error('iOS RSA private key is unavailable')
    const padding = options.padding === 3 ? 'none' : options.padding === 4 ? 'oaep' : ''
    const input = Buffer.isBuffer(ciphertext) ? ciphertext : Buffer.from(ciphertext)
    return Buffer.from(mobileIO('rsaDecrypt',String(key),padding,String(options.oaepHash || 'sha1'),mobileHex(input)),'hex')
  }
})
if (!globalThis.crypto) globalThis.crypto = mobileWebCrypto
const mobileHttpServers = new Map()
const http = Object.freeze({
  STATUS_CODES:Object.freeze({100:'Continue',101:'Switching Protocols',200:'OK',201:'Created',202:'Accepted',204:'No Content',206:'Partial Content',301:'Moved Permanently',302:'Found',303:'See Other',304:'Not Modified',307:'Temporary Redirect',308:'Permanent Redirect',400:'Bad Request',401:'Unauthorized',403:'Forbidden',404:'Not Found',405:'Method Not Allowed',408:'Request Timeout',409:'Conflict',410:'Gone',413:'Payload Too Large',415:'Unsupported Media Type',418:"I'm a Teapot",422:'Unprocessable Entity',429:'Too Many Requests',500:'Internal Server Error',501:'Not Implemented',502:'Bad Gateway',503:'Service Unavailable',504:'Gateway Timeout'}),
  createServer(handler) {
    let id = '', port = 0, closed = false
    class Server extends mobileEvents {
      get listening(){return !!id && !closed}
      listen(...args) {
        if (id || closed) throw new Error('Server already used')
        const config = args[0] && typeof args[0] === 'object' ? args[0] : null
        const requested = Number(config ? config.port ?? 0 : args[0] || 0)
        const host = config ? config.host || '127.0.0.1' : typeof args[1] === 'string' ? args[1] : '127.0.0.1'
        if (!Number.isInteger(requested) || requested < 0 || requested > 65535 || config?.path) throw new Error('Invalid listener')
        if (host !== '127.0.0.1' && host !== 'localhost') throw new Error('iOS callback server must bind to loopback')
        try {
          id = mobileIO('uuid')
          const result = JSON.parse(mobileIO('httpListen', id, String(requested)))
          id = result.id
          port = Number(result.port)
          mobileHttpServers.set(id,{handler,server})
        } catch (error) {
          id = ''
          this.emit('error',error)
          return this
        }
        const callback = args.find(value => typeof value === 'function')
        if (callback) callback.call(this)
        Promise.resolve().then(()=>{if (this.listening) this.emit('listening')})
        return this
      }
      address() { return this.listening ? {address:'127.0.0.1',family:'IPv4',port} : null }
      close(callback) {
        if (!closed && id) mobileIO('httpClose',id)
        closed = true
        if (id) mobileHttpServers.delete(id)
        if (callback) callback()
        return this
      }
      closeAllConnections() { return this.close() }
    }
    const server = new Server()
    return server
  }
})
const workerArgs = mobileIO('workerArgv')
const workerStream = stream => Object.freeze({write(value) {return mobileIO('workerWrite',stream,String(value))}})
const workerLog = stream => (...values) => workerStream(stream).write(values.map(v=>typeof v==='object'?JSON.stringify(v):String(v)).join(' ')+'\n')
const console = workerArgs ? Object.freeze({log:workerLog('stdout'),info:workerLog('stdout'),debug:workerLog('stdout'),warn:workerLog('stderr'),error:workerLog('stderr')}) : Object.freeze({log(){}, warn(){}, info(){}, error(){}, debug(){}})
const mobileEvents = (() => {
  const events = Symbol('events')
  function EventEmitter() { this[events] = new Map() }
  function check(fn) {
    if (typeof fn !== 'function') throw new TypeError('Expected an event listener')
  }
  function add(target, key, fn, front, single) {
    check(fn)
    const map = target[events]
    if (map.has('newListener')) target.emit('newListener', key, fn)
    let listener = fn
    if (single) {
      let fired = false
      listener = (...args) => {
        if (fired) return
        fired = true
        target.removeListener(key, listener)
        return fn.apply(target, args)
      }
      listener.listener = fn
    }
    const list = map.get(key) || []
    if (front) list.unshift(listener)
    else list.push(listener)
    map.set(key, list)
    return target
  }
  const proto = EventEmitter.prototype
  Object.assign(proto, {
    on(key, fn) { return add(this, key, fn, false, false) },
    once(key, fn) { return add(this, key, fn, false, true) },
    prependListener(key, fn) { return add(this, key, fn, true, false) },
    prependOnceListener(key, fn) { return add(this, key, fn, true, true) },
    removeListener(key, fn) {
      check(fn)
      const map = this[events], list = map.get(key)
      if (!list) return this
      for (let i = list.length - 1; i >= 0; i--) {
        const item = list[i]
        if (item !== fn && item.listener !== fn) continue
        list.splice(i, 1)
        if (!list.length) map.delete(key)
        if (map.has('removeListener')) this.emit('removeListener', key, item.listener || item)
        break
      }
      return this
    },
    removeAllListeners(key) {
      const map = this[events]
      if (!map.has('removeListener')) {
        if (arguments.length) map.delete(key)
        else map.clear()
      } else if (arguments.length) {
        for (const item of this.rawListeners(key).reverse()) this.removeListener(key, item)
      } else {
        for (const name of this.eventNames()) if (name !== 'removeListener') this.removeAllListeners(name)
        this.removeAllListeners('removeListener')
        map.clear()
      }
      return this
    },
    eventNames() { return Array.from(this[events].keys()) },
    rawListeners(key) { return this[events].get(key)?.slice() || [] },
    listeners(key) { return this.rawListeners(key).map(item => item.listener || item) },
    listenerCount(key, fn) {
      const list = this[events].get(key) || []
      return fn === undefined ? list.length : list.filter(item => item === fn || item.listener === fn).length
    },
    emit(key, ...args) {
      const list = this[events].get(key)
      if (!list) {
        if (key !== 'error') return false
        if (args[0] instanceof Error) throw args[0]
        throw Object.assign(new Error('Unhandled error event'), {code:'ERR_UNHANDLED_ERROR', context:args[0]})
      }
      for (const fn of list.slice()) fn.apply(this, args)
      return true
    }
  })
  proto.addListener = proto.on
  proto.off = proto.removeListener
  function once(target, key, {signal} = {}) {
    return new Promise((resolve, reject) => {
      const emitter = typeof target?.once === 'function' && typeof target?.removeListener === 'function'
      const eventTarget = value => typeof value?.addEventListener === 'function' && typeof value?.removeEventListener === 'function'
      if (!emitter && !eventTarget(target)) throw new TypeError('Expected EventEmitter or EventTarget')
      if (signal !== undefined && (!eventTarget(signal) || typeof signal.aborted !== 'boolean')) throw new TypeError('Invalid abort signal')
      const cleanup = () => {
        if (emitter) {
          target.removeListener(key, done)
          if (key !== 'error') target.removeListener('error', fail)
        } else target.removeEventListener(key, done)
        signal?.removeEventListener('abort', abort)
      }
      const done = (...args) => { cleanup(); resolve(args) }
      const fail = error => { cleanup(); reject(error) }
      const abort = () => fail(Object.assign(new Error('The operation was aborted'), {name:'AbortError', code:'ABORT_ERR', cause:signal.reason}))
      if (signal?.aborted) return abort()
      if (emitter) {
        target.once(key, done)
        if (key !== 'error') target.once('error', fail)
      } else target.addEventListener(key, done, {once:true})
      signal?.addEventListener('abort', abort, {once:true})
      if (signal?.aborted) abort()
    })
  }
  return Object.freeze(Object.assign(EventEmitter, {EventEmitter, once, listenerCount:(target, key) => target.listenerCount(key)}))
})()
const mobileChildProcess = (()=>{
  function start(mode,command,args,opts={}) {
    if (!['node','nodejs','bun'].includes(command) || !Array.isArray(args) || !args.length || args.some(arg=>typeof arg!=='string') || args[0].startsWith('-') || opts.shell || opts.detached || opts.env || opts.input || (opts.cwd && opts.cwd!=='/package')) {
      throw Object.assign(new Error('iOS 仅支持运行插件包内的独立脚本'),{code:'ENOTSUP'})
    }
    return JSON.parse(mobileIO('workerStart',mode,JSON.stringify(args)))
  }
  function child(result) {
    const channel=()=>Object.assign(new mobileEvents(),{setEncoding(value){if(value!=='utf8')throw new Error('UTF-8 only');this.text=true;return this}})
    const instance=Object.assign(new mobileEvents(),{
      stdout:channel(),stderr:channel(),exitCode:null,killed:false,
      kill(signal='SIGTERM') {
        if (this.killed || !result.handle || !['SIGTERM','SIGKILL'].includes(signal)) return false
        this.killed=mobileIO('workerStop',result.handle)
        if(this.killed) Promise.resolve().then(()=>{this.emit('exit',null,signal);this.emit('close',null,signal)})
        return this.killed
      }
    })
    if(result.handle) {
      instance.port=result.port
      instance.url='http://127.0.0.1:'+result.port
      instance.serviceHeaders=Object.freeze({'X-Magpie-Service':result.access})
    }
    Promise.resolve().then(()=>{
      instance.emit('spawn')
      for(const key of ['stdout','stderr']) {
        if(result[key]) instance[key].emit('data',instance[key].text?result[key]:Buffer.from(result[key]))
        if(!result.handle) instance[key].emit('end')
      }
      if(!result.handle){ instance.exitCode=0;instance.emit('exit',0,null);instance.emit('close',0,null) }
    })
    return instance
  }
  return Object.freeze({
    spawn(command,args,opts){return child(start('spawn',command,args,opts))},
    execFileSync(command,args,opts={}) {
      const r=start('run',command,args,opts)
      return opts.encoding==='utf8'?r.stdout:Buffer.from(r.stdout)
    },
    execFile(command,args,opts,callback){
      if(typeof opts==='function'){callback=opts;opts={}}
      let result
      try {result=start('run',command,args,opts)} catch(error){
        if(typeof callback!=='function') throw error
        Promise.resolve().then(()=>callback(error,'',''))
        return new mobileEvents()
      }
      const handle=child(result)
      if(typeof callback==='function') Promise.resolve().then(()=>callback(null,result.stdout,result.stderr))
      return handle
    }
  })
})()
const structuredClone = value => value === undefined ? undefined : JSON.parse(JSON.stringify(value))
const mobilePath = Object.freeze({
  sep:'/', delimiter:':',
  isAbsolute: value => typeof value === 'string' && value.startsWith('/'),
  normalize(value) {
    if (typeof value !== 'string') throw new TypeError('path must be a string')
    const absolute = value.startsWith('/'), parts = []
    for (const piece of value.split('/')) {
      if (!piece || piece === '.') continue
      if (piece === '..') {
        if (parts.length && parts[parts.length-1] !== '..') parts.pop()
        else if (!absolute) parts.push(piece)
      } else parts.push(piece)
    }
    return (absolute ? '/' : '') + parts.join('/') || '.'
  },
  join: (...values) => mobilePath.normalize(values.filter(v => v !== '').join('/')),
  resolve: (...values) => mobilePath.normalize(values.reduce((path,part) => part.startsWith('/') ? part : path+'/'+part, '/data')),
  dirname(value) {
    const path = mobilePath.normalize(value), pos = path.lastIndexOf('/')
    return pos < 0 ? '.' : path.slice(0,pos) || '/'
  },
  basename(value, suffix) {
    const name = value.replace(/\/+$/,'').split('/').pop()
    return suffix && name.endsWith(suffix) ? name.slice(0,-suffix.length) : name
  },
  extname(value) {
    const name = mobilePath.basename(value), pos = name.lastIndexOf('.')
    return pos > 0 ? name.slice(pos) : ''
  },
  relative(from, to) {
    const f = mobilePath.resolve(from).split('/').filter(Boolean)
    const t = mobilePath.resolve(to).split('/').filter(Boolean)
    let i = 0
    while (i < f.length && i < t.length && f[i] === t[i]) i++
    const up = new Array(f.length - i).fill('..')
    return up.concat(t.slice(i)).join('/')
  },
  parse(value) {
    if (typeof value !== 'string') throw new TypeError('path must be a string')
    const root = value.startsWith('/') ? '/' : ''
    const base = mobilePath.basename(value)
    const ext = mobilePath.extname(base)
    const name = ext ? base.slice(0, -ext.length) : base
    const dir = value ? (value === '/' ? '/' : mobilePath.dirname(value)) : ''
    return {root, dir: value.includes('/') ? dir : '', base, ext, name}
  },
  format(obj = {}) {
    const dir = obj.dir || obj.root || ''
    const base = obj.base || ((obj.name || '') + (obj.ext || ''))
    if (!dir) return base
    return dir === obj.root ? dir + base : dir.replace(/\/+$/, '') + '/' + base
  },
  toNamespacedPath: value => value,
  get posix() { return mobilePath }
})
const mobileFileURL = value => {
  const url = typeof value === 'string' ? new URL(value) : value
  if (!url || url.protocol !== 'file:' || url.host || url.search || url.hash || /%2f|%5c/i.test(url.pathname)) throw new TypeError('Invalid plugin URL')
  return decodeURIComponent(url.pathname)
}
const mobileSystem = Object.freeze({
  homedir:()=>'/data', tmpdir:()=>'/tmp', platform:()=> 'ios', arch:()=> 'arm64', EOL:'\n',
  hostname:()=>'localhost', type:()=>'Darwin', release:()=>'24.0.0', version:()=>'Darwin Kernel Version 24.0.0',
  machine:()=>'arm64', endianness:()=>'LE', cpus:()=>[], totalmem:()=>0, freemem:()=>0, uptime:()=>0,
  networkInterfaces:()=>({}), userInfo:()=>({uid:501,gid:501,username:'mobile',homedir:'/data',shell:null}),
  constants:Object.freeze({signals:Object.freeze({SIGINT:2,SIGTERM:15,SIGKILL:9}), errno:Object.freeze({ENOENT:2,EACCES:13,EEXIST:17,ENOTDIR:20,EISDIR:21,EINVAL:22,EROFS:30})})
})
const mobileURLModule = Object.freeze({URL,URLSearchParams,fileURLToPath:mobileFileURL,pathToFileURL:value=>new URL('file://'+mobilePath.resolve(value).split('/').map(encodeURIComponent).join('/'))})
const mobilePathError = code => Object.assign(new Error('Plugin filesystem: '+code),{code})
const mobileFSCheck = raw => {
  if (typeof raw === 'string' && raw.startsWith('!FS:')) throw mobilePathError(raw.slice(4))
  return raw
}
const mobileFSPath = value => {
  const input = typeof value === 'string' ? value : mobileFileURL(value)
  if (!input || /[\\\0:]/.test(input) || input.split('/').includes('..')) throw mobilePathError('EACCES')
  const path = mobilePath.resolve(input)
  if (path === '/data') return {path, dir:true, dataRel:'.'}
  if (path === '/package') return {path, dir:true, resource:'.'}
  if (path === '/' || path === '/tmp') return {path, dir:true}
  if (path.startsWith('/package/')) return {path, resource:path.slice(9)}
  if (path.startsWith('/data/')) {
    const rel = path.slice(6)
    const parts = rel.split('/')
    if (parts.length > 8 || parts.some(p => !p || p === '.' || p === '..' || p.length > 128 || Buffer.byteLength(p) > 128)) throw mobilePathError('EACCES')
    return {path, key:rel, dataRel:rel}
  }
  throw mobilePathError('EACCES')
}
const mobileFSStat = value => {
  const f = mobileFSPath(value)
  if (f.dir) return {isFile:()=>false,isDirectory:()=>true,isSymbolicLink:()=>false,size:0,mtimeMs:0,mtime:new Date(0)}
  if (f.resource) {
    const info = JSON.parse(mobileIO('packageStat', f.resource))
    return {isFile:()=>info.file,isDirectory:()=>info.directory,isSymbolicLink:()=>false,size:info.size,mtimeMs:0,mtime:new Date(0)}
  }
  const info = JSON.parse(mobileFSCheck(mobileIO('dataStat', f.dataRel)))
  return {isFile:()=>!!info.file,isDirectory:()=>!!info.directory,isSymbolicLink:()=>false,size:Number(info.size||0),mtimeMs:Number(info.mtimeMs||0),mtime:new Date(Number(info.mtimeMs||0))}
}
const mobileFSDirents = (list, withFileTypes) => withFileTypes
  ? list.map(e => ({name:e.name, isFile:()=>!!e.file, isDirectory:()=>!!e.dir, isSymbolicLink:()=>false}))
  : list.map(e => e.name)
const mobileFSEncoding = opts => String(typeof opts === 'string' ? opts : opts?.encoding || '').toLowerCase().replace('-','')
const mobileFSConstants = Object.freeze({F_OK:0, R_OK:4, W_OK:2, X_OK:1})
const mobileFS = Object.freeze({
  constants: mobileFSConstants,
  existsSync(value) { try { mobileFSStat(value); return true } catch { return false } },
  accessSync(value, mode = 0) {
    const f = mobileFSPath(value)
    mobileFSStat(value)
    if ((mode & 2) && !f.dataRel) throw mobilePathError('EROFS')
  },
  statSync(value,opts) { try { return mobileFSStat(value) } catch (e) { if (opts?.throwIfNoEntry === false && e.code === 'ENOENT') return undefined; throw e } },
  lstatSync(value,opts) { return mobileFS.statSync(value,opts) },
  realpathSync(value) { mobileFSStat(value); return mobileFSPath(value).path },
  readFileSync(value,opts) {
    const f = mobileFSPath(value), enc = mobileFSEncoding(opts)
    if (f.dir) throw mobilePathError('EISDIR')
    if (enc && !['utf8','hex','base64','base64url','latin1','binary','ascii','utf16le','ucs2'].includes(enc)) throw mobilePathError('EINVAL')
    if (f.resource) {
      if (enc === 'utf8') return mobileIO('packageText',f.resource)
      const buf = Buffer.from(mobileIO('packageRead',f.resource),'hex')
      return enc ? buf.toString(enc) : buf
    }
    const buf = Buffer.from(mobileFSCheck(mobileIO('dataReadHex', f.dataRel)), 'hex')
    return enc ? buf.toString(enc) : buf
  },
  writeFileSync(value,data,opts) {
    const f = mobileFSPath(value), enc = mobileFSEncoding(opts)
    if (!f.dataRel || f.dataRel === '.') throw mobilePathError('EROFS')
    if (enc && !Buffer.isEncoding(enc)) throw mobilePathError('EINVAL')
    const flag = opts?.flag || 'w'
    if (flag !== 'w' && flag !== 'a' && flag !== 'wx') throw mobilePathError('EINVAL')
    let bytes
    if (typeof data === 'string') bytes = Buffer.from(data, enc || 'utf8')
    else if (data instanceof ArrayBuffer) bytes = new Uint8Array(data)
    else if (ArrayBuffer.isView(data)) bytes = new Uint8Array(data.buffer, data.byteOffset, data.byteLength)
    else throw mobilePathError('EINVAL')
    if (bytes.length > 1 << 20) throw mobilePathError('EFBIG')
    const hex = mobileHex(bytes)
    if (flag === 'wx') mobileFSCheck(mobileIO('dataWriteHex', f.dataRel, hex, 'wx'))
    else mobileFSCheck(mobileIO(flag === 'a' ? 'dataAppendHex' : 'dataWriteHex', f.dataRel, hex))
  },
  appendFileSync(value,data,opts) {
    const options = typeof opts === 'string' ? {encoding: opts, flag: 'a'} : {...(opts || {}), flag: 'a'}
    mobileFS.writeFileSync(value, data, options)
  },
  mkdirSync(value,opts) {
    const f = mobileFSPath(value)
    if (!f.dataRel) throw mobilePathError('EROFS')
    const recursive = typeof opts === 'object' && !!opts?.recursive
    mobileFSCheck(mobileIO('dataMkdir', f.dataRel, recursive ? '1' : '0'))
    return recursive ? f.path : undefined
  },
  readdirSync(value,opts) {
    const f = mobileFSPath(value)
    const withFileTypes = typeof opts === 'object' && !!opts?.withFileTypes
    if (f.resource !== undefined) {
      const list = JSON.parse(mobileFSCheck(mobileIO('packageReaddir', f.resource)))
      return mobileFSDirents(list, withFileTypes)
    }
    if (f.dataRel !== undefined) {
      const list = JSON.parse(mobileFSCheck(mobileIO('dataReaddir', f.dataRel)))
      return mobileFSDirents(list, withFileTypes)
    }
    if (f.path === '/') return mobileFSDirents([{name:'data',dir:true},{name:'package',dir:true},{name:'tmp',dir:true}], withFileTypes)
    if (f.path === '/tmp') return []
    throw mobilePathError('EACCES')
  },
  unlinkSync(value) {
    const f = mobileFSPath(value)
    if (!f.dataRel || f.dataRel === '.') throw mobilePathError('EROFS')
    mobileFSCheck(mobileIO('dataUnlink', f.dataRel))
  },
  rmSync(value,opts) {
    const f = mobileFSPath(value)
    if (!f.dataRel || f.dataRel === '.') throw mobilePathError('EROFS')
    mobileFSCheck(mobileIO('dataRm', f.dataRel, opts?.recursive ? '1' : '0', opts?.force ? '1' : '0'))
  },
  rmdirSync(value,opts) {
    const f = mobileFSPath(value)
    if (!f.dataRel || f.dataRel === '.') throw mobilePathError('EROFS')
    const st = mobileFSStat(value)
    if (!st.isDirectory()) throw mobilePathError('ENOTDIR')
    if (!opts?.recursive && mobileFS.readdirSync(value).length > 0) throw mobilePathError('ENOTEMPTY')
    mobileFSCheck(mobileIO('dataRm', f.dataRel, opts?.recursive ? '1' : '0', '0'))
  },
  renameSync(oldPath,newPath) {
    const f1 = mobileFSPath(oldPath), f2 = mobileFSPath(newPath)
    if (!f1.dataRel || f1.dataRel === '.' || !f2.dataRel || f2.dataRel === '.') throw mobilePathError('EROFS')
    mobileFSCheck(mobileIO('dataRename', f1.dataRel, f2.dataRel))
  },
  copyFileSync(src,dest) {
    const buf = mobileFS.readFileSync(src)
    mobileFS.writeFileSync(dest, buf)
  },
  get promises() { return mobileFSPromises }
})
const mobileFSPromises = Object.freeze({
  constants: mobileFSConstants,
  access:async (...args)=>mobileFS.accessSync(...args),
  readFile:async (...args)=>mobileFS.readFileSync(...args),
  writeFile:async (...args)=>mobileFS.writeFileSync(...args),
  appendFile:async (...args)=>mobileFS.appendFileSync(...args),
  stat:async (...args)=>mobileFS.statSync(...args),
  lstat:async (...args)=>mobileFS.lstatSync(...args),
  realpath:async (...args)=>mobileFS.realpathSync(...args),
  mkdir:async (...args)=>mobileFS.mkdirSync(...args),
  readdir:async (...args)=>mobileFS.readdirSync(...args),
  unlink:async (...args)=>mobileFS.unlinkSync(...args),
  rm:async (...args)=>mobileFS.rmSync(...args),
  rmdir:async (...args)=>mobileFS.rmdirSync(...args),
  rename:async (...args)=>mobileFS.renameSync(...args),
  copyFile:async (...args)=>mobileFS.copyFileSync(...args)
})
const process = Object.freeze({platform:'ios',arch:'arm64',cwd:()=>workerArgs?'/package':'/data',env:Object.freeze({}),execPath:'node',argv:workerArgs?JSON.parse(workerArgs):['node'],...(workerArgs?{stdout:workerStream('stdout'),stderr:workerStream('stderr')}:{})})
const mobileZlib = (() => {
  const limit = 2 << 20
  const constants = Object.freeze({
    Z_NO_COMPRESSION: 0, Z_BEST_SPEED: 1, Z_BEST_COMPRESSION: 9, Z_DEFAULT_COMPRESSION: -1,
    Z_DATA_ERROR: -3, Z_FINISH: 4, BROTLI_PARAM_QUALITY: 1
  })
  const tooLarge = () => Object.assign(new RangeError('zlib buffer limit exceeded'), {code:'ERR_BUFFER_TOO_LARGE'})
  const encode = (input, remaining = limit) => {
    let bytes
    if (typeof input === 'string') {
      if (input.length > remaining) throw tooLarge()
      bytes = Buffer.from(input)
    } else if (input instanceof ArrayBuffer) bytes = new Uint8Array(input)
    else if (ArrayBuffer.isView(input)) bytes = new Uint8Array(input.buffer, input.byteOffset, input.byteLength)
    else throw new TypeError('Expected a string, ArrayBuffer or ArrayBuffer view')
    if (bytes.length > remaining) throw tooLarge()
    if (typeof bytes.toHex === 'function') return bytes.toHex()
    const parts = []
    for (let i = 0; i < bytes.length; i += 8192) parts.push(mobileHex(bytes.subarray(i, i + 8192)))
    return parts.join('')
  }
  const run = (op, hex, options = {}) => {
    if (!options || typeof options !== 'object') throw new TypeError('Invalid zlib options')
    const brotli = op === 'brotliCompress'
    const level = brotli ? options.params?.[constants.BROTLI_PARAM_QUALITY] : options.level
    const max = options.maxOutputLength === undefined ? limit : options.maxOutputLength
    if (!Number.isSafeInteger(max) || max < 1) throw new RangeError('Invalid maxOutputLength')
    if (level !== undefined && (!Number.isInteger(level) || level < (brotli ? 0 : -1) || level > (brotli ? 11 : 9))) throw new RangeError('Invalid compression level')
    if (options.dictionary != null || options.info || (options.finishFlush !== undefined && options.finishFlush !== constants.Z_FINISH)) throw new Error('Unsupported zlib option')
    const raw = mobileIO('zlib', op, hex, String(level ?? -1), String(Math.min(max, limit)))
    if (raw === '!ERR_BUFFER_TOO_LARGE') throw tooLarge()
    if (raw.startsWith('!')) throw Object.assign(new Error('Invalid compressed data'), {code:raw.slice(1)})
    const result = Buffer.alloc(raw.length / 2)
    if (typeof result.setFromHex === 'function') result.setFromHex(raw)
    else for (let i = 0; i < raw.length; i += 16384) result.set(Buffer.from(raw.slice(i, i + 16384), 'hex'), i / 2)
    return result
  }
  const api = {constants, ...constants}
  for (const op of ['gzip','gunzip','deflate','inflate','deflateRaw','inflateRaw','unzip','brotliCompress','brotliDecompress']) {
    api[op + 'Sync'] = (input, options) => run(op, encode(input), options)
    api[op] = (input, options, callback) => {
      if (typeof options === 'function') { callback = options; options = undefined }
      if (typeof callback !== 'function') throw new TypeError('Expected a callback')
      Promise.resolve().then(() => api[op + 'Sync'](input, options)).then(value => callback(null, value), callback)
    }
  }
  api.createGunzip = options => {
    const parts = [], listeners = Object.create(null)
    let remaining = limit, ended = false, output, failure, finish
    const ready = new Promise(resolve => { finish = resolve })
    const emit = (event, value) => {
      for (const fn of (listeners[event] || []).slice()) fn(value)
    }
    const stream = {
      on(event, fn) {
        if (!listeners[event]) listeners[event] = []
        listeners[event].push(fn)
        return stream
      },
      once(event, fn) {
        const one = value => { stream.removeListener(event, one); fn(value) }
        return stream.on(event, one)
      },
      removeListener(event, fn) {
        if (listeners[event]) listeners[event] = listeners[event].filter(item => item !== fn)
        return stream
      },
      write(chunk) {
        if (ended) throw new Error('write after end')
        try {
          const part = encode(chunk, remaining)
          if (part.length) parts.push(part)
          remaining -= part.length / 2
          return true
        } catch (error) {
          stream.destroy(error)
          return false
        }
      },
      end(chunk) {
        if (ended || (chunk != null && !stream.write(chunk))) return stream
        try { output = run('gunzip', parts.join(''), options) }
        catch (error) { return stream.destroy(error) }
        parts.length = 0
        ended = true
        finish()
        if (output.length) emit('data', output)
        emit('finish')
        emit('end')
        return stream
      },
      destroy(error) {
        if (ended) return stream
        ended = true
        failure = error
        parts.length = 0
        finish()
        if (error) emit('error', error)
        emit('close')
        return stream
      },
      [Symbol.asyncIterator]() {
        let offset = 0
        return {async next() {
          await ready
          if (failure) throw failure
          if (!output || offset >= output.length) return {done:true}
          const start = offset
          offset = Math.min(start + 16384, output.length)
          return {done:false, value:output.subarray(start, offset)}
        }}
      }
    }
    return stream
  }
  return Object.freeze(api)
})()

class MobileStringDecoder {
  constructor(encoding = 'utf8') {
    if (!Buffer.isEncoding(encoding)) throw new TypeError('Unsupported encoding')
    this.encoding = mobileNormEnc(encoding)
    if (this.encoding === 'utf8') this.decoder = new TextDecoder('utf-8', {ignoreBOM:true})
    this.pending = null
  }
  write(value) {
    if (typeof value === 'string') return value
    if (!ArrayBuffer.isView(value)) throw new TypeError('Expected bytes')
    if (this.decoder) return this.decoder.decode(value, {stream:true})
    const view = new MobileBuffer(value.buffer, value.byteOffset, value.byteLength)
    const data = this.pending ? Buffer.concat([this.pending, view]) : view
    let cut = data.length
    if (this.encoding === 'utf16le') {
      cut -= cut % 2
      if (cut && (data[cut - 1] & 0xfc) === 0xd8) cut -= 2
    } else if (this.encoding === 'base64' || this.encoding === 'base64url') cut -= cut % 3
    this.pending = cut < data.length ? Buffer.from(data.subarray(cut)) : null
    return data.toString(this.encoding, 0, cut)
  }
  end(value) {
    const text = value === undefined ? '' : this.write(value)
    if (this.decoder) return text + this.decoder.decode()
    const rest = this.pending
    this.pending = null
    return rest ? text + rest.toString(this.encoding) : text
  }
}

const [mobileTimers, resetMobileTimers] = (() => {
  const pending = new Map(), listeners = new Set()
  const {setTimeout, clearTimeout, setInterval, setImmediate, clearImmediate} = globalThis
  const schedule = (start, stop) => (...args) => {
    const handle = start(...args)
    pending.set(handle, stop)
    return handle
  }
  const cancel = stop => handle => {
    stop(handle)
    if (pending.get(handle) === stop) pending.delete(handle)
  }
  const clear = cancel(clearTimeout)
  const timers = {
    setTimeout:schedule(setTimeout, clearTimeout), clearTimeout:clear,
    setInterval:schedule(setInterval, clearTimeout), clearInterval:clear,
    setImmediate:schedule(setImmediate, clearImmediate), clearImmediate:cancel(clearImmediate)
  }
  Object.assign(globalThis, timers)
  function wait(ms = 1, value, {signal} = {}, immediate = false) {
    return new Promise((resolve, reject) => {
      let handle, active = true
      const detach = () => {
        active = false
        if (listeners.delete(detach)) signal.removeEventListener('abort', abort)
      }
      const abort = () => {
        if (!active) return
        if (handle != null) (immediate ? timers.clearImmediate : clear)(handle)
        detach()
        reject(Object.assign(new Error('The operation was aborted'), {name:'AbortError', code:'ABORT_ERR', cause:signal.reason}))
      }
      const finish = () => {
        pending.delete(handle)
        detach()
        resolve(value)
      }
      try {
        if (signal) {
          if (signal.aborted) return abort()
          if (typeof signal.addEventListener !== 'function' || typeof signal.removeEventListener !== 'function') throw new TypeError('Invalid AbortSignal')
          listeners.add(detach)
          signal.addEventListener('abort', abort, {once:true})
          if (!active || signal.aborted) return abort()
        }
        handle = immediate ? timers.setImmediate(finish) : timers.setTimeout(finish, ms)
      } catch (error) {
        detach()
        reject(error)
      }
    })
  }
  const promises = Object.freeze({
    setTimeout:(ms,value,opts) => wait(ms,value,opts),
    setImmediate:(value,opts) => wait(1,value,opts,true),
    scheduler:Object.freeze({wait:(ms,opts) => wait(ms,undefined,opts), yield:() => wait(1)})
  })
  const reset = () => {
    for (const detach of Array.from(listeners)) {
      try { detach() } catch {}
    }
    pending.forEach((stop, handle) => stop(handle))
    pending.clear()
  }
  return [Object.freeze({...timers, promises}), reset]
})()
const mobileTimersPromises = mobileTimers.promises
const [mobileNet, resetMobileSockets] = (() => {
  const isIPv4 = value => {
    if (typeof value !== 'string' || value.length > 15) return false
    const octets = value.split('.')
    return octets.length === 4 && octets.every(s => /^(0|[1-9][0-9]{0,2})$/.test(s) && Number(s) < 256)
  }
  const isIPv6 = value => {
    if (typeof value !== 'string' || value.length > 300 || !value.includes(':')) return false
    const zone = value.indexOf('%')
    if (zone >= 0) {
      if (!/^[0-9a-zA-Z.:-]+$/.test(value.slice(zone+1))) return false
      value = value.slice(0,zone)
    }
    if (value.length > 45) return false
    if (value.includes('.')) {
      const last = value.lastIndexOf(':')
      if (last < 0 || !isIPv4(value.slice(last+1))) return false
      value = value.slice(0,last) + ':0:0'
    }
    const sides = value.split('::')
    if (sides.length > 2) return false
    const groups = sides.flatMap(side => side ? side.split(':') : [])
    return (sides.length === 2 ? groups.length < 8 : groups.length === 8) && groups.every(s => /^[0-9a-fA-F]{1,4}$/.test(s))
  }
  const available = !workerArgs && mobileIO('socketAvailable')
  const servers = new Map(), pairs = new Set(), state = Symbol('socket')
  const later = fn => Promise.resolve().then(fn)
  const failure = code => Object.assign(new Error('iOS plugin loopback socket: ' + code), {code})
  function unsupported() { throw failure('ENOTSUP') }
  function io(op, ...args) {
    const value = mobileIO(op, ...args)
    if (value.startsWith('!')) throw failure(value.slice(1))
    return value
  }
  function options(value, keys) {
    if (!available || !value || typeof value !== 'object' || Array.isArray(value) ||
        Reflect.ownKeys(value).some(key => !keys.includes(key))) unsupported()
  }
  function address(args, listen) {
    const callback = typeof args[args.length - 1] === 'function' ? args.pop() : undefined
    let port, host
    if (args.length === 1) {
      options(args[0], ['port','host'])
      if (!Object.prototype.hasOwnProperty.call(args[0],'port') || !Object.prototype.hasOwnProperty.call(args[0],'host')) unsupported()
      port = args[0].port
      host = args[0].host
    } else if (args.length === 2) [port, host] = args
    else unsupported()
    if (!Number.isInteger(port) || port < (listen ? 0 : 1) || port > 65535 ||
        (host !== '127.0.0.1' && host !== 'localhost')) unsupported()
    return {host,port,callback}
  }
  function finishServer(server) {
    if (server.closing && !server.connections) {
      later(() => {
        if (!server.closing) return
        server.closing = false
        server.emit('close')
      })
    }
  }
  class Server extends mobileEvents {
    constructor(config = {}, handler) {
      super()
      if (typeof config === 'function' && handler === undefined) { handler = config; config = {} }
      options(config, [])
      this.port = this.connections = 0
      this.closing = false
      if (handler !== undefined) this.on('connection', handler)
    }
    get listening() { return servers.get(this.port) === this }
    address() { return this.listening ? {address:'127.0.0.1',family:'IPv4',port:this.port} : null }
    listen(...args) {
      if (this.listening || this.closing) throw failure('ERR_SERVER_ALREADY_LISTEN')
      const {host,port,callback} = address(args, true)
      this.port = Number(io('socketListen',host,String(port)))
      servers.set(this.port,this)
      later(() => {
        if (!this.listening) return
        this.emit('listening')
        if (callback) callback.call(this)
      })
      return this
    }
    close(callback) {
      if (!this.listening) throw failure('ERR_SERVER_NOT_RUNNING')
      if (callback !== undefined) this.once('close', callback)
      io('socketClose','127.0.0.1',String(this.port))
      servers.delete(this.port)
      this.closing = true
      finishServer(this)
      return this
    }
  }
  function release(pair, notify = true, origin, error) {
    if (!pairs.delete(pair)) return
    pair.server.connections--
    for (const socket of pair.ends) {
      socket[state] = null
      socket.connecting = false
      socket.destroyed = true
      socket.closing = notify
    }
    if (!notify) {
      pair.server.closing = false
      return
    }
    io('socketDestroy',pair.id)
    later(() => {
      for (const socket of pair.ends) {
        socket.closing = false
        if (socket === origin && error) socket.emit('error',error)
        socket.emit('close',!!error)
      }
      finishServer(pair.server)
    })
  }
  function reset() {
    for (const pair of pairs) release(pair, false)
    servers.clear()
  }
  function pump(socket) {
    const link = socket[state]
    if (!link || link.pending || !link.input.length) return
    link.pending = true
    later(() => {
      link.pending = false
      if (socket[state] !== link) return
      const bytes = link.input[0]
      if (bytes && !socket.listenerCount('data')) return
      link.input.shift()
      if (bytes) {
        socket.bytesRead += bytes.length
        const data = socket.decoder ? socket.decoder.write(bytes) : bytes
        if (data.length) socket.emit('data', data)
        pump(socket)
      } else {
        link.eof = true
        const tail = socket.decoder?.end()
        if (tail) socket.emit('data',tail)
        socket.emit('end')
        if (socket[state] !== link) return
        if (!link.ended) socket.end()
        if (link.other[state]?.eof) release(link.pair)
      }
    })
  }
  function writeLink(socket) {
    const link = socket[state]
    if (!link) throw failure('ENOTCONN')
    if (link.ended) throw failure('ERR_STREAM_WRITE_AFTER_END')
    return link
  }
  function transfer(socket, link, bytes) {
    const end = bytes === null
    let raw
    try {
      raw = io(end ? 'socketEnd' : 'socketWrite',link.pair.id,link.side,end ? '' : mobileHex(bytes))
    } catch (error) {
      if (error.code === 'ECONNRESET') release(link.pair)
      throw error
    }
    if (end) link.ended = true
    else socket.bytesWritten += bytes.length
    if (end || raw.length) {
      link.other[state].input.push(end ? null : Buffer.from(raw,'hex'))
      pump(link.other)
    }
  }
  class Socket extends mobileEvents {
    constructor(config = {}) {
      super()
      options(config, [])
      this[state] = null
      this.destroyed = this.connecting = this.closing = false
      this.bytesRead = this.bytesWritten = 0
    }
    get writable() { return !!this[state] && !this[state].ended }
    get readable() { return !!this[state] && !this[state].eof }
    connect(...args) {
      if (this[state] || this.closing) throw failure('EISCONN')
      const {host,port,callback} = address(args, false)
      const server = servers.get(port)
      if (!server) throw failure('ECONNREFUSED')
      const peer = new Socket()
      const pair = {id:io('socketConnect',host,String(port)),server,ends:[this,peer]}
      pairs.add(pair)
      server.connections++
      for (const [i,socket] of pair.ends.entries()) {
        socket[state] = {pair,side:String(i),other:pair.ends[1-i],input:[],ended:false,eof:false}
        socket.destroyed = false
        if (socket.decoder) socket.decoder = new MobileStringDecoder(socket.decoder.encoding)
        socket.bytesRead = socket.bytesWritten = 0
        socket.remoteAddress = socket.localAddress = '127.0.0.1'
        socket.remoteFamily = socket.localFamily = 'IPv4'
      }
      this.remotePort = peer.localPort = port
      this.connecting = true
      later(() => {
        if (!pairs.has(pair)) return
        this.connecting = false
        server.emit('connection',peer)
        if (!pairs.has(pair)) return
        this.emit('connect')
        if (callback && pairs.has(pair)) callback.call(this)
      })
      return this
    }
    on(key,fn) { super.on(key,fn); if (key === 'data') pump(this); return this }
    addListener(key,fn) { return this.on(key,fn) }
    once(key,fn) { super.once(key,fn); if (key === 'data') pump(this); return this }
    setEncoding(value) {
      if (value !== 'utf8' && value !== 'utf-8' && value !== 'hex') unsupported()
      this.decoder = new MobileStringDecoder(value)
      return this
    }
    write(data,encoding,callback) {
      const link = writeLink(this)
      if (typeof encoding === 'function') { callback = encoding; encoding = undefined }
      if (callback !== undefined && typeof callback !== 'function') unsupported()
      if (encoding !== undefined && encoding !== 'utf8' && encoding !== 'utf-8') unsupported()
      if (typeof data !== 'string' && !(data instanceof Uint8Array)) unsupported()
      if (data.length > 16384) throw failure('ENOBUFS')
      const bytes = typeof data === 'string' ? Buffer.from(data) : data
      if (bytes.length > 16384) throw failure('ENOBUFS')
      transfer(this,link,bytes)
      if (callback) later(() => callback())
      return true
    }
    end(data,encoding,callback) {
      const link = writeLink(this)
      if (typeof data === 'function') { callback = data; data = undefined }
      if (typeof encoding === 'function') { callback = encoding; encoding = undefined }
      if (callback !== undefined && typeof callback !== 'function') unsupported()
      if (data !== undefined && data !== null) this.write(data,encoding)
      transfer(this,link,null)
      later(() => { this.emit('finish'); if (callback) callback.call(this) })
      return this
    }
    destroy(error) {
      if (this[state]) release(this[state].pair,true,this,error)
      else if (!this.destroyed) {
        this.destroyed = this.closing = true
        later(() => {
          this.closing = false
          if (error) this.emit('error',error)
          this.emit('close',!!error)
        })
      }
      return this
    }
  }
  function connect(...args) { return new Socket().connect(...args) }
  return [Object.freeze({
    isIP: value => isIPv4(value) ? 4 : isIPv6(value) ? 6 : 0, isIPv4, isIPv6,
    connect, createConnection:connect, createServer:(...args) => new Server(...args), Socket, Server
  }),reset]
})()

const mobileQuerystring = (() => {
  function unescape(value) {
    const text = String(value)
    try { return decodeURIComponent(text) } catch {}
    const byte = i => {
      if (text[i] !== '%') return -1
      const hex = text.slice(i + 1, i + 3)
      return /^[\da-f]{2}$/i.test(hex) ? parseInt(hex, 16) : -1
    }
    const parts = []
    let start = 0, i = 0
    while (i < text.length) {
      const first = byte(i)
      if (first < 0) { i++; continue }
      if (i > start) parts.push(text.slice(start, i))
      i += 3
      let remaining = first < 0x80 ? 0 : first < 0xc2 || first > 0xf4 ? -1 : first < 0xe0 ? 1 : first < 0xf0 ? 2 : 3
      let point = first & (0x7f >> (remaining > 0 ? remaining + 1 : 0))
      let min = first === 0xe0 ? 0xa0 : first === 0xf0 ? 0x90 : 0x80
      let max = first === 0xed ? 0x9f : first === 0xf4 ? 0x8f : 0xbf
      while (remaining > 0) {
        const next = byte(i)
        if (next < min || next > max) break
        point = (point << 6) | (next & 63)
        min = 0x80
        max = 0xbf
        remaining--
        i += 3
      }
      parts.push(remaining === 0 ? String.fromCodePoint(point) : '\ufffd')
      start = i
    }
    return parts.join('') + text.slice(start)
  }
  function parse(text, sep, eq, options) {
    const out = Object.create(null)
    if (typeof text !== 'string' || !text) return out
    sep = String(sep || '&') || '&'
    eq = String(eq || '=') || '='
    const limit = typeof options?.maxKeys === 'number' ? options.maxKeys : 1000
    const decode = typeof options?.decodeURIComponent === 'function' ? options.decodeURIComponent : unescape
    function read(value) {
      value = value.replace(/\+/g, decode === unescape ? ' ' : '%20')
      try { return decode(value) } catch { return unescape(value) }
    }
    let start = 0, count = 0
    while (start < text.length && (!(limit > 0) || count < limit)) {
      const end = text.indexOf(sep, start)
      const pair = end < 0 ? text.slice(start) : text.slice(start, end)
      if (pair) {
        const split = pair.indexOf(eq)
        const key = read(split < 0 ? pair : pair.slice(0, split))
        const value = read(split < 0 ? '' : pair.slice(split + eq.length))
        if (out[key] === undefined) out[key] = value
        else if (Array.isArray(out[key])) out[key].push(value)
        else out[key] = [out[key], value]
      }
      count++
      if (end < 0) break
      start = end + sep.length
    }
    return out
  }
  function stringify(obj, sep, eq, options) {
    if (!obj || typeof obj !== 'object') return ''
    const encode = typeof options?.encodeURIComponent === 'function' ? options.encodeURIComponent : encodeURIComponent
    const pairs = []
    for (const key of Object.keys(obj)) {
      const value = obj[key], prefix = encode(key) + (eq || '=')
      for (const item of Array.isArray(value) ? value : [value]) {
        const scalar = typeof item === 'string' || typeof item === 'boolean' || typeof item === 'bigint' || Number.isFinite(item)
        pairs.push(prefix + encode(scalar ? String(item) : ''))
      }
    }
    return pairs.join(sep || '&')
  }
  return Object.freeze({parse, decode:parse, stringify, encode:stringify, escape:encodeURIComponent, unescape})
})()

function mobileDeepStrictEqual(actual, expected) {
  const left = new Map(), right = new Map()
  const keys = obj => Object.keys(obj).concat(Object.getOwnPropertySymbols(obj).filter(key => Object.prototype.propertyIsEnumerable.call(obj, key)))
  function collection(a, b) {
    if (a.size !== b.size) return false
    const map = a instanceof Map, used = new Set()
    for (const key of a.keys()) {
      if (!key || typeof key !== 'object') {
        if (!b.has(key) || (map && !same(a.get(key), b.get(key)))) return false
        continue
      }
      let found = false
      for (const other of b.keys()) {
        if (used.has(other) || !same(key, other) || (map && !same(a.get(key), b.get(other)))) continue
        used.add(other)
        found = true
        break
      }
      if (!found) return false
    }
    return true
  }
  function same(a, b) {
    if (Object.is(a, b)) return true
    if (!a || !b || typeof a !== 'object' || typeof b !== 'object' || Object.getPrototypeOf(a) !== Object.getPrototypeOf(b)) return false
    if (left.has(a) || right.has(b)) return left.get(a) === b && right.get(b) === a
    if (left.size >= 128) throw new RangeError('Comparison nesting limit exceeded')
    const tag = Object.prototype.toString.call(a)
    if (tag !== Object.prototype.toString.call(b)) return false
    left.set(a, b)
    right.set(b, a)
    try {
      if (Array.isArray(a)) {
        if (a.length !== b.length) return false
      } else if (a instanceof Map || a instanceof Set) {
        if (!collection(a, b)) return false
      } else if (a instanceof RegExp) {
        if (a.source !== b.source || a.flags !== b.flags || a.lastIndex !== b.lastIndex) return false
      } else if (a instanceof Date) {
        if (!Object.is(a.getTime(), b.getTime())) return false
      } else if (a instanceof Error) {
        if (a.name !== b.name || a.message !== b.message || !same(a.cause, b.cause)) return false
      } else if (ArrayBuffer.isView(a) || a instanceof ArrayBuffer) {
        if (a.byteLength !== b.byteLength) return false
        const bytes = value => ArrayBuffer.isView(value) ? new Uint8Array(value.buffer, value.byteOffset, value.byteLength) : new Uint8Array(value)
        const x = bytes(a), y = bytes(b)
        for (let i = 0; i < x.length; i++) if (x[i] !== y[i]) return false
      } else if (a instanceof Number || a instanceof String || a instanceof Boolean) {
        if (!Object.is(a.valueOf(), b.valueOf())) return false
      } else if (tag !== '[object Object]') return false
      const own = keys(a)
      return own.length === keys(b).length && own.every(key => Object.prototype.propertyIsEnumerable.call(b, key) && same(a[key], b[key]))
    } finally {
      left.delete(a)
      right.delete(b)
    }
  }
  return same(actual, expected)
}

const mobileUtil = (() => {
  function promisify(fn) {
    if (typeof fn !== 'function') throw new TypeError('Expected a callback function')
    const custom = fn[promisify.custom]
    if (custom !== undefined) {
      if (typeof custom !== 'function') throw new TypeError('Invalid custom promisifier')
      return custom
    }
    function wrapped(...args) {
      return new Promise((resolve, reject) => {
        fn.call(this, ...args, (err, value) => err ? reject(err) : resolve(value))
      })
    }
    Object.defineProperty(wrapped, promisify.custom, {value:wrapped})
    return wrapped
  }
  promisify.custom = Symbol.for('nodejs.util.promisify.custom')
  function inherits(child, parent) {
    if (typeof child !== 'function' || typeof parent !== 'function' || !parent.prototype || !child.prototype) throw new TypeError('Expected constructors')
    Object.defineProperty(child, 'super_', {value:parent, configurable:true, writable:true})
    Object.setPrototypeOf(child.prototype, parent.prototype)
  }
  const types = Object.freeze({
    isArrayBuffer: value => value instanceof ArrayBuffer,
    isAnyArrayBuffer: value => value instanceof ArrayBuffer || (typeof SharedArrayBuffer !== 'undefined' && value instanceof SharedArrayBuffer),
    isArrayBufferView: value => ArrayBuffer.isView(value),
    isDataView: value => value instanceof DataView,
    isTypedArray: value => ArrayBuffer.isView(value) && !(value instanceof DataView),
    isUint8Array: value => value instanceof Uint8Array,
    isNativeError: value => value instanceof Error,
    isPromise: value => value instanceof Promise,
    isDate: value => value instanceof Date,
    isRegExp: value => value instanceof RegExp,
    isMap: value => value instanceof Map,
    isSet: value => value instanceof Set
  })
  function inspect(value, options = {}) {
    const seen = new Set()
    let remaining = 100
    function render(item, depth) {
      if (typeof item === 'string') return "'" + item.slice(0,1024).replace(/['\\\n\r\t]/g, c => c === "'" ? "\\'" : JSON.stringify(c).slice(1,-1)) + (item.length > 1024 ? "…'" : "'")
      if (typeof item === 'function') return '[Function' + (item.name ? ': '+item.name : '') + ']'
      if (item === null || typeof item !== 'object' || item instanceof RegExp || item instanceof Date || item instanceof Error) return String(item)
      if (seen.has(item)) return '[Circular]'
      const array = Array.isArray(item)
      if (depth < 0) return array ? '[Array]' : '[Object]'
      seen.add(item)
      const parts = []
      for (const key in item) {
        if (!Object.prototype.hasOwnProperty.call(item, key)) continue
        if (--remaining < 0) { parts.push('…'); break }
        const field = Object.getOwnPropertyDescriptor(item, key)
        parts.push((array ? '' : key.slice(0,128)+': ') + (field.get || field.set ? '[Accessor]' : render(field.value, depth-1)))
      }
      seen.delete(item)
      return (array ? '[' : '{') + (parts.length ? ' '+parts.join(', ')+' ' : '') + (array ? ']' : '}')
    }
    return render(value, Number.isInteger(options?.depth) ? Math.min(options.depth, 5) : 2)
  }
  inspect.custom = Symbol.for('nodejs.util.inspect.custom')
  function format(...args) {
    const text = value => typeof value === 'string' ? value : inspect(value)
    if (args.length < 2 || typeof args[0] !== 'string') return args.map(text).join(' ')
    let i = 1
    const first = args[0].replace(/%[%sdifjoO]/g, token => {
      if (token === '%%') return '%'
      if (i >= args.length) return token
      const value = args[i++]
      if (token === '%s') return String(value)
      if (token === '%d') return String(Number(value))
      if (token === '%i') return String(parseInt(value))
      if (token === '%f') return String(parseFloat(value))
      if (token === '%j') return JSON.stringify(value)
      return inspect(value)
    })
    return [first, ...args.slice(i).map(text)].join(' ')
  }
  return Object.freeze({promisify, inherits, types, format, inspect, isBuffer:Buffer.isBuffer, isDeepStrictEqual:mobileDeepStrictEqual,
    TextEncoder:globalThis.TextEncoder, TextDecoder:globalThis.TextDecoder})
})()

const mobileStrictAssert = (() => {
  class AssertionError extends Error {
    constructor({actual, expected, operator, message}) {
      super(message == null ? 'Assertion failed: ' + operator : String(message))
      this.name = 'AssertionError'
      this.code = 'ERR_ASSERTION'
      this.generatedMessage = message == null
      this.actual = actual
      this.expected = expected
      this.operator = operator
    }
  }
  function failure(operator, actual, expected, message) {
    if (message instanceof Error) throw message
    throw new AssertionError({actual, expected, operator, message})
  }
  function ok(value, message) {
    if (!value) failure('==', value, true, message)
  }
  function compare(operator, equal, positive) {
    return function(actual, expected, message) {
      if (arguments.length < 2) throw new TypeError('Expected two values')
      if (equal(actual, expected) !== positive) failure(operator, actual, expected, message)
    }
  }
  const strictEqual = compare('strictEqual', Object.is, true)
  const notStrictEqual = compare('notStrictEqual', Object.is, false)
  const deepStrictEqual = compare('deepStrictEqual', mobileDeepStrictEqual, true)
  const notDeepStrictEqual = compare('notDeepStrictEqual', mobileDeepStrictEqual, false)
  function matches(error, expected) {
    if (expected instanceof RegExp) return expected.test(String(error))
    if (typeof expected === 'function') {
      if (expected.prototype && error instanceof expected) return true
      return expected !== Error && !(expected.prototype instanceof Error) && expected(error) === true
    }
    if (expected && typeof expected === 'object') {
      const keys = Object.keys(expected)
      if (expected instanceof Error) keys.push('name', 'message')
      if (!keys.length) throw new TypeError('Expected a non-empty error pattern')
      return error != null && keys.every(key => key in Object(error) && (expected[key] instanceof RegExp ? expected[key].test(error[key]) : mobileDeepStrictEqual(error[key], expected[key])))
    }
    throw new TypeError('Invalid expected error')
  }
  const missing = Symbol('no error')
  function check(operator, error, expected, message) {
    if (typeof expected === 'string') {
      message = expected
      expected = undefined
    }
    if (error === missing) failure(operator, undefined, expected, message)
    if (expected !== undefined && !matches(error, expected)) {
      if (typeof expected === 'function') throw error
      failure(operator, error, expected, message)
    }
  }
  function throws(fn, expected, message) {
    if (typeof fn !== 'function') throw new TypeError('Expected a function')
    let error = missing
    try { fn() } catch (e) { error = e }
    check('throws', error, expected, message)
  }
  async function rejects(value, expected, message) {
    const promise = typeof value === 'function' ? value() : value
    if (typeof promise?.then !== 'function') throw new TypeError('Expected a promise')
    let error = missing
    try { await promise } catch (e) { error = e }
    check('rejects', error, expected, message)
  }
  function match(actual, expected, message) {
    if (!(expected instanceof RegExp)) throw new TypeError('Expected a regular expression')
    if (typeof actual !== 'string' || !expected.test(actual)) failure('match', actual, expected, message)
  }
  return Object.freeze(Object.assign(ok, {
    ok, strict:ok, AssertionError, fail:message => failure('fail', undefined, undefined, message),
    strictEqual, equal:strictEqual, notStrictEqual, notEqual:notStrictEqual,
    deepStrictEqual, deepEqual:deepStrictEqual, notDeepStrictEqual, notDeepEqual:notDeepStrictEqual,
    throws, rejects, match
  }))
})()

const mobileAssert = (() => {
  const {AssertionError, ok, fail, strictEqual, notStrictEqual, deepStrictEqual, notDeepStrictEqual, throws, rejects, match} = mobileStrictAssert
  const looseEqual = (a, b, msg) => { if (a != b) throw new AssertionError({actual:a, expected:b, operator:'==', message:msg}) }
  const notLooseEqual = (a, b, msg) => { if (a == b) throw new AssertionError({actual:a, expected:b, operator:'!=', message:msg}) }
  const doesNotThrow = (fn, msg) => { try { fn() } catch (e) { throw new AssertionError({actual:e, expected:undefined, operator:'doesNotThrow', message:msg || 'Got unwanted exception'}) } }
  const doesNotReject = async (val, msg) => { const p = typeof val === 'function' ? val() : val; try { await p } catch (e) { throw new AssertionError({actual:e, expected:undefined, operator:'doesNotReject', message:msg || 'Got unwanted rejection'}) } }
  const ifError = val => { if (val !== null && val !== undefined) throw val }
  const assertFn = (val, msg) => ok(val, msg)
  return Object.freeze(Object.assign(assertFn, {
    ok, strict: mobileStrictAssert, AssertionError, fail,
    equal: looseEqual, notEqual: notLooseEqual,
    strictEqual, notStrictEqual,
    deepEqual: deepStrictEqual, notDeepEqual: notDeepStrictEqual,
    deepStrictEqual, notDeepStrictEqual,
    throws, rejects, doesNotThrow, doesNotReject, match, ifError
  }))
})()

const require = (() => {
  const builtins = Object.assign(Object.create(null), {
    crypto, http, fs:mobileFS, 'fs/promises':mobileFSPromises, os:mobileSystem,
    path:mobilePath, 'path/posix':mobilePath, url:mobileURLModule,
    buffer:Object.freeze({Buffer, SlowBuffer:function SlowBuffer(size) { return Buffer.alloc(size) }, constants:Object.freeze({MAX_LENGTH:mobileBufferLimit, MAX_STRING_LENGTH:536870888})}),
    zlib:mobileZlib, module:{}, net:mobileNet, util:mobileUtil, 'util/types':mobileUtil.types,
    process, timers:mobileTimers, 'timers/promises':mobileTimersPromises, string_decoder:Object.freeze({StringDecoder:MobileStringDecoder}),
    events:mobileEvents, querystring:mobileQuerystring, assert:mobileAssert, 'assert/strict':mobileStrictAssert
  })
  if (!workerArgs) builtins.child_process = mobileChildProcess
  const lookup = name => typeof name === 'string' ? builtins[name.startsWith('node:') ? name.slice(5) : name] : undefined
  const isBuiltin = name => lookup(name) !== undefined
  const load = name => {
    const builtin = lookup(name)
    if (builtin !== undefined) return builtin
    if (name === 'bun') return Bun
    if (!workerArgs && name === '@opencode-ai/plugin') return {tool}
    if (!workerArgs && name === '@opencode-ai/plugin/bun/node:crypto') return crypto
    throw new Error('iPhone 暂不支持此依赖')
  }
  load.resolve = name => { load(name); return name }
  const createRequire = source => {
    if (typeof source !== 'string' && !(source instanceof URL)) throw new TypeError('Invalid plugin module URL')
    const file = typeof source === 'string' && source.startsWith('file:') ? mobileFileURL(source) : source
    const target = mobileFSPath(file)
    if (!target.resource || target.dir) throw new TypeError('Invalid plugin module path')
    return load
  }
  builtins.module = Object.freeze({
    createRequire, isBuiltin, builtinModules:Object.freeze(Object.keys(builtins)),
    get Module() { return builtins.module }
  })
  return Object.freeze(load)
})()
module.require = require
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
  if (typeof api === 'function') add(api)
  if (def && typeof def === 'object' && ('server' in def || 'id' in def || 'tui' in def)) add(def.server)
  else for (const value of Object.values(api)) {
    if (typeof value === 'function') add(value)
    else if (value && typeof value.server === 'function') add(value.server)
  }
  return out
}
let providerScope = null
let providerChoices = {}
const providerAccount = id => providerScope?.provider === id ? providerScope.authAccount || id : id
const providerCurrentAuth = id => providerScope && providerScope.provider === id && providerScope.auth?.type ? structuredClone(providerScope.auth) : undefined
const providerClient = () => ({
  auth: {
    get: async opts => ({data:providerCurrentAuth(opts?.path?.id ?? opts?.id ?? providerScope?.provider)}),
    set: async opts => {
      const id = opts?.path?.id ?? opts?.id ?? opts?.providerID
      const body = opts?.body ?? opts?.auth
      if (!providerScope?.authAccount || id !== providerScope.provider || !body || typeof body !== 'object') throw new Error('auth.set requires the active account')
      const raw = JSON.stringify(body)
      mobileIO('authSet', id, providerScope.authAccount, raw)
      providerScope.auth = JSON.parse(raw)
      return {data:true}
    },
    remove: async () => { throw new Error('iOS bundled provider auth removal is unsupported') },
    lock: async (opts, fn) => fn(providerCurrentAuth(opts?.path?.id ?? opts?.id))
  },
  config: {get: async () => ({data:providerConfig})},
  tui: {showToast: async () => ({data:true})},
  app: {log: async () => ({data:true})}
})
const providerOptionValues = id => {
  const values = {}
  for (const option of providerAuth(id)?.hooks.auth.options || []) {
    if (!option || !/^[a-z0-9_-]{1,40}$/.test(option.key)) continue
    const value = providerChoices?.[id]?.[option.key]
    values[option.key] = typeof value === 'boolean' ? value : option.default === true
  }
  return values
}
const providerInput = () => ({
  client:providerClient(),
  project:{id:'magpie',worktree:'/package',time:{created:Date.now()}},
  directory:'/package',
  worktree:'/package',
  experimental_workspace:{register() {}},
  serverUrl:new URL('http://127.0.0.1:4096'),
  $:async () => { throw new Error('iOS bundled provider shell is unsupported') },
  magpie:{account:providerAccount,option:(id,key) => providerOptionValues(id)[key] ?? providerOptions[key],options:id => id ? providerOptionValues(id) : {...providerOptions}}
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
  providerChoices = payload.choices || {}
  const initial = payload.config && typeof payload.config === 'object' ? structuredClone(payload.config) : {}
  if (!initial.provider) initial.provider = {}
  providerConfig = initial
  providerHooks = []
  const input = providerInput()
  const def = api.default ?? api
  const direct = def && typeof def === 'object' && (def.auth?.provider || def.provider?.id) ? [def] : []
  if (direct.length) providerHooks.push({hooks:direct[0],spec:providerSpec})
  for (const factory of direct.length && def === api ? [] : providerFactories()) {
    const hooks = await factory(input, providerOptions)
    if (hooks && typeof hooks === 'object') providerHooks.push({hooks,spec:providerSpec})
  }
  for (const row of providerHooks) if (typeof row.hooks.config === 'function') await row.hooks.config(providerConfig)
  return [...new Set(providerHooks.map(row => row.hooks?.auth?.provider).filter(id => typeof id === 'string' && id.length > 0))]
}
const providerSignInMethods = auth => (Array.isArray(auth?.methods) ? auth.methods : []).filter(method => method?.type === 'api' || method?.type === 'oauth')
const providerMethods = auth => providerSignInMethods(auth).map(method => ({
  type:String(method?.type || ''), label:String(method?.label || ''), labels:method?.labels,
  placeholder:method?.placeholder,
  keyless:method?.type === 'api' && typeof method.authorize === 'function' && method.keyless === true,
  keyAsked:method?.type === 'api' && typeof method.authorize === 'function' && Array.isArray(method.prompts) && method.prompts.some(p => p?.type === 'password')
}))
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
    let fellBack = false
    if (typeof models === 'function') models = {}
    if (!stopped && !other && typeof provider.hook.models === 'function') {
      const proxy = payload.proxies?.[id]?.[account] ?? payload.proxies?.[id]?.[''] ?? payload.proxy ?? ''
      mobileFetchProxy = String(proxy || '')
      providerScope = {provider:id,authAccount:account,auth}
      try {
        const got = await provider.hook.models(providerLoaderInfo(provider), {auth:providerCurrentAuth(id), signal, options:cfg.options || {}, ...(Array.isArray(payload.refresh) && payload.refresh.includes(id) ? {refresh:true} : {})})
        if (got && typeof got === 'object') models = got
        fellBack = got?.[Symbol.for('magpie.fellBack')] === true
      } catch {
        signal.throwIfAborted()
        fellBack = true
      } finally {
        providerScope = payload
        mobileFetchProxy = ''
      }
    }
    rows.push({
      fellBack, quiet:stopped || other, listError:fellBack ? '插件未能获取服务商模型列表' : '',
      id, spec:provider.spec, name:provider.name, npm:provider.npm, api:provider.api, website:provider.website,
      methods:methodRows, single:provider.single, usage:typeof provider.auth.usage === 'function',
      checkin:typeof provider.auth.checkin === 'function', calls:typeof provider.auth.calls === 'function',
      actions:typeof provider.auth.action === 'function', renews:typeof provider.auth.refresh === 'function' && provider.auth.keepAlive !== false,
      rotating:provider.auth.rotating === true, models:providerModels(models, provider)
    })
  }
  return rows
}
const providerLoaderInfo = provider => {
  const {id,name,npm,api,website,cfg,hook} = provider
  const models = cfg.models || (typeof hook.models === 'object' ? hook.models : {})
  return structuredClone({id,name,npm,api,website,source:'config',env:cfg.env || [],models,options:cfg.options || {}})
}
const providerLoader = async provider => {
  if (typeof provider.auth.loader !== 'function' || !providerScope?.auth?.type) return {}
  return await provider.auth.loader(async () => providerCurrentAuth(provider.id),providerLoaderInfo(provider)) || {}
}
let providerLoadCache = null
async function providerLoad(payload = {}) {
  mobileFetchProxy = String(payload.proxy || '')
  const provider = providerMetadata(payload.provider)
  if (!provider.auth.provider) throw new Error('provider auth hook is unavailable')
  providerLoadCache = null
  const result = await providerLoader(provider)
  if (payload.fetchPair && typeof result.fetch === 'function') providerLoadCache = {provider:provider.id, account:String(payload.authAccount || payload.account || ''), result}
  const apiKey = result.apiKey || (payload.auth?.type === 'api' ? payload.auth.key : '') || ''
  const headers = mobileHeaderEntries(result.headers)
  return {baseURL:typeof result.baseURL === 'string' ? result.baseURL : '', apiKey:String(apiKey), headers, fetch:typeof result.fetch === 'function'}
}
async function providerFetch(payload = {}) {
  mobileFetchProxy = String(payload.proxy || '')
  const provider = providerMetadata(payload.provider)
  const account = String(payload.authAccount || payload.account || '')
  let result = providerLoadCache?.provider === provider.id && providerLoadCache?.account === account ? providerLoadCache.result : null
  providerLoadCache = null
  if (!result) result = await providerLoader(provider)
  if (typeof result?.fetch !== 'function') return {response:null}
  const input = payload.fetchRequest || {}
  const requestHeaders = new MobileHeaders(result.headers)
  for (const [key, value] of Object.entries(input.headers || {})) requestHeaders.set(key, value)
  const method = String(input.method || 'POST')
  const init = {method, headers:requestHeaders, signal}
  if (method !== 'GET' && method !== 'HEAD') {
    if (input.bodyBase64) init.body = Buffer.from(mobileIO('base64Decode', input.bodyBase64, 'base64'), 'hex')
    else if (input.body) init.body = String(input.body)
  }
  const response = await result.fetch(String(input.url || result.baseURL || provider.api || ''), init)
  if (!response || typeof response.status !== 'number' || !response.headers || typeof response.arrayBuffer !== 'function') throw new Error('provider loader fetch returned an invalid response')
  const bytes = new Uint8Array(await response.arrayBuffer())
  const bodyBase64 = mobileIO('base64Encode', mobileHex(bytes), 'base64')
  return {response:{status:response.status,statusText:String(response.statusText || ''),url:String(response.url || input.url || ''),headers:mobileHeaderEntries(response.headers),bodyBase64}}
}
const providerSessions = new Map()
const providerApplies = (prompt, inputs) => {
  if (prompt.when) {
    const value = inputs[prompt.when.key]
    if (value === undefined) return false
    const equal = value === prompt.when.value
    if (prompt.when.op === 'eq' ? !equal : equal) return false
  }
  return typeof prompt.condition !== 'function' || prompt.condition(inputs)
}
async function providerPrompt(payload = {}) {
  const provider = providerMetadata(payload.provider)
  const index = Number(payload.method || 0)
  const method = providerSignInMethods(provider.auth)[index]
  if (!method) throw new Error('no sign-in method')
  const inputs = payload.inputs || {}
  if (typeof method.ask === 'function') return {prompt:(await method.ask(inputs)) || null}
  for (const prompt of method.prompts || []) {
    if (Object.prototype.hasOwnProperty.call(inputs, prompt.key) || !providerApplies(prompt, inputs)) continue
    return {prompt:{type:prompt.type,key:prompt.key,message:prompt.message,messages:prompt.messages,placeholder:prompt.placeholder || '',options:prompt.type === 'select' ? (prompt.options || []).map(option => ({label:option.label,value:option.value,hint:option.hint || '',labels:option.labels,hints:option.hints})) : undefined}}
  }
  return {prompt:null}
}
async function providerValidate(payload = {}) {
  const provider = providerMetadata(payload.provider)
  const method = providerSignInMethods(provider.auth)[Number(payload.method || 0)]
  const prompt = method?.prompts?.find(item => item.key === payload.key)
  const result = typeof prompt?.validate === 'function' ? await prompt.validate(String(payload.value || '')) : null
  return {error:result ? '插件未通过输入校验，请检查格式后重试' : null}
}
function providerReleaseResources(servers, keys) {
  for (const serverID of servers || []) {
    const registered = mobileHttpServers.get(serverID)
    if (registered) registered.server.close()
  }
  for (const keyID of keys || []) {
    mobileIO('rsaForget',keyID)
    mobileCryptoKeyIDs.delete(keyID)
  }
}
function providerPruneSessions() {
  const now = Date.now()
  for (const [id, session] of providerSessions) {
    if (now - session.created > 600000) {
      providerSessions.delete(id)
      providerReleaseResources(session.servers,session.cryptoKeys)
    }
  }
  if (providerSessions.size >= 16) throw new Error('too many pending sign-ins')
}
async function providerAuthorize(payload = {}) {
  providerPruneSessions()
  mobileFetchProxy = String(payload.proxy || '')
  const provider = providerMetadata(payload.provider)
  const index = Number(payload.method || 0)
  const method = providerSignInMethods(provider.auth)[index]
  if (!method || method.type !== 'oauth' || typeof method.authorize !== 'function') throw new Error('not an oauth method')
  const inputs = method.prompts?.length ? payload.inputs || {} : undefined
  const previousServers = new Set(mobileHttpServers.keys())
  const previousKeys = new Set(mobileCryptoKeyIDs)
  const releaseNewResources = () => providerReleaseResources(
    [...mobileHttpServers.keys()].filter(id => !previousServers.has(id)),
    [...mobileCryptoKeyIDs].filter(id => !previousKeys.has(id))
  )
  let result
  try {
    result = await method.authorize(inputs, {signal})
  } catch (error) {
    releaseNewResources()
    throw error
  }
  const cryptoKeys = [...mobileCryptoKeyIDs].filter(id => !previousKeys.has(id))
  const servers = [...mobileHttpServers.keys()].filter(id => !previousServers.has(id))
  if (result?.type === 'failed') {
    releaseNewResources()
    return {ok:false,error:String(result.error?.message || result.error || '')}
  }
  if (!result || typeof result.callback !== 'function') {
    releaseNewResources()
    return {ok:false,error:`${provider.id}'s sign-in gave nothing to finish it with`}
  }
  const session = mobileIO('uuid')
  providerSessions.set(session,{provider:provider.id,index,authorization:result,servers,cryptoKeys,created:Date.now()})
  return {ok:true,session,url:String(result.url || ''),instructions:String(result.instructions || ''),method:result.method === 'code' ? 'code' : 'auto',opened:result.opened === true}
}
async function providerDispatchHTTP(serverID, raw) {
  const registered = mobileHttpServers.get(serverID)
  if (!registered) return
  const event = JSON.parse(raw)
  const request = {
    url:String(event.url || '/'), method:String(event.method || 'GET'), headers:event.headers || {},
    on(name, callback) {
      if (name === 'data' && event.body) callback(Buffer.from(String(event.body)))
      if (name === 'end') callback()
      return this
    },
    [Symbol.asyncIterator]() {
      let body=event.body
      return {next(){if(!body) return Promise.resolve({done:true});const value=Buffer.from(body);body='';return Promise.resolve({done:false,value})}}
    },
    setEncoding() { return this }
  }
  let headers = {}, body = '', ended = false
  const response = {
    statusCode:200,
    setHeader(name,value) { headers[String(name)] = String(value); return this },
    writeHead(code, values = {}) { this.statusCode = Number(code); headers = {...headers,...values}; return this },
    write(value) { body += Buffer.isBuffer(value) ? value.toString() : String(value); return true },
    end(value = '') {
      if (ended) return this
      if (value != null) body += Buffer.isBuffer(value) ? value.toString() : String(value)
      mobileIO('httpRespond',serverID,String(event.id),String(response.statusCode),JSON.stringify(headers),body)
      ended = true
      return this
    }
  }
  try {
    await registered.handler(request,response)
  } catch (error) {
    if (!ended) { response.statusCode = 500; headers = {}; body = 'Callback failed'; response.end() }
    throw error
  }
  if (!ended) response.end()
}
async function providerCallback(payload = {}) {
  mobileFetchProxy = String(payload.proxy || '')
  const id = String(payload.session || '')
  const session = providerSessions.get(id)
  if (!session) throw new Error('no such sign-in')
  providerSessions.delete(id)
  const code = session.authorization.method === 'code' ? String(payload.code || '') : undefined
  const callback = Promise.resolve().then(() => session.authorization.callback(code,{signal}))
  let settled = false
  callback.then(() => { settled = true }, () => { settled = true })
  try {
    while (!settled) {
      for (const serverID of session.servers) {
        const raw = mobileIO('httpPoll',serverID)
        if (raw) await providerDispatchHTTP(serverID,raw)
      }
      if (!settled) await new Promise(resolve => setTimeout(resolve,25))
    }
    const result = await callback
    return result && typeof result === 'object' ? result : {type:'failed',error:'sign-in returned no result'}
  } finally {
    providerReleaseResources(session.servers,session.cryptoKeys)
  }
}
function providerSelectedAnswers(method, inputs, metadata) {
  const result = {...(metadata || {})}
  for (const [key, value] of Object.entries(inputs || {})) {
    if (method.prompts?.some(prompt => prompt?.key === key && prompt.type === 'select')) result[key] = value
  }
  return result
}
async function providerAPIKey(payload = {}) {
  mobileFetchProxy = String(payload.proxy || '')
  const provider = providerMetadata(payload.provider)
  const index = Number(payload.method || 0)
  const method = providerSignInMethods(provider.auth)[index]
  if (!method || method.type !== 'api') throw new Error('not an API key method')
  if (typeof method.authorize !== 'function') return {type:'success',key:String(payload.key || ''),metadata:providerSelectedAnswers(method,payload.inputs)}
  const result = await method.authorize(payload.inputs || {}, {signal})
  if (!result || typeof result !== 'object') return {type:'failed',error:'API key authorization returned no result'}
  return {...result,metadata:providerSelectedAnswers(method,payload.inputs,result.metadata)}
}
async function providerInfo(payload = {}) {
  const provider = providerMetadata(payload.provider)
  return {id:provider.id,single:provider.single,methods:providerMethods(provider.auth)}
}
async function providerSetOptions(payload = {}) {
  providerChoices = payload.options && typeof payload.options === 'object' ? payload.options : {}
  providerLoadCache = null
  return true
}

export async function mobile(op, payload = {}) {
  resetMobileTimers()
  resetMobileSockets()
  try {
    return await mobileInvoke(op, payload)
  } finally {
    resetMobileTimers()
    resetMobileSockets()
  }
}

async function mobileInvoke(op, payload) {
  if (!op.startsWith('provider')) return mobileDispatch(op,payload)
  providerScope = payload
  mobileFetchProxy = String(payload?.proxy || '')
  try {
    return await mobileDispatch(op,payload)
  } catch (error) {
    try { mobileIO('failure',String(error?.name || '') + ' ' + String(error?.message || error || '').slice(0,2048)) } catch {}
    throw new Error('Provider operation failed')
  } finally {
    providerScope = null
    mobileFetchProxy = ''
  }
}

async function mobileDispatch(op, payload = {}) {
  if (op === 'workerHTTP' && workerArgs) return providerDispatchHTTP(payload.server,payload.raw)
  if (op === 'providerInit') return providerInit(payload)
  if (op === 'providerOptions') return providerSetOptions(payload)
  if (op === 'providerInfo') return providerInfo(payload)
  if (op === 'providerList') return providerList(payload)
  if (op === 'providerLoad') return providerLoad(payload)
  if (op === 'providerFetch') return providerFetch(payload)
  if (op === 'providerAPIKey') return providerAPIKey(payload)
  if (op === 'providerPrompt') return providerPrompt(payload)
  if (op === 'providerValidate') return providerValidate(payload)
  if (op === 'providerAuthorize') return providerAuthorize(payload)
  if (op === 'providerCallback') return providerCallback(payload)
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
