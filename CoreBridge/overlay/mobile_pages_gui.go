package gui

import (
	"encoding/json"
	"github.com/yetone/magpie/internal/gateway"
	"github.com/yetone/magpie/internal/plugin"
	"github.com/yetone/magpie/internal/settings"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
)

func mobilePageInstalled(dir string) bool {
	rel, err := filepath.Rel(filepath.Join(settings.Dir(), "ios-plugins"), dir)
	return err == nil && filepath.IsLocal(rel) && strings.HasPrefix(rel, "bundle-")
}

func mobilePageService(w http.ResponseWriter, r *http.Request, p *pluginPage, rel string) bool {
	if !mobilePageInstalled(p.dir) || !strings.HasPrefix(rel, pageServicePath) {
		return false
	}
	if !mobileLibraryLocal(w, r) {
		return true
	}
	if o := r.Header.Get("Origin"); o != "" && o != "null" {
		http.Error(w, "forbidden", 403)
		return true
	}
	port := p.servicePort()
	if port == 0 {
		http.NotFound(w, r)
		return true
	}
	root := plugin.Target(p.Spec)
	base := pluginPagePrefix + p.token + "/" + pageServicePath
	part := strings.TrimPrefix(rel, pageServicePath)
	h := w.Header()
	h.Set("Access-Control-Allow-Origin", "*")
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("Referrer-Policy", "no-referrer")
	own := strings.Join(ownSources(r, base), " ")
	policy := "sandbox allow-scripts; default-src 'none'; script-src " + own + "; connect-src " + own + "; img-src " + own + " data:; style-src 'unsafe-inline' " + own + "; font-src " + own + "; frame-ancestors 'self'; base-uri 'none'; form-action 'none'"
	if plugin.IOSFingerprintVerified(root) {
		policy = strings.Replace(policy, "connect-src "+own, "connect-src "+own+" https://lm.ikale.io/data/ https://cdn.jsdmirror.com/npm/lmfpd-data@latest/", 1)
	}
	h.Set("Content-Security-Policy", policy)
	if strings.HasPrefix(part, "_gateway/") {
		mobilePageGateway(w, r, root, strings.TrimPrefix(part, "_gateway/"))
		return true
	}
	if r.Method != "GET" && r.Method != "HEAD" {
		http.Error(w, "method not allowed", 405)
		return true
	}
	if part == "_runtime.js" {
		file, ok := plugin.FileIn(root, plugin.IOSPageScript)
		if !ok {
			http.NotFound(w, r)
			return true
		}
		code, err := os.ReadFile(file)
		if err != nil {
			http.NotFound(w, r)
			return true
		}
		options, _ := json.Marshal(map[string]any{"port": port})
		h.Set("Content-Type", "text/javascript; charset=utf-8")
		io.WriteString(w, "(function(options){\n"+mobilePageRuntime+"\nconst ready=start(function(module,exports,require){\n")
		w.Write(code)
		io.WriteString(w, "\n}); ready.catch(fail);})("+string(options)+");")
		return true
	}
	ui := filepath.Join(root, "dist", "ui")
	if _, ok := plugin.FileIn(root, "dist/ui/index.html"); !ok {
		ui = p.dir
	} else if part == "ui" {
		part = "index.html"
	}
	if part == "" || part == "index.html" {
		file, ok := plugin.FileIn(ui, "index.html")
		if !ok {
			http.NotFound(w, r)
			return true
		}
		data, err := os.ReadFile(file)
		if err != nil {
			http.NotFound(w, r)
			return true
		}
		h.Set("Content-Type", "text/html; charset=utf-8")
		html := string(data)
		script := `<script src="./_runtime.js"></script>`
		if i := strings.Index(html, "<head>"); i >= 0 {
			html = html[:i+6] + script + html[i+6:]
		} else {
			html = script + html
		}
		io.WriteString(w, html)
		return true
	}
	file, ok := plugin.FileIn(ui, part)
	if !ok {
		http.NotFound(w, r)
		return true
	}
	f, err := os.Open(file)
	if err != nil {
		http.NotFound(w, r)
		return true
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		http.NotFound(w, r)
		return true
	}
	servedAs(w, file)
	http.ServeContent(w, r, filepath.Base(file), st.ModTime(), f)
	return true
}

