package plugin

import (
  "context"
  "crypto/sha256"
  "encoding/json"
  "errors"
  "fmt"
  "os"
  "path/filepath"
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
      if strings.HasSuffix(base, "."+kind) && len(base) > len(kind)+1 { return kind }
    }
  }
  return ""
}

func mobileFile(file string) bool {
  if !filepath.IsAbs(file) { return false }
  if MobileKind(file) != "" {
    folder := filepath.Dir(file)
    return len(filepath.Base(folder)) == 64 && filepath.Dir(folder) == filepath.Join(settings.Dir(), "ios-plugins")
  }
  _, ok := mobileProviderEntry(file)
  return ok
}

func PrepareMobile(name, source string) (string, error) {
  loader := api.LoaderJS
  if strings.HasSuffix(strings.ToLower(name), "ts") { loader = api.LoaderTS }
  out := api.Transform(source, api.TransformOptions{
    Loader:loader, Sourcefile:name, Format:api.FormatCommonJS, Target:api.ES2020,
    Platform:api.PlatformNeutral, LegalComments:api.LegalCommentsInline,
  })
  if len(out.Errors) != 0 || len(out.Code) == 0 || len(out.Code) > mobileLimit*2 {
    return "", errors.New("脚本格式无效或转换结果过大")
  }
  code := string(out.Code)
  ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
  defer cancel()
  vm, err := mobileLoad(ctx, code, "")
  if err != nil { return "", err }
  if MobileKind(name) == "hooks" {
    var names []string
    if err := vm.call(ctx, "describe", nil, &names); err != nil { return "", err }
    for _, hook := range names {
      if hook == "onRequest" || hook == "onSignIn" { return code, nil }
    }
    return "", errors.New("Bun 请求钩子需导出 onRequest 或 onSignIn")
  }
  var tools []Tool
  if err := vm.call(ctx, "list", mobilePayload{Options:map[string]any{}}, &tools); err != nil { return "", err }
  if len(tools) == 0 || len(tools) > 128 { return "", errors.New("未找到可用的 OpenCode 工具。桌面服务商插件请使用远程实例") }
  return code, nil
}

type mobilePayload struct {
  Options map[string]any `json:"options"`
  Info *GatewayContext `json:"info,omitempty"`
  Body json.RawMessage `json:"body,omitempty"`
  Name string `json:"name,omitempty"`
  Args json.RawMessage `json:"args,omitempty"`
  Agent string `json:"agent,omitempty"`
  Event *SignInEvent `json:"event,omitempty"`
}

type mobileVM struct {
  rt *moejs.Runtime
  loop *eventloop.Loop
  entry moejs.Hook
  ctx context.Context
  file string
  validationOnly bool
  validationFiles map[string]string
  providerIDs map[string]struct{}
  outcome string
  count uint64
}

var mobileStart = time.Now()
var mobileStorage sync.Mutex
var errMobile = errors.New("本机脚本执行失败，请检查插件接口、参数及支持的依赖")

