package plugin

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/md5"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/sha512"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"hash"
	"strconv"
	"strings"

	"github.com/MoeForge/moejs"
	"golang.org/x/crypto/pbkdf2"
	"golang.org/x/crypto/scrypt"
)

func mobileHashNew(name string) func() hash.Hash {
	switch strings.ToLower(strings.ReplaceAll(name, "-", "")) {
	case "md5":
		return md5.New
	case "sha1":
		return sha1.New
	case "sha256":
		return sha256.New
	case "sha384":
		return sha512.New384
	case "sha512":
		return sha512.New
	}
	return nil
}

func mobileDigest(name string, data []byte) ([]byte, error) {
	create := mobileHashNew(name)
	if create == nil || len(data) > mobileLimit {
		return nil, errMobile
	}
	h := create()
	h.Write(data)
	return h.Sum(nil), nil
}

func mobileDecodeHex(raw string, limit int) ([]byte, error) {
	if len(raw) > limit*2 || len(raw)%2 != 0 {
		return nil, errMobile
	}
	data, err := hex.DecodeString(raw)
	if err != nil {
		return nil, errMobile
	}
	return data, nil
}

type mobileCipherInput struct {
	Action, Alg, KeyHex, IVHex, DataHex, AADHex, TagHex string
	TagLen                                              int
	AutoPad                                             bool
}

type mobileCipherOutput struct {
	DataHex string `json:"dataHex"`
	TagHex  string `json:"tagHex,omitempty"`
}

func mobileAES(raw string) (string, error) {
	in := mobileCipherInput{AutoPad: true, TagLen: 16}
	if len(raw) > 4*mobileLimit+4096 || json.Unmarshal([]byte(raw), &in) != nil || (in.Action != "encrypt" && in.Action != "decrypt") {
		return "", errMobile
	}
	key, err := mobileDecodeHex(in.KeyHex, 32)
	if err != nil {
		return "", errMobile
	}
	defer clear(key)
	block, err := aes.NewCipher(key)
	if err != nil {
		return "", errMobile
	}
	prefix := "aes-" + strconv.Itoa(len(key)*8) + "-"
	mode, ok := strings.CutPrefix(strings.ToLower(in.Alg), prefix)
	if !ok {
		return "", errMobile
	}
	iv, err := mobileDecodeHex(in.IVHex, 256)
	if err != nil || len(iv) == 0 {
		return "", errMobile
	}
	data, err := mobileDecodeHex(in.DataHex, mobileLimit)
	if err != nil {
		return "", errMobile
	}
	encrypt := in.Action == "encrypt"
	if mode != "gcm" && (len(iv) != aes.BlockSize || in.AADHex != "" || in.TagHex != "") {
		return "", errMobile
	}
	result := mobileCipherOutput{}
	switch mode {
	case "gcm":
		if in.TagLen < 12 || in.TagLen > 16 {
			return "", errMobile
		}
		var aead cipher.AEAD
		if len(iv) == 12 {
			aead, err = cipher.NewGCMWithTagSize(block, in.TagLen)
		} else if in.TagLen == 16 {
			aead, err = cipher.NewGCMWithNonceSize(block, len(iv))
		} else {
			return "", errMobile
		}
		if err != nil {
			return "", errMobile
		}
		aad, err := mobileDecodeHex(in.AADHex, mobileLimit)
		if err != nil {
			return "", errMobile
		}
		if encrypt {
			if in.TagHex != "" {
				return "", errMobile
			}
			sealed := aead.Seal(nil, iv, data, aad)
			result.TagHex = hex.EncodeToString(sealed[len(data):])
			data = sealed[:len(data)]
		} else {
			tag, err := mobileDecodeHex(in.TagHex, 16)
			if err != nil || len(tag) != in.TagLen {
				return "", errMobile
			}
			data, err = aead.Open(nil, iv, append(data, tag...), aad)
			if err != nil {
				return "", errMobile
			}
		}
	case "ctr":
		cipher.NewCTR(block, iv).XORKeyStream(data, data)
	case "cbc":
		if in.AutoPad && encrypt {
			n := aes.BlockSize - len(data)%aes.BlockSize
			if len(data)+n > mobileLimit {
				return "", errMobile
			}
			data = append(data, bytes.Repeat([]byte{byte(n)}, n)...)
		}
		if len(data)%aes.BlockSize != 0 {
			return "", errMobile
		}
		if encrypt {
			cipher.NewCBCEncrypter(block, iv).CryptBlocks(data, data)
		} else {
			cipher.NewCBCDecrypter(block, iv).CryptBlocks(data, data)
			if in.AutoPad {
				if len(data) == 0 {
					return "", errMobile
				}
				n := int(data[len(data)-1])
				valid := subtle.ConstantTimeLessOrEq(1, n) & subtle.ConstantTimeLessOrEq(n, aes.BlockSize)
				for i := 1; i <= aes.BlockSize; i++ {
					valid &= (1 - subtle.ConstantTimeLessOrEq(i, n)) | subtle.ConstantTimeByteEq(byte(n), data[len(data)-i])
				}
				if valid != 1 {
					return "", errMobile
				}
				data = data[:len(data)-n]
			}
		}
	default:
		return "", errMobile
	}
	result.DataHex = hex.EncodeToString(data)
	encoded, err := json.Marshal(result)
	return string(encoded), err
}

