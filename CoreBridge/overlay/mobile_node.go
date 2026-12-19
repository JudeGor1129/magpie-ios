package plugin

import (
	"slices"
	"strings"
)

var iosWorkerNodeModules = [...]string{
	"crypto", "http", "fs", "fs/promises", "os", "path", "path/posix", "url", "buffer", "zlib",
	"module", "net", "util", "util/types", "events", "querystring", "assert", "assert/strict", "process", "timers", "timers/promises", "string_decoder",
}

func iosWorkerBuiltin(name string) bool {
	return name == "bun" || slices.Contains(iosWorkerNodeModules[:], strings.TrimPrefix(name, "node:"))
}
