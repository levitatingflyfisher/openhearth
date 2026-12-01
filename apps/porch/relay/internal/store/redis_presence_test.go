package store

import (
	"bufio"
	"bytes"
	"context"
	"fmt"
	"net"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

// recordingRedis is a minimal RESP2 server that parses length-prefixed bulk
// commands (including multi-line Lua scripts), records every command, and
// delegates replies to a handler.
type recordingRedis struct {
	t       *testing.T
	ln      net.Listener
	handler func(args []string) []byte

	mu   sync.Mutex
	cmds [][]string
}

func newRecordingRedis(t *testing.T, handler func(args []string) []byte) *recordingRedis {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	r := &recordingRedis{t: t, ln: ln, handler: handler}
	go r.accept()
	t.Cleanup(func() { ln.Close() })
	return r
}

func (r *recordingRedis) addr() string { return r.ln.Addr().String() }

func (r *recordingRedis) recorded() [][]string {
	r.mu.Lock()
	defer r.mu.Unlock()
	out := make([][]string, len(r.cmds))
	copy(out, r.cmds)
	return out
}

func (r *recordingRedis) accept() {
	for {
		c, err := r.ln.Accept()
		if err != nil {
			return
		}
		go r.serve(c)
	}
}

func (r *recordingRedis) serve(c net.Conn) {
	defer c.Close()
	br := bufio.NewReader(c)
	for {
		args, err := readBulkCommand(br)
		if err != nil {
			return
		}
		cmd := strings.ToUpper(args[0])
		if cmd == "PING" {
			c.Write([]byte("+PONG\r\n"))
			continue
		}
		r.mu.Lock()
		r.cmds = append(r.cmds, args)
		r.mu.Unlock()
		c.Write(r.handler(args))
	}
}

func readBulkCommand(br *bufio.Reader) ([]string, error) {
	line, err := br.ReadString('\n')
	if err != nil {
		return nil, err
	}
	if len(line) < 3 || line[0] != '*' {
		return nil, fmt.Errorf("bad array header %q", line)
	}
	n, err := strconv.Atoi(strings.TrimSpace(line[1:]))
	if err != nil {
		return nil, err
	}
	args := make([]string, n)
	for i := range args {
		hdr, err := br.ReadString('\n')
		if err != nil {
			return nil, err
		}
		if len(hdr) < 3 || hdr[0] != '$' {
			return nil, fmt.Errorf("bad bulk header %q", hdr)
		}
		sz, err := strconv.Atoi(strings.TrimSpace(hdr[1:]))
		if err != nil {
			return nil, err
		}
		buf := make([]byte, sz+2)
		if _, err := ioReadFull(br, buf); err != nil {
			return nil, err
		}
		args[i] = string(buf[:sz])
	}
	return args, nil
}

func respBulk(b []byte) []byte {
	return append(append([]byte(fmt.Sprintf("$%d\r\n", len(b))), b...), "\r\n"...)
}

func TestRedisPresenceUsesPerChannelZSetIndexWithoutScan(t *testing.T) {
	if strings.Contains(strings.ToUpper(luaPresenceList), "SCAN") {
		t.Fatal("luaPresenceList must not use SCAN")
	}
	for _, want := range []string{"ZREMRANGEBYSCORE", "ZRANGE", "MGET", "PTTL", "ZREM"} {
		if !strings.Contains(luaPresenceList, want) {
			t.Fatalf("luaPresenceList missing expected command %s", want)
		}
	}
	for _, want := range []string{"ZREMRANGEBYSCORE", "ZADD", "keepAtLeast(KEYS[4], ttl)"} {
		if !strings.Contains(luaPresenceSet, want) {
			t.Fatalf("luaPresenceSet missing expected index update %s", want)
		}
	}

	blobA := []byte{0x00, 0x01, '\r', '\n', 'A'}
	blobB := []byte("blob-b")

	srv := newRecordingRedis(t, func(args []string) []byte {
		if strings.ToUpper(args[0]) != "EVAL" {
			t.Errorf("unexpected non-EVAL command %q", args[0])
			return []byte("-ERR unexpected\r\n")
		}
		script := args[1]
		switch script {
		case luaPresenceSet:
			// Reply {'ok', 1}
			var buf bytes.Buffer
			buf.WriteString("*2\r\n")
			buf.Write(respBulk([]byte("ok")))
			buf.WriteString(":1\r\n")
			return buf.Bytes()
		case luaPresenceList:
			// Reply flat array: [slotA, blobA, 60000, slotB, blobB, 120000]
			var buf bytes.Buffer
			buf.WriteString("*6\r\n")
			buf.Write(respBulk([]byte("slot-a")))
			buf.Write(respBulk(blobA))
			buf.WriteString(":60000\r\n")
			buf.Write(respBulk([]byte("slot-b")))
			buf.Write(respBulk(blobB))
			buf.WriteString(":120000\r\n")
			return buf.Bytes()
		default:
			t.Errorf("unexpected EVAL script")
			return []byte("-ERR unexpected script\r\n")
		}
	})

	rs, err := NewRedis(srv.addr(), DefaultLimits())
	if err != nil {
		t.Fatalf("NewRedis: %v", err)
	}
	defer rs.Close()

	ctx := context.Background()
	if err := rs.PresenceSet(ctx, "ch-42", "slot-a", blobA, time.Minute); err != nil {
		t.Fatalf("PresenceSet: %v", err)
	}

	before := time.Now()
	slots, err := rs.PresenceList(ctx, "ch-42")
	if err != nil {
		t.Fatalf("PresenceList: %v", err)
	}
	if len(slots) != 2 {
		t.Fatalf("got %d slots, want 2", len(slots))
	}
	if slots[0].SlotID != "slot-a" || !bytes.Equal(slots[0].Blob, blobA) {
		t.Fatalf("slot 0 mismatch: %+v", slots[0])
	}
	if slots[1].SlotID != "slot-b" || !bytes.Equal(slots[1].Blob, blobB) {
		t.Fatalf("slot 1 mismatch: %+v", slots[1])
	}
	if slots[0].ExpiresAt.Before(before.Add(55*time.Second)) || slots[0].ExpiresAt.After(before.Add(65*time.Second)) {
		t.Fatalf("slot 0 expiry out of range: %v", slots[0].ExpiresAt)
	}
	if slots[1].ExpiresAt.Before(before.Add(115*time.Second)) || slots[1].ExpiresAt.After(before.Add(125*time.Second)) {
		t.Fatalf("slot 1 expiry out of range: %v", slots[1].ExpiresAt)
	}

	cmds := srv.recorded()
	if len(cmds) != 2 {
		t.Fatalf("want exactly 2 Redis commands (1 set EVAL + 1 list EVAL), got %d", len(cmds))
	}
	// Verify PresenceSet keys: p:ch-42:slot-a, chans, chw:ch-42, pi:ch-42
	setCmd := cmds[0]
	if setCmd[2] != "4" || setCmd[3] != "p:ch-42:slot-a" || setCmd[4] != "chans" || setCmd[5] != "chw:ch-42" || setCmd[6] != "pi:ch-42" {
		t.Fatalf("PresenceSet keys mismatch: %v", setCmd[2:7])
	}
	// Verify PresenceList keys & argv: 1 key pi:ch-42, argv p:ch-42:
	listCmd := cmds[1]
	if listCmd[2] != "1" || listCmd[3] != "pi:ch-42" || listCmd[4] != "p:ch-42:" {
		t.Fatalf("PresenceList args mismatch: %v", listCmd[2:])
	}
}

func TestRedisPresenceListEmptyAndMalformedReplies(t *testing.T) {
	var reply []byte
	srv := newRecordingRedis(t, func(args []string) []byte { return reply })
	rs, err := NewRedis(srv.addr(), DefaultLimits())
	if err != nil {
		t.Fatalf("NewRedis: %v", err)
	}
	defer rs.Close()

	reply = []byte("*0\r\n")
	slots, err := rs.PresenceList(context.Background(), "ch-empty")
	if err != nil {
		t.Fatalf("empty PresenceList: %v", err)
	}
	if len(slots) != 0 {
		t.Fatalf("want 0 slots, got %d", len(slots))
	}

	// Length not divisible by 3 must fail loudly.
	reply = []byte("*2\r\n$6\r\nslot-a\r\n$1\r\nx\r\n")
	if _, err := rs.PresenceList(context.Background(), "ch-bad"); err == nil {
		t.Fatal("expected error for malformed reply length")
	}
}