var mobileKDFSlot = make(chan struct{}, 1)

func (vm *mobileVM) mobileDerive(op string, arg func(int) string) ([]byte, error) {
	password, err := mobileDecodeHex(arg(1), 64<<10)
	if err != nil {
		return nil, errMobile
	}
	defer clear(password)
	salt, err := mobileDecodeHex(arg(2), 64<<10)
	if err != nil {
		return nil, errMobile
	}
	lengthAt := 3
	if op == "pbkdf2" {
		lengthAt = 5
	}
	length, err := strconv.Atoi(arg(lengthAt))
	if err != nil || length < 1 || length > 4096 {
		return nil, errMobile
	}
	select {
	case <-vm.ctx.Done():
		return nil, vm.ctx.Err()
	case mobileKDFSlot <- struct{}{}:
		defer func() { <-mobileKDFSlot }()
	}
	if err := vm.ctx.Err(); err != nil {
		return nil, err
	}
	if op == "pbkdf2" {
		n, err := strconv.Atoi(arg(3))
		create := mobileHashNew(arg(4))
		if err != nil || n < 1 || n > 1000000 || create == nil {
			return nil, errMobile
		}
		size := create().Size()
		if n*((length+size-1)/size) > 1000000 {
			return nil, errMobile
		}
		return pbkdf2.Key(password, salt, n, length, create), nil
	}
	opts := struct{ N, R, P, MaxMem int }{MaxMem: 32 << 20}
	raw := arg(4)
	if len(raw) > 512 || json.Unmarshal([]byte(raw), &opts) != nil {
		return nil, errMobile
	}
	n, r, p := opts.N, opts.R, opts.P
	if n < 2 || n > 1<<18 || n&(n-1) != 0 || r < 1 || r > 128 || p < 1 || p > 64 || n*r*p > 1<<20 || 128*r*(n+p+2) > min(opts.MaxMem, 32<<20) {
		return nil, errMobile
	}
	return scrypt.Key(password, salt, n, r, p, length)
}

func (vm *mobileVM) mobileCryptoIO(op string, arg func(int) string) (moejs.Value, error) {
	switch op {
	case "hmac":
		create := mobileHashNew(arg(1))
		if create == nil {
			return moejs.Undefined(), errMobile
		}
		key, err := mobileDecodeHex(arg(2), mobileLimit)
		if err != nil {
			return moejs.Undefined(), errMobile
		}
		defer clear(key)
		data, err := mobileDecodeHex(arg(3), mobileLimit)
		if err != nil {
			return moejs.Undefined(), errMobile
		}
		h := hmac.New(create, key)
		h.Write(data)
		return moejs.String(hex.EncodeToString(h.Sum(nil))), nil
	case "timingSafeEqual":
		a, err := mobileDecodeHex(arg(1), mobileLimit)
		if err != nil {
			return moejs.Undefined(), errMobile
		}
		b, err := mobileDecodeHex(arg(2), mobileLimit)
		if err != nil || len(a) != len(b) {
			return moejs.Undefined(), errMobile
		}
		return moejs.Bool(subtle.ConstantTimeCompare(a, b) == 1), nil
	case "cipher":
		text, err := mobileAES(arg(1))
		if err != nil {
			return moejs.Undefined(), errMobile
		}
		return moejs.String(text), nil
	case "pbkdf2", "scrypt":
		data, err := vm.mobileDerive(op, arg)
		if err != nil {
			return moejs.Undefined(), err
		}
		defer clear(data)
		if err := vm.ctx.Err(); err != nil {
			return moejs.Undefined(), err
		}
		return moejs.String(hex.EncodeToString(data)), nil
	}
	return moejs.Undefined(), errMobile
}
