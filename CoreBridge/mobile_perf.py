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

  patch("skillnew.go", "\tcollection := func(o string) bool {", "\n}", '''\tparent := func(d string) string { return d[:max(0, strings.LastIndexByte(d, '/'))] }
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
	for _, key := range keys {
		best := make(map[string]int, len(list))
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
  patch("market.go", '''\tif l, lerr := loadLocked(); lerr == nil {
		for i := range out {
			out[i].Have = l.haveServer(&out[i].server)
		}
	}''', "", '''\tif l, lerr := loadLocked(); lerr == nil && len(out) > 0 {
		if len(l.MCP) == 0 {
			for i := range out {
				out[i].Have = ""
			}
		} else {
			have := make(map[string]string, len(l.MCP))
			for _, s := range slices.Backward(l.MCP) {
				have[serverKey(s)] = s.Name
			}
			for i := range out {
				out[i].Have = have[serverKey(&out[i].server)]
			}
		}
	}''')