func mobilePageGateway(w http.ResponseWriter, r *http.Request, root, endpoint string) {
	if !plugin.IOSFingerprintVerified(root) {
		http.NotFound(w, r)
		return
	}
	switch endpoint {
	case "v1/models":
		if r.Method != "GET" {
			http.Error(w, "method not allowed", 405)
			return
		}
	case "v1/chat/completions", "v1/responses", "v1/messages":
		if r.Method != "POST" || r.Header.Get("X-Magpie-Page") != "fingerprint" {
			if r.Method == "OPTIONS" {
				w.Header().Set("Access-Control-Allow-Headers", "Content-Type, X-Magpie-Page")
				w.Header().Set("Access-Control-Allow-Methods", "POST")
				w.WriteHeader(204)
				return
			}
			http.Error(w, "forbidden", 403)
			return
		}
	default:
		http.NotFound(w, r)
		return
	}
	req, err := http.NewRequestWithContext(r.Context(), r.Method, "http://127.0.0.1:"+gateway.Port()+"/"+endpoint, http.MaxBytesReader(w, r.Body, 16384))
	if err != nil {
		http.Error(w, "bad request", 400)
		return
	}
	req.Header.Set("Content-Type", "application/json")
	client := &http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	resp, err := client.Do(req)
	if err != nil {
		http.Error(w, "local gateway unavailable", 502)
		return
	}
	defer resp.Body.Close()
	for _, key := range []string{"Content-Type", "X-Magpie-Provider", "X-Magpie-Model"} {
		w.Header().Set(key, resp.Header.Get(key))
	}
	w.Header().Set("Access-Control-Expose-Headers", "X-Magpie-Provider,X-Magpie-Model")
	w.WriteHeader(resp.StatusCode)
	io.Copy(w, io.LimitReader(resp.Body, 8<<20))
}

