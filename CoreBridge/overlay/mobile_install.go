package plugin

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/sha512"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/yetone/magpie/internal/lazyre"
	"io"
	"maps"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode/utf8"

	semver "github.com/blang/semver"
	"github.com/evanw/esbuild/pkg/api"
	"github.com/yetone/magpie/internal/netproxy"
	"github.com/yetone/magpie/internal/settings"
	"github.com/yetone/magpie/internal/source"
)

const iosNPMPackageLimit int64 = 20 << 20
const iosNPMExpandedLimit int64 = 30 << 20
const iosNPMFileLimit = 2048
const iosNPMDependencyLimit = 128
const iosNPMDepthLimit = 20

var iosNPMRangePart = lazyre.New(`^(\^|~|>=|<=|!=|>|<|=)?\s*((?:[0-9]+|[xX*])(?:\.(?:[0-9]+|[xX*])){0,2}(?:-[0-9A-Za-z.-]+)?)$`)
var iosNPMNumeric = lazyre.New(`^[0-9]+$`)
var iosGitRepoPart = lazyre.New(`^[A-Za-z0-9_.-]+$`)
var iosGitRefPart = lazyre.New(`^[A-Za-z0-9._/-]+$`)
var iosGitCommit = lazyre.New(`(?i)^[0-9a-f]{40,64}$`)
var iosNPMRegistryMu sync.Mutex
var iosNPMInstallSlot = make(chan struct{}, 1)
var iosNPMInstaller func(context.Context, string) (string, string, error)

type IOSPackageBundle struct {
	Commit       string
	Name         string
	Version      string
	Entry        string
	Files        map[string][]byte
	Manifest     map[string]json.RawMessage
	ManifestData []byte
}

type iosNPMDist struct {
	Tarball   string `json:"tarball"`
	Integrity string `json:"integrity"`
	Shasum    string `json:"shasum"`
}

type iosNPMPackageVersion struct {
	Name                 string            `json:"name"`
	Version              string            `json:"version"`
	Dist                 iosNPMDist        `json:"dist"`
	Dependencies         map[string]string `json:"dependencies"`
	OptionalDependencies map[string]string `json:"optionalDependencies"`
	PeerDependencies     map[string]string `json:"peerDependencies"`
	PeerDependenciesMeta map[string]struct {
		Optional bool `json:"optional"`
	} `json:"peerDependenciesMeta"`
}

type iosNPMRegistryDocument struct {
	DistTags map[string]string          `json:"dist-tags"`
	Versions map[string]json.RawMessage `json:"versions"`
}

type iosNPMRegistryMap struct {
	Fingerprint string            `json:"fingerprint,omitempty"`
	Packages    map[string]string `json:"packages"`
	Specs       map[string]string `json:"specs,omitempty"`
	Commits     map[string]string `json:"commits,omitempty"`
}

func SetIOSNPMInstaller(installer func(context.Context, string) (string, string, error)) {
	iosNPMRegistryMu.Lock()
	iosNPMInstaller = installer
	iosNPMRegistryMu.Unlock()
}

func IOSInstallNPM(ctx context.Context, spec string) error {
	iosNPMRegistryMu.Lock()
	installer := iosNPMInstaller
	iosNPMRegistryMu.Unlock()
	if installer == nil {
		return errors.New("iPhone marketplace installer is not connected")
	}
	root, commit, err := installer(ctx, spec)
	if err != nil {
		return err
	}
	if IsGit(spec) {
		return RegisterIOSGitPackage(spec, root, commit)
	}
	return RegisterIOSPackage(spec, root)
}

func RegisterIOSPackage(spec, root string) error {
	name := Name(spec)
	if name == "" || IsPath(spec) || IsGit(spec) {
		return errors.New("iOS package identity is invalid")
	}
	base := filepath.Join(settings.Dir(), "ios-plugins")
	if !filepath.IsAbs(base) || !filepath.IsAbs(root) {
		return errors.New("iOS package directory is invalid")
	}
	rel, err := filepath.Rel(base, root)
	if err != nil || filepath.IsAbs(rel) || rel == "." || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return errors.New("iOS package escaped its storage directory")
	}
	parts := strings.Split(rel, string(filepath.Separator))
	if len(parts) != 1 || !strings.HasPrefix(parts[0], "bundle-") || len(parts[0]) != len("bundle-")+64 {
		return errors.New("iOS package directory name is invalid")
	}
	for _, c := range strings.TrimPrefix(parts[0], "bundle-") {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return errors.New("iOS package directory digest is invalid")
		}
	}
	info, err := os.Lstat(root)
	if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return errors.New("iOS package directory is unavailable")
	}
	iosNPMRegistryMu.Lock()
	defer iosNPMRegistryMu.Unlock()
	mapping := iosNPMRegistryMap{Packages: map[string]string{}, Specs: map[string]string{}, Commits: map[string]string{}}
	if b, readErr := os.ReadFile(iosNPMRegistryPath()); readErr == nil {
		if json.Unmarshal(b, &mapping) != nil || mapping.Packages == nil {
			return errors.New("iOS package registry is corrupt")
		}
	} else if !os.IsNotExist(readErr) {
		return readErr
	}
	oldRoot := mapping.Packages[name]
	mapping.Packages[name] = root
	if name == "@magpie-community/page-fingerprint" {
		if _, ok := iosFingerprintRoots.LoadAndDelete(root); ok {
			mapping.Fingerprint = root
		} else if oldRoot != root {
			mapping.Fingerprint = ""
		}
	}
	b, err := json.MarshalIndent(mapping, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(iosNPMRegistryPath()), 0700); err != nil {
		return err
	}
	if err := writeWhole(iosNPMRegistryPath(), append(b, '\n')); err != nil {
		return err
	}
	IOSPackageRuntimeChanged(name)
	if oldRoot != "" && oldRoot != root {
		return removeIOSPackageRootIfUnused(oldRoot, iosPackageRoots(mapping))
	}
	return nil
}

func iosPackageRoots(mapping iosNPMRegistryMap) map[string]string {
	roots := make(map[string]string, len(mapping.Packages)+len(mapping.Specs))
	for name, root := range mapping.Packages {
		roots[name] = root
	}
	for spec, root := range mapping.Specs {
		roots["git:"+spec] = root
	}
	return roots
}

func RegisterIOSGitPackage(spec, root, commit string) error {
	if !IsGit(spec) || IsPath(spec) || !iosGitCommit.MatchString(commit) {
		return errors.New("iOS Git package identity is invalid")
	}
	base := filepath.Join(settings.Dir(), "ios-plugins")
	if !filepath.IsAbs(base) || !filepath.IsAbs(root) {
		return errors.New("iOS package directory is invalid")
	}
	rel, err := filepath.Rel(base, root)
	if err != nil || filepath.IsAbs(rel) || rel == "." || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return errors.New("iOS package escaped its storage directory")
	}
	parts := strings.Split(rel, string(filepath.Separator))
	if len(parts) != 1 || !strings.HasPrefix(parts[0], "bundle-") || len(parts[0]) != len("bundle-")+64 {
		return errors.New("iOS package directory name is invalid")
	}
	for _, value := range strings.TrimPrefix(parts[0], "bundle-") {
		if !(value >= '0' && value <= '9' || value >= 'a' && value <= 'f') {
			return errors.New("iOS package directory digest is invalid")
		}
	}
	info, err := os.Lstat(root)
	if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return errors.New("iOS package directory is unavailable")
	}
	iosNPMRegistryMu.Lock()
	defer iosNPMRegistryMu.Unlock()
	mapping := iosNPMRegistryMap{Packages: map[string]string{}, Specs: map[string]string{}, Commits: map[string]string{}}
	if data, readErr := os.ReadFile(iosNPMRegistryPath()); readErr == nil {
		if json.Unmarshal(data, &mapping) != nil || mapping.Packages == nil {
			return errors.New("iOS package registry is corrupt")
		}
	} else if !os.IsNotExist(readErr) {
		return readErr
	}
	if mapping.Specs == nil {
		mapping.Specs = map[string]string{}
	}
	if mapping.Commits == nil {
		mapping.Commits = map[string]string{}
	}
	oldRoot := mapping.Specs[spec]
	mapping.Specs[spec] = root
	mapping.Commits[spec] = strings.ToLower(commit)
	data, err := json.MarshalIndent(mapping, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(iosNPMRegistryPath()), 0700); err != nil {
		return err
	}
	if err := writeWhole(iosNPMRegistryPath(), append(data, '\n')); err != nil {
		return err
	}
	IOSPackageRuntimeChanged(spec)
	if oldRoot != "" && oldRoot != root {
		return removeIOSPackageRootIfUnused(oldRoot, iosPackageRoots(mapping))
	}
	return nil
}

