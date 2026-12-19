package plugin

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"

	"github.com/yetone/magpie/internal/settings"
)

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

func IOSWindowPackages(entries []Entry) (map[string]string, error) {
	var roots map[string]string
	var mapping iosNPMRegistryMap
	for _, e := range entries {
		if e.Off || IsPath(e.Spec) {
			continue
		}
		if roots == nil {
			var err error
			if mapping, err = readIOSRegistry(); err != nil {
				return nil, err
			}
			roots = make(map[string]string, len(entries))
		}
		if root, _ := mapping.resolve(e.Spec); root != "" {
			roots[e.Spec] = root
		}
	}
	return roots, nil
}
