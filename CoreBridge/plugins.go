package main

/*
#include <stddef.h>
#include <stdlib.h>
static size_t magpie_bounded_strlen(const char *s, size_t max) {
  size_t n = 0;
  if (s == NULL) return 0;
  while (n < max && s[n] != '\0') n++;
  return n;
}
*/
import "C"

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/MoeForge/moejs"
	"github.com/yetone/magpie/internal/jsmod"
	"github.com/yetone/magpie/internal/middleware"
	"github.com/yetone/magpie/internal/plugin"
	"github.com/yetone/magpie/internal/pluginrt"
	"github.com/yetone/magpie/internal/settings"
)

const iosPluginMaxBytes = 1 << 20
const iosPluginMaxNameBytes = 255
const iosPluginValidationLimit = 3 * time.Second

var errIOSPluginUnsupported = errors.New("仅支持 *.middleware.js、*.middleware.mjs、*.gateway.js 或 *.gateway.mjs 本机中间件")

type iosPluginImport struct {
	URL     string `json:"url,omitempty"`
	Name    string `json:"name,omitempty"`
	Spec    string `json:"spec,omitempty"`
	Enabled bool   `json:"enabled"`
	Error   string `json:"error,omitempty"`
}

func iosPluginName(name string) error {
	if name == "" || len(name) > iosPluginMaxNameBytes || !utf8.ValidString(name) || strings.IndexByte(name, 0) >= 0 || strings.ContainsAny(name, "/\\:") || filepath.Base(name) != name || name == "." || name == ".." {
		return errIOSPluginUnsupported
	}
	lower := strings.ToLower(name)
	for _, suffix := range []string{".middleware.js", ".middleware.mjs", ".gateway.js", ".gateway.mjs"} {
		if strings.HasSuffix(lower, suffix) && len(name) > len(suffix) {
			return nil
		}
	}
	return errIOSPluginUnsupported
}

func iosModuleHasHook(mod *moejs.Module, rt *moejs.Runtime, path ...string) bool {
	for _, prefix := range [][]string{nil, {"default"}} {
		full := append(append([]string{}, prefix...), path...)
		hook, err := mod.Hook(full[0], full[1:]...)
		if err != nil {
			continue
		}
		if ok, _ := rt.Has(hook); ok {
			return true
		}
	}
	return false
}

func iosModuleValue(rt *moejs.Runtime, name string) (moejs.Value, bool, error) {
	value, ok := rt.Export(name)
	if ok && !value.IsUndefined() {
		return value, true, nil
	}
	root, ok := rt.Export("default")
	if !ok || !root.IsObject() {
		return moejs.Value{}, false, nil
	}
	value, err := rt.Get(root, name)
	if err != nil {
		return moejs.Value{}, false, err
	}
	return value, !value.IsUndefined(), nil
}

func iosPluginStrategyName(name string) bool {
	if name == "" {
		return false
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		allowed := c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c >= '0' && c <= '9'
		if i > 0 {
			allowed = allowed || c == '.' || c == '_' || c == '-'
		}
		if !allowed {
			return false
		}
	}
	return true
}

func iosModuleHasStrategy(mod *moejs.Module, rt *moejs.Runtime) (bool, error) {
	value, ok, err := iosModuleValue(rt, "strategies")
	if err != nil || !ok {
		return false, err
	}
	if !value.IsObject() {
		return false, errors.New("strategies 导出必须是对象")
	}
	raw, err := rt.ToGo(value)
	if err != nil {
		return false, err
	}
	names, ok := raw.(map[string]any)
	if !ok {
		return false, errors.New("strategies 导出必须是对象")
	}
	if len(names) == 0 {
		return false, nil
	}
	for name := range names {
		if !iosPluginStrategyName(name) {
			return false, fmt.Errorf("策略名称 %q 不受本机支持", name)
		}
		if !iosModuleHasHook(mod, rt, "strategies", name) && !iosModuleHasHook(mod, rt, "strategies", name, "order") {
			return false, fmt.Errorf("策略 %q 必须是函数或含 order 函数的对象", name)
		}
	}
	return true, nil
}

