package plugin

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"syscall"
	"unicode/utf8"

	"github.com/MoeForge/moejs"
	"github.com/google/uuid"
	"github.com/yetone/magpie/internal/settings"
)

const mobileDataLimit = 32

type mobileDataEntry struct {
	File      bool  `json:"file"`
	Directory bool  `json:"directory"`
	Size      int64 `json:"size"`
	Mtime     int64 `json:"mtimeMs"`
	info      os.FileInfo
}

type mobileDataDirent struct {
	Name string `json:"name"`
	File bool   `json:"file"`
	Dir  bool   `json:"dir"`
}

type mobileDataTree struct {
	root    *os.Root
	entries map[string]mobileDataEntry
	memory  map[string]string
}

func mobileDataResult(raw string, err error) (moejs.Value, error) {
	if err == nil {
		return moejs.String(raw), nil
	}
	var errno syscall.Errno
	errors.As(err, &errno)
	code := map[syscall.Errno]string{
		syscall.ENOENT: "ENOENT", syscall.EEXIST: "EEXIST", syscall.EACCES: "EACCES",
		syscall.EPERM: "EACCES", syscall.ELOOP: "EACCES", syscall.EISDIR: "EISDIR",
		syscall.ENOTDIR: "ENOTDIR", syscall.ENOTEMPTY: "ENOTEMPTY", syscall.EINVAL: "EINVAL",
		syscall.EROFS: "EROFS", syscall.ENOSPC: "ENOSPC", syscall.EFBIG: "EFBIG",
	}[errno]
	if code == "" {
		code = "EIO"
	}
	return moejs.String("!FS:" + code), nil
}

func mobileDataJSON(value any) (string, error) {
	data, err := json.Marshal(value)
	return string(data), err
}

func mobileDataRelPath(name string) bool {
	if name == "." {
		return true
	}
	if len(name) > 8*128+7 || !utf8.ValidString(name) || strings.ContainsAny(name, "\\:\x00") || strings.Count(name, "/") >= 8 {
		return false
	}
	for _, part := range strings.Split(name, "/") {
		if part == "" || part == "." || part == ".." || len(part) > 128 {
			return false
		}
	}
	return true
}

func (vm *mobileVM) mobileDataIO(op string, arg func(int) string) (moejs.Value, error) {
	name := arg(1)
	if op == "packageReaddir" {
		return mobileDataResult(vm.mobilePackageReaddir(name))
	}
	if vm.worker != nil || !mobileDataRelPath(name) || op == "dataRename" && !mobileDataRelPath(arg(2)) {
		return mobileDataResult("", syscall.EACCES)
	}
	if op == "dataMkdir" || op == "dataRm" {
		valid := func(flag string) bool { return flag == "0" || flag == "1" }
		if !valid(arg(2)) || op == "dataRm" && !valid(arg(3)) {
			return mobileDataResult("", syscall.EINVAL)
		}
	}
	mobileStorage.Lock()
	defer mobileStorage.Unlock()
	if vm.ctx != nil && vm.ctx.Err() != nil {
		return moejs.Undefined(), vm.ctx.Err()
	}
	tree := mobileDataTree{entries: make(map[string]mobileDataEntry)}
	if vm.validationOnly {
		if vm.validationFiles == nil {
			vm.validationFiles = make(map[string]string)
		}
		tree.memory = vm.validationFiles
		for key, data := range tree.memory {
			path, dir := strings.CutSuffix(key, "/")
			tree.entries[path] = mobileDataEntry{File: !dir, Directory: dir, Size: int64(len(data))}
		}
	} else {
		root, err := mobileDataRoot(vm.file)
		if err != nil {
			return mobileDataResult("", err)
		}
		defer root.Close()
		tree.root = root
		if err := tree.scan("."); err != nil {
			return mobileDataResult("", err)
		}
	}
	return mobileDataResult(tree.run(op, name, arg))
}