func IOSGitPackageCommit(spec string) string {
	if !IsGit(spec) || IsPath(spec) {
		return ""
	}
	data, err := os.ReadFile(iosNPMRegistryPath())
	if err != nil {
		return ""
	}
	var mapping iosNPMRegistryMap
	if json.Unmarshal(data, &mapping) != nil {
		return ""
	}
	commit := strings.ToLower(mapping.Commits[spec])
	if !iosGitCommit.MatchString(commit) {
		return ""
	}
	return commit
}

func IOSGitPackageName(spec string) string {
	if !IsGit(spec) {
		return ""
	}
	registry, err := readIOSRegistry()
	if err != nil {
		return ""
	}
	_, name := registry.resolve(spec)
	return name
}

func IOSPackageTarget(spec string) (string, bool) {
	if IsPath(spec) {
		return "", false
	}
	registry, err := readIOSRegistry()
	if err != nil {
		return "", false
	}
	root, _ := registry.resolve(spec)
	return root, root != ""
}

func RemoveIOSPackage(spec string) error {
	if IsPath(spec) {
		return nil
	}
	iosNPMRegistryMu.Lock()
	defer iosNPMRegistryMu.Unlock()
	data, err := os.ReadFile(iosNPMRegistryPath())
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	var mapping iosNPMRegistryMap
	if json.Unmarshal(data, &mapping) != nil || mapping.Packages == nil {
		return errors.New("iOS package registry is corrupt")
	}
	name := Name(spec)
	dataName := name
	var oldRoot string
	if IsGit(spec) {
		oldRoot = mapping.Specs[spec]
		delete(mapping.Specs, spec)
		delete(mapping.Commits, spec)
		if packageName := iosPackageRootName(oldRoot); packageName != "" {
			dataName = packageName
		}
	} else {
		oldRoot = mapping.Packages[name]
		delete(mapping.Packages, name)
		if mapping.Fingerprint == oldRoot {
			mapping.Fingerprint = ""
		}
	}
	encoded, err := json.MarshalIndent(mapping, "", "  ")
	if err != nil {
		return err
	}
	if err := writeWhole(iosNPMRegistryPath(), append(encoded, '\n')); err != nil {
		return err
	}
	changeKey := name
	if IsGit(spec) {
		changeKey = spec
	}
	IOSPackageRuntimeChanged(changeKey)
	if oldRoot != "" {
		if err := removeIOSPackageRootIfUnused(oldRoot, iosPackageRoots(mapping)); err != nil {
			return err
		}
	}
	if dataName != "" && !iosPackageNameIsReferenced(dataName, mapping) {
		return removeIOSPluginData(dataName)
	}
	return nil
}

func iosPackageRootName(root string) string {
	if root == "" || !filepath.IsAbs(root) {
		return ""
	}
	base := filepath.Join(settings.Dir(), "ios-plugins")
	rel, err := filepath.Rel(base, root)
	if err != nil || filepath.IsAbs(rel) || rel == "." || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return ""
	}
	parts := strings.Split(rel, string(filepath.Separator))
	if len(parts) != 1 || !strings.HasPrefix(parts[0], "bundle-") || len(parts[0]) != len("bundle-")+64 {
		return ""
	}
	for _, value := range strings.TrimPrefix(parts[0], "bundle-") {
		if !(value >= '0' && value <= '9' || value >= 'a' && value <= 'f') {
			return ""
		}
	}
	rootInfo, err := os.Lstat(root)
	if err != nil || !rootInfo.IsDir() || rootInfo.Mode()&os.ModeSymlink != 0 {
		return ""
	}
	manifestPath := filepath.Join(root, "package.json")
	manifestInfo, err := os.Lstat(manifestPath)
	if err != nil || !manifestInfo.Mode().IsRegular() || manifestInfo.Mode()&os.ModeSymlink != 0 {
		return ""
	}
	data, err := os.ReadFile(manifestPath)
	if err != nil {
		return ""
	}
	var manifest struct {
		Name string `json:"name"`
	}
	if json.Unmarshal(data, &manifest) != nil {
		return ""
	}
	return manifest.Name
}

func iosPackageNameIsReferenced(name string, mapping iosNPMRegistryMap) bool {
	for _, root := range iosPackageRoots(mapping) {
		if iosPackageRootName(root) == name {
			return true
		}
	}
	return false
}

func removeIOSPluginData(name string) error {
	base := filepath.Join(settings.Dir(), "ios-plugins")
	baseInfo, err := os.Lstat(base)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil || !baseInfo.IsDir() || baseInfo.Mode()&os.ModeSymlink != 0 {
		return errors.New("iOS plugin data directory is invalid")
	}
	dataPath := filepath.Join(base, fmt.Sprintf("data-%x", sha256.Sum256([]byte("package:"+name))))
	info, err := os.Lstat(dataPath)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return errors.New("iOS plugin data path is invalid")
	}
	return os.RemoveAll(dataPath)
}

func removeIOSPackageRootIfUnused(root string, packages map[string]string) error {
	for _, existing := range packages {
		if existing == root {
			return nil
		}
	}
	base := filepath.Join(settings.Dir(), "ios-plugins")
	rel, err := filepath.Rel(base, root)
	if err != nil || filepath.IsAbs(rel) || rel == "." || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return errors.New("iOS package cleanup path is invalid")
	}
	parts := strings.Split(rel, string(filepath.Separator))
	if len(parts) != 1 || !strings.HasPrefix(parts[0], "bundle-") || len(parts[0]) != len("bundle-")+64 {
		return errors.New("iOS package cleanup directory is invalid")
	}
	for _, value := range strings.TrimPrefix(parts[0], "bundle-") {
		if !(value >= '0' && value <= '9' || value >= 'a' && value <= 'f') {
			return errors.New("iOS package cleanup digest is invalid")
		}
	}
	baseInfo, err := os.Lstat(base)
	if err != nil || !baseInfo.IsDir() || baseInfo.Mode()&os.ModeSymlink != 0 {
		return errors.New("iOS package cleanup root is unavailable")
	}
	info, err := os.Lstat(root)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return errors.New("iOS package cleanup target is unavailable")
	}
	return os.RemoveAll(root)
}

func iosNPMRegistryPath() string {
	return filepath.Join(settings.Dir(), "ios-plugins", "npm-packages.json")
}

