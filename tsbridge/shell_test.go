package tsbridge

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"net"
	"strings"
	"testing"
	"time"

	"golang.org/x/crypto/ssh"
)

// A small SSH server that lets in one key and echoes what is typed; "exit"
// ends the shell, "break" cuts the connection, "flood" sends a megabyte.
func echoServer(t *testing.T, allowed func() string, wait time.Duration) (addr, hostKey string, sizes chan [2]uint32) {
	_, priv, _ := ed25519.GenerateKey(rand.Reader)
	host, _ := ssh.NewSignerFromKey(priv)
	cfg := &ssh.ServerConfig{PublicKeyCallback: func(_ ssh.ConnMetadata, k ssh.PublicKey) (*ssh.Permissions, error) {
		if strings.TrimSpace(string(ssh.MarshalAuthorizedKey(k))) == allowed() {
			return nil, nil
		}
		return nil, context.Canceled
	}}
	cfg.AddHostKey(host)
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	sizes = make(chan [2]uint32, 8)
	serve := func(c net.Conn) {
		time.Sleep(wait)
		sc, chans, reqs, err := ssh.NewServerConn(c, cfg)
		if err != nil {
			return
		}
		go ssh.DiscardRequests(reqs)
		for nc := range chans {
			ch, rq, _ := nc.Accept()
			go func() {
				for r := range rq {
					if r.Type == "window-change" {
						var w struct{ C, R, X, Y uint32 }
						ssh.Unmarshal(r.Payload, &w)
						sizes <- [2]uint32{w.C, w.R}
					}
					r.Reply(true, nil)
				}
			}()
			go func() {
				b := make([]byte, 4096)
				for {
					n, err := ch.Read(b)
					if err != nil {
						return
					}
					switch s := string(b[:n]); s {
					case "exit":
						ch.SendRequest("exit-status", false, ssh.Marshal(struct{ S uint32 }{3}))
						ch.Close()
						return
					case "break":
						sc.Close()
						return
					case "flood":
						ch.Write(bytes.Repeat([]byte("x"), 1<<20))
					default:
						ch.Write(b[:n])
					}
				}
			}()
		}
	}
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go serve(c)
		}
	}()
	return ln.Addr().String(), strings.TrimSpace(string(ssh.MarshalAuthorizedKey(host.PublicKey()))), sizes
}

func TestShell(t *testing.T) {
	var pub string
	addr, host, sizes := echoServer(t, func() string { return pub }, 0)
	key := func() { pub, _ = ShellKey() }
	id := 0
	open := func() error {
		err := ShellConnect(addr, true, "root", "ssh-rsa AAAA\n"+host)
		if err == nil {
			id, err = ShellStart(80, 24)
		}
		return err
	}

	if err := open(); err == nil {
		t.Fatal("opened without a key")
	}
	key()
	if err := ShellConnect(addr, true, "root", "ssh-rsa AAAA"); err == nil || !strings.Contains(err.Error(), "something else answered") {
		t.Fatal("another host key:", err)
	}
	key()
	pub = "other"
	if err := open(); err == nil || !strings.Contains(err.Error(), "didn't accept") {
		t.Fatal("another key:", err)
	}
	for _, end := range []string{"exit", "break"} {
		key()
		if err := open(); err != nil {
			t.Fatal(err)
		}
		ShellResize(id, 100, 30)
		if s := <-sizes; s != [2]uint32{100, 30} {
			t.Fatal("size", s)
		}
		ShellWrite(id, []byte("hello"))
		if b, err := ShellRead(id); string(b) != "hello" || err != nil {
			t.Fatal(string(b), err)
		}
		ShellWrite(id, []byte("flood"))
		for n := 0; n < 1<<20; {
			b, err := ShellRead(id)
			if err != nil || len(b) == 0 {
				t.Fatal("flood stopped at", n, err)
			}
			n += len(b)
		}
		ShellWrite(id, []byte(end))
		if b, err := ShellRead(id); len(b) != 0 || (err != nil) != (end == "break") {
			t.Fatal(end, len(b), err)
		}
	}
	// Closing gets past a flood nobody reads, and ends a waiting read.
	key()
	open()
	ShellWrite(id, []byte("flood"))
	time.Sleep(50 * time.Millisecond)
	ShellClose()
	ShellClose()
	key()
	open()
	done := make(chan bool)
	go func() { ShellRead(id); done <- true }()
	time.Sleep(20 * time.Millisecond)
	ShellClose()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("the read still waits")
	}
}

