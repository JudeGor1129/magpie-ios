package plugin

import (
	"context"
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/sha512"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"hash"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/MoeForge/moejs"
	"github.com/MoeForge/moejs/eventloop"
	"github.com/evanw/esbuild/pkg/api"
	"github.com/google/uuid"
	"github.com/yetone/magpie/internal/settings"
)

const mobileLimit = 1 << 20

func MobileKind(file string) string {
	name := strings.ToLower(filepath.Base(file))
	ext := filepath.Ext(name)
	switch ext {
	case ".js", ".mjs", ".ts", ".mts":
		base := strings.TrimSuffix(name, ext)
		for _, kind := range []string{"hooks", "tools", "plugin"} {
			if strings.HasSuffix(base, "."+kind) && len(base) > len(kind)+1 {
				return kind
			}
		}
	}
	return ""
}

func mobileFile(file string) bool {
	if !filepath.IsAbs(file) {
		target, ok := IOSPackageTarget(file)
		if !ok {
			return false
		}
		file = target
	}
	if MobileKind(file) != "" {
		folder := filepath.Dir(file)
		name := strings.TrimPrefix(filepath.Base(folder), "bundle-")
		if len(name) != 64 || filepath.Dir(folder) != filepath.Join(settings.Dir(), "ios-plugins") {
			return false
		}
		if _, err := hex.DecodeString(name); err != nil {
			return false
		}
		info, err := os.Lstat(folder)
		return err == nil && info.IsDir() && info.Mode()&os.ModeSymlink == 0
	}
	_, ok := mobileProviderEntry(file)
	return ok
}

func PrepareMobile(name, source string) (string, error) {
	loader := api.LoaderJS
	if strings.HasSuffix(strings.ToLower(name), "ts") {
		loader = api.LoaderTS
	}
	out := api.Transform(source, api.TransformOptions{
		Loader: loader, Sourcefile: name, Format: api.FormatCommonJS, Target: api.ES2020,
		Platform: api.PlatformNeutral, LegalComments: api.LegalCommentsInline,
	})
	if len(out.Errors) != 0 || len(out.Code) == 0 || len(out.Code) > mobileLimit*2 {
		return "", errors.New("脚本格式无效或转换结果过大")
	}
	code := string(out.Code)
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	vm, err := mobileLoad(ctx, code, "")
	if err != nil {
		return "", err
	}
	if MobileKind(name) == "hooks" {
		var names []string
		if err := vm.call(ctx, "describe", nil, &names); err != nil {
			return "", err
		}
		for _, hook := range names {
			if hook == "onRequest" || hook == "onSignIn" {
				return code, nil
			}
		}
		return "", errors.New("Bun 请求钩子需导出 onRequest 或 onSignIn")
	}
	var tools []Tool
	if err := vm.call(ctx, "list", mobilePayload{Options: map[string]any{}}, &tools); err != nil {
		return "", err
	}
	if len(tools) == 0 || len(tools) > 128 {
		return "", errors.New("未找到可用的 OpenCode 工具。桌面服务商插件请使用远程实例")
	}
	return code, nil
}

type mobilePayload struct {
	Options map[string]any  `json:"options"`
	Info    *GatewayContext `json:"info,omitempty"`
	Body    json.RawMessage `json:"body,omitempty"`
	Name    string          `json:"name,omitempty"`
	Args    json.RawMessage `json:"args,omitempty"`
	Agent   string          `json:"agent,omitempty"`
	Event   *SignInEvent    `json:"event,omitempty"`
}

type mobileVM struct {
	worker          *iosWorker
	rt              *moejs.Runtime
	loop            *eventloop.Loop
	entry           moejs.Hook
	ctx             context.Context
	file            string
	validationOnly  bool
	validationFiles map[string]string
	bundleRoot      string
	providerIDs     map[string]struct{}
	authScope       map[string]string
	failure         string
	outcome         string
	count           uint64
}

var mobileStart = time.Now()
var mobileStorage sync.Mutex

type mobileHTTPEvent struct {
	ID      string            `json:"id"`
	URL     string            `json:"url"`
	Method  string            `json:"method"`
	Headers map[string]string `json:"headers"`
	Body    string            `json:"body"`
}

type mobileHTTPReply struct {
	Status  int
	Headers map[string]string
	Body    string
}

type mobileHTTPServer struct {
	access    string
	id        string
	listener  net.Listener
	server    *http.Server
	requests  chan mobileHTTPEvent
	mu        sync.Mutex
	waiting   map[string]chan mobileHTTPReply
	closed    chan struct{}
	closeOnce sync.Once
}