func parseIOSGitHubSpec(spec string) (string, string, string, error) {
	value, ref, _ := strings.Cut(spec, "#")
	var repository string
	if strings.HasPrefix(value, "github:") {
		repository = strings.TrimPrefix(value, "github:")
	} else {
		value = strings.TrimPrefix(value, "git+")
		parsed, err := url.Parse(value)
		if err != nil || parsed.Scheme != "https" || !strings.EqualFold(parsed.Hostname(), "github.com") || parsed.User != nil || parsed.Port() != "" {
			return "", "", "", errors.New("iPhone Git installer accepts public GitHub HTTPS repositories only")
		}
		repository = strings.Trim(parsed.Path, "/")
	}
	repository = strings.TrimSuffix(repository, ".git")
	parts := strings.Split(repository, "/")
	if len(parts) != 2 || !iosGitRepoPart.MatchString(parts[0]) || !iosGitRepoPart.MatchString(parts[1]) || parts[0] == "." || parts[1] == "." || parts[0] == ".." || parts[1] == ".." {
		return "", "", "", errors.New("GitHub plugin spec must name owner/repository")
	}
	if strings.HasPrefix(ref, "semver:") || ref != "" && (!iosGitRefPart.MatchString(ref) || strings.Contains(ref, "..")) {
		return "", "", "", errors.New("GitHub plugin ref is unsupported")
	}
	return parts[0], parts[1], ref, nil
}

