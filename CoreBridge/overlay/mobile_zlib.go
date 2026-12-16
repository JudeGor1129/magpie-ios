package plugin

import (
	"bytes"
	"compress/flate"
	"compress/gzip"
	"compress/zlib"
	"encoding/hex"
	"errors"
	"io"
	"strconv"

	"github.com/MoeForge/moejs"
	"github.com/andybalholm/brotli"
)

const mobileZlibLimit = 2 * mobileLimit

var errMobileZlibLimit = errors.New("zlib buffer limit exceeded")

type mobileZlibOutput struct {
	buf   bytes.Buffer
	limit int
}

func (out *mobileZlibOutput) Write(p []byte) (int, error) {
	if len(p) > out.limit-out.buf.Len() {
		return 0, errMobileZlibLimit
	}
	return out.buf.Write(p)
}

func mobileZlibIO(arg func(int) string) (moejs.Value, error) {
	result, err := mobileZlib(arg(1), arg(2), arg(3), arg(4))
	if errors.Is(err, errMobileZlibLimit) {
		return moejs.String("!ERR_BUFFER_TOO_LARGE"), nil
	}
	if err != nil {
		return moejs.String("!Z_DATA_ERROR"), nil
	}
	return moejs.String(result), nil
}

func mobileZlib(op, encoded, quality, maxOutput string) (string, error) {
	if len(encoded) > 2*mobileZlibLimit {
		return "", errMobileZlibLimit
	}
	limit, err := strconv.Atoi(maxOutput)
	if err != nil || limit < 1 {
		return "", errMobile
	}
	level, err := strconv.Atoi(quality)
	if err != nil || level < -1 || level > 9 && op != "brotliCompress" || level > 11 {
		return "", errMobile
	}
	data, err := hex.DecodeString(encoded)
	if err != nil {
		return "", err
	}
	out := &mobileZlibOutput{limit: min(limit, mobileZlibLimit)}
	if op == "unzip" {
		op = "inflate"
		if bytes.HasPrefix(data, []byte{0x1f, 0x8b}) {
			op = "gunzip"
		}
	}
	src := bytes.NewReader(data)
	var reader io.ReadCloser
	var writer io.WriteCloser
	switch op {
	case "gzip":
		writer, err = gzip.NewWriterLevel(out, level)
	case "deflate":
		writer, err = zlib.NewWriterLevel(out, level)
	case "deflateRaw":
		writer, err = flate.NewWriter(out, level)
	case "brotliCompress":
		if level < 0 {
			level = brotli.DefaultCompression
		}
		writer = brotli.NewWriterLevel(out, level)
	case "gunzip":
		reader, err = gzip.NewReader(src)
	case "inflate":
		reader, err = zlib.NewReader(src)
	case "inflateRaw":
		reader = flate.NewReader(src)
	case "brotliDecompress":
		reader = io.NopCloser(brotli.NewReader(src))
	default:
		return "", errMobile
	}
	if err != nil {
		return "", err
	}
	if reader != nil {
		_, err = io.Copy(out, reader)
		err = errors.Join(err, reader.Close())
	} else {
		_, err = writer.Write(data)
		err = errors.Join(err, writer.Close())
	}
	if err != nil {
		return "", err
	}
	return hex.EncodeToString(out.buf.Bytes()), nil
}