var mobileHTTPServers = struct {
	sync.Mutex
	byID map[string]*mobileHTTPServer
}{byID: map[string]*mobileHTTPServer{}}

type mobileRSAKey struct{ private *rsa.PrivateKey }

var mobileRSAKeys = struct {
	sync.Mutex
	byID map[string]mobileRSAKey
}{byID: map[string]mobileRSAKey{}}

func mobileBundleResource(vm *mobileVM, name string) (string, os.FileInfo, error) {
	if vm.bundleRoot == "" || len(name) > 1024 || !filepath.IsLocal(name) || filepath.Clean(name) != name || strings.ContainsAny(name, "\\:\x00") {
		return "", nil, errMobile
	}
	if name == "package.json" {
		if _, err := os.Lstat(filepath.Join(vm.bundleRoot, "package.source.json")); err == nil {
			name = "package.source.json"
		}
	}
	current := vm.bundleRoot
	info, err := os.Lstat(current)
	if err != nil || !info.IsDir() {
		return "", nil, errMobile
	}
	if name != "." {
		for _, part := range strings.Split(name, "/") {
			current = filepath.Join(current, part)
			info, err = os.Lstat(current)
			if err != nil || info.Mode()&os.ModeSymlink != 0 {
				return "", nil, errMobile
			}
		}
	}
	return current, info, nil
}

var errMobile = errors.New("本机脚本执行失败，请检查插件接口、参数及支持的依赖")