// Closed while it still connects: no session may be left behind.
func TestShellClosedEarly(t *testing.T) {
	var pub string
	addr, host, _ := echoServer(t, func() string { return pub }, 200*time.Millisecond)
	pub, _ = ShellKey()
	res := make(chan error)
	go func() { res <- ShellConnect(addr, true, "root", host) }()
	time.Sleep(50 * time.Millisecond)
	ShellClose()
	if err := <-res; err == nil {
		t.Fatal("opened after it was closed")
	}
	if ShellWrite(1, []byte("x")) == nil {
		t.Fatal("a session was left")
	}
}

// Two shells on one connection: apart from each other, until the connection breaks.
func TestShellTabs(t *testing.T) {
	var pub string
	addr, host, _ := echoServer(t, func() string { return pub }, 0)
	pub, _ = ShellKey()
	if _, err := ShellStart(80, 24); err == nil {
		t.Fatal("started without a connection")
	}
	if err := ShellConnect(addr, true, "root", host); err != nil {
		t.Fatal(err)
	}
	start := func() int {
		id, err := ShellStart(80, 24)
		if err != nil {
			t.Fatal(err)
		}
		return id
	}
	says := func(id int, s string) {
		t.Helper()
		ShellWrite(id, []byte(s))
		if b, err := ShellRead(id); string(b) != s || err != nil {
			t.Fatal(id, string(b), err)
		}
	}
	a, b := start(), start()
	says(a, "one")
	says(b, "two")
	// A flood nobody reads in one doesn't hold up the other.
	ShellWrite(a, []byte("flood"))
	time.Sleep(50 * time.Millisecond)
	says(b, "still here")
	ShellEnd(a)
	says(b, "alone")
	c := start()
	ShellWrite(c, []byte("exit"))
	if d, err := ShellRead(c); len(d) != 0 || err != nil {
		t.Fatal("exit", d, err)
	}
	says(b, "after exit")
	d := start()
	ShellWrite(d, []byte("break"))
	for _, id := range []int{b, d} {
		if _, err := ShellRead(id); err == nil {
			t.Fatal("no word of the broken connection")
		}
	}
	if _, err := ShellStart(80, 24); err == nil {
		t.Fatal("started on a broken connection")
	}
	ShellClose()
	if len(shTabs) != 0 {
		t.Fatal("shells left")
	}
}

func TestForwardOnce(t *testing.T) {
	ln, _ := net.Listen("tcp", "127.0.0.1:0")
	defer ln.Close()
	go func() { c, _ := ln.Accept(); b := make([]byte, 5); c.Read(b); c.Write(bytes.ToUpper(b)); c.Close() }()
	port, err := forwardOnce(func(context.Context) (net.Conn, error) { return net.Dial("tcp", ln.Addr().String()) })
	if err != nil {
		t.Fatal(err)
	}
	c, err := net.Dial("tcp", "127.0.0.1:"+port)
	if err != nil {
		t.Fatal(err)
	}
	c.Write([]byte("hello"))
	b := make([]byte, 9)
	if n, _ := c.Read(b); string(b[:n]) != "HELLO" {
		t.Fatal(string(b[:n]))
	}
	if _, err := net.DialTimeout("tcp", "127.0.0.1:"+port, time.Second); err == nil {
		t.Fatal("a second connection got in")
	}
}
