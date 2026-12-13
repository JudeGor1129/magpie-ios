package library

import (
	"encoding/json"
	"fmt"
	slash "path"
	"reflect"
	"runtime"
	"slices"
	"sort"
	"strings"
	"testing"
	"time"
)

func mobilePair[T any](t *testing.T, name string, batch int, baseline, production func() T) {
	t.Helper()
	want := baseline()
	if !reflect.DeepEqual(want, production()) {
		t.Fatalf("%s returned different results", name)
	}
	measure := func(f func() T) (int64, uint64) {
		runtime.GC()
		var a, b runtime.MemStats
		runtime.ReadMemStats(&a)
		var got T
		start := time.Now()
		for range batch {
			got = f()
			runtime.KeepAlive(got)
		}
		ns := time.Since(start).Nanoseconds()
		runtime.ReadMemStats(&b)
		if !reflect.DeepEqual(want, got) {
			t.Fatalf("%s result changed during timing", name)
		}
		return ns, b.TotalAlloc - a.TotalAlloc
	}
	for i := -2; i < 12; i++ {
		var ns [2]int64
		var alloc [2]uint64
		for j := range 2 {
			side := (i + j) & 1
			ns[side], alloc[side] = measure([2]func() T{baseline, production}[side])
		}
		if i >= 0 {
			t.Logf("mobile-sample %s %d %d %d %d %d %d", name, i, batch, ns[0], ns[1], alloc[0], alloc[1])
		}
	}
}

func TestMobileListParity(t *testing.T) {
	paths := []string{"", "x", "x/nested", "y", "z", "z/a", "z/b", "z/a/sub", "other/b", ".tool/skills/b", "node_modules/p", "hidden/.bad/f", "deep/a/b/c/d"}
	var tree gitTree
	for _, d := range paths {
		tree.Tree = append(tree.Tree, gitEntry{Type: "blob", Path: slash.Join(d, "SKILL.md")})
	}
	for _, base := range []string{"", "x", "z", "other", "absent"} {
		if !reflect.DeepEqual(originalDirs(&tree, base), skillDirsIn(&tree, base)) {
			t.Fatalf("directory mismatch under %q", base)
		}
	}
	items := []Candidate{{Name: "x", Path: ".app/skills/a"}, {Name: "x", Path: "p/b"}, {Name: "y", Path: "b"}, {Name: "z", Path: "other/a"}}
	pathOf := func(c Candidate) string { return c.Path }
	name := func(c Candidate) string { return c.Name }
	leaf := func(c Candidate) string { return lastPart(c.Path) }
	for range len(items) {
		want := originalUnhidden(items, pathOf, func(a, b Candidate) bool { return name(a) == name(b) || leaf(a) == leaf(b) })
		if !reflect.DeepEqual(want, unhiddenFirst(items, pathOf, name, leaf)) {
			t.Fatal("candidate mismatch")
		}
		items = append(items[1:], items[0])
	}
}

func TestMobileLibraryTimings(t *testing.T) {
	sandbox(t)
	var entries []skillsShEntry
	if err := json.Unmarshal(skillsSnapshot(), &entries); err != nil {
		t.Fatal(err)
	}
	var tree, grouped gitTree
	byRepo := map[string]*gitTree{}
	var repos []*gitTree
	seen := map[string]bool{}
	for _, e := range entries {
		if e.SkillID == "" || strings.Contains(e.SkillID, "/") {
			continue
		}
		blob := gitEntry{Type: "blob", Path: "skills/" + e.SkillID + "/SKILL.md"}
		if !seen[e.SkillID] {
			seen[e.SkillID] = true
			tree.Tree = append(tree.Tree, blob)
		}
		if byRepo[e.Source] == nil {
			byRepo[e.Source] = &gitTree{}
			repos = append(repos, byRepo[e.Source])
		}
		g := byRepo[e.Source]
		g.Tree = append(g.Tree, blob)
		grouped.Tree = append(grouped.Tree, blob)
	}
	bySource := func(f func(*gitTree, string) []string) [][]string {
		out := make([][]string, len(repos))
		for i, g := range repos {
			out[i] = f(g, "skills")
		}
		return out
	}
	mobilePair(t, fmt.Sprintf("skillDirsIn-%d-in-%d-repos", len(grouped.Tree), len(repos)), 2,
		func() [][]string { return bySource(originalDirs) },
		func() [][]string { return bySource(skillDirsIn) })
	if len(tree.Tree) < 196 {
		t.Fatal("missing skills snapshot")
	}
	sort.Slice(tree.Tree, func(i, j int) bool { return tree.Tree[i].Path < tree.Tree[j].Path })
	for _, n := range []int{32, 196, len(tree.Tree)} {
		sample := &gitTree{Tree: tree.Tree[:n]}
		mobilePair(t, fmt.Sprintf("skillDirsIn-%d", n), max(1, 512/n),
			func() []string { return originalDirs(sample, "skills") },
			func() []string { return skillDirsIn(sample, "skills") })
	}
	market := func(f func(string) ([]MarketServer, error)) []MarketServer {
		results, err := f("")
		if err != nil || len(results) < 128 {
			t.Fatalf("market returned %d entries, error %v", len(results), err)
		}
		return results
	}
	all := market(originalMarket)
	slices.SortStableFunc(all, func(a, b MarketServer) int {
		if a.server.Remote() == b.server.Remote() {
			return 0
		}
		if a.server.Remote() {
			return -1
		}
		return 1
	})
	for _, n := range []int{0, 16, 128, len(all)} {
		l := &Library{}
		for i, m := range all[:n] {
			s := m.server
			s.Name = fmt.Sprintf("server-%04d", i)
			l.MCP = append(l.MCP, &s)
		}
		if err := l.save(); err != nil {
			t.Fatal(err)
		}
		if loaded, err := loadLocked(); err != nil || len(loaded.MCP) != n {
			t.Fatalf("could not load %d servers, error %v", n, err)
		}
		mobilePair(t, fmt.Sprintf("MarketServers-%d-of-%d", n, len(all)), 2,
			func() []MarketServer { return market(originalMarket) },
			func() []MarketServer { return market(MarketServers) })
	}
	first, last := all[0].server, all[0].server
	first.Name, last.Name = "alias-a", "alias-z"
	if err := (&Library{MCP: []*Server{&last, &first}}).save(); err != nil {
		t.Fatal(err)
	}
	got := market(MarketServers)
	i := slices.IndexFunc(got, func(m MarketServer) bool { return m.ID == all[0].ID })
	if !reflect.DeepEqual(got, market(originalMarket)) || i < 0 || got[i].Have != first.Name {
		t.Fatalf("expected first alias %s on %s", first.Name, all[0].ID)
	}
}
