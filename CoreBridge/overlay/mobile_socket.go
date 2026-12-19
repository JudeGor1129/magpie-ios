package plugin

import (
	"context"
	"encoding/hex"
	"io"
	"net"
	"strconv"
	"time"

	"github.com/MoeForge/moejs"
	"github.com/google/uuid"
)

const (
	mobileSocketServers = 4
	mobileSocketPairs   = 8
	mobileSocketDials   = 64
	mobileSocketChunk   = 16 << 10
	mobileSocketBudget  = 512 << 10
)

type mobileSockets struct {
	ports                map[int]bool
	pairs                map[string]*mobileSocketPair
	dials, writes, bytes int
}

type mobileSocketPair struct {
	conn  [2]*net.TCPConn
	ended [2]bool
}

func (s *mobileSockets) destroy(id string) {
	if pair := s.pairs[id]; pair != nil {
		delete(s.pairs, id)
		for _, conn := range pair.conn {
			_ = conn.Close()
		}
	}
}

func (s *mobileSockets) close() {
	for id := range s.pairs {
		s.destroy(id)
	}
	s.ports = nil
}

func mobileSocketDeadline(ctx context.Context) time.Time {
	limit := time.Now().Add(time.Second)
	if deadline, ok := ctx.Deadline(); ok && deadline.Before(limit) {
		return deadline
	}
	return limit
}

func newMobileSocketPair(ctx context.Context) (*mobileSocketPair, error) {
	deadline := mobileSocketDeadline(ctx)
	listener, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		return nil, errMobile
	}
	defer listener.Close()
	if listener.SetDeadline(deadline) != nil {
		return nil, errMobile
	}
	dialer := net.Dialer{Deadline: deadline}
	conn, err := dialer.DialContext(ctx, "tcp4", listener.Addr().String())
	if err != nil {
		return nil, errMobile
	}
	client, ok := conn.(*net.TCPConn)
	if !ok {
		_ = conn.Close()
		return nil, errMobile
	}
	peer, err := listener.AcceptTCP()
	if err != nil {
		_ = client.Close()
		return nil, errMobile
	}
	if ctx.Err() != nil || peer.RemoteAddr().String() != client.LocalAddr().String() || peer.LocalAddr().String() != client.RemoteAddr().String() {
		_ = peer.Close()
		_ = client.Close()
		return nil, errMobile
	}
	return &mobileSocketPair{conn: [2]*net.TCPConn{client, peer}}, nil
}

func (p *mobileSocketPair) transfer(ctx context.Context, side int, data []byte, end bool) (string, error) {
	writer, reader := p.conn[side], p.conn[1-side]
	deadline := mobileSocketDeadline(ctx)
	if p.ended[side] || writer.SetWriteDeadline(deadline) != nil || reader.SetReadDeadline(deadline) != nil {
		return "", errMobile
	}
	if end {
		if writer.CloseWrite() != nil {
			return "", errMobile
		}
		if n, err := reader.Read(make([]byte, 1)); n != 0 || err != io.EOF {
			return "", errMobile
		}
		p.ended[side] = true
		return "", nil
	}
	received := make([]byte, len(data))
	for pos := 0; pos < len(data); {
		next := min(pos+4096, len(data))
		if n, err := writer.Write(data[pos:next]); err != nil || n != next-pos {
			return "", errMobile
		}
		if _, err := io.ReadFull(reader, received[pos:next]); err != nil {
			return "", errMobile
		}
		pos = next
	}
	return hex.EncodeToString(received), nil
}

func (s *mobileSockets) io(ctx context.Context, op string, arg func(int) string) (moejs.Value, error) {
	if ctx.Err() != nil {
		return moejs.Undefined(), ctx.Err()
	}
	switch op {
	case "socketListen", "socketClose", "socketConnect":
		host, raw := arg(1), arg(2)
		port, err := strconv.Atoi(raw)
		if host != "127.0.0.1" && host != "localhost" || err != nil || port < 0 || port > 65535 || strconv.Itoa(port) != raw {
			return moejs.String("!ENOTSUP"), nil
		}
		if op == "socketListen" {
			if len(s.ports) >= mobileSocketServers {
				return moejs.String("!EMFILE"), nil
			}
			if port == 0 {
				for port = 49152; s.ports[port]; port++ {
				}
			}
			if s.ports[port] {
				return moejs.String("!EADDRINUSE"), nil
			}
			if s.ports == nil {
				s.ports = make(map[int]bool)
			}
			s.ports[port] = true
			return moejs.String(strconv.Itoa(port)), nil
		}
		if !s.ports[port] {
			return moejs.String("!ECONNREFUSED"), nil
		}
		if op == "socketClose" {
			delete(s.ports, port)
			return moejs.String(""), nil
		}
		if len(s.pairs) >= mobileSocketPairs || s.dials >= mobileSocketDials {
			return moejs.String("!EMFILE"), nil
		}
		s.dials++
		pair, err := newMobileSocketPair(ctx)
		if err != nil {
			return moejs.String("!ECONNREFUSED"), nil
		}
		if s.pairs == nil {
			s.pairs = make(map[string]*mobileSocketPair)
		}
		id := uuid.NewString()
		s.pairs[id] = pair
		return moejs.String(id), nil
	case "socketDestroy":
		s.destroy(arg(1))
		return moejs.String(""), nil
	case "socketWrite", "socketEnd":
		id, direction := arg(1), arg(2)
		pair := s.pairs[id]
		if pair == nil || direction != "0" && direction != "1" {
			return moejs.String("!ENOTCONN"), nil
		}
		side := int(direction[0] - '0')
		if pair.ended[side] {
			return moejs.String("!EPIPE"), nil
		}
		var data []byte
		if op == "socketWrite" {
			raw := arg(3)
			if len(raw) > 2*mobileSocketChunk || s.writes >= 512 || s.bytes+len(raw)/2 > mobileSocketBudget {
				return moejs.String("!ENOBUFS"), nil
			}
			var err error
			data, err = hex.DecodeString(raw)
			if err != nil {
				return moejs.String("!EINVAL"), nil
			}
			s.writes++
			s.bytes += len(data)
		}
		received, err := pair.transfer(ctx, side, data, op == "socketEnd")
		if err != nil {
			s.destroy(id)
			return moejs.String("!ECONNRESET"), nil
		}
		return moejs.String(received), nil
	}
	return moejs.Undefined(), errMobile
}
