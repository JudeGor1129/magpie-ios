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
    this._bytes = value.bodyBase64 ? Uint8Array.from(mobileIO('base64Decode', value.bodyBase64, 'base64').match(/../g) || [], byte => parseInt(byte, 16)) : null
    this._text = typeof value.body === 'string' ? value.body : value.body == null ? '' : String(value.body)
    this.bodyUsed = false
  }
  get ok() { return this.status >= 200 && this.status < 300 }
  async text() { this.bodyUsed = true; return this._bytes ? new TextDecoder().decode(this._bytes) : this._text }
  async json() { return JSON.parse(await this.text()) }
  async arrayBuffer() {
    this.bodyUsed = true
    const bytes = this._bytes || mobileUtf8(this._text)
    return bytes.slice().buffer
  }
  clone() {
    return new MobileResponse({status:this.status,statusText:this.statusText,url:this.url,headers:this.headers,body:this._text,bodyBase64:this._bytes ? mobileIO('base64Encode',mobileHex(this._bytes),'base64') : ''})
  }
}
class MobileAbortController {
  constructor() {
    const listeners = new Set()
    this.signal = {aborted:false, addEventListener(name, fn){ if (name === 'abort') listeners.add(fn) }, removeEventListener(name, fn){ listeners.delete(fn) }, throwIfAborted(){ if (this.aborted) throw new Error('aborted') }}
    this.abort = () => { if (this.signal.aborted) return; this.signal.aborted = true; for (const fn of listeners) fn() }
  }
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
globalThis.fetch = async (input, init = {}) => {
  const url = typeof input === 'string' ? input : String(input?.url || input)
  const method = String(init.method || input?.method || 'GET')
  const headers = mobileHeaderEntries(input?.headers)
  Object.assign(headers, mobileHeaderEntries(init.headers))
  const value = init.body == null ? null : init.body
  let body = '', bodyBase64 = ''
  if (typeof value === 'string') body = value
  else if (typeof URLSearchParams !== 'undefined' && value instanceof URLSearchParams) body = value.toString()
  else if (value instanceof ArrayBuffer || ArrayBuffer.isView(value)) {
    const bytes = value instanceof ArrayBuffer ? new Uint8Array(value) : new Uint8Array(value.buffer, value.byteOffset, value.byteLength)
    bodyBase64 = mobileIO('base64Encode', mobileHex(bytes), 'base64')
  } else if (value != null) body = String(value)
  const request = {method, headers, body, bodyBase64, proxy:mobileFetchProxy}
  const raw = await mobileIO('fetch', url, JSON.stringify(request))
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
    text: async () => mobileIO('read', String(path)),
    json: async () => JSON.parse(mobileIO('read', String(path))),
    exists: async () => mobileIO('exists', String(path))
  }),
  write: async (path, text) => mobileIO('write', String(path), String(text))
})
const mobileHex = value => Array.from(value, byte => byte.toString(16).padStart(2, '0')).join('')
const mobileUtf8 = value => {
  const encoded = unescape(encodeURIComponent(String(value)))
  return Uint8Array.from(encoded, char => char.charCodeAt(0))
}
class MobileBuffer extends Uint8Array {
  static from(value, encoding = 'utf8') {
    if (value instanceof MobileBuffer) return new MobileBuffer(value)
    if (value instanceof ArrayBuffer) return new MobileBuffer(new Uint8Array(value))
    if (ArrayBuffer.isView(value) || Array.isArray(value)) return new MobileBuffer(value)
    const text = String(value)
    if (encoding === 'hex') {
      const bytes = []
      for (let index = 0; index + 1 < text.length; index += 2) bytes.push(parseInt(text.slice(index, index + 2), 16))
      return new MobileBuffer(bytes)
    }
    if (encoding === 'base64' || encoding === 'base64url') return MobileBuffer.from(mobileIO('base64Decode', text, encoding), 'hex')
    return new MobileBuffer(mobileUtf8(text))
  }
  static alloc(size, fill = 0) { const out = new MobileBuffer(new Uint8Array(size)); out.fill(Number(fill) & 255); return out }
  static concat(values, size) {
    const bytes = values.flatMap(value => Array.from(value))
    return new MobileBuffer(size === undefined ? bytes : bytes.slice(0, size))
  }
  static isBuffer(value) { return value instanceof MobileBuffer }
  static byteLength(value) { return mobileUtf8(value).length }
  toString(encoding = 'utf8') {
    if (encoding === 'hex') return mobileHex(this)
    if (encoding === 'base64' || encoding === 'base64url') return mobileIO('base64Encode', mobileHex(this), encoding)
    return decodeURIComponent(escape(String.fromCharCode(...this)))
  }
  equals(value) { return value instanceof Uint8Array && this.length === value.length && this.every((byte, index) => byte === value[index]) }
}
const Buffer = MobileBuffer
globalThis.Buffer = Buffer
const mobileCryptoKeyIDs = new Set()
const crypto = Object.freeze({
  constants:Object.freeze({RSA_PKCS1_OAEP_PADDING:4,RSA_NO_PADDING:3}),
  randomUUID: () => mobileIO('uuid'),
  randomBytes(size, callback) {
    const result = Buffer.from(mobileIO('randomHex', String(Number(size))), 'hex')
    if (typeof callback === 'function') { callback(null, result); return }
    return result
  },
  createHash(algorithm) {
    const parts = []
    return {
      update(value, encoding) { parts.push(Buffer.isBuffer(value) ? value : Buffer.from(value, encoding)); return this },
      digest(encoding) {
        const hex = parts.map(mobileHex).join('')
        const result = Buffer.from(mobileIO('hash', String(algorithm), 'hex:' + hex), 'hex')
        return encoding ? result.toString(encoding) : result
      }
    }
  },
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
const mobileHttpServers = new Map()
const http = Object.freeze({
  STATUS_CODES:Object.freeze({100:'Continue',101:'Switching Protocols',200:'OK',201:'Created',202:'Accepted',204:'No Content',206:'Partial Content',301:'Moved Permanently',302:'Found',303:'See Other',304:'Not Modified',307:'Temporary Redirect',308:'Permanent Redirect',400:'Bad Request',401:'Unauthorized',403:'Forbidden',404:'Not Found',405:'Method Not Allowed',408:'Request Timeout',409:'Conflict',410:'Gone',413:'Payload Too Large',415:'Unsupported Media Type',418:"I'm a Teapot",422:'Unprocessable Entity',429:'Too Many Requests',500:'Internal Server Error',501:'Not Implemented',502:'Bad Gateway',503:'Service Unavailable',504:'Gateway Timeout'}),
  createServer(handler) {
    let id = '', port = 0, closed = false
    const server = {
      ...workerEvents(),
      get listening(){return !!id && !closed},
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
      },
      address() { return this.listening ? {address:'127.0.0.1',family:'IPv4',port} : null },
      close(callback) {
        if (!closed && id) mobileIO('httpClose',id)
        closed = true
        if (id) mobileHttpServers.delete(id)
        if (callback) callback()
        return this
      },
      closeAllConnections() { return this.close() }
    }
    return server
  }
})
const workerArgs = mobileIO('workerArgv')
const workerStream = stream => Object.freeze({write(value) {return mobileIO('workerWrite',stream,String(value))}})
const workerLog = stream => (...values) => workerStream(stream).write(values.map(v=>typeof v==='object'?JSON.stringify(v):String(v)).join(' ')+'\n')
const console = workerArgs ? Object.freeze({log:workerLog('stdout'),info:workerLog('stdout'),debug:workerLog('stdout'),warn:workerLog('stderr'),error:workerLog('stderr')}) : Object.freeze({log(){}, warn(){}, info(){}, error(){}, debug(){}})
const workerEvents = () => {
  const events = new Map()
  return {
    on(key,fn) {events.set(key,[...(events.get(key)||[]),fn]);return this},
    once(key,fn) {
      const once = (...args)=>{this.off(key,once);fn(...args)}
      once.listener=fn
      return this.on(key,once)
    },
    off(key,fn) {events.set(key,(events.get(key)||[]).filter(f=>f!==fn && f.listener!==fn));return this},
    removeListener(key,fn){return this.off(key,fn)},
    emit(key,...args) {
      const handlers=events.get(key)||[]
      if (!handlers.length && key==='error') throw args[0]
      for (const fn of handlers) fn.apply(this,args)
      return handlers.length>0
    }
  }
}
const mobileChildProcess = (()=>{
  function start(mode,command,args,opts={}) {
    if (!['node','nodejs','bun'].includes(command) || !Array.isArray(args) || !args.length || args.some(arg=>typeof arg!=='string') || args[0].startsWith('-') || opts.shell || opts.detached || opts.env || opts.input || (opts.cwd && opts.cwd!=='/package')) {
      throw Object.assign(new Error('iOS 仅支持运行插件包内的独立脚本'),{code:'ENOTSUP'})
    }
    return JSON.parse(mobileIO('workerStart',mode,JSON.stringify(args)))
  }
  function child(result) {
    const channel=()=>Object.assign(workerEvents(),{setEncoding(value){if(value!=='utf8')throw new Error('UTF-8 only');this.text=true;return this}})
    const instance=Object.assign(workerEvents(),{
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
        return workerEvents()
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
  get posix() { return mobilePath }
})
const mobileFileURL = value => {
  const url = typeof value === 'string' ? new URL(value) : value
  if (!url || url.protocol !== 'file:' || url.host || url.search || url.hash || /%2f|%5c/i.test(url.pathname)) throw new TypeError('Invalid plugin URL')
  return decodeURIComponent(url.pathname)
}
const mobileSystem = Object.freeze({homedir:()=>'/data',tmpdir:()=>'/tmp',platform:()=> 'ios',arch:()=> 'arm64',EOL:'\n'})
const mobileURLModule = Object.freeze({URL,URLSearchParams,fileURLToPath:mobileFileURL,pathToFileURL:value=>new URL('file://'+mobilePath.resolve(value).split('/').map(encodeURIComponent).join('/'))})
const mobilePathError = code => Object.assign(new Error('Plugin filesystem: '+code),{code})
const mobileFSPath = value => {
  const input = typeof value === 'string' ? value : mobileFileURL(value)
  if (!input || /[\\\0:]/.test(input) || input.split('/').includes('..')) throw mobilePathError('EACCES')
  const path = mobilePath.resolve(input)
  if (['/','/data','/package','/tmp'].includes(path)) return {path,dir:true}
  if (path.startsWith('/package/')) return {path,resource:path.slice(9)}
  if (!/^\/data\/[^./][^/]*$/.test(path)) throw mobilePathError('EACCES')
  return {path,key:path.slice(6)}
}
const mobileFSStat = value => {
  const f = mobileFSPath(value)
  if (f.dir) return {isFile:()=>false,isDirectory:()=>true,isSymbolicLink:()=>false,size:0}
  if (f.resource) {
    const info = JSON.parse(mobileIO('packageStat', f.resource))
    return {isFile:()=>info.file,isDirectory:()=>info.directory,isSymbolicLink:()=>false,size:info.size}
  }
  if (!mobileIO('exists',f.key)) throw mobilePathError('ENOENT')
  return {isFile:()=>true,isDirectory:()=>false,isSymbolicLink:()=>false,size:Buffer.byteLength(mobileIO('read',f.key))}
}
const mobileFSEncoding = opts => String(typeof opts === 'string' ? opts : opts?.encoding || '').toLowerCase().replace('-','')
const mobileFS = Object.freeze({
  existsSync(value) { try { mobileFSStat(value); return true } catch { return false } },
  statSync(value,opts) { try { return mobileFSStat(value) } catch (e) { if (opts?.throwIfNoEntry === false) return undefined; throw e } },
  realpathSync(value) { mobileFSStat(value); return mobileFSPath(value).path },
  readFileSync(value,opts) {
    const f = mobileFSPath(value), enc = mobileFSEncoding(opts)
    if (f.dir) throw mobilePathError('EISDIR')
    if (enc && !['utf8','hex','base64','base64url'].includes(enc)) throw mobilePathError('EINVAL')
    if (enc === 'utf8') return f.resource ? mobileIO('packageText',f.resource) : mobileIO('read',f.key)
    const buf = f.resource ? Buffer.from(mobileIO('packageRead',f.resource),'hex') : Buffer.from(mobileIO('read',f.key))
    return enc ? buf.toString(enc) : buf
  },
  writeFileSync(value,text,opts) {
    const f = mobileFSPath(value), enc = mobileFSEncoding(opts)
    if (!f.key) throw mobilePathError('EROFS')
    if (typeof text !== 'string' || enc && enc !== 'utf8' || opts?.flag && opts.flag !== 'w') throw mobilePathError('EINVAL')
    mobileIO('write',f.key,text)
  },
  get promises() { return mobileFSPromises }
})
const mobileFSPromises = Object.freeze({
  readFile:async (...args)=>mobileFS.readFileSync(...args),
  writeFile:async (...args)=>mobileFS.writeFileSync(...args),
  stat:async (...args)=>mobileFS.statSync(...args),
  realpath:async (...args)=>mobileFS.realpathSync(...args)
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

const require = name => {
  const core = name.startsWith('node:') ? name.slice(5) : name
  if (core === 'child_process') return mobileChildProcess
  if (core === 'zlib') return mobileZlib
  if (core === 'fs') return mobileFS
  if (core === 'fs/promises') return mobileFSPromises
  if (core === 'path' || core === 'path/posix') return mobilePath
  if (core === 'os') return mobileSystem
  if (core === 'url') return mobileURLModule
  if (core === 'buffer') return {Buffer}
  if (name === 'bun') return Bun
  if (name === '@opencode-ai/plugin') return {tool}
  if (name === '@opencode-ai/plugin/bun/node:crypto') return crypto
  if (name === 'node:crypto' || name === 'crypto') return crypto
  if (name === 'node:http' || name === 'http') return http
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
let providerLoadCache = null
async function providerLoad(payload = {}) {
  mobileFetchProxy = String(payload.proxy || '')
  const provider = providerMetadata(payload.provider)
  if (!provider.auth.provider) throw new Error('provider auth hook is unavailable')
  let result = {}
  if (typeof provider.auth.loader === 'function') result = await provider.auth.loader(async () => payload.auth || {}, {id:provider.id, name:provider.name, npm:provider.npm, api:provider.api, website:provider.website}) || {}
  providerLoadCache = {provider:provider.id, account:String(payload.authAccount || payload.account || ''), result}
  const apiKey = result.apiKey || (payload.auth?.type === 'api' ? payload.auth.key : '') || ''
  const headers = {}
  if (result.headers && typeof result.headers === 'object') for (const [key, value] of Object.entries(result.headers)) headers[key] = String(value)
  return {baseURL:String(result.baseURL || provider.api || ''), apiKey:String(apiKey), headers, fetch:typeof result.fetch === 'function'}
}
async function providerFetch(payload = {}) {
  mobileFetchProxy = String(payload.proxy || '')
  const provider = providerMetadata(payload.provider)
  const account = String(payload.authAccount || payload.account || '')
  let result = providerLoadCache?.provider === provider.id && providerLoadCache?.account === account ? providerLoadCache.result : null
  providerLoadCache = null
  if (!result && typeof provider.auth.loader === 'function') result = await provider.auth.loader(async () => payload.auth || {}, {id:provider.id, name:provider.name, npm:provider.npm, api:provider.api, website:provider.website}) || {}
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
  const method = provider.auth.methods?.[index]
  if (!method) throw new Error('no sign-in method')
  const inputs = payload.inputs || {}
  if (typeof method.ask === 'function') return {prompt:(await method.ask(inputs)) || null}
  for (const prompt of method.prompts || []) {
    if (Object.prototype.hasOwnProperty.call(inputs, prompt.key) || !providerApplies(prompt, inputs)) continue
    return {prompt:{type:prompt.type,key:prompt.key,message:prompt.message,messages:prompt.messages,placeholder:prompt.placeholder || '',options:prompt.type === 'select' ? (prompt.options || []).map(option => ({label:option.label,value:option.value,hint:option.hint || '',labels:option.labels,hints:option.hints})) : undefined}}
  }
  return {prompt:null}
}
function providerValidate(payload = {}) {
  const provider = providerMetadata(payload.provider)
  const method = provider.auth.methods?.[Number(payload.method || 0)]
  const prompt = method?.prompts?.find(item => item.key === payload.key)
  const result = typeof prompt?.validate === 'function' ? prompt.validate(String(payload.value || '')) : null
  return {error:result ? String(result.message || result) : null}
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
  const method = provider.auth.methods?.[index]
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
  const method = provider.auth.methods?.[index]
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
  if (payload.options && typeof payload.options === 'object') Object.assign(providerOptions, payload.options)
  return true
}

export async function mobile(op, payload = {}) {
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