func validateIOSMiddleware(file string) (err error) {
	deadline := time.Now().Add(iosPluginValidationLimit)
	mod, err := jsmod.Compile(file, file, "本机中间件")
	if err != nil {
		return fmt.Errorf("中间件代码无效或导入不受支持：%w", err)
	}
	remaining := time.Until(deadline)
	if remaining <= 0 {
		return errors.New("本机插件验证超时")
	}
	rt := moejs.NewRuntime(moejs.Options{MemoryLimit: 16 << 20, MaxDynamicSource: iosPluginMaxBytes, DisableDynamicCode: true})
	timedOut := make(chan struct{})
	timer := time.AfterFunc(remaining, func() {
		rt.Interrupt(errors.New("本机插件验证超时"))
		close(timedOut)
	})
	defer func() {
		if !timer.Stop() {
			<-timedOut
			rt.ClearInterrupt()
			err = errors.New("本机插件验证超时")
		}
	}()
	if err = rt.Load(mod); err != nil {
		return fmt.Errorf("中间件初始化失败：%w", err)
	}
	supported := false
	for _, name := range []string{"onRequest", "onAccount", "onProvider", "onEvent", "onResponse", "onUsage"} {
		if iosModuleHasHook(mod, rt, name) {
			supported = true
			break
		}
	}
	strategy, strategyErr := iosModuleHasStrategy(mod, rt)
	if strategyErr != nil {
		return fmt.Errorf("无法读取策略导出：%w", strategyErr)
	}
	if !supported && !strategy {
		return errors.New("插件没有导出本机支持的中间件钩子、strategies 或 onUsage")
	}
	return nil
}

func writeIOSPlugin(name, source string) (string, error) {
	if err := iosPluginName(name); err != nil {
		return "", err
	}
	if len(source) == 0 || len(source) > iosPluginMaxBytes || !utf8.ValidString(source) || strings.IndexByte(source, 0) >= 0 {
		return "", errors.New("插件源码必须是 1 MiB 以内的有效 UTF-8 文本，且不能含 NUL")
	}
	root := settings.Dir()
	if root == "" || !filepath.IsAbs(root) {
		return "", errors.New("无法确定本机插件存储目录")
	}
	pluginRoot := filepath.Join(root, "ios-plugins")
	if err := os.MkdirAll(pluginRoot, 0700); err != nil {
		return "", fmt.Errorf("无法创建本机插件目录：%w", err)
	}
	info, err := os.Lstat(pluginRoot)
	if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return "", errors.New("本机插件目录无效")
	}
	staging, err := os.MkdirTemp(pluginRoot, ".validation-")
	if err != nil {
		return "", fmt.Errorf("无法创建本机插件验证目录：%w", err)
	}
	defer os.RemoveAll(staging)
	validationFile := filepath.Join(staging, name)
	if err := os.WriteFile(validationFile, []byte(source), 0600); err != nil {
		return "", fmt.Errorf("无法准备本机插件验证文件：%w", err)
	}
	if err := validateIOSMiddleware(validationFile); err != nil {
		return "", err
	}
	hash := sha256.Sum256([]byte(source))
	directory := filepath.Join(pluginRoot, hex.EncodeToString(hash[:]))
	if err := os.Mkdir(directory, 0700); err != nil && !errors.Is(err, os.ErrExist) {
		return "", fmt.Errorf("无法创建本机插件版本目录：%w", err)
	}
	info, err = os.Lstat(directory)
	if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return "", errors.New("本机插件版本目录无效")
	}
	target := filepath.Join(directory, name)
	info, err = os.Lstat(target)
	switch {
	case err == nil:
		if !info.Mode().IsRegular() || info.Mode()&os.ModeSymlink != 0 {
			return "", errors.New("同名本机插件文件不是普通文件")
		}
		existing, readErr := os.ReadFile(target)
		if readErr != nil {
			return "", fmt.Errorf("无法读取已有本机插件：%w", readErr)
		}
		if string(existing) != source {
			return "", errors.New("相同版本目录中已存在不同内容，未覆盖原文件")
		}
	case errors.Is(err, os.ErrNotExist):
		file, openErr := os.OpenFile(target, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
		if openErr != nil {
			return "", fmt.Errorf("无法安全创建本机插件文件：%w", openErr)
		}
		_, writeErr := file.WriteString(source)
		closeErr := file.Close()
		if writeErr != nil {
			_ = os.Remove(target)
			return "", fmt.Errorf("无法写入本机插件文件：%w", writeErr)
		}
		if closeErr != nil {
			_ = os.Remove(target)
			return "", fmt.Errorf("无法保存本机插件文件：%w", closeErr)
		}
	default:
		return "", fmt.Errorf("无法检查本机插件文件：%w", err)
	}
	absolute, err := filepath.Abs(target)
	if err != nil {
		return "", fmt.Errorf("无法确定本机插件路径：%w", err)
	}
	return absolute, nil
}

