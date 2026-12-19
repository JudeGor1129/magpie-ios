package plugin

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"

	"github.com/yetone/magpie/internal/lastgood"
	"github.com/yetone/magpie/internal/settings"
	"github.com/yetone/magpie/internal/steady"
)

func iosReadPluginList(path string, _ lastgood.Valid) ([]byte, error) {
	data, err := steady.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		if _, backupErr := os.Stat(lastgood.Bak(path)); !errors.Is(backupErr, os.ErrNotExist) {
			return nil, ErrListUnreadable
		}
	}
	return data, err
}

func iosCurrentBundle(spec string) string {
	if !filepath.IsAbs(spec) || filepath.Clean(spec) != spec {
		return spec
	}
	base := filepath.Join(settings.Dir(), "ios-plugins")
	dir := filepath.Dir(spec)
	if dir == base || !strings.HasSuffix(dir, "/Library/Application Support/Magpie/config/magpie/ios-plugins") {
		return spec
	}
	if !strings.HasSuffix(base, "/Library/Application Support/Magpie/config/magpie/ios-plugins") {
		return spec
	}
	prefix := strings.TrimSuffix(dir, "/Library/Application Support/Magpie/config/magpie/ios-plugins")
	if !strings.HasSuffix(filepath.Dir(prefix), "/Containers/Data/Application") || len(filepath.Base(prefix)) != 36 {
		return spec
	}
	target := filepath.Join(base, filepath.Base(spec))
	info, err := os.Lstat(base)
	if err != nil || !info.IsDir() || iosPackageRootName(target) == "" {
		return spec
	}
	return target
}

func readIOSRegistry() (iosNPMRegistryMap, error) {
	var mapping iosNPMRegistryMap
	raw, err := os.ReadFile(iosNPMRegistryPath())
	if errors.Is(err, os.ErrNotExist) {
		return mapping, nil
	}
	if err != nil {
		return mapping, err
	}
	if json.Unmarshal(raw, &mapping) != nil || mapping.Packages == nil {
		return iosNPMRegistryMap{}, errors.New("iOS package registry is corrupt")
	}
	return mapping, nil
}

func (m iosNPMRegistryMap) resolve(spec string) (string, string) {
	git := IsGit(spec)
	name := ""
	root := m.Specs[spec]
	if !git {
		name = Name(spec)
		if root == "" {
			root = m.Packages[name]
		}
	}
	if root != "" {
		root = iosCurrentBundle(root)
		if pkg := iosPackageRootName(root); pkg != "" && (git || name == pkg) {
			return root, pkg
		}
	}
	return "", ""
}

type IOSCatalog struct {
	Entries    []Entry
	mapping    iosNPMRegistryMap
	loaded     bool
	failure    error
	Incomplete bool
}

func IOSActiveCatalog() (*IOSCatalog, error) {
	list, err := readList()
	if err != nil {
		return &IOSCatalog{}, err
	}
	enabled := make([]Entry, 0, len(list.Plugins))
	for _, entry := range list.Plugins {
		if !entry.Off {
			entry.Options = cloneMap(entry.Options)
			enabled = append(enabled, entry)
		}
	}
	return &IOSCatalog{Entries: enabled}, nil
}

func (c *IOSCatalog) Resolve(spec string) string {
	if IsPath(spec) {
		root := Target(spec)
		if info, err := os.Lstat(root); err != nil || info.Mode()&os.ModeSymlink != 0 || !info.IsDir() && !info.Mode().IsRegular() {
			c.Incomplete = true
			return ""
		}
		return root
	}
	if !c.loaded {
		c.mapping, c.failure = readIOSRegistry()
		c.loaded = true
	}
	root, _ := c.mapping.resolve(spec)
	if root == "" {
		c.Incomplete = true
	}
	return root
}

func IOSWindowPackages(entries []Entry) (map[string]string, error) {
	c := IOSCatalog{}
	roots := make(map[string]string, len(entries))
	for _, e := range entries {
		if e.Off || IsPath(e.Spec) {
			continue
		}
		if root := c.Resolve(e.Spec); root != "" {
			roots[e.Spec] = root
		}
		if c.failure != nil {
			return nil, c.failure
		}
	}
	return roots, nil
}