func (vm *mobileVM) io(realm *moejs.Realm, _ moejs.Value, args []moejs.Value) (moejs.Value, error) {
	stringAt := func(index int) string {
		arg := moejs.Arg(args, index)
		if !arg.IsString() {
			return ""
		}
		s, err := realm.ToString(arg)
		if err != nil {
			return ""
		}
		return s.GoString()
	}
	op := stringAt(0)
	if op == "cancelled" {
		return moejs.Bool(vm.ctx.Err() != nil), nil
	}
	if vm.ctx.Err() != nil {
		return moejs.Undefined(), vm.ctx.Err()
	}
	if op == "workerArgv" {
		if vm.worker == nil {
			return moejs.String(""), nil
		}
		return moejs.String(vm.worker.argv), nil
	}
	if w := vm.worker; w != nil {
		switch op {
		case "workerWrite":
			if err := w.write(stringAt(1), stringAt(2)); err != nil {
				return moejs.Undefined(), err
			}
			return moejs.Bool(true), nil
		case "httpListen":
			if !w.service || w.listener != "" {
				return moejs.Undefined(), errMobile
			}
		case "httpRespond", "httpClose":
			if w.listener == "" || w.listener != stringAt(1) {
				return moejs.Undefined(), errMobile
			}
		case "packageRead", "packageText", "packageStat", "time", "uuid", "uuid7", "randomHex", "hash", "base64Encode", "base64Decode", "parseURL", "zlib":
		default:
			return moejs.Undefined(), errMobile
		}
	}
	switch op {
	case "workerStart":
		raw, err := vm.startWorker(stringAt(1), stringAt(2))
		if err != nil {
			return moejs.Undefined(), err
		}
		return moejs.String(raw), nil
	case "workerStop":
		return moejs.Bool(vm.stopWorker(stringAt(1))), nil
	case "packageRead", "packageText", "packageStat":
		target, info, err := mobileBundleResource(vm, stringAt(1))
		if err != nil {
			return moejs.Undefined(), err
		}
		switch op {
		case "packageRead", "packageText":
			if !info.Mode().IsRegular() || info.Size() > mobileLimit {
				return moejs.Undefined(), errMobile
			}
			data, err := os.ReadFile(target)
			if err != nil || len(data) > mobileLimit {
				return moejs.Undefined(), errMobile
			}
			if op == "packageText" {
				return moejs.String(string(data)), nil
			}
			return moejs.String(hex.EncodeToString(data)), nil
		case "packageStat":
			if !info.IsDir() && (!info.Mode().IsRegular() || info.Size() > mobileLimit) {
				return moejs.Undefined(), errMobile
			}
			value, err := json.Marshal(map[string]any{"file": info.Mode().IsRegular(), "directory": info.IsDir(), "size": info.Size()})
			if err != nil {
				return moejs.Undefined(), errMobile
			}
			return moejs.String(string(value)), nil
		default:
			return moejs.Undefined(), errMobile
		}
	case "zlib":
		return mobileZlibIO(stringAt)
	case "time":
		return moejs.Int(time.Since(mobileStart).Nanoseconds()), nil
	case "randomHex":
		size, err := strconv.Atoi(stringAt(1))
		if err != nil || size < 1 || size > 4096 {
			return moejs.Undefined(), errMobile
		}
		data := make([]byte, size)
		if _, err := rand.Read(data); err != nil {
			return moejs.Undefined(), errMobile
		}
		return moejs.String(hex.EncodeToString(data)), nil
	case "hash":
		encoded := stringAt(2)
		data := []byte(encoded)
		if strings.HasPrefix(encoded, "hex:") {
			data, _ = hex.DecodeString(strings.TrimPrefix(encoded, "hex:"))
		}
		digest, err := mobileDigest(stringAt(1), data)
		if err != nil {
			return moejs.Undefined(), errMobile
		}
		return moejs.String(hex.EncodeToString(digest)), nil
	case "base64Encode":
		data, err := hex.DecodeString(stringAt(1))
		if err != nil {
			return moejs.Undefined(), errMobile
		}
		if stringAt(2) == "base64url" {
			return moejs.String(base64.RawURLEncoding.EncodeToString(data)), nil
		}
		return moejs.String(base64.StdEncoding.EncodeToString(data)), nil
	case "base64Decode":
		encoded := stringAt(1)
		var data []byte
		var err error
		if stringAt(2) == "base64url" {
			data, err = base64.RawURLEncoding.DecodeString(strings.TrimRight(encoded, "="))
		} else {
			data, err = base64.StdEncoding.DecodeString(encoded)
			if err != nil {
				data, err = base64.RawStdEncoding.DecodeString(encoded)
			}
		}
		if err != nil {
			return moejs.Undefined(), errMobile
		}
		return moejs.String(hex.EncodeToString(data)), nil
	case "rsaGenerate":
		if vm.validationOnly {
			return moejs.Undefined(), errMobile
		}
		bits, err := strconv.Atoi(stringAt(1))
		if err != nil || bits != 2048 {
			return moejs.Undefined(), errMobile
		}
		raw, err := mobileRSAGenerate(bits)
		if err != nil {
			return moejs.Undefined(), errMobile
		}
		return moejs.String(raw), nil
	case "rsaDecrypt":
		if vm.validationOnly {
			return moejs.Undefined(), errMobile
		}
		ciphertext, err := hex.DecodeString(stringAt(4))
		if err != nil {
			return moejs.Undefined(), errMobile
		}
		plaintext, err := mobileRSADecrypt(stringAt(1), stringAt(2), stringAt(3), ciphertext)
		if err != nil {
			return moejs.Undefined(), errMobile
		}
		return moejs.String(hex.EncodeToString(plaintext)), nil
	case "rsaForget":
		mobileRSAForget(stringAt(1))
		return moejs.Bool(true), nil
	case "parseURL":
		target, err := url.Parse(stringAt(1))
		if err != nil {
			return moejs.Undefined(), errMobile
		}
		if base := stringAt(2); base != "" {
			parent, err := url.Parse(base)
			if err != nil || !parent.IsAbs() {
				return moejs.Undefined(), errMobile
			}
			target = parent.ResolveReference(target)
		}
		if !target.IsAbs() {
			return moejs.Undefined(), errMobile
		}
		if target.Host != "" && target.Path == "" {
			target.Path = "/"
		}
		origin := "null"
		if target.Host != "" {
			origin = target.Scheme + "://" + target.Host
		}
		query := target.RawQuery
		target.RawQuery, target.ForceQuery = "", false
		fragment := target.EscapedFragment()
		target.Fragment, target.RawFragment = "", ""
		raw, err := json.Marshal(map[string]string{"prefix": target.String(), "origin": origin, "protocol": target.Scheme + ":", "hostname": target.Hostname(), "host": target.Host, "port": target.Port(), "pathname": target.EscapedPath(), "query": query, "fragment": fragment})
		if err != nil {
			return moejs.Undefined(), errMobile
		}
		return moejs.String(string(raw)), nil
	case "httpListen":
		if vm.validationOnly {
			return moejs.Undefined(), errMobile
		}
		if _, bundled := mobileProviderEntry(filepath.Dir(vm.file)); !bundled {
			return moejs.Undefined(), errMobile
		}
		id := stringAt(1)
		access := ""
		if vm.worker != nil {
			access = uuid.NewString()
			id = uuid.NewString()
		}
		raw, err := mobileHTTPListen(id, stringAt(2), access)
		if err == nil && vm.worker != nil {
			vm.worker.listener = id
		}
		if err != nil {
			return moejs.Undefined(), err
		}
		return moejs.String(raw), nil
	case "httpPoll":
		raw, err := mobileHTTPPoll(stringAt(1))
		if err != nil {
			return moejs.Undefined(), err
		}
		return moejs.String(raw), nil
	case "httpRespond":
		status, err := strconv.Atoi(stringAt(3))
		if err != nil {
			return moejs.Undefined(), errMobile
		}
		var headers map[string]string
		if json.Unmarshal([]byte(stringAt(4)), &headers) != nil {
			return moejs.Undefined(), errMobile
		}
		if err := mobileHTTPRespond(stringAt(1), stringAt(2), mobileHTTPReply{Status: status, Headers: headers, Body: stringAt(5)}); err != nil {
			return moejs.Undefined(), err
		}
		return moejs.Bool(true), nil
	case "httpClose":
		mobileHTTPClose(stringAt(1))
		return moejs.Bool(true), nil
	case "uuid":
		return moejs.String(uuid.NewString()), nil
	case "uuid7":
		id, err := uuid.NewV7()
		if err != nil {
			return moejs.Undefined(), errMobile
		}
		return moejs.String(id.String()), nil
	case "report":
		switch code := stringAt(1); code {
		case "ready", "empty", "unbound", "unauthorized", "unavailable", "invalid", "skipped":
			vm.outcome, vm.count = code, 0
			n, err := realm.ToNumber(moejs.Arg(args, 2))
			if err == nil && n >= 0 && n <= 32768 && n == float64(uint64(n)) {
				vm.count = uint64(n)
			}
		}
		return moejs.Undefined(), nil
	case "failure":
		vm.failure = stringAt(1)
		if len(vm.failure) > 2048 {
			vm.failure = vm.failure[:2048]
		}
		return moejs.Undefined(), nil
	case "authSet":
		if vm.validationOnly {
			return moejs.Undefined(), errMobile
		}
		provider, account, raw := stringAt(1), stringAt(2), stringAt(3)
		var auth map[string]any
		if provider == "" || account == "" || raw == "" || json.Unmarshal([]byte(raw), &auth) != nil {
			return moejs.Undefined(), errMobile
		}
		if _, ok := vm.providerIDs[provider]; !ok || vm.authScope[provider] != account {
			return moejs.Undefined(), errors.New("插件只能更新当前服务商已选账户的认证")
		}
		if err := mobileStoreAuth(vm.ctx, provider, account, auth, true); err != nil {
			return moejs.Undefined(), err
		}
		return moejs.Bool(true), nil
	case "fetch":
		if vm.validationOnly {
			return moejs.Undefined(), errMobile
		}
		if _, bundled := mobileProviderEntry(vm.file); !bundled {
			return moejs.Undefined(), errMobile
		}
		var request mobileFetchInput
		target, raw := stringAt(1), stringAt(2)
		if target == "" || json.Unmarshal([]byte(raw), &request) != nil {
			return moejs.Undefined(), errMobile
		}
		if request.Proxy == "" {
			request.Proxy = stringAt(3)
		}
		response, err := mobileProviderFetchRequest(vm.ctx, target, request)
		if err != nil {
			return moejs.Undefined(), err
		}
		value, err := vm.rt.FromGo(response)
		if err != nil {
			return moejs.Undefined(), errMobile
		}
		return value, nil
	case "read", "exists", "write":
		name := strings.TrimPrefix(stringAt(1), "./")
		if name == "" || len(name) > 128 || strings.ContainsAny(name, "/\\:\x00") || strings.HasPrefix(name, ".") {
			return moejs.Undefined(), errMobile
		}
		if vm.validationOnly {
			value, found := vm.validationFiles[name]
			switch op {
			case "exists":
				return moejs.Bool(found), nil
			case "read":
				if !found {
					return moejs.Undefined(), errMobile
				}
				return moejs.String(value), nil
			case "write":
				data := stringAt(2)
				if len(data) > mobileLimit || !moejs.Arg(args, 2).IsString() || !found && len(vm.validationFiles) >= 32 {
					return moejs.Undefined(), errMobile
				}
				vm.validationFiles[name] = data
				return moejs.Int(int64(len(data))), nil
			}
		}
		if !mobileFile(vm.file) {
			return moejs.Undefined(), errMobile
		}
		mobileStorage.Lock()
		defer mobileStorage.Unlock()
		folder, dataKey := mobileProviderDataIdentity(vm.file)
		dir := filepath.Join(folder, fmt.Sprintf("data-%x", sha256.Sum256([]byte(dataKey))))
		legacyKey := filepath.Base(filepath.Dir(vm.file))
		legacyDir := filepath.Join(folder, fmt.Sprintf("data-%x", sha256.Sum256([]byte(legacyKey))))
		if strings.HasPrefix(dataKey, "package:") && legacyDir != dir {
			legacyInfo, legacyErr := os.Lstat(legacyDir)
			_, targetErr := os.Lstat(dir)
			if legacyErr != nil && !os.IsNotExist(legacyErr) || targetErr != nil && !os.IsNotExist(targetErr) {
				return moejs.Undefined(), errMobile
			}
			if legacyErr == nil && (!legacyInfo.IsDir() || legacyInfo.Mode()&os.ModeSymlink != 0) {
				return moejs.Undefined(), errMobile
			}
			if legacyErr == nil && os.IsNotExist(targetErr) {
				if err := os.Rename(legacyDir, dir); err != nil {
					return moejs.Undefined(), errMobile
				}
			}
		}
		if err := os.Mkdir(dir, 0700); err != nil && !os.IsExist(err) {
			return moejs.Undefined(), errMobile
		}
		if info, err := os.Lstat(dir); err != nil || !info.IsDir() {
			return moejs.Undefined(), errMobile
		}
		path := filepath.Join(dir, name)
		info, err := os.Lstat(path)
		if err != nil && !os.IsNotExist(err) || err == nil && (!info.Mode().IsRegular() || info.Size() > mobileLimit) {
			return moejs.Undefined(), errMobile
		}
		if op == "exists" {
			return moejs.Bool(err == nil), nil
		}
		if op == "read" {
			data, err := os.ReadFile(path)
			if err != nil {
				return moejs.Undefined(), errMobile
			}
			return moejs.String(string(data)), nil
		}
		data := stringAt(2)
		if len(data) > mobileLimit || !moejs.Arg(args, 2).IsString() {
			return moejs.Undefined(), errMobile
		}
		entries, err := os.ReadDir(dir)
		if err != nil || info == nil && len(entries) >= 32 {
			return moejs.Undefined(), errMobile
		}
		return moejs.Int(int64(len(data))), os.WriteFile(path, []byte(data), 0600)
	}
	return moejs.Undefined(), errMobile
}