func iosAcquireInstall(ctx context.Context) error {
	select {
	case iosNPMInstallSlot <- struct{}{}:
		if err := ctx.Err(); err != nil {
			iosReleaseInstall()
			return err
		}
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func iosReleaseInstall() {
	<-iosNPMInstallSlot
}

func iosRetryDownload(ctx context.Context, timeout time.Duration, fetch func(context.Context) ([]byte, error)) ([]byte, error) {
	if timeout > 0 {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, timeout)
		defer cancel()
	}
	for attempt := 0; ; attempt++ {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		data, err := fetch(ctx)
		if canceled := ctx.Err(); canceled != nil {
			return nil, canceled
		}
		if err == nil {
			return data, nil
		}
		if attempt != 0 || !(errors.Is(err, io.ErrUnexpectedEOF) || errors.Is(err, io.EOF) || errors.Is(err, syscall.ECONNRESET)) {
			return nil, err
		}
	}
}

func iosGetPackage(client *http.Client, request *http.Request, limit int64, statusPrefix, limitMessage string) ([]byte, error) {
	return iosRetryDownload(request.Context(), client.Timeout, func(ctx context.Context) ([]byte, error) {
		response, err := source.DoOfficial(client, request.WithContext(ctx))
		if err != nil {
			return nil, err
		}
		defer response.Body.Close()
		if response.StatusCode != http.StatusOK {
			return nil, fmt.Errorf("%s %d %s", statusPrefix, response.StatusCode, http.StatusText(response.StatusCode))
		}
		if response.ContentLength > limit {
			return nil, errors.New(limitMessage)
		}
		data, err := io.ReadAll(io.LimitReader(response.Body, limit+1))
		if int64(len(data)) > limit {
			return nil, errors.New(limitMessage)
		}
		if err != nil {
			return nil, err
		}
		if int64(len(data)) < response.ContentLength {
			return nil, io.ErrUnexpectedEOF
		}
		return data, nil
	})
}

func fetchIOSGitHub(ctx context.Context, requestURL, accept string, limit int64) ([]byte, error) {
	requestContext := netproxy.Downloads(ctx)
	request, err := http.NewRequestWithContext(requestContext, http.MethodGet, requestURL, nil)
	if err != nil {
		return nil, err
	}
	request.Header.Set("Accept", accept)
	request.Header.Set("User-Agent", "Magpie-iOS")
	client := http.Client{Transport: http.DefaultClient.Transport, Timeout: 90 * time.Second, CheckRedirect: func(request *http.Request, via []*http.Request) error {
		if request.URL.Host != "api.github.com" && request.URL.Host != "codeload.github.com" && request.URL.Host != "github.com" {
			return errors.New("GitHub package redirect host is not allowed")
		}
		if len(via) >= 5 {
			return errors.New("GitHub package redirect limit exceeded")
		}
		return nil
	}}
	return iosGetPackage(&client, request, limit, "GitHub returned HTTP", "GitHub package archive exceeds its download limit")
}

func iosGitHubCommit(ctx context.Context, owner, repository, ref string) (string, error) {
	base := "https://api.github.com/repos/" + url.PathEscape(owner) + "/" + url.PathEscape(repository)
	if ref == "" {
		data, err := fetchIOSGitHub(ctx, base, "application/vnd.github+json", 1<<20)
		if err != nil {
			return "", err
		}
		var info struct {
			DefaultBranch string `json:"default_branch"`
		}
		if json.Unmarshal(data, &info) != nil || info.DefaultBranch == "" {
			return "", errors.New("GitHub repository has no default branch")
		}
		ref = info.DefaultBranch
	}
	if iosGitCommit.MatchString(ref) {
		return strings.ToLower(ref), nil
	}
	data, err := fetchIOSGitHub(ctx, base+"/commits/"+url.PathEscape(ref), "application/vnd.github+json", 1<<20)
	if err != nil {
		return "", err
	}
	var commit struct {
		SHA string `json:"sha"`
	}
	if json.Unmarshal(data, &commit) != nil || !iosGitCommit.MatchString(commit.SHA) {
		return "", errors.New("GitHub did not return a valid commit hash")
	}
	return strings.ToLower(commit.SHA), nil
}

func DownloadIOSGitPackage(ctx context.Context, spec string) (IOSPackageBundle, error) {
	if !IsGit(spec) || IsPath(spec) {
		return IOSPackageBundle{}, errors.New("iOS Git installer requires a Git market spec")
	}
	owner, repository, ref, err := parseIOSGitHubSpec(spec)
	if err != nil {
		return IOSPackageBundle{}, err
	}
	if err := iosAcquireInstall(ctx); err != nil {
		return IOSPackageBundle{}, err
	}
	defer iosReleaseInstall()
	commit, err := iosGitHubCommit(ctx, owner, repository, ref)
	if err != nil {
		return IOSPackageBundle{}, err
	}
	archiveURL := "https://codeload.github.com/" + url.PathEscape(owner) + "/" + url.PathEscape(repository) + "/tar.gz/" + commit
	archive, err := fetchIOSGitHub(ctx, archiveURL, "application/vnd.github+json", iosNPMPackageLimit)
	if err != nil {
		return IOSPackageBundle{}, err
	}
	files, err := iosGitTarballFiles(archive)
	if err != nil {
		return IOSPackageBundle{}, err
	}
	manifestData := files["package.json"]
	var manifest iosNPMPackageVersion
	if len(manifestData) == 0 || json.Unmarshal(manifestData, &manifest) != nil || !pkgName.MatchString(manifest.Name) || manifest.Version == "" {
		return IOSPackageBundle{}, errors.New("GitHub repository has no valid package.json identity")
	}
	state := &iosNPMResolveState{files: files, installed: map[string]string{}, locations: map[string]string{}, chain: map[string]bool{}}
	for _, content := range files {
		state.bytes += int64(len(content))
		state.count++
	}
	if state.bytes > iosNPMExpandedLimit || state.count > iosNPMFileLimit {
		return IOSPackageBundle{}, errors.New("GitHub package exceeds expanded size limits")
	}
	entry := iosNPMModuleEntry(iosNPMManifestMap(manifestData), files)
	if entry == "" {
		return IOSPackageBundle{}, errors.New("GitHub package does not declare a JS or TS plugin entry")
	}
	key := manifest.Name + "@" + manifest.Version
	state.installed[key] = manifest.Version
	state.locations[key] = "."
	state.chain[key] = true
	if _, page := IOSPageEntry(iosNPMManifestMap(manifestData)); !page {
		if err := state.installDependencies(ctx, manifest, manifest.Name, ".", 0); err != nil {
			return IOSPackageBundle{}, err
		}
	}
	parsedManifest := iosNPMManifestMap(manifestData)
	if err := ctx.Err(); err != nil {
		return IOSPackageBundle{}, err
	}
	return IOSPackageBundle{Commit: commit, Name: manifest.Name, Version: manifest.Version, Entry: entry, Files: state.files, Manifest: parsedManifest, ManifestData: manifestData}, nil
}

func iosNPMManifestMap(data []byte) map[string]json.RawMessage {
	var manifest map[string]json.RawMessage
	if json.Unmarshal(data, &manifest) != nil {
		return nil
	}
	return manifest
}

func DownloadIOSPackage(ctx context.Context, spec string) (IOSPackageBundle, error) {
	if IsPath(spec) || IsGit(spec) {
		return IOSPackageBundle{}, errors.New("iOS marketplace installer accepts npm packages only")
	}
	if err := iosAcquireInstall(ctx); err != nil {
		return IOSPackageBundle{}, err
	}
	defer iosReleaseInstall()
	name := Name(spec)
	requested := "latest"
	if selected, ok := strings.CutPrefix(spec, name+"@"); ok && selected != "" {
		requested = selected
	}
	state := &iosNPMResolveState{files: map[string][]byte{}, installed: map[string]string{}, locations: map[string]string{}, chain: map[string]bool{}}
	version, _, err := state.install(ctx, name, requested, ".", 0, true)
	if err != nil {
		return IOSPackageBundle{}, err
	}
	manifestData := state.files["package.json"]
	var parsed map[string]json.RawMessage
	if len(manifestData) == 0 || json.Unmarshal(manifestData, &parsed) != nil {
		return IOSPackageBundle{}, errors.New("npm tarball has no valid package.json")
	}
	entry := iosNPMModuleEntry(parsed, state.files)
	if entry == "" {
		return IOSPackageBundle{}, errors.New("npm package does not declare a JS or TS plugin entry")
	}
	if err := ctx.Err(); err != nil {
		return IOSPackageBundle{}, err
	}
	bundle := IOSPackageBundle{Name: name, Version: version, Entry: entry, Files: state.files, Manifest: parsed, ManifestData: manifestData}
	if state.fingerprint {
		iosRememberFingerprint(bundle)
	}
	return bundle, nil
}

type iosNPMResolveState struct {
	fingerprint bool
	files       map[string][]byte
	installed   map[string]string
	locations   map[string]string
	chain       map[string]bool
	bytes       int64
	count       int
}

func (s *iosNPMResolveState) clone() *iosNPMResolveState {
	return &iosNPMResolveState{files: maps.Clone(s.files), installed: maps.Clone(s.installed), locations: maps.Clone(s.locations), chain: maps.Clone(s.chain), bytes: s.bytes, count: s.count}
}

func (s *iosNPMResolveState) restore(snapshot *iosNPMResolveState) {
	*s = *snapshot
}

func iosNPMDependency(alias, requested string) (string, string, error) {
	if !strings.HasPrefix(requested, "npm:") {
		return alias, requested, nil
	}
	spec := strings.TrimPrefix(requested, "npm:")
	name := Name(spec)
	if name == "" || !pkgName.MatchString(name) {
		return "", "", fmt.Errorf("unsupported npm alias %q", requested)
	}
	version := strings.TrimPrefix(spec, name)
	version = strings.TrimPrefix(version, "@")
	if version == "" {
		version = "latest"
	}
	return name, version, nil
}

func iosFetchNPM(ctx context.Context, name, suffix string, limit int64) ([]byte, error) {
	return iosRetryDownload(ctx, http.DefaultClient.Timeout, func(ctx context.Context) ([]byte, error) {
		data, err := fetchNPM(ctx, name, suffix, limit+1)
		if int64(len(data)) > limit {
			return nil, errors.New("npm metadata exceeds its download limit")
		}
		return data, err
	})
}

func iosNPMResolveMetadata(ctx context.Context, name, wanted string) ([]byte, string, error) {
	if wanted == "" || strings.EqualFold(wanted, "latest") {
		wanted = "latest"
	}
	base := "/" + npmPath(name)
	if exactVersion.MatchString(wanted) || wanted == "latest" {
		data, err := iosFetchNPM(ctx, name, base+"/"+url.PathEscape(wanted), 6<<20)
		if err == nil {
			var v iosNPMPackageVersion
			if json.Unmarshal(data, &v) == nil && v.Version != "" {
				if wanted != "latest" && wanted != v.Version {
					return nil, "", errors.New("incorrect npm version")
				}
				if v.Dist.Tarball != "" {
					return data, v.Version, nil
				}
				if wanted == "latest" && exactVersion.MatchString(v.Version) {
					wanted = v.Version
					if data, err = iosFetchNPM(ctx, name, base+"/"+wanted, 6<<20); err == nil {
						return data, wanted, nil
					}
				}
			}
		} else if !errors.Is(err, errNotFound) {
			return nil, "", err
		}
	}
	data, err := iosFetchNPM(ctx, name, base, 18<<20)
	if err != nil {
		return nil, "", err
	}
	var document iosNPMRegistryDocument
	if err := json.Unmarshal(data, &document); err != nil {
		return nil, "", err
	}
	if !iosNPMIsRange(wanted) {
		if !exactVersion.MatchString(wanted) {
			tagged := document.DistTags[wanted]
			if !exactVersion.MatchString(tagged) {
				return nil, "", fmt.Errorf("npm dist-tag %q does not exist", wanted)
			}
			wanted = tagged
		}
		if raw := document.Versions[wanted]; len(raw) > 0 {
			return raw, wanted, nil
		}
		data, err = iosFetchNPM(ctx, name, base+"/"+url.PathEscape(wanted), 6<<20)
		return data, wanted, err
	}
	var selected json.RawMessage
	var best semver.Version
	for version, raw := range document.Versions {
		if !iosNPMVersionMatches(version, wanted) {
			continue
		}
		parsed, parseErr := semver.Parse(version)
		if parseErr != nil {
			continue
		}
		if selected == nil || parsed.GT(best) {
			selected, best = raw, parsed
		}
	}
	if selected == nil {
		return nil, "", fmt.Errorf("no published version satisfies %s", wanted)
	}
	return selected, best.String(), nil
}

func iosNPMIsRange(wanted string) bool {
	if strings.ContainsAny(wanted, "^~!=<>*| ") {
		return true
	}
	parts := strings.Split(wanted, ".")
	for _, part := range parts {
		if part == "x" || part == "X" {
			return true
		}
	}
	return len(parts) < 3 && iosNPMNumeric.MatchString(parts[0])
}

func (s *iosNPMResolveState) addFiles(dir string, files map[string][]byte) error {
	total := s.bytes
	for relative, content := range files {
		destination := path.Join(dir, relative)
		if _, exists := s.files[destination]; exists {
			return fmt.Errorf("npm dependency path collides at %s", destination)
		}
		total += int64(len(content))
	}
	if total > iosNPMExpandedLimit || s.count+len(files) > iosNPMFileLimit {
		return errors.New("npm dependency tree exceeds expanded size limits")
	}
	for relative, content := range files {
		s.files[path.Join(dir, relative)] = content
	}
	s.bytes = total
	s.count += len(files)
	return nil
}

func (s *iosNPMResolveState) install(ctx context.Context, name, wanted, dir string, depth int, top bool) (string, iosNPMPackageVersion, error) {
	if ctx.Err() != nil {
		return "", iosNPMPackageVersion{}, ctx.Err()
	}
	if depth > iosNPMDepthLimit || len(s.installed) >= iosNPMDependencyLimit {
		return "", iosNPMPackageVersion{}, errors.New("npm dependency tree exceeds the iPhone package limit")
	}
	key := name + "@" + wanted
	if version := s.installed[key]; version != "" {
		if sourceDir := s.locations[key]; sourceDir != "" && sourceDir != dir {
			prefix := strings.TrimSuffix(sourceDir, "/") + "/"
			cached := make(map[string][]byte)
			for file, data := range s.files {
				if relative, ok := strings.CutPrefix(file, prefix); ok {
					cached[relative] = data
				}
			}
			if err := s.addFiles(dir, cached); err != nil {
				return "", iosNPMPackageVersion{}, err
			}
		}
		return version, iosNPMPackageVersion{}, nil
	}
	if s.chain[key] {
		return "", iosNPMPackageVersion{}, nil
	}
	tarball, selected, err := iosPackageArchive(ctx, name, wanted, top)
	if err != nil {
		return "", iosNPMPackageVersion{}, fmt.Errorf("cannot resolve npm package %s@%s: %w", name, wanted, err)
	}
	var manifest iosNPMPackageVersion
	files, err := iosNPMTarballFiles(tarball)
	if err != nil {
		return "", iosNPMPackageVersion{}, fmt.Errorf("invalid npm tarball %s@%s: %w", name, selected, err)
	}
	packageManifest, ok := files["package.json"]
	manifest = iosNPMPackageVersion{}
	if !ok || json.Unmarshal(packageManifest, &manifest) != nil || manifest.Name != name || manifest.Version == "" {
		return "", iosNPMPackageVersion{}, fmt.Errorf("npm tarball identity does not match %s", name)
	}
	if manifest.Version != selected {
		return "", iosNPMPackageVersion{}, fmt.Errorf("npm tarball version %s does not match %s", manifest.Version, wanted)
	}
	if top && name == "@magpie-community/page-fingerprint" {
		sum := sha512.Sum512(tarball)
		if base64.StdEncoding.EncodeToString(sum[:]) == "BDLwfxSVxzv1UryMUDIulV8ZpkUm6ge4uJA75doDfl9zKnpZ/6kxPAAYRDcqF47D8D/haba02EqzzNrsw+ejqQ==" {
			s.fingerprint = true
		}
	}
	if err := s.addFiles(dir, files); err != nil {
		return "", iosNPMPackageVersion{}, err
	}
	s.installed[key] = manifest.Version
	s.locations[key] = dir
	if top {
		if _, page := IOSPageEntry(iosNPMManifestMap(packageManifest)); page {
			return manifest.Version, manifest, nil
		}
	}
	s.chain[key] = true
	if err := s.installDependencies(ctx, manifest, name, dir, depth); err != nil {
		return "", iosNPMPackageVersion{}, err
	}
	delete(s.chain, key)
	if top {
		return manifest.Version, manifest, nil
	}
	return manifest.Version, manifest, nil
}

func (s *iosNPMResolveState) installDependencies(ctx context.Context, manifest iosNPMPackageVersion, parentName, dir string, depth int) error {
	dependencies := make(map[string]string, len(manifest.Dependencies)+len(manifest.OptionalDependencies)+len(manifest.PeerDependencies))
	optionalDependencies := make(map[string]bool, len(manifest.OptionalDependencies))
	for dep, constraint := range manifest.Dependencies {
		dependencies[dep] = constraint
	}
	for dep, constraint := range manifest.OptionalDependencies {
		if _, required := dependencies[dep]; !required {
			dependencies[dep] = constraint
			optionalDependencies[dep] = true
		}
	}
	for dep, constraint := range manifest.PeerDependencies {
		if _, optional := manifest.PeerDependenciesMeta[dep]; !optional || !manifest.PeerDependenciesMeta[dep].Optional {
			dependencies[dep] = constraint
			delete(optionalDependencies, dep)
		}
	}
	dependencyNames := make([]string, 0, len(dependencies))
	for dep := range dependencies {
		dependencyNames = append(dependencyNames, dep)
	}
	sort.Strings(dependencyNames)
	for _, dep := range dependencyNames {
		if err := ctx.Err(); err != nil {
			return err
		}
		if !pkgName.MatchString(dep) {
			return fmt.Errorf("unsupported npm dependency name %q", dep)
		}
		actualName, constraint, aliasErr := iosNPMDependency(dep, dependencies[dep])
		if aliasErr != nil {
			if optionalDependencies[dep] {
				continue
			}
			return aliasErr
		}
		depDir := path.Join(dir, "node_modules", dep)
		depKey := actualName + "@" + constraint
		if s.chain[depKey] {
			continue
		}
		before := (*iosNPMResolveState)(nil)
		if optionalDependencies[dep] {
			before = s.clone()
		}
		if _, _, err := s.install(ctx, actualName, constraint, depDir, depth+1, false); err != nil {
			if optionalDependencies[dep] {
				s.restore(before)
				continue
			}
			return fmt.Errorf("dependency %s required by %s@%s: %w", dep, parentName, manifest.Version, err)
		}
	}
	return ctx.Err()
}

func iosNPMVersionMatches(version, constraint string) bool {
	parsed, err := semver.Parse(version)
	if err != nil {
		return false
	}
	constraint = strings.TrimSpace(constraint)
	if constraint == "" || constraint == "*" || strings.EqualFold(constraint, "latest") {
		return parsed.Pre == nil
	}
	if !iosNPMIsRange(constraint) {
		requested, parseErr := semver.Parse(constraint)
		return parseErr == nil && parsed.Compare(requested) == 0
	}
	for _, alternative := range strings.Split(constraint, "||") {
		if iosNPMRangeAlternative(parsed, strings.TrimSpace(alternative)) {
			return true
		}
	}
	return false
}

func iosNPMRangeAlternative(version semver.Version, expression string) bool {
	expression = strings.TrimSpace(expression)
	if expression == "" || expression == "*" || strings.EqualFold(expression, "x") {
		return version.Pre == nil
	}
	if left, right, ok := strings.Cut(expression, " - "); ok {
		return iosNPMRangeAlternative(version, ">="+left) && iosNPMRangeAlternative(version, "<="+right)
	}
	for _, part := range strings.Fields(expression) {
		if !iosNPMRangePart.MatchString(part) {
			return false
		}
		match := iosNPMRangePart.FindStringSubmatch(part)
		op, value := match[1], match[2]
		if op == "^" || op == "~" {
			lower, upper, ok := iosNPMBounds(op, value)
			if !ok || version.LT(lower) || !version.LT(upper) {
				return false
			}
			continue
		}
		if strings.ContainsAny(value, "xX*") || strings.Count(strings.SplitN(value, "-", 2)[0], ".") < 2 {
			lower, upper, ok := iosNPMWildcardBounds(value)
			if !ok || !iosNPMPartialMatches(version, op, lower, upper) {
				return false
			}
			continue
		}
		required, err := semver.Parse(value)
		if err != nil || !iosNPMCompare(version, op, required) {
			return false
		}
	}
	return version.Pre == nil || strings.Contains(expression, "-")
}

func iosNPMPartialMatches(version semver.Version, op string, lower semver.Version, upper *semver.Version) bool {
	atOrAboveLower := !version.LT(lower)
	belowUpper := upper == nil || version.LT(*upper)
	switch op {
	case "<":
		return version.LT(lower)
	case "<=":
		return belowUpper
	case ">":
		return upper != nil && !version.LT(*upper)
	case ">=":
		return atOrAboveLower
	case "!=":
		return !atOrAboveLower || !belowUpper
	default:
		return atOrAboveLower && belowUpper
	}
}

func iosNPMCompare(version semver.Version, op string, required semver.Version) bool {
	cmp := version.Compare(required)
	switch op {
	case ">":
		return cmp > 0
	case ">=":
		return cmp >= 0
	case "<":
		return cmp < 0
	case "<=":
		return cmp <= 0
	case "!=":
		return cmp != 0
	case "!":
		return cmp != 0
	default:
		return cmp == 0
	}
}

func iosNPMBounds(operator, raw string) (semver.Version, semver.Version, bool) {
	parts := strings.SplitN(raw, "-", 2)
	core := strings.Split(parts[0], ".")
	if len(core) == 0 || len(core) > 3 {
		return semver.Version{}, semver.Version{}, false
	}
	values := [3]uint64{}
	for i, value := range core {
		if value == "" || value == "x" || value == "X" || value == "*" {
			break
		}
		n, err := strconv.ParseUint(value, 10, 64)
		if err != nil {
			return semver.Version{}, semver.Version{}, false
		}
		values[i] = n
	}
	lower, err := semver.Parse(fmt.Sprintf("%d.%d.%d", values[0], values[1], values[2]))
	if len(parts) == 2 {
		lower, err = semver.Parse(strings.Join(core, ".") + "-" + parts[1])
	}
	if err != nil {
		return semver.Version{}, semver.Version{}, false
	}
	upper := values
	if operator == "~" {
		if len(core) == 1 {
			upper[0]++
			upper[1], upper[2] = 0, 0
		} else {
			upper[1]++
			upper[2] = 0
		}
	} else if len(core) == 1 || values[0] > 0 {
		upper[0]++
		upper[1], upper[2] = 0, 0
	} else if values[1] > 0 || len(core) == 2 {
		upper[1]++
		upper[2] = 0
	} else {
		upper[2]++
	}
	bound, err := semver.Parse(fmt.Sprintf("%d.%d.%d", upper[0], upper[1], upper[2]))
	return lower, bound, err == nil
}

func iosNPMWildcardBounds(raw string) (semver.Version, *semver.Version, bool) {
	parts := strings.Split(raw, ".")
	values := [3]uint64{}
	for i := 0; i < len(parts) && i < 3; i++ {
		if parts[i] == "x" || parts[i] == "X" || parts[i] == "*" {
			break
		}
		n, err := strconv.ParseUint(parts[i], 10, 64)
		if err != nil {
			return semver.Version{}, nil, false
		}
		values[i] = n
	}
	lower, err := semver.Parse(fmt.Sprintf("%d.%d.%d", values[0], values[1], values[2]))
	if err != nil {
		return semver.Version{}, nil, false
	}
	if len(parts) >= 3 && parts[2] != "x" && parts[2] != "X" && parts[2] != "*" {
		return lower, nil, true
	}
	upper := values
	if len(parts) <= 1 || parts[1] == "x" || parts[1] == "X" || parts[1] == "*" {
		upper[0]++
		upper[1], upper[2] = 0, 0
	} else {
		upper[1]++
		upper[2] = 0
	}
	bound, err := semver.Parse(fmt.Sprintf("%d.%d.%d", upper[0], upper[1], upper[2]))
	return lower, &bound, err == nil
}

func iosNPMTarball(ctx context.Context, packageName string, dist iosNPMDist) ([]byte, error) {
	if dist.Tarball == "" || len(dist.Tarball) > 2048 {
		return nil, errors.New("package metadata has no tarball")
	}
	target, err := url.Parse(dist.Tarball)
	if err != nil || target.Scheme != "https" || target.Host == "" || target.User != nil || target.Fragment != "" {
		return nil, errors.New("package tarball URL is invalid")
	}
	base, token, official := npmBase(packageName)
	registry, _ := url.Parse(base)
	if !official && !strings.EqualFold(target.Host, registry.Host) {
		token = ""
	}
	requestContext := netproxy.Downloads(ctx)
	request, err := http.NewRequestWithContext(requestContext, http.MethodGet, target.String(), nil)
	if err != nil {
		return nil, err
	}
	request.Header.Set("User-Agent", "magpie-ios")
	if token != "" {
		request.Header.Set("Authorization", "Bearer "+token)
	}
	client := *http.DefaultClient
	client.CheckRedirect = func(request *http.Request, via []*http.Request) error {
		if len(via) >= 10 {
			return errors.New("stopped after 10 redirects")
		}
		if request.URL.Host != via[0].URL.Host {
			request.Header.Del("Authorization")
		}
		return nil
	}
	data, err := iosGetPackage(&client, request, iosNPMPackageLimit, "tarball server returned", "compressed npm package exceeds 20 MiB")
	if err != nil {
		return nil, err
	}
	if err := iosNPMVerifyIntegrity(data, dist); err != nil {
		return nil, err
	}
	return data, nil
}

func iosNPMVerifyIntegrity(data []byte, dist iosNPMDist) error {
	if dist.Integrity != "" {
		for _, item := range strings.Fields(dist.Integrity) {
			algorithm, encoded, ok := strings.Cut(item, "-")
			if !ok || algorithm != "sha512" && algorithm != "sha384" && algorithm != "sha256" && algorithm != "sha1" {
				continue
			}
			expected, err := base64.StdEncoding.DecodeString(strings.Split(encoded, "?")[0])
			if err != nil {
				continue
			}
			var actual []byte
			switch algorithm {
			case "sha512":
				sum := sha512.Sum512(data)
				actual = sum[:]
			case "sha384":
				sum := sha512.Sum384(data)
				actual = sum[:]
			case "sha256":
				sum := sha256.Sum256(data)
				actual = sum[:]
			case "sha1":
				sum := sha1.Sum(data)
				actual = sum[:]
			}
			if bytes.Equal(actual, expected) {
				return nil
			}
		}
		return errors.New("npm package integrity check failed")
	}
	if dist.Shasum != "" {
		expected, err := hex.DecodeString(dist.Shasum)
		if err != nil {
			return errors.New("npm package checksum is invalid")
		}
		sum := sha1.Sum(data)
		if !bytes.Equal(sum[:], expected) {
			return errors.New("npm package checksum verification failed")
		}
		return nil
	}
	return errors.New("npm package has no integrity checksum")
}

func iosFinishTarball(reader *gzip.Reader) error {
	n, err := io.Copy(io.Discard, io.LimitReader(reader, iosNPMExpandedLimit+1))
	if err != nil {
		return err
	}
	if n > iosNPMExpandedLimit {
		return errors.New("package archive has excessive trailing data")
	}
	return nil
}

func iosNPMTarballFiles(data []byte) (map[string][]byte, error) {
	reader, err := gzip.NewReader(bytes.NewReader(data))
	if err != nil {
		return nil, err
	}
	defer reader.Close()
	archive := tar.NewReader(reader)
	files := map[string][]byte{}
	var expanded int64
	for {
		header, nextErr := archive.Next()
		if nextErr == io.EOF {
			break
		}
		if nextErr != nil {
			return nil, nextErr
		}
		if header.Typeflag == tar.TypeDir || header.Typeflag == tar.TypeXGlobalHeader {
			continue
		}
		if header.Typeflag != tar.TypeReg && header.Typeflag != tar.TypeRegA {
			return nil, fmt.Errorf("npm tarball contains an unsupported file type: %s", header.Name)
		}
		clean := path.Clean(strings.TrimPrefix(header.Name, "./"))
		if !filepath.IsLocal(filepath.FromSlash(clean)) {
			return nil, errors.New("npm tarball contains a path outside its package")
		}
		first, relative, ok := strings.Cut(clean, "/")
		if !ok || first != "package" || relative == "" || strings.HasPrefix(relative, "../") {
			return nil, errors.New("npm tarball file path is invalid")
		}
		if _, duplicate := files[relative]; duplicate {
			return nil, errors.New("npm tarball contains duplicate paths")
		}
		if len(files) >= iosNPMFileLimit || header.Size < 0 || header.Size > iosNPMExpandedLimit {
			return nil, errors.New("npm tarball exceeds file limits")
		}
		content, readErr := io.ReadAll(io.LimitReader(archive, iosNPMExpandedLimit+1))
		if readErr != nil {
			return nil, readErr
		}
		if int64(len(content)) != header.Size {
			return nil, errors.New("npm tarball member size is invalid")
		}
		expanded += int64(len(content))
		if expanded > iosNPMExpandedLimit {
			return nil, errors.New("npm tarball expands beyond 30 MiB")
		}
		files[filepath.ToSlash(relative)] = content
	}
	if len(files) == 0 {
		return nil, errors.New("npm tarball contains no regular files")
	}
	if err := iosFinishTarball(reader); err != nil {
		return nil, err
	}
	return files, nil
}

func iosGitTarballFiles(data []byte) (map[string][]byte, error) {
	reader, err := gzip.NewReader(bytes.NewReader(data))
	if err != nil {
		return nil, err
	}
	defer reader.Close()
	archive := tar.NewReader(reader)
	files := map[string][]byte{}
	var archiveRoot string
	var total int64
	for {
		header, err := archive.Next()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return nil, err
		}
		if header.Typeflag == tar.TypeXGlobalHeader {
			continue
		}
		name := strings.TrimPrefix(header.Name, "./")
		if header.Typeflag == tar.TypeDir {
			name = strings.TrimRight(name, "/")
		}
		clean := path.Clean(name)
		if name == "" || clean != name || strings.Contains(name, "\\") || !filepath.IsLocal(name) {
			return nil, errors.New("GitHub archive contains an unsafe path")
		}
		parts := strings.Split(name, "/")
		if archiveRoot == "" {
			archiveRoot = parts[0]
		}
		if parts[0] != archiveRoot {
			return nil, errors.New("GitHub archive contains multiple root directories")
		}
		if clean == archiveRoot {
			if header.Typeflag != tar.TypeDir {
				return nil, errors.New("GitHub archive root is not a directory")
			}
			continue
		}
		relative := strings.TrimPrefix(clean, archiveRoot+"/")
		if relative == "" || !filepath.IsLocal(relative) {
			return nil, errors.New("GitHub archive contains an unsafe file path")
		}
		if header.Typeflag == tar.TypeDir {
			continue
		}
		if header.Typeflag != tar.TypeReg && header.Typeflag != tar.TypeRegA {
			return nil, errors.New("GitHub archive contains a link or special file")
		}
		if header.Size < 0 || header.Size > iosNPMExpandedLimit || total+header.Size > iosNPMExpandedLimit || len(files) >= iosNPMFileLimit {
			return nil, errors.New("GitHub package exceeds expanded size limits")
		}
		content, err := io.ReadAll(io.LimitReader(archive, header.Size+1))
		if err != nil || int64(len(content)) != header.Size {
			return nil, errors.New("GitHub archive entry size is invalid")
		}
		if _, exists := files[relative]; exists {
			return nil, errors.New("GitHub archive contains duplicate files")
		}
		total += int64(len(content))
		files[relative] = content
	}
	if archiveRoot == "" || len(files) == 0 {
		return nil, errors.New("GitHub archive is empty")
	}
	if err := iosFinishTarball(reader); err != nil {
		return nil, err
	}
	return files, nil
}

