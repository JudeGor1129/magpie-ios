package plugin

import (
	"context"
	"testing"
	"time"
)

func TestIOSNPMNodeCryptoVectors(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	vm, err := mobileLoad(ctx, `module.exports.onRequest = async () => {
    const c=require('node:crypto')
    const hex=bytes=>Buffer.from(bytes).toString('hex')
    const check=(actual,expected)=>{if(actual!==expected) throw new Error('crypto mismatch')}
    check(c.createHmac('sha256',Buffer.alloc(20,11)).update('Hi ').update('There').digest('hex'),'b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7')
    check(hex(c.pbkdf2Sync('password','salt',1,32,'sha256')),'120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b')
    check(hex(c.scryptSync('','',32,{N:16,r:1,p:1})),'77d6576238657b203b19ca42c18a0497f16b4844e3074ae8dfdffa3fede21442')
    const key=Buffer.alloc(16),iv=Buffer.alloc(12),data=Buffer.alloc(16)
    const gcm=c.createCipheriv('aes-128-gcm',key,iv)
    const ct=Buffer.concat([gcm.update(data),gcm.final()])
    check(hex(ct),'0388dace60b6a392f328c2b971b2fe78')
    check(hex(gcm.getAuthTag()),'ab6e47d42cec13bdf53a67b21257bddf')
    const clear=c.createDecipheriv('aes-128-gcm',key,iv)
    clear.setAuthTag(gcm.getAuthTag())
    check(hex(Buffer.concat([clear.update(ct),clear.final()])),hex(data))
    const bad=c.createDecipheriv('aes-128-gcm',key,iv)
    bad.setAuthTag(Buffer.alloc(16))
    bad.update(ct)
    let rejected=false
    try { bad.final() } catch { rejected=true }
    if(!rejected) return false
    const k=await c.subtle.importKey('raw',key,'AES-GCM',false,['encrypt'])
    const packet=await c.subtle.encrypt({name:'AES-GCM',iv},k,data)
    check(hex(packet),hex(ct)+hex(gcm.getAuthTag()))
    for (const op of [()=>c.subtle.exportKey('raw',k),()=>c.subtle.decrypt({name:'AES-GCM',iv},k,packet)]) {
      try { await op(); return false } catch {}
    }
    return true
  }`, "")
	if err != nil {
		t.Fatal(err)
	}
	var result struct{ Body bool }
	if err := vm.call(ctx, "onRequest", map[string]any{}, &result); err != nil || !result.Body {
		t.Fatalf("crypto runtime failed: %v", err)
	}
}

func TestIOSNPMNodeCryptoLimits(t *testing.T) {
	vm := &mobileVM{ctx: context.Background()}
	for _, args := range [][]string{
		{"scrypt", "", "", "32", `{"N":16384,"r":8,"p":1,"maxmem":128}`},
		{"scrypt", "", "", "32", `{"N":131072,"r":8,"p":1}`},
		{"pbkdf2", "", "", "1000001", "sha256", "32"},
		{"pbkdf2", "", "", "1000000", "sha256", "4096"},
		{"pbkdf2", "", "", "1", "sha256", "4097"},
	} {
		if _, err := vm.mobileDerive(args[0], func(i int) string { return args[i] }); err == nil {
			t.Fatalf("unbounded %s accepted", args[0])
		}
	}
}