func mobileLoad(ctx context.Context, source, file string) (*mobileVM, error) {
	root := ""
	if file != "" {
		if entry, ok := mobileProviderEntry(file); ok {
			root = filepath.Dir(entry)
		}
	}
	return mobileLoadScoped(ctx, source, file, root)
}

func mobileLoadScoped(ctx context.Context, source, file, root string) (*mobileVM, error) {
	return mobileLoadWorker(ctx, source, file, root, nil)
}

func mobileLoadWorker(ctx context.Context, source, file, root string, worker *iosWorker) (*mobileVM, error) {
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	mod, err := moejs.Compile("plugin.js", strings.Replace(mobileWrapper, "__IOS_BUNDLE__", source, 1))
	if err != nil {
		return nil, errors.New("iPhone 无法解析此插件，请导入独立的 JS 或 TS 模块")
	}
	entry, err := mod.Hook("mobile")
	if err != nil {
		return nil, errMobile
	}
	rt := moejs.NewRuntime(moejs.Options{MemoryLimit: 32 << 20, DisableDynamicCode: true})
	loop, err := eventloop.New(rt, eventloop.Options{})
	if err != nil {
		return nil, errMobile
	}
	vm := &mobileVM{worker: worker, rt: rt, loop: loop, entry: entry, file: file, bundleRoot: root, ctx: ctx, validationOnly: file == "", validationFiles: make(map[string]string), outcome: "skipped"}
	if err := rt.SetGlobal("mobileIO", moejs.NativeFunc(vm.io)); err != nil {
		return nil, errMobile
	}
	stop := vm.arm(ctx)
	defer stop()
	if err := loop.Run(func(runtime *moejs.Runtime) error { return runtime.Load(mod) }); err != nil {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		return nil, mobileFailure("module", err.Error())
	}
	return vm, ctx.Err()
}