func iosNPMModuleEntry(manifest map[string]json.RawMessage, files map[string][]byte) string {
	if entry, ok := IOSPageEntry(manifest); ok {
		return entry
	}
	if entry, only := IOSMiddlewareEntry(manifest, files); only {
		return entry
	}
	var exports map[string]json.RawMessage
	var exported string
	if value := manifest["exports"]; len(value) != 0 {
		_ = json.Unmarshal(value, &exports)
		_ = json.Unmarshal(value, &exported)
	}
	if value := iosNPMExport(exports["./server"]); value != "" {
		return value
	}
	if value := iosNPMString(manifest["main"]); value != "" {
		return value
	}
	if value := iosNPMExport(exports["."]); value != "" {
		return value
	}
	if exported != "" {
		return exported
	}
	for _, file := range []string{"index.ts", "index.js", "index.mjs", "index.cjs"} {
		if _, ok := files[file]; ok {
			return file
		}
	}
	return ""
}

func IOSMiddlewareEntry(manifest map[string]json.RawMessage, files map[string][]byte) (string, bool) {
	var metadata struct {
		Main    string          `json:"main"`
		Exports json.RawMessage `json:"exports"`
		Magpie  struct {
			Middleware string `json:"middleware"`
			Gateway    string `json:"gateway"`
		} `json:"magpie"`
	}
	b, err := json.Marshal(manifest)
	if err != nil || json.Unmarshal(b, &metadata) != nil || strings.TrimSpace(metadata.Main) != "" || len(metadata.Exports) != 0 && string(metadata.Exports) != "null" {
		return "", false
	}
	entry := strings.TrimSpace(metadata.Magpie.Middleware)
	if entry == "" {
		entry = strings.TrimSpace(metadata.Magpie.Gateway)
	}
	entry = strings.TrimPrefix(entry, "./")
	clean, err := safeIOSPackagePath(entry)
	if err != nil || clean != entry {
		return "", false
	}
	if _, ok := files[entry]; !ok {
		return "", false
	}
	return entry, true
}