func mobileDataRoot(file string) (*os.Root, error) {
	base := filepath.Join(settings.Dir(), "ios-plugins")
	if !filepath.IsAbs(file) || filepath.Clean(file) != file || filepath.Dir(filepath.Dir(file)) != base {
		return nil, syscall.EACCES
	}
	for _, dir := range []string{base, filepath.Dir(file)} {
		if info, err := os.Lstat(dir); err != nil || !info.IsDir() {
			return nil, syscall.EACCES
		}
	}
	if info, err := os.Lstat(file); err != nil || !info.Mode().IsRegular() || !mobileFile(file) {
		return nil, syscall.EACCES
	}
	folder, key := mobileProviderDataIdentity(file)
	parent, err := os.OpenRoot(folder)
	if err != nil {
		return nil, err
	}
	defer parent.Close()
	name := fmt.Sprintf("data-%x", sha256.Sum256([]byte(key)))
	info, err := parent.Lstat(name)
	if errors.Is(err, os.ErrNotExist) && strings.HasPrefix(key, "package:") {
		legacy := fmt.Sprintf("data-%x", sha256.Sum256([]byte(filepath.Base(filepath.Dir(file)))))
		info, err = parent.Lstat(legacy)
		if err == nil {
			if !info.IsDir() {
				return nil, syscall.EACCES
			}
			if err = parent.Rename(legacy, name); err != nil {
				return nil, err
			}
		}
	}
	if errors.Is(err, os.ErrNotExist) {
		if err = parent.Mkdir(name, 0700); err != nil {
			return nil, err
		}
		info, err = parent.Lstat(name)
	}
	if err != nil || !info.IsDir() {
		return nil, syscall.EACCES
	}
	root, err := parent.OpenRoot(name)
	if err != nil {
		return nil, err
	}
	if actual, err := root.Stat("."); err != nil || !os.SameFile(info, actual) {
		root.Close()
		return nil, syscall.EACCES
	}
	return root, nil
}

func mobileDataRegular(info os.FileInfo) bool {
	stat, ok := info.Sys().(*syscall.Stat_t)
	return info.Mode().IsRegular() && ok && stat.Nlink == 1
}

func mobileDataNames(root *os.Root, name string, limit int) ([]string, error) {
	dir, err := root.OpenFile(name, os.O_RDONLY|syscall.O_DIRECTORY, 0)
	if err != nil {
		return nil, err
	}
	defer dir.Close()
	names, err := dir.Readdirnames(limit + 1)
	if err != nil && err != io.EOF {
		return nil, err
	}
	if len(names) > limit {
		return nil, syscall.ENOSPC
	}
	sort.Strings(names)
	return names, nil
}

func (vm *mobileVM) mobilePackageReaddir(name string) (string, error) {
	if vm.bundleRoot == "" || len(name) > 1024 || !utf8.ValidString(name) || !filepath.IsLocal(name) || filepath.Clean(name) != name || strings.ContainsAny(name, "\\:\x00") {
		return "", syscall.EACCES
	}
	if info, err := os.Lstat(vm.bundleRoot); err != nil || !info.IsDir() {
		return "", syscall.EACCES
	}
	root, err := os.OpenRoot(vm.bundleRoot)
	if err != nil {
		return "", err
	}
	defer root.Close()
	rel := "."
	for _, part := range strings.Split(name, "/") {
		rel = filepath.Join(rel, part)
		info, err := root.Lstat(rel)
		if err != nil {
			return "", err
		}
		if info.Mode()&os.ModeSymlink != 0 {
			return "", syscall.EACCES
		}
		if !info.IsDir() {
			return "", syscall.ENOTDIR
		}
	}
	names, err := mobileDataNames(root, name, iosNPMFileLimit+2)
	if err != nil {
		return "", err
	}
	list := make([]mobileDataDirent, 0, len(names))
	for _, child := range names {
		_, info, err := mobileBundleResource(vm, filepath.Join(name, child))
		if err != nil || !utf8.ValidString(child) || !info.IsDir() && (!mobileDataRegular(info) || info.Size() > mobileLimit) {
			continue
		}
		list = append(list, mobileDataDirent{child, !info.IsDir(), info.IsDir()})
	}
	return mobileDataJSON(list)
}