func (vm *mobileVM) arm(ctx context.Context) func() {
	vm.ctx = ctx
	done := make(chan struct{})
	stop := context.AfterFunc(ctx, func() { vm.loop.Interrupt(context.Canceled); close(done) })
	return func() {
		if !stop() {
			<-done
		}
		vm.rt.ClearInterrupt()
	}
}

func (vm *mobileVM) call(ctx context.Context, op string, input, output any) error {
	if ctx.Err() != nil {
		return ctx.Err()
	}
	stop := vm.arm(ctx)
	defer stop()
	vm.failure = ""
	vm.bindAuth(op, input)
	defer func() { vm.authScope, vm.failure = nil, "" }()
	data, err := json.Marshal(input)
	if err != nil || len(data) > 8<<20 {
		return errors.New("插件输入格式无效或超过 8 MiB 限制")
	}
	payload, err := vm.rt.ParseJSON(data)
	if err != nil {
		return mobileFailure(op, "invalid response")
	}
	var value moejs.Value
	err = vm.loop.Run(func(runtime *moejs.Runtime) error {
		var callErr error
		value, callErr = runtime.Call(vm.entry, moejs.String(op), payload)
		return callErr
	})
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if err != nil {
		if vm.failure != "" {
			return mobileFailure(op, vm.failure)
		}
		return mobileFailure(op, err.Error())
	}
	if state, result, ok := moejs.PromiseResult(value); ok {
		if state != moejs.PromiseFulfilled {
			return mobileFailure(op, vm.failure)
		}
		value = result
	}
	if output == nil {
		return nil
	}
	raw, err := vm.rt.AppendJSON(nil, value)
	if len(raw) > 8<<20 {
		return errors.New("插件返回结果超过 8 MiB 限制")
	}
	if err != nil || json.Unmarshal(raw, output) != nil {
		return mobileFailure(op, "invalid response")
	}
	return ctx.Err()
}

