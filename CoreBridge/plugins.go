package main

/*
#include <stddef.h>
void MagpieNotifyGatewayWork(void);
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
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
	"unicode/utf8"
	"unsafe"

	"github.com/evanw/esbuild/pkg/api"
	"github.com/yetone/magpie/internal/gateway"
	"github.com/yetone/magpie/internal/middleware"
	"github.com/yetone/magpie/internal/plugin"
	"github.com/yetone/magpie/internal/pluginrt"
	"github.com/yetone/magpie/internal/settings"
	"golang.org/x/text/unicode/norm"
)

func init() {
	gateway.IOSWorkChanged = func() { C.MagpieNotifyGatewayWork() }
}

const iosPluginMaxBytes = 1 << 20
const iosPluginMaxNameBytes = 128

var errIOSPluginUnsupported = errors.New("本机仅支持可打包的 JavaScript Provider、OpenCode 工具和中间件插件")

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
	if strings.IndexFunc(name, func(r rune) bool { return r < 32 || r == 127 }) >= 0 {
		return errIOSPluginUnsupported
	}
	lower := strings.ToLower(name)
	if plugin.MobileKind(name) != "" {
		if strings.TrimSpace(name[:len(name)-len(filepath.Ext(name))-len(plugin.MobileKind(name))-1]) != "" {
			return nil
		}
		return errIOSPluginUnsupported
	}
	for _, suffix := range []string{".middleware.js", ".middleware.mjs", ".gateway.js", ".gateway.mjs"} {
		if strings.HasSuffix(lower, suffix) && strings.TrimSpace(name[:len(name)-len(suffix)]) != "" {
			return nil
		}
	}
	return errIOSPluginUnsupported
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
	if plugin.MobileKind(name) != "" {
		prepared, prepareErr := plugin.PrepareMobile(name, source)
		if prepareErr != nil {
			return "", fmt.Errorf("本机 Bun 兼容检查失败：%w", prepareErr)
		}
		source = prepared
	} else {
		if err := os.WriteFile(validationFile, []byte(source), 0600); err != nil {
			return "", fmt.Errorf("无法准备本机插件验证文件：%w", err)
		}
		if err := middleware.ValidateMobile(validationFile); err != nil {
			return "", err
		}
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

const iosPluginBundleMaxBytes = 20 << 20
const iosPluginBundleMaxFiles = 256
const iosPluginBundleMaxExpandedBytes = 30 << 20
const iosPluginBundleManifestMaxBytes = 1 << 20
const iosPluginBundleOutputMaxBytes = 12 << 20
const iosPluginBundleEntry = "bundle.js"
const iosPluginBundleOriginalManifest = "package.source.json"

type iosPluginBundle struct {
	market       bool
	files        map[string][]byte
	directories  []string
	manifest     map[string]json.RawMessage
	manifestData []byte
	entry        string
	name         string
}

func safeIOSArchivePath(name string, directory bool) (string, error) {
	if name == "" || !utf8.ValidString(name) || strings.IndexByte(name, 0) >= 0 || strings.ContainsAny(name, "\\:") || strings.HasPrefix(name, "/") || strings.IndexFunc(name, func(r rune) bool { return r < 32 || r == 127 }) >= 0 {
		return "", errors.New("ZIP 包含无效或不安全的路径")
	}
	if directory != strings.HasSuffix(name, "/") {
		return "", errors.New("ZIP 条目类型与路径不一致")
	}
	clean := strings.TrimSuffix(name, "/")
	if clean == "" || path.Clean(clean) != clean || path.IsAbs(clean) {
		return "", errors.New("ZIP 包含路径穿越条目")
	}
	for _, part := range strings.Split(clean, "/") {
		if part == "" || part == "." || part == ".." {
			return "", errors.New("ZIP 包含路径穿越条目")
		}
	}
	return clean, nil
}

func consumeUniqueJSONValue(decoder *json.Decoder) error {
	token, err := decoder.Token()
	if err != nil {
		return err
	}
	delimiter, ok := token.(json.Delim)
	if !ok {
		return nil
	}
	switch delimiter {
	case '{':
		seen := make(map[string]struct{})
		for decoder.More() {
			keyToken, tokenErr := decoder.Token()
			if tokenErr != nil {
				return tokenErr
			}
			key, keyOK := keyToken.(string)
			if !keyOK {
				return errors.New("JSON 对象键无效")
			}
			if _, exists := seen[key]; exists {
				return errors.New("package.json 含有重复字段")
			}
			seen[key] = struct{}{}
			if err := consumeUniqueJSONValue(decoder); err != nil {
				return err
			}
		}
		closing, closeErr := decoder.Token()
		if closeErr != nil || closing != json.Delim('}') {
			return errors.New("JSON 对象未闭合")
		}
	case '[':
		for decoder.More() {
			if err := consumeUniqueJSONValue(decoder); err != nil {
				return err
			}
		}
		closing, closeErr := decoder.Token()
		if closeErr != nil || closing != json.Delim(']') {
			return errors.New("JSON 数组未闭合")
		}
	default:
		return errors.New("JSON 结构无效")
	}
	return nil
}

func decodeIOSPackageManifest(data []byte) (map[string]json.RawMessage, error) {
	if len(data) == 0 || len(data) > iosPluginBundleManifestMaxBytes || !utf8.Valid(data) || bytes.IndexByte(data, 0) >= 0 {
		return nil, errors.New("package.json 必须是有效 UTF-8 文本，且不能含 NUL")
	}
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.UseNumber()
	if err := consumeUniqueJSONValue(decoder); err != nil {
		return nil, errors.New("package.json 不是有效 JSON")
	}
	if _, err := decoder.Token(); !errors.Is(err, io.EOF) {
		return nil, errors.New("package.json 含有多余 JSON 数据")
	}
	var manifest map[string]json.RawMessage
	if err := json.Unmarshal(data, &manifest); err != nil || manifest == nil {
		return nil, errors.New("package.json 必须是 JSON 对象")
	}
	return manifest, nil
}

func iosPackageString(raw json.RawMessage) string {
	var value string
	if len(raw) == 0 || json.Unmarshal(raw, &value) != nil {
		return ""
	}
	return strings.TrimSpace(value)
}

func iosPackageExportTarget(raw json.RawMessage) string {
	if value := iosPackageString(raw); value != "" {
		return value
	}
	var conditions map[string]json.RawMessage
	if json.Unmarshal(raw, &conditions) != nil || conditions == nil {
		return ""
	}
	if imported, exists := conditions["import"]; exists && !bytes.Equal(bytes.TrimSpace(imported), []byte("null")) {
		return iosPackageString(imported)
	}
	return iosPackageString(conditions["default"])
}

func iosPackageEntryPath(value string) (string, error) {
	value = strings.TrimSpace(value)
	if value == "" || strings.ContainsAny(value, "\\:") || strings.IndexByte(value, 0) >= 0 || strings.HasPrefix(value, "/") {
		return "", errors.New("OpenCode 插件入口路径无效")
	}
	clean := path.Clean(value)
	if clean == "." || clean == ".." || strings.HasPrefix(clean, "../") {
		return "", errors.New("OpenCode 插件入口越过了包目录")
	}
	switch strings.ToLower(path.Ext(clean)) {
	case ".js", ".mjs", ".cjs", ".jsx", ".ts", ".tsx", ".mts", ".cts":
		return clean, nil
	default:
		return "", errors.New("OpenCode 插件入口必须是 JS 或 TS 文件")
	}
}

func resolveIOSPackageEntry(manifest map[string]json.RawMessage, files map[string][]byte) (string, error) {
	if entry, page := plugin.IOSPageEntry(manifest); page {
		return entry, nil
	}
	var exports map[string]json.RawMessage
	var exportString string
	if raw, exists := manifest["exports"]; exists {
		_ = json.Unmarshal(raw, &exports)
		_ = json.Unmarshal(raw, &exportString)
	}
	resolve := func(value string) (string, error) {
		entry, err := iosPackageEntryPath(value)
		if err != nil {
			return "", err
		}
		if _, exists := files[entry]; !exists {
			return "", errors.New("package.json 指向的 OpenCode 插件入口不存在")
		}
		return entry, nil
	}
	if raw, exists := exports["./server"]; exists {
		if target := iosPackageExportTarget(raw); target != "" {
			return resolve(target)
		}
	}
	if target := iosPackageString(manifest["main"]); target != "" {
		return resolve(target)
	}
	if raw, exists := exports["."]; exists {
		if target := iosPackageExportTarget(raw); target != "" {
			return resolve(target)
		}
	}
	if target := strings.TrimSpace(exportString); target != "" {
		return resolve(target)
	}
	var metadata struct {
		Middleware string `json:"middleware"`
		Gateway    string `json:"gateway"`
	}
	if raw := manifest["magpie"]; len(raw) != 0 {
		_ = json.Unmarshal(raw, &metadata)
	}
	target := strings.TrimSpace(metadata.Middleware)
	if target == "" {
		target = strings.TrimSpace(metadata.Gateway)
	}
	if target != "" {
		return resolve(target)
	}
	for _, entry := range []string{"index.ts", "index.tsx", "index.js", "index.mjs", "index.cjs"} {
		if _, exists := files[entry]; exists {
			return entry, nil
		}
	}
	return "", errors.New("ZIP 包必须在根目录包含 package.json 和 JS/TS 插件入口")
}

func validateIOSZIPEntryCount(archive []byte) error {
	if len(archive) < 22 {
		return errors.New("ZIP 文件头无效")
	}
	minimum := len(archive) - (22 + 65535)
	if minimum < 0 {
		minimum = 0
	}
	for offset := len(archive) - 22; offset >= minimum; offset-- {
		if !bytes.Equal(archive[offset:offset+4], []byte{'P', 'K', 5, 6}) {
			continue
		}
		commentLength := int(binary.LittleEndian.Uint16(archive[offset+20 : offset+22]))
		if offset+22+commentLength != len(archive) {
			continue
		}
		diskNumber := binary.LittleEndian.Uint16(archive[offset+4 : offset+6])
		centralDisk := binary.LittleEndian.Uint16(archive[offset+6 : offset+8])
		diskEntries := binary.LittleEndian.Uint16(archive[offset+8 : offset+10])
		totalEntries := binary.LittleEndian.Uint16(archive[offset+10 : offset+12])
		if diskNumber != 0 || centralDisk != 0 || diskEntries != totalEntries {
			return errors.New("ZIP 分卷格式不受支持")
		}
		if totalEntries == 0xffff {
			return errors.New("ZIP64 格式不受支持")
		}
		if totalEntries > iosPluginBundleMaxFiles {
			return errors.New("ZIP 文件数超过 256")
		}
		return nil
	}
	return errors.New("ZIP 中央目录无效")
}

func readIOSPluginBundle(archive []byte) (iosPluginBundle, error) {
	if len(archive) == 0 || len(archive) > iosPluginBundleMaxBytes {
		return iosPluginBundle{}, errors.New("ZIP 插件包不能超过 20 MiB")
	}
	if err := validateIOSZIPEntryCount(archive); err != nil {
		return iosPluginBundle{}, err
	}
	reader, err := zip.NewReader(bytes.NewReader(archive), int64(len(archive)))
	if err != nil || len(reader.File) == 0 || len(reader.File) > iosPluginBundleMaxFiles {
		return iosPluginBundle{}, errors.New("ZIP 插件包无效或文件数超过 256")
	}
	files := make(map[string][]byte, len(reader.File))
	directories := make([]string, 0, len(reader.File))
	declared := make(map[string]bool, len(reader.File))
	nodes := make(map[string]bool, len(reader.File)*2)
	folded := make(map[string]string, len(reader.File)*2)
	var expanded uint64
	for _, member := range reader.File {
		isDirectory := strings.HasSuffix(member.Name, "/")
		name, nameErr := safeIOSArchivePath(member.Name, isDirectory)
		if nameErr != nil {
			return iosPluginBundle{}, nameErr
		}
		key := norm.NFC.String(strings.ToLower(name))
		if previous, exists := folded[key]; exists && (previous != name || !isDirectory || declared[name]) {
			return iosPluginBundle{}, fmt.Errorf("ZIP 路径重复或在 iOS 文件系统中冲突：%s 与 %s", previous, name)
		}
		folded[key] = name
		if declared[name] {
			return iosPluginBundle{}, errors.New("ZIP 包含重复路径")
		}
		declared[name] = true
		for parent := path.Dir(name); parent != "."; parent = path.Dir(parent) {
			parentKey := norm.NFC.String(strings.ToLower(parent))
			if previous, exists := folded[parentKey]; exists && previous != parent {
				return iosPluginBundle{}, errors.New("ZIP 路径在 iOS 文件系统中存在大小写冲突")
			}
			folded[parentKey] = parent
			if isDirectoryAt, exists := nodes[parent]; exists && !isDirectoryAt {
				return iosPluginBundle{}, errors.New("ZIP 文件路径与目录路径冲突")
			}
			nodes[parent] = true
		}
		if isDirectory {
			if isDirectoryAt, exists := nodes[name]; exists && !isDirectoryAt {
				return iosPluginBundle{}, errors.New("ZIP 文件路径与目录路径冲突")
			}
			nodes[name] = true
		} else {
			if _, exists := nodes[name]; exists {
				return iosPluginBundle{}, errors.New("ZIP 文件路径与目录路径冲突")
			}
			nodes[name] = false
		}
		mode := member.Mode()
		unixType := (member.ExternalAttrs >> 16) & 0170000
		if unixType != 0 && unixType != 0100000 && unixType != 0040000 {
			return iosPluginBundle{}, errors.New("ZIP 包含链接或特殊文件")
		}
		if member.Flags&1 != 0 || (member.Method != zip.Store && member.Method != zip.Deflate) {
			return iosPluginBundle{}, errors.New("ZIP 使用了不支持的加密或压缩方式")
		}
		if isDirectory {
			if mode.Type() != 0 && !mode.IsDir() || unixType == 0100000 || member.UncompressedSize64 != 0 {
				return iosPluginBundle{}, errors.New("ZIP 目录条目无效")
			}
		} else if !mode.IsRegular() || unixType == 0040000 {
			return iosPluginBundle{}, errors.New("ZIP 包含非普通文件")
		}
		if member.UncompressedSize64 > uint64(iosPluginBundleMaxExpandedBytes)-expanded {
			return iosPluginBundle{}, errors.New("ZIP 展开后不能超过 30 MiB")
		}
		expanded += member.UncompressedSize64
		stream, openErr := member.Open()
		if openErr != nil {
			return iosPluginBundle{}, errors.New("无法读取 ZIP 插件包")
		}
		data, readErr := io.ReadAll(io.LimitReader(stream, int64(member.UncompressedSize64)+1))
		closeErr := stream.Close()
		if readErr != nil || closeErr != nil || uint64(len(data)) != member.UncompressedSize64 {
			return iosPluginBundle{}, errors.New("ZIP 条目大小或校验值无效")
		}
		if isDirectory {
			directories = append(directories, name)
			continue
		}
		extension := strings.ToLower(path.Ext(name))
		switch extension {
		case ".js", ".mjs", ".cjs", ".jsx", ".ts", ".tsx", ".mts", ".cts", ".json":
			if !utf8.Valid(data) || bytes.IndexByte(data, 0) >= 0 {
				return iosPluginBundle{}, fmt.Errorf("ZIP 源文件必须是有效 UTF-8 文本且不能含 NUL：%s", name)
			}
		}
		files[name] = data
	}
	if _, exists := files["package.json"]; !exists {
		root := ""
		stripped := make(map[string][]byte, len(files))
		for name, data := range files {
			if strings.HasPrefix(name, "__MACOSX/") || path.Base(name) == ".DS_Store" {
				continue
			}
			folder, relative, wrapped := strings.Cut(name, "/")
			if !wrapped || root != "" && root != folder {
				return iosPluginBundle{}, errors.New("请选择包含一个 package.json 的独立插件目录")
			}
			root = folder
			stripped[relative] = data
		}
		files = stripped
		inner := make([]string, 0, len(directories))
		for _, directory := range directories {
			if strings.HasPrefix(directory, root+"/") {
				inner = append(inner, strings.TrimPrefix(directory, root+"/"))
			}
		}
		directories = inner
	}
	manifestData, exists := files["package.json"]
	if !exists {
		return iosPluginBundle{}, errors.New("ZIP 根目录缺少 package.json")
	}
	manifest, err := decodeIOSPackageManifest(manifestData)
	if err != nil {
		return iosPluginBundle{}, err
	}
	for _, reserved := range []string{"magpie.generated.cjs", iosPluginBundleOriginalManifest} {
		reservedKey := norm.NFC.String(strings.ToLower(reserved))
		for name := range files {
			if norm.NFC.String(strings.ToLower(name)) == reservedKey {
				return iosPluginBundle{}, errors.New("ZIP 使用了保留的打包文件名")
			}
		}
	}
	entry, err := resolveIOSPackageEntry(manifest, files)
	if err != nil {
		return iosPluginBundle{}, err
	}
	name := "已导入插件包"
	if packageName := iosPackageString(manifest["name"]); packageName != "" {
		if len(packageName) > 128 || strings.IndexByte(packageName, 0) >= 0 || strings.IndexFunc(packageName, func(r rune) bool { return r < 32 || r == 127 }) >= 0 {
			return iosPluginBundle{}, errors.New("package.json 中的插件名称无效")
		}
		name = packageName
	}
	return iosPluginBundle{files: files, directories: directories, manifest: manifest, manifestData: manifestData, entry: entry, name: name}, nil
}

func writeIOSBundleFile(root, name string, data []byte) error {
	destination := filepath.Join(root, filepath.FromSlash(name))
	if err := os.MkdirAll(filepath.Dir(destination), 0700); err != nil {
		return err
	}
	file, err := os.OpenFile(destination, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	_, writeErr := file.Write(data)
	closeErr := file.Close()
	if writeErr != nil {
		_ = os.Remove(destination)
		return writeErr
	}
	if closeErr != nil {
		_ = os.Remove(destination)
		return closeErr
	}
	return nil
}

func buildIOSPluginBundle(staging string, bundle iosPluginBundle) error {
	for _, name := range bundle.directories {
		if err := os.MkdirAll(filepath.Join(staging, filepath.FromSlash(name)), 0700); err != nil {
			return fmt.Errorf("无法保留 ZIP 目录结构：%w", err)
		}
	}
	for name, data := range bundle.files {
		if err := writeIOSBundleFile(staging, name, data); err != nil {
			return fmt.Errorf("无法安全展开 ZIP 插件包：%w", err)
		}
	}
	if _, page := plugin.IOSPageEntry(bundle.manifest); page {
		return plugin.PrepareIOSPage(staging, bundle.manifest, bundle.files)
	}
	outputName := iosPluginBundleEntry
	for suffix := 0; ; suffix++ {
		collision := false
		for name := range bundle.files {
			if strings.EqualFold(strings.SplitN(name, "/", 2)[0], outputName) {
				collision = true
				break
			}
		}
		if !collision {
			break
		}
		if suffix == 0 {
			outputName = "magpie.generated.cjs"
		} else {
			outputName = fmt.Sprintf("magpie.generated-%d.cjs", suffix)
		}
	}
	if _, only := plugin.IOSMiddlewareEntry(bundle.manifest, bundle.files); only {
		return middleware.ValidateMobile(filepath.Join(staging, filepath.FromSlash(bundle.entry)))
	}
	stagingRoot, err := filepath.Abs(staging)
	if err != nil {
		return err
	}
	stagingRoot, err = filepath.EvalSymlinks(stagingRoot)
	if err != nil {
		return fmt.Errorf("无法规范化插件临时目录：%w", err)
	}
	localFiles := api.Plugin{Name: "ios-package-files", Setup: func(build api.PluginBuild) {
		build.OnLoad(api.OnLoadOptions{Filter: ".*", Namespace: "file"}, func(args api.OnLoadArgs) (api.OnLoadResult, error) {
			modulePath := args.Path
			if !filepath.IsAbs(modulePath) {
				modulePath = filepath.Join(stagingRoot, modulePath)
			}
			modulePath, err := filepath.Abs(modulePath)
			if err != nil {
				return api.OnLoadResult{}, errors.New("插件模块路径无效")
			}
			modulePath, err = filepath.EvalSymlinks(modulePath)
			if err != nil {
				return api.OnLoadResult{}, errors.New("插件模块路径无法规范化")
			}
			relative, err := filepath.Rel(stagingRoot, modulePath)
			if err != nil || relative == ".." || strings.HasPrefix(relative, ".."+string(filepath.Separator)) || filepath.IsAbs(relative) {
				return api.OnLoadResult{}, errors.New("插件解析路径越出包目录")
			}
			relative = filepath.ToSlash(filepath.Clean(relative))
			contents, ok := bundle.files[relative]
			if !ok {
				return api.OnLoadResult{}, errors.New("插件解析到归档外文件")
			}
			source := string(contents)
			loader := api.LoaderJS
			switch strings.ToLower(filepath.Ext(relative)) {
			case ".ts":
				loader = api.LoaderTS
			case ".tsx":
				loader = api.LoaderTSX
			case ".jsx":
				loader = api.LoaderJSX
			case ".json":
				loader = api.LoaderJSON
			case ".css":
				loader = api.LoaderCSS
			}
			source, err = plugin.IOSModuleSource(source, relative, loader)
			if err != nil {
				return api.OnLoadResult{}, err
			}
			return api.OnLoadResult{Contents: &source, Loader: loader, ResolveDir: filepath.Dir(modulePath)}, nil
		})
	}}
	result := api.Build(api.BuildOptions{
		AbsWorkingDir: staging,
		EntryPoints:   []string{filepath.FromSlash(bundle.entry)},
		Outfile:       filepath.Join(staging, outputName),
		TsconfigRaw:   "{}",
		MainFields:    []string{"module", "main"},
		Plugins:       []api.Plugin{localFiles},
		Bundle:        true,
		Write:         false,
		Format:        api.FormatCommonJS,
		Platform:      api.PlatformNeutral,
		Target:        api.ES2020,
		External:      plugin.IOSPluginModules(false),
	})
	if len(result.Errors) != 0 {
		return fmt.Errorf("无法打包插件依赖：%s", strings.TrimSpace(result.Errors[0].Text))
	}
	if len(result.OutputFiles) != 1 {
		return errors.New("无法打包插件依赖；请检查入口和 ZIP 内的依赖闭包")
	}
	output := result.OutputFiles[0].Contents
	if len(output) == 0 || len(output) > iosPluginBundleOutputMaxBytes || !utf8.Valid(output) || bytes.IndexByte(output, 0) >= 0 {
		return errors.New("插件打包结果无效或超过 iOS Provider host 的 12 MiB 限制")
	}
	if err := writeIOSBundleFile(staging, outputName, output); err != nil {
		return fmt.Errorf("无法保存插件打包入口：%w", err)
	}
	if err := writeIOSBundleFile(staging, iosPluginBundleOriginalManifest, bundle.manifestData); err != nil {
		return fmt.Errorf("无法保存原始 package.json：%w", err)
	}
	metadata := make(map[string]json.RawMessage, len(bundle.manifest)+1)
	for key, value := range bundle.manifest {
		if key != "main" && key != "exports" {
			metadata[key] = value
		}
	}
	main, err := json.Marshal(outputName)
	if err != nil {
		return err
	}
	metadata["main"] = main
	moduleType, err := json.Marshal("commonjs")
	if err != nil {
		return err
	}
	metadata["type"] = moduleType
	exports, err := json.Marshal(map[string]string{"./server": "./" + outputName, ".": "./" + outputName})
	if err != nil {
		return err
	}
	metadata["exports"] = exports
	generatedManifest, err := json.MarshalIndent(metadata, "", "  ")
	if err != nil {
		return errors.New("无法生成插件包元数据")
	}
	generatedManifest = append(generatedManifest, '\n')
	if len(generatedManifest) > iosPluginBundleManifestMaxBytes {
		return errors.New("生成的插件包元数据超过 1 MiB")
	}
	manifestPath := filepath.Join(staging, "package.json")
	info, err := os.Lstat(manifestPath)
	if err != nil || !info.Mode().IsRegular() || info.Mode()&os.ModeSymlink != 0 {
		return errors.New("展开后的 package.json 不是普通文件")
	}
	if err := os.WriteFile(manifestPath, generatedManifest, 0600); err != nil {
		return fmt.Errorf("无法保存插件包元数据：%w", err)
	}
	return nil
}

func iosPluginBundleFingerprint(root string) (string, error) {
	records := make([]string, 0, iosPluginBundleMaxFiles+3)
	err := filepath.WalkDir(root, func(name string, entry os.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		info, err := entry.Info()
		if err != nil {
			return err
		}
		if name == root && info.IsDir() {
			return nil
		}
		if info.IsDir() {
			relative, err := filepath.Rel(root, name)
			if err != nil {
				return err
			}
			records = append(records, "d:"+filepath.ToSlash(relative))
			return nil
		}
		if !info.Mode().IsRegular() || info.Mode()&os.ModeSymlink != 0 {
			return errors.New("内容地址目录包含非普通文件")
		}
		data, err := os.ReadFile(name)
		if err != nil {
			return err
		}
		digest := sha256.Sum256(data)
		relative, err := filepath.Rel(root, name)
		if err != nil {
			return err
		}
		records = append(records, "f:"+filepath.ToSlash(relative)+":"+hex.EncodeToString(digest[:]))
		return nil
	})
	if err != nil {
		return "", err
	}
	sort.Strings(records)
	digest := sha256.Sum256([]byte(strings.Join(records, "\x00")))
	return hex.EncodeToString(digest[:]), nil
}

func writeIOSPluginBundle(archive []byte) (string, string, error) {
	bundle, err := readIOSPluginBundle(archive)
	if err != nil {
		return "", "", err
	}
	archiveHash := sha256.New()
	_, _ = archiveHash.Write([]byte("magpie-ios-plugin-bundle\x00"))
	_, _ = archiveHash.Write(archive)
	return storeIOSPluginBundle(bundle, hex.EncodeToString(archiveHash.Sum(nil)))
}

func writeIOSMarketplacePluginBundle(source plugin.IOSPackageBundle) (string, error) {
	if source.Name == "" || source.Version == "" || source.Entry == "" || len(source.Files) == 0 {
		return "", errors.New("npm plugin bundle metadata is incomplete")
	}
	manifestName := iosPackageString(source.Manifest["name"])
	manifestVersion := iosPackageString(source.Manifest["version"])
	if manifestName != source.Name || manifestVersion != source.Version || string(source.Files["package.json"]) != string(source.ManifestData) {
		return "", errors.New("npm plugin bundle identity does not match its manifest")
	}
	if len(source.Files) > 2048 {
		return "", errors.New("npm plugin bundle contains too many files")
	}
	var expanded int64
	for name, data := range source.Files {
		safe, err := safeIOSArchivePath(name, false)
		if err != nil || safe != name {
			return "", errors.New("npm plugin bundle contains an unsafe path")
		}
		expanded += int64(len(data))
		if expanded > 30<<20 {
			return "", errors.New("npm plugin bundle exceeds 30 MiB expanded")
		}
	}
	bundle := iosPluginBundle{market: true, files: source.Files, manifest: source.Manifest, manifestData: source.ManifestData, entry: source.Entry, name: source.Name}
	returnRoot, _, err := storeIOSPluginBundle(bundle, plugin.IOSNPMBundleDigest(source))
	return returnRoot, err
}

func storeIOSPluginBundle(bundle iosPluginBundle, digest string) (string, string, error) {
	if len(digest) != 64 {
		return "", "", errors.New("plugin bundle digest is invalid")
	}
	for _, c := range digest {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return "", "", errors.New("plugin bundle digest is invalid")
		}
	}
	root := settings.Dir()
	if root == "" || !filepath.IsAbs(root) {
		return "", "", errors.New("无法确定本机插件存储目录")
	}
	pluginRoot := filepath.Join(root, "ios-plugins")
	if err := os.MkdirAll(pluginRoot, 0700); err != nil {
		return "", "", fmt.Errorf("无法创建本机插件目录：%w", err)
	}
	info, err := os.Lstat(pluginRoot)
	if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return "", "", errors.New("本机插件目录无效")
	}
	staging, err := os.MkdirTemp(pluginRoot, ".bundle-validation-")
	if err != nil {
		return "", "", fmt.Errorf("无法创建本机插件验证目录：%w", err)
	}
	defer os.RemoveAll(staging)
	var buildErr error
	if bundle.market {
		output := "magpie.generated.cjs"
		if _, only := plugin.IOSMiddlewareEntry(bundle.manifest, bundle.files); only {
			output = "magpie.generated.mjs"
		}
		buildErr = plugin.BuildIOSPluginBundle(staging, plugin.IOSPackageBundle{Name: bundle.name, Version: iosPackageString(bundle.manifest["version"]), Files: bundle.files, Entry: bundle.entry, Manifest: bundle.manifest, ManifestData: bundle.manifestData}, output)
	} else {
		buildErr = buildIOSPluginBundle(staging, bundle)
	}
	if err := buildErr; err != nil {
		return "", "", err
	}
	expectedFingerprint, err := iosPluginBundleFingerprint(staging)
	if err != nil {
		return "", "", fmt.Errorf("无法验证打包结果：%w", err)
	}
	directory := filepath.Join(pluginRoot, "bundle-"+digest)
	if existing, statErr := os.Lstat(directory); statErr == nil {
		if !existing.IsDir() || existing.Mode()&os.ModeSymlink != 0 {
			return "", "", errors.New("内容地址插件目录无效")
		}
		existingFingerprint, fingerprintErr := iosPluginBundleFingerprint(directory)
		if fingerprintErr != nil || existingFingerprint != expectedFingerprint {
			return "", "", errors.New("相同版本目录中的插件包内容不一致，未覆盖原文件")
		}
	} else if !errors.Is(statErr, os.ErrNotExist) {
		return "", "", fmt.Errorf("无法检查内容地址插件目录：%w", statErr)
	} else if renameErr := os.Rename(staging, directory); renameErr != nil {
		existing, statErr := os.Lstat(directory)
		if statErr != nil || !existing.IsDir() || existing.Mode()&os.ModeSymlink != 0 {
			return "", "", fmt.Errorf("无法保存内容地址插件包：%w", renameErr)
		}
		existingFingerprint, fingerprintErr := iosPluginBundleFingerprint(directory)
		if fingerprintErr != nil || existingFingerprint != expectedFingerprint {
			return "", "", errors.New("并发导入产生了不一致的内容地址目录")
		}
	}
	absolute, err := filepath.Abs(directory)
	if err != nil {
		return "", "", fmt.Errorf("无法确定本机插件包路径：%w", err)
	}
	return absolute, bundle.name, nil
}

func installIOSMarketplacePlugin(ctx context.Context, spec string) (string, string, error) {
	var bundle plugin.IOSPackageBundle
	var err error
	if plugin.IsGit(spec) {
		bundle, err = plugin.DownloadIOSGitPackage(ctx, spec)
	} else {
		bundle, err = plugin.DownloadIOSPackage(ctx, spec)
	}
	if err != nil {
		return "", "", err
	}
	if bundle.Name == "" || !plugin.IsGit(spec) && bundle.Name != plugin.Name(spec) {
		return "", "", errors.New("marketplace archive identity does not match the requested spec")
	}
	manifest, err := decodeIOSPackageManifest(bundle.ManifestData)
	if err != nil {
		return "", "", err
	}
	bundle.Manifest = manifest
	entry, err := resolveIOSPackageEntry(manifest, bundle.Files)
	if err != nil {
		return "", "", err
	}
	bundle.Entry = entry
	root, err := writeIOSMarketplacePluginBundle(bundle)
	if err != nil {
		return "", "", err
	}
	if _, page := plugin.IOSPageEntry(manifest); page {
		return root, bundle.Commit, nil
	}
	if file, middlewareOnly := plugin.Middleware(root); middlewareOnly {
		if err := middleware.ValidateMobile(file); err != nil {
			return "", "", fmt.Errorf("无法加载中间件：%w", err)
		}
	} else {
		if err := plugin.ValidateIOSPluginBundle(ctx, root); err != nil {
			return "", "", err
		}
	}
	return root, bundle.Commit, nil
}

func iosStandaloneArchive(source []byte) ([]byte, error) {
	if len(source) == 0 || len(source) > iosPluginBundleOutputMaxBytes || !utf8.Valid(source) || bytes.IndexByte(source, 0) >= 0 {
		return nil, errors.New("独立 Bundle 应为不超过 12 MiB 的 UTF-8 JavaScript 文件")
	}
	var data bytes.Buffer
	writer := zip.NewWriter(&data)
	for _, name := range []string{"package.json", "bundle.js"} {
		file, err := writer.CreateHeader(&zip.FileHeader{Name: name, Method: zip.Store})
		if err != nil {
			return nil, err
		}
		content := source
		if name == "package.json" {
			digest := sha256.Sum256(source)
			packageName := "local-bundle-" + hex.EncodeToString(digest[:6])
			content = []byte(`{"main":"./bundle.js","name":"` + packageName + `"}`)
		}
		if _, err := file.Write(content); err != nil {
			return nil, err
		}
	}
	if err := writer.Close(); err != nil {
		return nil, err
	}
	return data.Bytes(), nil
}

func importIOSPluginBundle(archive []byte) (iosPluginImport, error) {
	target, name, err := writeIOSPluginBundle(archive)
	if err != nil {
		return iosPluginImport{}, err
	}
	if plugin.IsPi(target) {
		return iosPluginImport{}, errors.New("本机 ZIP 导入只接受 OpenCode 插件包")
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
		return iosPluginImport{}, fmt.Errorf("无法登记本机插件包：%w", err)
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

//export MagpieImportPluginBundle
func MagpieImportPluginBundle(archiveData unsafe.Pointer, archiveLength C.int, isSource C.int) (result *C.char) {
	runtimeLock.Lock()
	defer runtimeLock.Unlock()
	defer func() {
		if recover() != nil {
			result = C.CString(`{"error":"本机插件包导入失败"}`)
		}
	}()
	if runtimeWeb == nil || runtimeRoot == "" {
		return C.CString(`{"error":"请先启动本机 Magpie 服务"}`)
	}
	if archiveData == nil || archiveLength <= 0 || archiveLength > C.int(iosPluginBundleMaxBytes) {
		return C.CString(`{"error":"ZIP 插件包不能为空且不能超过 20 MiB"}`)
	}
	archive := C.GoBytes(archiveData, archiveLength)
	var imported iosPluginImport
	var err error
	if isSource != 0 {
		archive, err = iosStandaloneArchive(archive)
	}
	if err == nil {
		imported, err = importIOSPluginBundle(archive)
	}
	if err != nil {
		imported = iosPluginImport{Error: err.Error()}
	}
	data, marshalErr := json.Marshal(imported)
	if marshalErr != nil {
		return C.CString(`{"error":"无法编码本机插件包结果"}`)
	}
	return C.CString(string(data))
}