const mobilePageRuntime = `
const mod={exports:{}}, nativeFetch=window.fetch.bind(window), base=new URL('./',location.href), servers=new Map(), files=new Map(), process={env:{},platform:'ios'}, enc=new TextEncoder(), dec=new TextDecoder()
const fail=err=>{const el=document.createElement('p');el.textContent='页面服务不可用: '+err.message;document.documentElement.append(el)}
class Buffer extends Uint8Array {
 static from(v){return new Buffer(typeof v==='string'?enc.encode(v):v)}
 static alloc(n){return new Buffer(n)}
 static concat(list){const b=new Buffer(list.reduce((n,x)=>n+x.length,0));let p=0;for(const x of list){b.set(x,p);p+=x.length}return b}
 toString(t){return t==='hex'?Array.from(this,x=>x.toString(16).padStart(2,'0')).join(''):t==='base64'?btoa(String.fromCharCode(...this)):dec.decode(this)}
 readUInt32LE(p=0){return new DataView(this.buffer,this.byteOffset).getUint32(p,true)}
 writeUInt32LE(n,p=0){new DataView(this.buffer,this.byteOffset).setUint32(p,n,true)}
}
const token=crypto.getRandomValues(new Buffer(32)).toString('hex'), rand=n=>crypto.getRandomValues(new Buffer(n)), query=new URLSearchParams(location.search)
window.__FINGERPRINT__={token,initialProvider:query.get('provider')||'',theme:query.get('theme')||'',lang:query.get('lang')||''}
const path={join:(...xs)=>xs.join('/').replace(/\/+/g,'/'),dirname:x=>x.slice(0,x.lastIndexOf('/')),extname:x=>x.slice(x.lastIndexOf('.')),isAbsolute:x=>x.startsWith('/'),relative:(a,b)=>b.slice(a.length+1)}
path.resolve=path.join
function read(p){if(!files.has(p))throw Object.assign(Error('Missing file'),{code:'ENOENT'});return files.get(p)}
const fs={mkdir:async()=>{},readdir:async p=>Array.from(files.keys()).filter(x=>x.startsWith(p+'/')).map(x=>x.slice(p.length+1)),readFile:async(p,t)=>t?read(p).toString():read(p),writeFile:async(p,v)=>files.set(p,Buffer.from(v)),rename:async(a,b)=>{files.set(b,read(a));files.delete(a)},access:async p=>read(p),stat:async p=>({size:read(p).length,mtimeMs:Date.now()}),unlink:async p=>files.delete(p),rm:async p=>files.delete(p),utimes:async()=>{}}
// Safari 15.0-15.3 have getRandomValues but not randomUUID.
const pageUUID=()=>{
 if(typeof crypto.randomUUID==='function')return crypto.randomUUID()
 const bytes=rand(16)
 bytes[6]=(bytes[6]&15)|64
 bytes[8]=(bytes[8]&63)|128
 const hex=bytes.toString('hex')
 return [hex.slice(0,8),hex.slice(8,12),hex.slice(12,16),hex.slice(16,20),hex.slice(20)].join('-')
}
const identity=rand(32).toString('hex')
const load=id=>{
 switch(id.replace(/^node:/,'')){
 case 'fs/promises':return fs
 case 'fs':return {promises:fs,readFileSync:read,mkdirSync(){},rmSync(){}}
 case 'os':return {homedir:()=>'/data'}
 case 'path':return path
 case 'util':return {stripVTControlCharacters:x=>x}
 case 'buffer':return {Buffer}
 case 'crypto':return {randomBytes:n=>{const b=rand(n);if(n===32&&!servers.size)serviceToken=b.toString('hex');return b},randomUUID:pageUUID,timingSafeEqual:(a,b)=>a.length===b.length&&a.every((x,i)=>x===b[i]),createHmac:()=>({update:()=>({digest:()=>identity})})}
 default:throw Error('不支持的页面模块: '+id)
 }
}
let serviceToken=token
const Bun={sleep:n=>new Promise(r=>setTimeout(r,n)),serve:cfg=>{const port=cfg.port||48000+servers.size;servers.set(port,cfg.fetch);return {port,url:new URL('http://127.0.0.1:'+port),stop:()=>servers.delete(port)}}}
const setInterval=(fn,n)=>{const id=window.setInterval(fn,n);return {unref(){},valueOf:()=>id}}
const servicePort=Number(options.port)
async function requestInit(input,init){
 if(!(input instanceof Request))return init
 const req=new Request(input,init)
 return {method:req.method,headers:req.headers,signal:req.signal,body:req.body===null?undefined:await req.arrayBuffer()}
}
async function call(port,suffix,init){
 const handler=servers.get(port);if(!handler)throw Error('Service not started')
 const req=new Request('http://127.0.0.1:'+port+suffix,init)
 if(req.signal.aborted)throw req.signal.reason||new DOMException('Aborted','AbortError')
 const headers=new Headers(req.headers);headers.set('host','127.0.0.1:'+port)
 Object.defineProperty(req,'headers',{value:headers})
 return handler(req)
}
async function fetch(input,init={}){
 const url=new URL(input.url||input,base)
 if(url.protocol==='http:'&&url.hostname==='127.0.0.1'&&servers.has(Number(url.port)))return call(Number(url.port),url.pathname+url.search,await requestInit(input,init))
 if(url.origin==='http://127.0.0.1:'+servicePort)throw Error('Not ready')
 if(url.origin==='http://127.0.0.1:3425'){
  if(url.pathname==='/v1/magpie/quotas')return Response.json([])
  init=await requestInit(input,init)
  const method=String(init.method||'GET').toUpperCase()
  if(method!=='GET'&&method!=='POST')throw Error('Unsupported method')
  const post=method==='POST'
  return nativeFetch(new URL('_gateway'+url.pathname,base),{method:post?'POST':'GET',credentials:'omit',signal:init.signal,headers:post?{'Content-Type':'application/json','X-Magpie-Page':'fingerprint'}:{},body:post?init.body:undefined})
 }
 if(url.href.startsWith('https://lm.ikale.io/data/')||url.href.startsWith('https://cdn.jsdmirror.com/npm/lmfpd-data@latest/'))return nativeFetch(url,{signal:init.signal,credentials:'omit',redirect:'error'})
 throw Error('Unsupported request')
}
window.fetch=async(input,init={})=>{
 const u=new URL(input.url||input,base)
 if(u.origin!==base.origin)return nativeFetch(input,init)
 const path=u.pathname.startsWith(base.pathname)?'/'+u.pathname.slice(base.pathname.length):u.pathname
 if(!path.startsWith('/api/'))return nativeFetch(input,init)
 await ready
 init=await requestInit(input,init)
 return call(servicePort,path+u.search,{...init,headers:{...Object.fromEntries(new Headers(init.headers)),authorization:'Bearer '+serviceToken}})
}
async function start(evaluate){
 evaluate(mod,mod.exports,load)
 const entry=mod.exports.default||mod.exports
 let server=entry.server||entry
 if(typeof server!=='function'&&!mod.exports.default){
  const choices=new Set(Object.values(mod.exports).map(v=>v?.server||v).filter(v=>typeof v==='function'))
  if(choices.size===1)server=choices.values().next().value
 }
 if(typeof server!=='function')throw Error('未找到唯一的页面服务入口')
 await server({}, {...options,port:servicePort,gateway:'http://127.0.0.1:3425',uiDir:'/package/dist/ui'})
}
`
