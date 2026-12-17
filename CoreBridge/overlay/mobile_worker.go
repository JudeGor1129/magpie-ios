package plugin

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/evanw/esbuild/pkg/api"
	"github.com/google/uuid"
)

type iosWorker struct {
	id, owner, spec, listener, argv string
	stdout, stderr                  strings.Builder
	cancel                          context.CancelFunc
	ctx                             context.Context
	service                         bool
}

type iosWorkerResult struct {
	Handle string `json:"handle"`
	Stdout string `json:"stdout"`
	Stderr string `json:"stderr"`
	Port   int    `json:"port"`
	Access string `json:"access,omitempty"`
}

var iosWorkers = struct {
	sync.Mutex
	active map[string]*iosWorker
	closed bool
}{active: make(map[string]*iosWorker)}

func iosStopWorkers(specs ...string) {
	iosWorkers.Lock()
	defer iosWorkers.Unlock()
	for _, w := range iosWorkers.active {
		stop := len(specs) == 0
		for _, spec := range specs {
			if spec == w.spec || spec == w.owner || spec == Name(w.spec) {
				stop = true
				break
			}
		}
		if stop {
			w.cancel()
		}
	}
}

func iosWorkerState(closed bool) {
	iosWorkers.Lock()
	iosWorkers.closed = closed
	iosWorkers.Unlock()
	if closed {
		iosStopWorkers()
	}
}

func ResumeIOSWorkers() {
	iosWorkerState(false)
}

func (w *iosWorker) release() {
	w.cancel()
	if w.listener != "" {
		mobileHTTPClose(w.listener)
	}
	iosWorkers.Lock()
	delete(iosWorkers.active, w.id)
	iosWorkers.Unlock()
}

func (vm *mobileVM) stopWorker(id string) bool {
	iosWorkers.Lock()
	defer iosWorkers.Unlock()
	w := iosWorkers.active[id]
	if w == nil || vm.validationOnly || vm.worker != nil || vm.bundleRoot != w.owner {
		return false
	}
	w.cancel()
	return true
}

func (vm *mobileVM) reserveWorker(service bool) (*iosWorker, error) {
	if vm.worker != nil || vm.validationOnly || vm.bundleRoot == "" || vm.ctx.Err() != nil {
		return nil, errMobile
	}
	iosWorkers.Lock()
	defer iosWorkers.Unlock()
	if iosWorkers.closed || len(iosWorkers.active) >= 4 {
		return nil, errMobile
	}
	count := 0
	for _, w := range iosWorkers.active {
		if w.owner == vm.bundleRoot {
			count++
		}
	}
	if count >= 2 {
		return nil, errMobile
	}
	installed, err := LoadNow()
	if err != nil {
		return nil, errMobile
	}
	for _, e := range installed.Plugins {
		if e.Off {
			continue
		}
		entry, ok := mobileProviderEntry(e.Spec)
		if !ok || entry != vm.file || filepath.Dir(entry) != vm.bundleRoot {
			continue
		}
		parent := vm.ctx
		if service {
			parent = context.Background()
		}
		ctx, cancel := context.WithCancel(parent)
		w := &iosWorker{id: uuid.NewString(), owner: vm.bundleRoot, spec: e.Spec, ctx: ctx, cancel: cancel, service: service}
		iosWorkers.active[w.id] = w
		return w, nil
	}
	return nil, errMobile
}

func (vm *mobileVM) workerModule(name string) (string, error) {
	for _, suffix := range []string{"", ".js", ".mjs", ".cjs", ".ts", ".json", "/index.js", "/index.mjs", "/index.ts"} {
		path := name + suffix
		file, info, err := mobileBundleResource(vm, path)
		if err == nil && info.Mode().IsRegular() && info.Size() <= mobileLimit && file != vm.file {
			return path, nil
		}
	}
	return "", errMobile
}

func (vm *mobileVM) workerImport(importer, target string) (string, error) {
	dir := filepath.Dir(importer)
	if strings.HasPrefix(target, "./") || strings.HasPrefix(target, "../") {
		return vm.workerModule(filepath.Join(dir, target))
	}
	if _, err := safeIOSPackagePath(target); err != nil || len(target) > 512 {
		return "", errMobile
	}
	for {
		pkg := filepath.Join(dir, "node_modules", target)
		file, info, err := mobileBundleResource(vm, pkg+"/package.json")
		if err == nil && info.Mode().IsRegular() && info.Size() <= 65536 {
			data, err := os.ReadFile(file)
			var m map[string]json.RawMessage
			if err != nil || json.Unmarshal(data, &m) != nil {
				return "", errMobile
			}
			var exports map[string]json.RawMessage
			_ = json.Unmarshal(m["exports"], &exports)
			for _, key := range []string{iosNPMExport(exports["."]), iosNPMExport(m["exports"]), iosNPMString(m["module"]), iosNPMString(m["main"])} {
				if key != "" && filepath.IsLocal(key) {
					if path, err := vm.workerModule(filepath.Join(pkg, key)); err == nil {
						return path, nil
					}
				}
			}
		}
		if path, err := vm.workerModule(pkg); err == nil {
			return path, nil
		}
		if dir == "." {
			break
		}
		dir = filepath.Dir(dir)
	}
	return "", errMobile
}