func importIOSPlugin(name, source string) (iosPluginImport, error) {
	target, err := writeIOSPlugin(name, source)
	if err != nil {
		return iosPluginImport{}, err
	}
	if plugin.IsPi(target) || !plugin.InMagpieOnly(target) {
		return iosPluginImport{}, errors.New("此插件需要外部运行时，不能在本机执行")
	}
	alreadyListed := false
	for _, current := range plugin.Load().Plugins {
		if current.Spec == target {
			alreadyListed = true
			break
		}
	}
	entry, err := plugin.AddExact(context.Background(), target)
	if err != nil {
		return iosPluginImport{}, fmt.Errorf("无法登记本机插件：%w", err)
	}
	middleware.Reload()
	if _, err := pluginrt.Refresh(); err != nil {
		if !alreadyListed {
			_ = plugin.Remove(context.Background(), entry.Spec)
			middleware.Reload()
		}
		return iosPluginImport{}, fmt.Errorf("无法刷新本机插件运行时：%w", err)
	}
	return iosPluginImport{URL: "/?view=plugins", Name: name, Spec: entry.Spec, Enabled: !entry.Off}, nil
}

func boundedIOSCString(value *C.char, maximum int, label string) (string, error) {
	if value == nil {
		return "", fmt.Errorf("%s不能为空", label)
	}
	length := C.magpie_bounded_strlen(value, C.size_t(maximum+1))
	if uint64(length) > uint64(maximum) {
		return "", fmt.Errorf("%s过长", label)
	}
	text := C.GoStringN(value, C.int(length))
	if !utf8.ValidString(text) {
		return "", fmt.Errorf("%s不是有效 UTF-8", label)
	}
	return text, nil
}

//export MagpieImportPlugin
func MagpieImportPlugin(name *C.char, source *C.char) (result *C.char) {
	runtimeLock.Lock()
	defer runtimeLock.Unlock()
	defer func() {
		if recover() != nil {
			result = C.CString(`{"error":"本机插件导入失败"}`)
		}
	}()
	if runtimeWeb == nil || runtimeRoot == "" {
		return C.CString(`{"error":"请先启动本机 Magpie 服务"}`)
	}
	pluginName, err := boundedIOSCString(name, iosPluginMaxNameBytes, "插件文件名")
	if err != nil {
		data, _ := json.Marshal(iosPluginImport{Error: err.Error()})
		return C.CString(string(data))
	}
	pluginSource, err := boundedIOSCString(source, iosPluginMaxBytes, "插件源码")
	var imported iosPluginImport
	if err == nil {
		imported, err = importIOSPlugin(pluginName, pluginSource)
	}
	if err != nil {
		imported = iosPluginImport{Error: err.Error()}
	}
	data, marshalErr := json.Marshal(imported)
	if marshalErr != nil {
		return C.CString(`{"error":"无法编码本机插件结果"}`)
	}
	return C.CString(string(data))
}