func (vm *mobileVM) io(realm *moejs.Realm, _ moejs.Value, args []moejs.Value) (moejs.Value, error) {
  stringAt := func(index int) string {
    arg := moejs.Arg(args, index)
    if !arg.IsString() { return "" }
    s, err := realm.ToString(arg)
    if err != nil { return "" }
    return s.GoString()
  }
  op := stringAt(0)
  if op == "cancelled" { return moejs.Bool(vm.ctx.Err() != nil), nil }
  if vm.ctx.Err() != nil { return moejs.Undefined(), vm.ctx.Err() }
  switch op {
  case "time": return moejs.Int(time.Since(mobileStart).Nanoseconds()), nil
  case "uuid": return moejs.String(uuid.NewString()), nil
  case "uuid7":
    id, err := uuid.NewV7()
    if err != nil { return moejs.Undefined(), errMobile }
    return moejs.String(id.String()), nil
  case "report":
    switch code := stringAt(1); code {
    case "ready", "empty", "unbound", "unauthorized", "unavailable", "invalid", "skipped":
      vm.outcome, vm.count = code, 0
      n, err := realm.ToNumber(moejs.Arg(args, 2))
      if err == nil && n >= 0 && n <= 32768 && n == float64(uint64(n)) { vm.count = uint64(n) }
    }
    return moejs.Undefined(), nil
  case "authSet":
    provider, account, raw := stringAt(1), stringAt(2), stringAt(3)
    var auth map[string]any
    if provider == "" || account == "" || raw == "" || json.Unmarshal([]byte(raw), &auth) != nil { return moejs.Undefined(), errMobile }
    if _, ok := vm.providerIDs[provider]; !ok { return moejs.Undefined(), errors.New("插件只能保存自己声明的 Provider 认证") }
    if err := mobileProviderWriteAuth(provider, account, auth); err != nil { return moejs.Undefined(), err }
    return moejs.Bool(true), nil
  case "fetch":
    if vm.validationOnly { return moejs.Undefined(), errMobile }
    if _, bundled := mobileProviderEntry(vm.file); !bundled { return moejs.Undefined(), errMobile }
    var request mobileFetchInput
    target, raw := stringAt(1), stringAt(2)
    if target == "" || json.Unmarshal([]byte(raw), &request) != nil { return moejs.Undefined(), errMobile }
    if request.Proxy == "" { request.Proxy = stringAt(3) }
    response, err := mobileProviderFetchRequest(vm.ctx, target, request)
    if err != nil { return moejs.Undefined(), err }
    value, err := vm.rt.FromGo(response)
    if err != nil { return moejs.Undefined(), errMobile }
    return value, nil
  case "read", "exists", "write":
    name := strings.TrimPrefix(stringAt(1), "./")
    if name == "" || len(name) > 128 || strings.ContainsAny(name, "/\\:\x00") || strings.HasPrefix(name, ".") { return moejs.Undefined(), errMobile }
    if vm.validationOnly {
      value, found := vm.validationFiles[name]
      switch op {
      case "exists": return moejs.Bool(found), nil
      case "read":
        if !found { return moejs.Undefined(), errMobile }
        return moejs.String(value), nil
      case "write":
        data := stringAt(2)
        if len(data) > mobileLimit || !moejs.Arg(args, 2).IsString() || !found && len(vm.validationFiles) >= 32 { return moejs.Undefined(), errMobile }
        vm.validationFiles[name] = data
        return moejs.Int(int64(len(data))), nil
      }
    }
    if !mobileFile(vm.file) { return moejs.Undefined(), errMobile }
    mobileStorage.Lock()
    defer mobileStorage.Unlock()
    folder := filepath.Dir(vm.file)
    dataKey := filepath.Base(vm.file)
    if _, bundled := mobileProviderEntry(vm.file); bundled {
      dataKey = filepath.Base(folder)
      folder = filepath.Join(settings.Dir(), "ios-plugins")
    }
    dir := filepath.Join(folder, fmt.Sprintf("data-%x", sha256.Sum256([]byte(dataKey))))
    if err := os.Mkdir(dir, 0700); err != nil && !os.IsExist(err) { return moejs.Undefined(), errMobile }
    if info, err := os.Lstat(dir); err != nil || !info.IsDir() { return moejs.Undefined(), errMobile }
    path := filepath.Join(dir, name)
    info, err := os.Lstat(path)
    if err != nil && !os.IsNotExist(err) || err == nil && (!info.Mode().IsRegular() || info.Size() > mobileLimit) { return moejs.Undefined(), errMobile }
    if op == "exists" { return moejs.Bool(err == nil), nil }
    if op == "read" {
      data, err := os.ReadFile(path)
      if err != nil { return moejs.Undefined(), errMobile }
      return moejs.String(string(data)), nil
    }
    data := stringAt(2)
    if len(data) > mobileLimit || !moejs.Arg(args, 2).IsString() { return moejs.Undefined(), errMobile }
    entries, err := os.ReadDir(dir)
    if err != nil || info == nil && len(entries) >= 32 { return moejs.Undefined(), errMobile }
    return moejs.Int(int64(len(data))), os.WriteFile(path, []byte(data), 0600)
  }
  return moejs.Undefined(), errMobile
}

func mobileLoad(ctx context.Context, source, file string) (*mobileVM, error) {
  if ctx.Err() != nil { return nil, ctx.Err() }
  mod, err := moejs.Compile("plugin.js", strings.Replace(mobileWrapper, "__IOS_BUNDLE__", source, 1))
  if err != nil { return nil, errors.New("iPhone 无法解析此插件，请导入独立的 JS 或 TS 模块") }
  entry, err := mod.Hook("mobile")
  if err != nil { return nil, errMobile }
  rt := moejs.NewRuntime(moejs.Options{MemoryLimit:32 << 20, DisableDynamicCode:true})
  loop, err := eventloop.New(rt, eventloop.Options{})
  if err != nil { return nil, errMobile }
  vm := &mobileVM{rt:rt, loop:loop, entry:entry, file:file, ctx:ctx, validationOnly:file == "", validationFiles:make(map[string]string), outcome:"skipped"}
  if err := rt.SetGlobal("mobileIO", moejs.NativeFunc(vm.io)); err != nil { return nil, errMobile }
  stop := vm.arm(ctx)
  defer stop()
  if err := loop.Run(func(runtime *moejs.Runtime) error { return runtime.Load(mod) }); err != nil {
    if ctx.Err() != nil { return nil, ctx.Err() }
    return nil, errors.New("本机初始化失败，仅支持 bun、node:crypto 和 @opencode-ai/plugin 的部分接口")
  }
  return vm, ctx.Err()
}

