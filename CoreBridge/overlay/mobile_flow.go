package plugin

import (
	"encoding/hex"
	"os"
	"path/filepath"
	"strings"

	"github.com/yetone/magpie/internal/settings"
)

func mobileHookEntry(spec string) string {
	if MobileKind(spec) == "hooks" && mobileFile(spec) {
		return spec
	}
	target := Target(spec)
	hook := Gateway(target)
	rel, err := filepath.Rel(target, hook)
	if err != nil || !filepath.IsLocal(rel) || !filepath.IsAbs(hook) || !mobileBundleHookFile(hook) {
		return ""
	}
	return hook
}

func mobileBundleHookFile(file string) bool {
	base := filepath.Join(settings.Dir(), "ios-plugins")
	if !filepath.IsAbs(base) || !filepath.IsAbs(file) {
		return false
	}
	rel, err := filepath.Rel(base, file)
	if err != nil || rel == "." || filepath.IsAbs(rel) || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return false
	}
	parts := strings.Split(rel, string(filepath.Separator))
	if len(parts) < 2 || !strings.HasPrefix(parts[0], "bundle-") || len(strings.TrimPrefix(parts[0], "bundle-")) != 64 {
		return false
	}
	if _, err := hex.DecodeString(strings.TrimPrefix(parts[0], "bundle-")); err != nil {
		return false
	}
	rootInfo, err := os.Lstat(base)
	if err != nil || !rootInfo.IsDir() || rootInfo.Mode()&os.ModeSymlink != 0 {
		return false
	}
	for i := 0; i < len(parts)-1; i++ {
		current := filepath.Join(append([]string{base}, parts[:i+1]...)...)
		info, statErr := os.Lstat(current)
		if statErr != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
			return false
		}
	}
	info, err := os.Lstat(file)
	if err != nil || !info.Mode().IsRegular() || info.Mode()&os.ModeSymlink != 0 || info.Size() < 1 || info.Size() > 2*mobileLimit {
		return false
	}
	ext := strings.ToLower(filepath.Ext(file))
	return ext == ".js" || ext == ".mjs"
}