func mobileHTTPListen(id, requestedPort, access string) (string, error) {
	if _, err := uuid.Parse(id); err != nil {
		return "", errMobile
	}
	port := 0
	if requestedPort != "" {
		parsed, err := strconv.Atoi(requestedPort)
		if err != nil || parsed < 0 || parsed > 65535 {
			return "", errMobile
		}
		port = parsed
	}
	listener, err := net.Listen("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(port)))
	if err != nil {
		return "", err
	}
	state := &mobileHTTPServer{access: access, id: id, listener: listener, requests: make(chan mobileHTTPEvent, 16), waiting: map[string]chan mobileHTTPReply{}, closed: make(chan struct{})}
	state.server = &http.Server{Handler: state, ReadHeaderTimeout: 10 * time.Second, WriteTimeout: 130 * time.Second, IdleTimeout: 30 * time.Second}
	mobileHTTPServers.Lock()
	if len(mobileHTTPServers.byID) >= 8 || mobileHTTPServers.byID[id] != nil {
		mobileHTTPServers.Unlock()
		_ = listener.Close()
		return "", errMobile
	}
	mobileHTTPServers.byID[id] = state
	mobileHTTPServers.Unlock()
	address, ok := listener.Addr().(*net.TCPAddr)
	if !ok {
		mobileHTTPClose(id)
		return "", errMobile
	}
	go func() {
		_ = state.server.Serve(listener)
		mobileHTTPClose(id)
	}()
	result, err := json.Marshal(map[string]any{"id": id, "port": address.Port})
	if err != nil {
		mobileHTTPClose(id)
		return "", errMobile
	}
	return string(result), nil
}

func (s *mobileHTTPServer) ServeHTTP(writer http.ResponseWriter, request *http.Request) {
	if s.access != "" {
		if request.Host != s.listener.Addr().String() || request.Header.Get("X-Magpie-Service") != s.access || request.Header.Get("Origin") != "" {
			http.Error(writer, "forbidden", http.StatusForbidden)
			return
		}
		request.Header.Del("X-Magpie-Service")
	}
	host, _, err := net.SplitHostPort(request.RemoteAddr)
	ip := net.ParseIP(host)
	if err != nil || ip == nil || !ip.IsLoopback() {
		http.Error(writer, "forbidden", http.StatusForbidden)
		return
	}
	body, err := io.ReadAll(io.LimitReader(request.Body, (1<<20)+1))
	if err != nil || len(body) > 1<<20 {
		http.Error(writer, "request too large", http.StatusRequestEntityTooLarge)
		return
	}
	id := uuid.NewString()
	waiting := make(chan mobileHTTPReply, 1)
	s.mu.Lock()
	s.waiting[id] = waiting
	s.mu.Unlock()
	defer func() { s.mu.Lock(); delete(s.waiting, id); s.mu.Unlock() }()
	headers := make(map[string]string, len(request.Header)+1)
	for key, values := range request.Header {
		headers[strings.ToLower(key)] = strings.Join(values, ",")
	}
	headers["host"] = request.Host
	event := mobileHTTPEvent{ID: id, URL: request.URL.RequestURI(), Method: request.Method, Headers: headers, Body: string(body)}
	select {
	case s.requests <- event:
	case <-s.closed:
		http.Error(writer, "server closed", http.StatusServiceUnavailable)
		return
	case <-time.After(30 * time.Second):
		http.Error(writer, "callback unavailable", http.StatusGatewayTimeout)
		return
	}
	var reply mobileHTTPReply
	select {
	case reply = <-waiting:
	case <-s.closed:
		select {
		case reply = <-waiting:
		default:
			http.Error(writer, "server closed", http.StatusServiceUnavailable)
			return
		}
	case <-time.After(120 * time.Second):
		http.Error(writer, "callback timed out", http.StatusGatewayTimeout)
		return
	}
	for key, value := range reply.Headers {
		if s.access != "" && !strings.EqualFold(key, "Content-Type") && !strings.EqualFold(key, "Cache-Control") {
			continue
		}
		writer.Header().Set(key, value)
	}
	if s.access != "" {
		writer.Header().Set("Content-Security-Policy", "default-src 'none'; sandbox")
		writer.Header().Set("X-Content-Type-Options", "nosniff")
		writer.Header().Set("Cache-Control", "no-store")
	}
	writer.WriteHeader(reply.Status)
	_, _ = io.WriteString(writer, reply.Body)
}

func mobileHTTPPoll(id string) (string, error) {
	mobileHTTPServers.Lock()
	server := mobileHTTPServers.byID[id]
	mobileHTTPServers.Unlock()
	if server == nil {
		return "", nil
	}
	select {
	case event := <-server.requests:
		data, err := json.Marshal(event)
		if err != nil {
			return "", errMobile
		}
		return string(data), nil
	case <-server.closed:
		return "", nil
	default:
		return "", nil
	}
}

func mobileHTTPRespond(id, requestID string, reply mobileHTTPReply) error {
	if reply.Status < 100 || reply.Status > 599 || len(reply.Body) > 1<<20 {
		return errMobile
	}
	mobileHTTPServers.Lock()
	server := mobileHTTPServers.byID[id]
	mobileHTTPServers.Unlock()
	if server == nil {
		return errMobile
	}
	server.mu.Lock()
	waiting := server.waiting[requestID]
	delete(server.waiting, requestID)
	server.mu.Unlock()
	if waiting == nil {
		return errMobile
	}
	select {
	case waiting <- reply:
		return nil
	case <-server.closed:
		return errMobile
	default:
		return errMobile
	}
}

func mobileHTTPClose(id string) {
	mobileHTTPServers.Lock()
	server := mobileHTTPServers.byID[id]
	delete(mobileHTTPServers.byID, id)
	mobileHTTPServers.Unlock()
	if server == nil {
		return
	}
	server.closeOnce.Do(func() {
		close(server.closed)
		go func() {
			ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
			defer cancel()
			if err := server.server.Shutdown(ctx); err != nil {
				_ = server.server.Close()
			}
		}()
	})
}

func mobileRSAGenerate(bits int) (string, error) {
	key, err := rsa.GenerateKey(rand.Reader, bits)
	if err != nil {
		return "", err
	}
	id := uuid.NewString()
	mobileRSAKeys.Lock()
	if len(mobileRSAKeys.byID) >= 32 {
		mobileRSAKeys.Unlock()
		return "", errMobile
	}
	mobileRSAKeys.byID[id] = mobileRSAKey{private: key}
	mobileRSAKeys.Unlock()
	public := x509.MarshalPKCS1PublicKey(&key.PublicKey)
	value, err := json.Marshal(map[string]any{"id": id, "public": hex.EncodeToString(public)})
	if err != nil {
		mobileRSAForget(id)
		return "", err
	}
	return string(value), nil
}

func mobileRSADecrypt(id, padding, algorithm string, ciphertext []byte) ([]byte, error) {
	mobileRSAKeys.Lock()
	stored, ok := mobileRSAKeys.byID[id]
	mobileRSAKeys.Unlock()
	if !ok || stored.private == nil || len(ciphertext) != stored.private.Size() {
		return nil, errMobile
	}
	switch padding {
	case "oaep":
		var digest crypto.Hash
		switch strings.ToLower(algorithm) {
		case "sha1":
			digest = crypto.SHA1
		case "sha256":
			digest = crypto.SHA256
		case "sha384":
			digest = crypto.SHA384
		case "sha512":
			digest = crypto.SHA512
		default:
			return nil, errMobile
		}
		var newHash func() hash.Hash
		switch digest {
		case crypto.SHA1:
			newHash = sha1.New
		case crypto.SHA256:
			newHash = sha256.New
		case crypto.SHA384:
			newHash = sha512.New384
		case crypto.SHA512:
			newHash = sha512.New
		}
		return rsa.DecryptOAEP(newHash(), rand.Reader, stored.private, ciphertext, nil)
	case "none":
		value := new(big.Int).SetBytes(ciphertext)
		if value.Cmp(stored.private.N) >= 0 {
			return nil, errMobile
		}
		plain := new(big.Int).Exp(value, stored.private.D, stored.private.N).Bytes()
		out := make([]byte, stored.private.Size())
		copy(out[len(out)-len(plain):], plain)
		return out, nil
	default:
		return nil, errMobile
	}
}

func mobileRSAForget(id string) {
	mobileRSAKeys.Lock()
	delete(mobileRSAKeys.byID, id)
	mobileRSAKeys.Unlock()
}

func mobileDigest(algorithm string, data []byte) ([]byte, error) {
	switch strings.ToLower(algorithm) {
	case "sha1":
		sum := sha1.Sum(data)
		return sum[:], nil
	case "sha256":
		sum := sha256.Sum256(data)
		return sum[:], nil
	case "sha384":
		sum := sha512.Sum384(data)
		return sum[:], nil
	case "sha512":
		sum := sha512.Sum512(data)
		return sum[:], nil
	default:
		return nil, errors.New("unsupported hash algorithm")
	}
}
func mobileOpen(ctx context.Context, file string) (*mobileVM, error) {
	if entry, ok := mobileProviderEntry(file); ok {
		file = entry
	}
	if !mobileFile(file) {
		return nil, errMobile
	}
	info, err := os.Lstat(file)
	limit := int64(2 * mobileLimit)
	if _, ok := mobileProviderEntry(file); ok {
		limit = mobileProviderPackageLimit
	}
	if err != nil || !info.Mode().IsRegular() || info.Size() > limit {
		return nil, errMobile
	}
	data, err := os.ReadFile(file)
	if err != nil {
		return nil, errMobile
	}
	if strings.EqualFold(filepath.Ext(file), ".mjs") {
		out := api.Transform(string(data), api.TransformOptions{Loader: api.LoaderJS, Sourcefile: file, Format: api.FormatCommonJS, Target: api.ES2020, Platform: api.PlatformNeutral})
		if len(out.Errors) != 0 || len(out.Code) == 0 || len(out.Code) > mobileProviderPackageLimit {
			return nil, errMobile
		}
		data = out.Code
	}
	return mobileLoad(ctx, string(data), file)
}

func mobileTools(ctx context.Context, e Entry, name string, args json.RawMessage, agent string, result any) error {
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	vm, err := mobileOpen(ctx, e.Spec)
	if err != nil {
		return err
	}
	if e.Options == nil {
		e.Options = map[string]any{}
	}
	payload := mobilePayload{Options: e.Options, Name: name, Args: args, Agent: agent}
	if name == "" {
		return vm.call(ctx, "list", payload, result)
	}
	return vm.call(ctx, "tool", payload, result)
}

func mobilePlugins(ctx context.Context) ([]Loaded, error) {
	var list []Loaded
	for _, e := range Load().Plugins {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		if e.Off || MobileKind(e.Spec) == "hooks" {
			continue
		}
		if _, ok := mobileProviderEntry(e.Spec); ok {
			list = append(list, mobileProviderLoaded(ctx, e))
			continue
		}
		if !mobileFile(e.Spec) {
			continue
		}
		item := Loaded{Spec: e.Spec}
		if err := mobileTools(ctx, e, "", nil, "", &item.Tools); err != nil {
			item.Error = err.Error()
		}
		list = append(list, item)
	}
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	noteTools(list)
	return list, nil
}

func mobileRunTool(ctx context.Context, spec, name string, args json.RawMessage, agent string) (ToolAnswer, error) {
	for _, e := range Load().Plugins {
		if e.Spec != spec || e.Off || name == "" || MobileKind(e.Spec) == "hooks" {
			continue
		}
		if len(args) == 0 || string(args) == "null" {
			args = json.RawMessage(`{}`)
		}
		var out ToolAnswer
		if _, bundled := mobileProviderEntry(e.Spec); bundled {
			h, err := mobileProviderRuntimeFor(ctx, e)
			if err != nil {
				return ToolAnswer{}, err
			}
			if e.Options == nil {
				e.Options = map[string]any{}
			}
			payload := map[string]any{"options": e.Options, "name": name, "args": args, "agent": agent}
			if err := h.call(ctx, "tool", payload, &out); err != nil {
				return ToolAnswer{}, err
			}
		} else if err := mobileTools(ctx, e, name, args, agent, &out); err != nil {
			return ToolAnswer{}, err
		}
		return out, nil
	}
	return ToolAnswer{}, errors.New("此工具未启用")
}