func iosNPMString(raw json.RawMessage) string {
	var value string
	if json.Unmarshal(raw, &value) == nil {
		return strings.TrimSpace(value)
	}
	return ""
}

func iosNPMExport(raw json.RawMessage) string {
	if value := iosNPMString(raw); value != "" {
		return value
	}
	var conditions map[string]json.RawMessage
	if json.Unmarshal(raw, &conditions) != nil {
		return ""
	}
	for _, condition := range []string{"import", "node", "default", "require"} {
		if value := iosNPMString(conditions[condition]); value != "" {
			return value
		}
	}
	return ""
}

func IOSPluginModules(middleware bool) []string {
	modules := []string{"@opencode-ai/plugin", "@opencode-ai/plugin/bun/node:crypto", "bun"}
	addNode := func(names ...string) {
		for _, name := range names {
			modules = append(modules, name, "node:"+name)
		}
	}
	if middleware {
		addNode("crypto", "http")
	} else {
		addNode(iosWorkerNodeModules[:]...)
		addNode("child_process")
	}
	return modules
}

func IOSModuleSource(source, relative string, loader api.Loader) (string, error) {
	if loader == api.LoaderJSON || loader == api.LoaderCSS || !(strings.Contains(source, "import.meta") || strings.Contains(source, "__dirname") || strings.Contains(source, "__filename")) {
		return source, nil
	}
	file := "/package/" + relative
	uri := (&url.URL{Scheme: "file", Path: file}).String()
	quote := func(s string) string { data, _ := json.Marshal(s); return string(data) }
	result := api.Transform(source, api.TransformOptions{Sourcefile: relative, Loader: loader, TsconfigRaw: "{}", Define: map[string]string{"import.meta.url": quote(uri), "import.meta.dirname": quote(path.Dir(file)), "import.meta.filename": quote(file), "__dirname": quote(path.Dir(file)), "__filename": quote(file)}})
	if len(result.Errors) > 0 {
		return "", fmt.Errorf("cannot prepare %s: %s", relative, result.Errors[0].Text)
	}
	return string(result.Code), nil
}