func (vm *mobileVM) workerSource(name string) (string, error) {
	switch filepath.Ext(name) {
	case ".js", ".cjs", ".mjs", ".ts", ".mts", ".cts":
	default:
		return "", errMobile
	}
	var lock sync.Mutex
	remaining := 4 * mobileLimit
	files := 128
	modules := api.Plugin{Name: "ios-worker", Setup: func(build api.PluginBuild) {
		build.OnResolve(api.OnResolveOptions{Filter: ".*"}, func(args api.OnResolveArgs) (api.OnResolveResult, error) {
			if args.Kind == api.ResolveEntryPoint {
				return api.OnResolveResult{Path: name, Namespace: "ios-worker"}, nil
			}
			switch strings.TrimPrefix(args.Path, "node:") {
			case "http", "path", "path/posix", "url", "buffer", "os", "fs", "fs/promises", "crypto", "zlib", "bun":
				return api.OnResolveResult{Path: args.Path, External: true}, nil
			}
			path, err := vm.workerImport(args.Importer, args.Path)
			return api.OnResolveResult{Path: path, Namespace: "ios-worker"}, err
		})
		build.OnLoad(api.OnLoadOptions{Filter: ".*", Namespace: "ios-worker"}, func(args api.OnLoadArgs) (api.OnLoadResult, error) {
			file, info, err := mobileBundleResource(vm, args.Path)
			if err != nil || !info.Mode().IsRegular() || info.Size() > mobileLimit || file == vm.file {
				return api.OnLoadResult{}, errMobile
			}
			lock.Lock()
			files--
			remaining -= int(info.Size())
			ok := files >= 0 && remaining >= 0
			lock.Unlock()
			if !ok {
				return api.OnLoadResult{}, errMobile
			}
			loader := api.LoaderJS
			switch filepath.Ext(args.Path) {
			case ".js", ".cjs", ".mjs":
			case ".ts", ".mts", ".cts":
				loader = api.LoaderTS
			case ".json":
				loader = api.LoaderJSON
			default:
				return api.OnLoadResult{}, errMobile
			}
			data, err := os.ReadFile(file)
			if err != nil || !utf8.Valid(data) || len(data) > mobileLimit {
				return api.OnLoadResult{}, errMobile
			}
			src, err := IOSModuleSource(string(data), args.Path, loader)
			return api.OnLoadResult{Contents: &src, Loader: loader}, err
		})
	}}
	code := api.Build(api.BuildOptions{EntryPoints: []string{"./" + name}, Bundle: true, Write: false, Plugins: []api.Plugin{modules}, Format: api.FormatCommonJS, Target: api.ES2020, Platform: api.PlatformNeutral, TsconfigRaw: "{}", LogLevel: api.LogLevelSilent})
	if len(code.Errors) > 0 || len(code.OutputFiles) != 1 || len(code.OutputFiles[0].Contents) > 2*mobileLimit {
		return "", errMobile
	}
	return string(code.OutputFiles[0].Contents), nil
}

func (w *iosWorker) write(stream, text string) error {
	if w.stdout.Len()+w.stderr.Len()+len(text) > 65536 {
		return errors.New("插件子任务输出超过 64 KiB")
	}
	if stream == "stderr" {
		w.stderr.WriteString(text)
	} else {
		w.stdout.WriteString(text)
	}
	return nil
}

func (vm *mobileVM) startWorker(mode, raw string) (string, error) {
	var args []string
	if len(raw) > 16384 || json.Unmarshal([]byte(raw), &args) != nil || len(args) < 1 || len(args) > 64 || (mode != "run" && mode != "spawn") {
		return "", errMobile
	}
	name := strings.TrimPrefix(strings.TrimPrefix(args[0], "/package/"), "./")
	w, err := vm.reserveWorker(mode == "spawn")
	if err != nil {
		return "", err
	}
	started := false
	defer func() {
		if !started {
			w.release()
		}
	}()
	src, err := vm.workerSource(name)
	if err != nil {
		return "", err
	}
	args[0] = "/package/" + name
	argv, _ := json.Marshal(append([]string{"node"}, args...))
	w.argv = string(argv)
	ctx, cancel := context.WithTimeout(w.ctx, 3*time.Second)
	defer cancel()
	stop := context.AfterFunc(vm.ctx, cancel)
	defer stop()
	child, err := mobileLoadWorker(ctx, src, vm.file, vm.bundleRoot, w)
	if err != nil {
		return "", err
	}
	if ctx.Err() != nil {
		return "", ctx.Err()
	}
	result := iosWorkerResult{Stdout: w.stdout.String(), Stderr: w.stderr.String()}
	if w.listener != "" {
		mobileHTTPServers.Lock()
		server := mobileHTTPServers.byID[w.listener]
		mobileHTTPServers.Unlock()
		if server == nil {
			return "", errMobile
		}
		result.Handle = w.id
		result.Access = server.access
		result.Port = server.listener.Addr().(*net.TCPAddr).Port
		started = true
		go w.serve(child, server)
	}
	data, err := json.Marshal(result)
	return string(data), err
}

func (w *iosWorker) serve(child *mobileVM, server *mobileHTTPServer) {
	defer w.release()
	defer func() { _ = recover() }()
	for {
		select {
		case <-w.ctx.Done():
			return
		case <-server.closed:
			return
		case event := <-server.requests:
			if w.ctx.Err() != nil {
				return
			}
			data, err := json.Marshal(event)
			if err != nil {
				return
			}
			ctx, cancel := context.WithTimeout(w.ctx, 5*time.Second)
			err = child.call(ctx, "workerHTTP", map[string]string{"server": w.listener, "raw": string(data)}, nil)
			cancel()
			if err != nil {
				_ = mobileHTTPRespond(w.listener, event.ID, mobileHTTPReply{Status: 500, Body: "Service failed"})
				return
			}
			w.stdout.Reset()
			w.stderr.Reset()
		}
	}
}