func (vm *mobileVM) arm(ctx context.Context) func() {
  vm.ctx = ctx
  done := make(chan struct{})
  stop := context.AfterFunc(ctx, func() { vm.loop.Interrupt(context.Canceled); close(done) })
  return func() {
    if !stop() { <-done }
    vm.rt.ClearInterrupt()
  }
}

func (vm *mobileVM) call(ctx context.Context, op string, input, output any) error {
  if ctx.Err() != nil { return ctx.Err() }
  stop := vm.arm(ctx)
  defer stop()
  data, err := json.Marshal(input)
  if err != nil || len(data) > 8<<20 { return errMobile }
  payload, err := vm.rt.ParseJSON(data)
  if err != nil { return errMobile }
  var value moejs.Value
  err = vm.loop.Run(func(runtime *moejs.Runtime) error {
    var callErr error
    value, callErr = runtime.Call(vm.entry, moejs.String(op), payload)
    return callErr
  })
  if ctx.Err() != nil { return ctx.Err() }
  if err != nil { return errMobile }
  if state, result, ok := moejs.PromiseResult(value); ok {
    if state != moejs.PromiseFulfilled { return errMobile }
    value = result
  }
  if output == nil { return nil }
  raw, err := vm.rt.AppendJSON(nil, value)
  if err != nil || len(raw) > 8<<20 || json.Unmarshal(raw, output) != nil { return errMobile }
  return ctx.Err()
}

func mobileOpen(ctx context.Context, file string) (*mobileVM, error) {
  if entry, ok := mobileProviderEntry(file); ok { file = entry }
  if !mobileFile(file) { return nil, errMobile }
  info, err := os.Lstat(file)
  limit := int64(2*mobileLimit)
  if _, ok := mobileProviderEntry(file); ok { limit = mobileProviderPackageLimit }
  if err != nil || !info.Mode().IsRegular() || info.Size() > limit { return nil, errMobile }
  data, err := os.ReadFile(file)
  if err != nil { return nil, errMobile }
  if strings.EqualFold(filepath.Ext(file), ".mjs") {
    out := api.Transform(string(data), api.TransformOptions{Loader:api.LoaderJS, Sourcefile:file, Format:api.FormatCommonJS, Target:api.ES2020, Platform:api.PlatformNeutral})
    if len(out.Errors) != 0 || len(out.Code) == 0 || len(out.Code) > mobileProviderPackageLimit { return nil, errMobile }
    data = out.Code
  }
  return mobileLoad(ctx, string(data), file)
}

func mobileTools(ctx context.Context, e Entry, name string, args json.RawMessage, agent string, result any) error {
  ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
  defer cancel()
  vm, err := mobileOpen(ctx, e.Spec)
  if err != nil { return err }
  if e.Options == nil { e.Options = map[string]any{} }
  payload := mobilePayload{Options:e.Options, Name:name, Args:args, Agent:agent}
  if name == "" { return vm.call(ctx, "list", payload, result) }
  return vm.call(ctx, "tool", payload, result)
}

func mobilePlugins(ctx context.Context) ([]Loaded, error) {
  var list []Loaded
  for _, e := range Load().Plugins {
    if ctx.Err() != nil { return nil, ctx.Err() }
    if e.Off || MobileKind(e.Spec) == "hooks" { continue }
    if _, ok := mobileProviderEntry(e.Spec); ok {
      list = append(list, mobileProviderLoaded(ctx, e))
      continue
    }
    if !mobileFile(e.Spec) { continue }
    item := Loaded{Spec:e.Spec}
    if err := mobileTools(ctx, e, "", nil, "", &item.Tools); err != nil { item.Error = err.Error() }
    list = append(list, item)
  }
  if ctx.Err() != nil { return nil, ctx.Err() }
  noteTools(list)
  return list, nil
}

func mobileRunTool(ctx context.Context, spec, name string, args json.RawMessage, agent string) (ToolAnswer, error) {
  for _, e := range Load().Plugins {
    if e.Spec != spec || e.Off || name == "" || MobileKind(e.Spec) == "hooks" { continue }
    if len(args) == 0 || string(args) == "null" { args = json.RawMessage(`{}`) }
    var out ToolAnswer
    if _, bundled := mobileProviderEntry(e.Spec); bundled {
      h, err := mobileProviderRuntimeFor(ctx, e)
      if err != nil { return ToolAnswer{}, err }
      if e.Options == nil { e.Options = map[string]any{} }
      payload := map[string]any{"options":e.Options, "name":name, "args":args, "agent":agent}
      if err := h.call(ctx, "tool", payload, &out); err != nil { return ToolAnswer{}, err }
    } else if err := mobileTools(ctx, e, name, args, agent, &out); err != nil { return ToolAnswer{}, err }
    return out, nil
  }
  return ToolAnswer{}, errors.New("此工具未启用")
}