func BuildIOSPluginBundle(staging string, bundle IOSPackageBundle, outputName string) error {
	if bundle.Name == "magpie-gptfree" {
		return errors.New("GPTFree 的动态管理页和桌面文件对话框尚未完成本机适配。请切换到远程实例。")
	}
	if bundle.Name == "" || bundle.Version == "" || len(bundle.Files) == 0 || len(bundle.Files) > iosNPMFileLimit {
		return errors.New("npm package bundle metadata is invalid")
	}
	middlewareEntry, only := IOSMiddlewareEntry(bundle.Manifest, bundle.Files)
	if only {
		if middlewareEntry != bundle.Entry {
			return errors.New("inconsistent middleware entry")
		}
	}
	if _, err := safeIOSPackagePath(outputName); err != nil || (filepath.Ext(outputName) != ".cjs" && filepath.Ext(outputName) != ".js" && filepath.Ext(outputName) != ".mjs") {
		return errors.New("npm bundle output path is invalid")
	}
	for name := range bundle.Files {
		if strings.EqualFold(name, outputName) || strings.EqualFold(name, "package.source.json") {
			return errors.New("reserved output name in package")
		}
	}
	if _, collision := bundle.Files[outputName]; collision {
		return errors.New("npm bundle output path collides with a package file")
	}
	for relative, data := range bundle.Files {
		clean, err := safeIOSPackagePath(relative)
		if err != nil || clean != relative {
			return errors.New("npm package path is invalid")
		}
		if err := os.MkdirAll(filepath.Dir(filepath.Join(staging, filepath.FromSlash(relative))), 0700); err != nil {
			return err
		}
		if err := os.WriteFile(filepath.Join(staging, filepath.FromSlash(relative)), data, 0600); err != nil {
			return err
		}
	}
	if _, page := IOSPageEntry(bundle.Manifest); page {
		return PrepareIOSPage(staging, bundle.Manifest, bundle.Files)
	}
	entry, err := safeIOSPackagePath(strings.TrimPrefix(bundle.Entry, "./"))
	if err != nil {
		return errors.New("npm package entry is invalid")
	}
	result := IOSCompilePackage(staging, entry, outputName, bundle.Files, only)
	if len(result.Errors) != 0 {
		for _, message := range result.Errors {
			if strings.Contains(message.Text, "child_process") {
				return errors.New("此插件依赖 child_process，iOS 本机不能启动桌面子进程。请切换到远程实例。")
			}
		}
		return fmt.Errorf("cannot bundle npm plugin: %s", strings.TrimSpace(result.Errors[0].Text))
	}
	if len(result.OutputFiles) != 1 || len(result.OutputFiles[0].Contents) == 0 || len(result.OutputFiles[0].Contents) > 12<<20 || !utf8.Valid(result.OutputFiles[0].Contents) || bytes.IndexByte(result.OutputFiles[0].Contents, 0) >= 0 {
		return errors.New("bundled npm plugin is empty, invalid or exceeds 12 MiB")
	}
	if err := os.WriteFile(filepath.Join(staging, outputName), result.OutputFiles[0].Contents, 0600); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(staging, "package.source.json"), bundle.ManifestData, 0600); err != nil {
		return err
	}
	metadata := make(map[string]json.RawMessage, len(bundle.Manifest)+2)
	for key, value := range bundle.Manifest {
		if key != "main" && key != "exports" {
			metadata[key] = value
		}
	}
	moduleType, err := json.Marshal("commonjs")
	if err != nil {
		return err
	}
	metadata["type"] = moduleType
	if only {
		metadata["type"] = json.RawMessage(`"module"`)
		var magpie map[string]json.RawMessage
		if json.Unmarshal(metadata["magpie"], &magpie) != nil {
			return errors.New("npm middleware metadata is invalid")
		}
		middleware, err := json.Marshal("./" + filepath.ToSlash(outputName))
		if err != nil {
			return err
		}
		magpie["middleware"] = middleware
		updated, err := json.Marshal(magpie)
		if err != nil {
			return err
		}
		metadata["magpie"] = updated
	} else {
		main, err := json.Marshal("./" + filepath.ToSlash(outputName))
		if err != nil {
			return err
		}
		metadata["main"] = main
		exports, err := json.Marshal(map[string]string{".": "./" + filepath.ToSlash(outputName), "./server": "./" + filepath.ToSlash(outputName)})
		if err != nil {
			return err
		}
		metadata["exports"] = exports
	}
	generatedManifest, err := json.MarshalIndent(metadata, "", "  ")
	if err != nil {
		return errors.New("cannot generate bundled npm manifest")
	}
	generatedManifest = append(generatedManifest, '\n')
	if len(generatedManifest) > 1<<20 {
		return errors.New("generated npm manifest exceeds 1 MiB")
	}
	if err := os.WriteFile(filepath.Join(staging, "package.json"), generatedManifest, 0600); err != nil {
		return err
	}
	return nil
}