func (tree *mobileDataTree) scan(dir string) error {
	names, err := mobileDataNames(tree.root, dir, mobileDataLimit-len(tree.entries))
	if err != nil {
		return err
	}
	for _, child := range names {
		if len(tree.entries) >= mobileDataLimit {
			return syscall.ENOSPC
		}
		name := filepath.Join(dir, child)
		if !mobileDataRelPath(name) {
			return syscall.EACCES
		}
		info, err := tree.root.Lstat(name)
		if err != nil {
			return err
		}
		entry := mobileDataEntry{File: !info.IsDir(), Directory: info.IsDir(), Mtime: info.ModTime().UnixMilli(), info: info}
		if entry.File {
			if !mobileDataRegular(info) {
				return syscall.EACCES
			}
			if info.Size() > mobileLimit {
				return syscall.EFBIG
			}
			entry.Size = info.Size()
		}
		tree.entries[name] = entry
		if entry.Directory {
			if err := tree.scan(name); err != nil {
				return err
			}
		}
	}
	return nil
}

func (tree *mobileDataTree) read(name string) ([]byte, error) {
	entry := tree.entries[name]
	if entry.Directory {
		return nil, syscall.EISDIR
	}
	if !entry.File {
		return nil, syscall.ENOENT
	}
	if tree.root == nil {
		return []byte(tree.memory[name]), nil
	}
	file, err := tree.root.OpenFile(name, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !mobileDataRegular(info) || !os.SameFile(info, entry.info) {
		return nil, syscall.EACCES
	}
	data, err := io.ReadAll(io.LimitReader(file, mobileLimit+1))
	if len(data) > mobileLimit {
		return nil, syscall.EFBIG
	}
	return data, err
}

func (tree *mobileDataTree) write(name, raw string, appendMode, exclusive bool) error {
	entry := tree.entries[name]
	if exclusive && (entry.File || entry.Directory) {
		return syscall.EEXIST
	}
	if entry.Directory {
		return syscall.EISDIR
	}
	if !entry.File && len(tree.entries) >= mobileDataLimit {
		return syscall.ENOSPC
	}
	if len(raw) > 2*mobileLimit || appendMode && entry.Size+int64(len(raw)/2) > mobileLimit {
		return syscall.EFBIG
	}
	data, err := hex.DecodeString(raw)
	if err != nil {
		return syscall.EINVAL
	}
	if appendMode && entry.File {
		old, err := tree.read(name)
		if err != nil {
			return err
		}
		if len(old)+len(data) > mobileLimit {
			return syscall.EFBIG
		}
		data = append(old, data...)
	}
	if tree.root == nil {
		tree.memory[name] = string(data)
		return nil
	}
	target := name
	if entry.File {
		target = ".write-" + uuid.NewString()
	}
	file, err := tree.root.OpenFile(target, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	_, err = file.Write(data)
	if closeErr := file.Close(); err == nil {
		err = closeErr
	}
	if err == nil && entry.File {
		err = tree.root.Rename(target, name)
	}
	if err != nil {
		tree.root.Remove(target)
	}
	return err
}

func (tree *mobileDataTree) run(op, name string, arg func(int) string) (string, error) {
	if op == "dataMkdir" {
		return "", tree.mkdir(name, arg(2) == "1")
	}
	entry, exists := tree.entries[name]
	if name == "." {
		switch op {
		case "dataStat", "dataReaddir":
			entry, exists = mobileDataEntry{Directory: true}, true
		case "dataReadHex":
			return "", syscall.EISDIR
		default:
			return "", syscall.EROFS
		}
	}
	force := op == "dataRm" && arg(3) == "1"
	if err := tree.parents(name); err != nil {
		if force && err == syscall.ENOENT {
			return "", nil
		}
		return "", err
	}
	if op == "dataWriteHex" || op == "dataAppendHex" {
		return "", tree.write(name, arg(2), op == "dataAppendHex", arg(3) == "wx")
	}
	if !exists {
		if force {
			return "", nil
		}
		return "", syscall.ENOENT
	}
	switch op {
	case "dataStat":
		return mobileDataJSON(entry)
	case "dataReadHex":
		data, err := tree.read(name)
		return hex.EncodeToString(data), err
	case "dataReaddir":
		if !entry.Directory {
			return "", syscall.ENOTDIR
		}
		list := make([]mobileDataDirent, 0)
		for path, child := range tree.entries {
			if filepath.Dir(path) == name {
				list = append(list, mobileDataDirent{filepath.Base(path), child.File, child.Directory})
			}
		}
		sort.Slice(list, func(i, j int) bool { return list[i].Name < list[j].Name })
		return mobileDataJSON(list)
	case "dataRename":
		return "", tree.rename(name, arg(2))
	case "dataUnlink", "dataRm":
		if entry.Directory && op == "dataUnlink" {
			return "", syscall.EISDIR
		}
		paths := tree.subtree(name)
		if len(paths) > 1 && arg(2) != "1" {
			return "", syscall.ENOTEMPTY
		}
		sort.Sort(sort.Reverse(sort.StringSlice(paths)))
		for _, path := range paths {
			if tree.root == nil {
				delete(tree.memory, tree.key(path))
			} else if err := tree.root.Remove(path); err != nil {
				return "", err
			}
		}
		return "", nil
	}
	return "", syscall.EINVAL
}

func (tree *mobileDataTree) parents(name string) error {
	for dir := filepath.Dir(name); dir != "."; dir = filepath.Dir(dir) {
		if tree.entries[dir].File {
			return syscall.ENOTDIR
		}
	}
	if dir := filepath.Dir(name); dir != "." && !tree.entries[dir].Directory {
		return syscall.ENOENT
	}
	return nil
}

func (tree *mobileDataTree) mkdir(name string, recursive bool) error {
	if name == "." || tree.entries[name].Directory {
		if recursive {
			return nil
		}
		return syscall.EEXIST
	}
	if tree.entries[name].File {
		return syscall.EEXIST
	}
	var missing []string
	for dir := name; dir != "." && !tree.entries[dir].Directory; dir = filepath.Dir(dir) {
		if tree.entries[dir].File {
			return syscall.ENOTDIR
		}
		missing = append(missing, dir)
	}
	if !recursive && len(missing) > 1 {
		return syscall.ENOENT
	}
	if len(missing)+len(tree.entries) > mobileDataLimit {
		return syscall.ENOSPC
	}
	for i := len(missing) - 1; i >= 0; i-- {
		if tree.root == nil {
			tree.memory[missing[i]+"/"] = ""
		} else if err := tree.root.Mkdir(missing[i], 0700); err != nil {
			return err
		}
	}
	return nil
}

func (tree *mobileDataTree) key(name string) string {
	if tree.entries[name].Directory {
		return name + "/"
	}
	return name
}

func (tree *mobileDataTree) subtree(name string) []string {
	paths := []string{name}
	for path := range tree.entries {
		if strings.HasPrefix(path, name+"/") {
			paths = append(paths, path)
		}
	}
	return paths
}

func (tree *mobileDataTree) rename(old, next string) error {
	if next == "." {
		return syscall.EROFS
	}
	if old == next {
		return nil
	}
	if strings.HasPrefix(next, old+"/") && tree.entries[old].Directory {
		return syscall.EINVAL
	}
	if err := tree.parents(next); err != nil {
		return err
	}
	src, dst := tree.entries[old], tree.entries[next]
	if dst.Directory {
		if !src.Directory {
			return syscall.EISDIR
		}
		if len(tree.subtree(next)) != 1 {
			return syscall.ENOTEMPTY
		}
	} else if dst.File && src.Directory {
		return syscall.ENOTDIR
	}
	paths := tree.subtree(old)
	for _, path := range paths {
		if !mobileDataRelPath(next + path[len(old):]) {
			return syscall.EACCES
		}
	}
	if tree.root != nil {
		if !dst.Directory && !dst.File {
			if _, err := tree.root.Lstat(next); !errors.Is(err, os.ErrNotExist) {
				return syscall.EEXIST
			}
		}
		return tree.root.Rename(old, next)
	}
	for _, path := range paths {
		key := tree.key(path)
		tree.memory[next+key[len(old):]] = tree.memory[key]
		delete(tree.memory, key)
	}
	return nil
}
