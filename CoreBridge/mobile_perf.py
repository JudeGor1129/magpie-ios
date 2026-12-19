from pathlib import Path


def apply(root: Path) -> None:
  library = root / "internal/library"

  def patch(file: str, start: str, end: str, replacement: str) -> None:
    path = library / file
    text = path.read_text()
    if text.count(start) != 1:
      raise RuntimeError(f"Expected one {start!r} in {path}")
    left, _, right = text.partition(start)
    if end:
      right = right[right.index(end):]
    path.write_text(left + replacement + right)

  patch("skillnew.go", "\tvar dirs []string", "", '''\tdirs := []string{}
	prefix := base + "/"
	flat := true
entries:''')
  patch("skillnew.go", 'strings.CutPrefix(dir, base+"/")', "", "strings.CutPrefix(dir, prefix)")
  patch("skillnew.go", "\t\tparts := []string{}", "\t\tdirs = append(dirs, dir)", '''\t\tvar levels [4]string
		parts := levels[:0]
		for part := range strings.SplitSeq(rel, "/") {
			if len(parts) == len(levels) || part == "node_modules" {
				continue entries
			}
			parts = append(parts, part)
		}
		if !hiddenThroughSkills(parts) {
			continue
		}
		flat = flat && rel != "" && len(parts) == 1
''')
  patch("skillnew.go", "\tcollection := func(o string) bool {", "\n}", '''\tif flat {
		return slices.Compact(dirs)
	}
	parent := func(d string) string {
		return d[:max(0, strings.LastIndexByte(d, '/'))]
	}
	children := make(map[string]int, len(dirs))
	for _, d := range dirs {
		if d != "" && strings.LastIndexByte(d, '/') != 0 {
			children[parent(d)]++
		}
	}
	out := dirs[:0]
next:
	for _, d := range dirs {
		for p := d; p != "" && p != base; {
			p = parent(p)
			if children[p] < 0 {
				continue next
			}
		}
		out = append(out, d)
		if children[d] < 2 {
			children[d] = -1
		}
	}
	return unhiddenFirst(out, func(d string) string { return d }, slash.Base)''')
  patch("skills.go", "\treturn unhiddenFirst(out, func(c Candidate)", "\n}", '''\treturn unhiddenFirst(out, func(c Candidate) string { return c.Path },
		func(c Candidate) string { return c.Name }, func(c Candidate) string { return lastPart(c.Path) })''')
  patch("skills.go", "func unhiddenFirst[T any](list []T, path func(T) string, same func(a, b T) bool)", "",
        "func unhiddenFirst[T any](list []T, path func(T) string, keys ...func(T) string)")
  patch("skills.go", "\tout := make([]T, 0, len(list))", "\n}", '''\tdrop := make([]bool, len(list))
	best := make(map[string]int, len(list))
	for _, key := range keys {
		clear(best)
		for i, c := range list {
			k := key(c)
			if j, ok := best[k]; ok {
				if before(list[j], j, c, i) {
					drop[i] = true
					continue
				}
				drop[j] = true
			}
			best[k] = i
		}
	}
	out := make([]T, 0, len(list))
	for i, c := range list {
		if !drop[i] {
			out = append(out, c)
		}
	}
	return out''')
  patch("market.go", "\tvar out []MarketServer", "\t\tfound, ferr := searchWords(q)", '''\tvar out []MarketServer
	var at map[string]int
	var err error
	if q == "" || addr != "" {
		featured, popular := featuredServers(), popularServers()
		n := 0
		if q == "" {
			n = len(featured) + len(popular)
		}
		out = make([]MarketServer, 0, n)
		at = make(map[string]int, n)
		add := func(list []MarketServer, filter bool) {
			for i := range list {
				m := &list[i]
				if filter && addrScore(addr, m.addrs) <= 0 {
					continue
				}
				k := serverKey(&m.server)
				if _, ok := at[k]; ok {
					continue
				}
				at[k] = len(out)
				out = append(out, *m)
				if filter {
					out[len(out)-1].Match = true
				}
			}
		}
		add(featured, addr != "")
		add(popular, addr != "")
		if addr != "" {
			found, ferr := searchAt(raw, addr)
			err = ferr
			add(found, false)
		}
	} else {
''')
  patch("market.go", "\tif out == nil {\n\t\tout = []MarketServer{}", "\treturn out, err", '''\tif l, lerr := loadLocked(); lerr == nil && len(out) > 0 {
		if at == nil && len(l.MCP) > 0 {
			at = make(map[string]int, len(out))
			for i := range out {
				at[serverKey(&out[i].server)] = i
			}
		}
		for i := range out {
			out[i].Have = ""
		}
		for _, s := range slices.Backward(l.MCP) {
			if i, ok := at[serverKey(s)]; ok {
				out[i].Have = s.Name
			}
		}
	}
''')