func safeIOSPackagePath(value string) (string, error) {
	if value == "" || strings.ContainsAny(value, "\\:") || strings.IndexByte(value, 0) >= 0 || !filepath.IsLocal(filepath.FromSlash(value)) || path.Clean(value) != value {
		return "", errors.New("package path is invalid")
	}
	for _, part := range strings.Split(value, "/") {
		if part == "" || part == "." || part == ".." {
			return "", errors.New("package path is invalid")
		}
	}
	return value, nil
}

func IOSNPMBundleDigest(bundle IOSPackageBundle) string {
	names := make([]string, 0, len(bundle.Files))
	for name := range bundle.Files {
		names = append(names, name)
	}
	sort.Strings(names)
	hash := sha256.New()
	for _, name := range names {
		_, _ = hash.Write([]byte(name))
		_, _ = hash.Write([]byte{0})
		_, _ = hash.Write(bundle.Files[name])
		_, _ = hash.Write([]byte{0})
	}
	_, _ = hash.Write([]byte(bundle.Name + "@" + bundle.Version))
	return hex.EncodeToString(hash.Sum(nil))
}

func IOSCompilePackage(staging, entry, outputName string, files map[string][]byte, only bool) api.BuildResult {
	format := api.FormatCommonJS
	if only {
		format = api.FormatESModule
	}
	staging, err := filepath.Abs(staging)
	if err != nil {
		return api.BuildResult{Errors: []api.Message{{Text: err.Error()}}}
	}
	stagingRoot, err := filepath.EvalSymlinks(staging)
	if err != nil {
		return api.BuildResult{Errors: []api.Message{{Text: err.Error()}}}
	}
	pluginFiles := api.Plugin{Name: "ios-npm-package", Setup: func(build api.PluginBuild) {
		build.OnLoad(api.OnLoadOptions{Filter: ".*", Namespace: "file"}, func(args api.OnLoadArgs) (api.OnLoadResult, error) {
			file := args.Path
			if !filepath.IsAbs(file) {
				file = filepath.Join(stagingRoot, file)
			}
			file, err := filepath.Abs(file)
			if err != nil {
				return api.OnLoadResult{}, errors.New("npm module path is invalid")
			}
			file, err = filepath.EvalSymlinks(file)
			if err != nil {
				return api.OnLoadResult{}, errors.New("npm module path cannot be normalized")
			}
			relative, err := filepath.Rel(stagingRoot, file)
			if err != nil || relative == ".." || strings.HasPrefix(relative, ".."+string(filepath.Separator)) || filepath.IsAbs(relative) {
				return api.OnLoadResult{}, errors.New("npm module leaves package directory")
			}
			relative = filepath.ToSlash(relative)
			content, ok := files[relative]
			if !ok {
				return api.OnLoadResult{}, fmt.Errorf("npm module was not verified: %s", relative)
			}
			loader := api.LoaderJS
			switch strings.ToLower(filepath.Ext(relative)) {
			case ".ts", ".mts", ".cts":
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
			sourceText := string(content)
			if !only {
				sourceText, err = IOSModuleSource(sourceText, relative, loader)
				if err != nil {
					return api.OnLoadResult{}, err
				}
			}
			return api.OnLoadResult{Contents: &sourceText, Loader: loader, ResolveDir: filepath.Dir(file)}, nil
		})
	}}
	return api.Build(api.BuildOptions{
		AbsWorkingDir: staging,
		EntryPoints:   []string{filepath.FromSlash(entry)},
		Outfile:       filepath.Join(staging, outputName),
		Bundle:        true,
		Write:         false,
		Format:        format,
		TsconfigRaw:   "{}",
		Platform:      api.PlatformNeutral,
		Target:        api.ES2020,
		MainFields:    []string{"module", "main"},
		External:      IOSPluginModules(only),
		Plugins:       []api.Plugin{pluginFiles},
	})
}
