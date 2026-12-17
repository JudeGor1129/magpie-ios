package plugin

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func iosWorkerFixture(t *testing.T, body string) (string, *mobileVM) {
	t.Helper()
	root := mobileProviderFixture(t, `import {tool} from '@opencode-ai/plugin';import {execFileSync,spawn} from 'node:child_process';export default async function Plugin(){return {tool:{run:tool({description:'run',args:{},execute:async()=>{`+body+`}})}}}`)
	entry, err := AddExact(context.Background(), root)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { iosStopWorkers(root); _ = Remove(context.Background(), entry.Spec) })
	vm, err := mobileOpen(context.Background(), entry.Spec)
	if err != nil {
		t.Fatal(err)
	}
	return root, vm
}

func iosWorkerFile(t *testing.T, root, name, source string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(root, name), []byte(source), 0600); err != nil {
		t.Fatal(err)
	}
}

func TestIOSNPMWorkerExecution(t *testing.T) {
	root, _ := iosWorkerFixture(t, `const out=execFileSync('node',['./job.ts','世界'],{encoding:'utf8'});return {output:out}`)
	if err := os.MkdirAll(filepath.Join(root, "node_modules", "sample-text"), 0700); err != nil {
		t.Fatal(err)
	}
	iosWorkerFile(t, root, "node_modules/sample-text/package.json", `{"main":"message.cjs"}`)
	iosWorkerFile(t, root, "node_modules/sample-text/message.cjs", `module.exports='Hello '`)
	iosWorkerFile(t, root, "helper.js", `import prefix from 'sample-text'; export const text=arg=>prefix+arg`)
	iosWorkerFile(t, root, "job.ts", `import {text} from './helper.js'; const arg:string=process.argv[2]; process.stdout.write(text(arg))`)
	answer, err := mobileRunTool(context.Background(), root, "run", json.RawMessage(`{}`), "test")
	if err != nil || answer.Text != "Hello 世界" {
		t.Fatalf("worker: %q, %v", answer.Text, err)
	}
}

func TestIOSNPMWorkerLoopback(t *testing.T) {
	root, vm := iosWorkerFixture(t, `const s=spawn('node',['server.mjs']);return {output:JSON.stringify([s.url,s.serviceHeaders['X-Magpie-Service']])}`)
	iosWorkerFile(t, root, "server.mjs", `import http from 'node:http'; let calls=0; http.createServer((req,res)=>{res.setHeader('content-type','text/plain');res.end(req.method+':'+req.url+':'+(++calls))}).listen(0,'127.0.0.1')`)
	answer, err := mobileRunTool(context.Background(), root, "run", json.RawMessage(`{}`), "test")
	var addr []string
	if err != nil || json.Unmarshal([]byte(answer.Text), &addr) != nil || len(addr) != 2 || !strings.HasPrefix(addr[0], "http://127.0.0.1:") || addr[1] == "" {
		t.Fatal("no service", err)
	}
	client := &http.Client{Timeout: 3 * time.Second}
	for i := 0; i <= 2; i++ {
		req, err := http.NewRequest("POST", addr[0]+"/test", nil)
		if err != nil {
			t.Fatal(err)
		}
		if i != 0 {
			req.Header.Set("X-Magpie-Service", addr[1])
		}
		resp, err := client.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		b, err := io.ReadAll(resp.Body)
		resp.Body.Close()
		if err != nil || i == 0 && resp.StatusCode != 403 || i > 0 && (resp.StatusCode != 200 || string(b) != fmt.Sprintf("POST:/test:%d", i)) {
			t.Fatalf("response %d: %d %v", i, resp.StatusCode, err)
		}
	}
	if err := SetOff(root, true); err != nil {
		t.Fatal(err)
	}
	if _, err := vm.startWorker("spawn", `["server.mjs"]`); err == nil {
		t.Fatal("disabled plugin started service")
	}
	host := strings.TrimPrefix(addr[0], "http://")
	end := time.Now().Add(2 * time.Second)
	for time.Now().Before(end) {
		ln, err := net.Listen("tcp", host)
		if err == nil {
			ln.Close()
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("listener survived disable")
}

func TestIOSNPMWorkerBoundaries(t *testing.T) {
	root, vm := iosWorkerFixture(t, `return {output:'fixture'}`)
	iosWorkerFile(t, root, "nested.js", `require('node:child_process').spawn('node',['job.js'])`)
	iosWorkerFile(t, root, "job.js", `console.log('ok')`)
	iosWorkerFile(t, root, "lan.js", `require('http').createServer(()=>{}).listen(0,'0.0.0.0')`)
	iosWorkerFile(t, root, "overflow.js", `process.stdout.write('a'.repeat(65537))`)
	if err := os.Symlink(filepath.Join(root, "job.js"), filepath.Join(root, "link.js")); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"../outside.js", "/etc/hosts", "nested.js", "lan.js", "overflow.js", "link.js", "bundle.js"} {
		raw, _ := json.Marshal([]string{name})
		if _, err := vm.startWorker("spawn", string(raw)); err == nil {
			t.Fatalf("allowed %s", name)
		}
	}
	vm.validationOnly = true
	if _, err := vm.startWorker("run", `["job.js"]`); err == nil {
		t.Fatal("executed at install")
	}
}
