package tsbridge

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"io"
	"net"
	"strconv"
	"strings"
	"sync"
	"time"

	"golang.org/x/crypto/ssh"
)

// The app's terminal: SSH to a server the router starts for one session. The
// router lets in only the key made here for that session (ShellKey), and the
// phone accepts only the host keys the router named.
//
// Android has an SSH client of its own and needs only a way through the
// tailnet (StartForward). The iPhone uses the Shell functions.

// One SSH connection (the router lets in only one login), and on it a shell for
// every tab of the terminal.

type shellConn struct {
	ses  *ssh.Session
	in   io.WriteCloser
	out  chan []byte
	done chan struct{} // closed by ShellClose
	once sync.Once
	mu   sync.Mutex
	err  error // why it ended, once out is closed; nil: the shell ended
}

var (
	shMu   sync.Mutex
	shKey  ssh.Signer
	shCli  *ssh.Client
	shTabs = map[int]*shellConn{}
	shLast int
	shTurn int // counts closings: a call that was closed meanwhile gives up
)

// ShellKey makes a new key for the next session and returns its public half
// ("ecdsa-sha2-nistp256 AAAA..."). The private half stays in memory here.
func ShellKey() (string, error) {
	k, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return "", err
	}
	s, err := ssh.NewSignerFromKey(k)
	if err != nil {
		return "", err
	}
	shMu.Lock()
	shKey = s
	shMu.Unlock()
	return strings.TrimSpace(string(ssh.MarshalAuthorizedKey(s.PublicKey()))), nil
}

// ShellConnect connects to target ("host:port") with the key from ShellKey.
// ShellStart then starts the shells. direct: over the phone's own network, not the built-in
// Tailscale. hostKeys: the keys to accept, one "type base64" per line.
func ShellConnect(target string, direct bool, user, hostKeys string) error {
	key, turn := endShell()
	if key == nil {
		return errors.New("no key for this session")
	}
	good := map[string]bool{}
	for _, l := range strings.Split(hostKeys, "\n") {
		if f := strings.Fields(l); len(f) == 2 {
			good[f[1]] = true
		}
	}
	conn, err := dialShell(target, direct)
	if err != nil {
		_, port, _ := net.SplitHostPort(target)
		return errors.New("the terminal started, but this phone can't reach port " + port + " on the router. If you connect through your own VPN, allow that port there")
	}
	conn.SetDeadline(time.Now().Add(15 * time.Second))
	cc, chans, reqs, err := ssh.NewClientConn(conn, target, &ssh.ClientConfig{
		User: user,
		Auth: []ssh.AuthMethod{ssh.PublicKeys(key)},
		HostKeyCallback: func(_ string, _ net.Addr, k ssh.PublicKey) error {
			if good[base64.StdEncoding.EncodeToString(k.Marshal())] {
				return nil
			}
			return errors.New("something else answered in the router's place, so nothing was sent to it")
		},
	})
	if err != nil {
		conn.Close()
		if strings.Contains(err.Error(), "unable to authenticate") {
			return errors.New("the router didn't accept this session's key")
		}
		return err
	}
	conn.SetDeadline(time.Time{})
	cli := ssh.NewClient(cc, chans, reqs)
	shMu.Lock()
	defer shMu.Unlock()
	if shTurn != turn {
		cli.Close()
		return errors.New("closed")
	}
	shCli = cli
	go sshKeepAlive(cli)
	return nil
}

// ShellStart starts a shell on the connection and returns its number.
func ShellStart(columns, rows int) (int, error) {
	shMu.Lock()
	cli, turn := shCli, shTurn
	shMu.Unlock()
	if cli == nil {
		return 0, errors.New("the terminal isn't connected")
	}
	c := &shellConn{out: make(chan []byte, 16), done: make(chan struct{})}
	if err := c.start(cli, columns, rows); err != nil {
		c.close()
		return 0, err
	}
	shMu.Lock()
	defer shMu.Unlock()
	if shTurn != turn {
		c.close()
		return 0, errors.New("closed")
	}
	shLast++
	shTabs[shLast] = c
	return shLast, nil
}

func dialShell(target string, direct bool) (net.Conn, error) {
	if direct {
		return net.DialTimeout("tcp", target, 10*time.Second)
	}
	mu.Lock()
	s := srv
	mu.Unlock()
	if s == nil {
		return nil, errors.New("tailscale not started")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	return s.Dial(ctx, "tcp", target)
}

func (c *shellConn) start(cli *ssh.Client, columns, rows int) error {
	var err error
	if c.ses, err = cli.NewSession(); err != nil {
		return errors.New("the connection was lost")
	}
	if err = c.ses.RequestPty("xterm-256color", rows, columns, ssh.TerminalModes{}); err != nil {
		return err
	}
	if c.in, err = c.ses.StdinPipe(); err != nil {
		return err
	}
	out, err := c.ses.StdoutPipe()
	if err != nil {
		return err
	}
	if err = c.ses.Shell(); err != nil {
		return err
	}
	go func() {
		for {
			b := make([]byte, 16*1024)
			n, err := out.Read(b)
			if n > 0 {
				// A slow screen holds the router back; closing gets past it.
				select {
				case c.out <- b[:n]:
				case <-c.done:
				}
			}
			if err != nil {
				break
			}
		}
		// How the shell ended. Without a word about it the connection broke.
		var missing *ssh.ExitMissingError
		if err := c.ses.Wait(); errors.As(err, &missing) {
			c.mu.Lock()
			c.err = errors.New("the connection was lost")
			c.mu.Unlock()
		}
		close(c.out)
	}()
	return nil
}

func shell(id int) *shellConn {
	shMu.Lock()
	defer shMu.Unlock()
	return shTabs[id]
}

// ShellRead waits for output of a shell, all there is. It returns nothing when
// the shell has ended, or an error when the connection broke.
func ShellRead(id int) ([]byte, error) {
	c := shell(id)
	if c == nil {
		return nil, nil
	}
	b, ok := <-c.out
	if !ok {
		c.mu.Lock()
		defer c.mu.Unlock()
		return nil, c.err
	}
	for len(b) < 64*1024 {
		select {
		case more, ok := <-c.out:
			if !ok {
				return b, nil // the next call reports the end
			}
			b = append(b, more...)
		default:
			return b, nil
		}
	}
	return b, nil
}

// ShellWrite sends typed text.
func ShellWrite(id int, b []byte) error {
	c := shell(id)
	if c == nil {
		return errors.New("the terminal isn't connected")
	}
	_, err := c.in.Write(b)
	return err
}

// ShellResize tells the router the terminal's new size.
func ShellResize(id, columns, rows int) {
	if c := shell(id); c != nil {
		c.ses.WindowChange(rows, columns)
	}
}

// ShellEnd ends one shell; the others keep the connection.
func ShellEnd(id int) {
	shMu.Lock()
	c := shTabs[id]
	delete(shTabs, id)
	shMu.Unlock()
	if c != nil {
		c.close()
	}
}

// ShellClose ends the connection with all its shells, also one that is still
// connecting; the router's server goes with it.
func ShellClose() { endShell() }

// endShell returns the key that was waiting for a session, and the new turn.
func endShell() (ssh.Signer, int) {
	shMu.Lock()
	cli, tabs, key := shCli, shTabs, shKey
	shCli, shTabs, shKey = nil, map[int]*shellConn{}, nil
	shTurn++
	turn := shTurn
	shMu.Unlock()
	if cli != nil {
		cli.Close()
	}
	for _, c := range tabs {
		c.close()
	}
	return key, turn
}

func (c *shellConn) close() {
	c.once.Do(func() { close(c.done) })
	if c.ses != nil {
		c.ses.Close()
	}
}

// StartForward opens a port on this phone that leads to target ("host:port")
// on the tailnet, and returns its number. It takes one connection, within 30
// seconds. Another app that gets there first finds an SSH server that wants a
// key only this app has.
func StartForward(target string) (string, error) {
	mu.Lock()
	s := srv
	mu.Unlock()
	if s == nil {
		return "", errors.New("tailscale not started")
	}
	return forwardOnce(func(ctx context.Context) (net.Conn, error) { return s.Dial(ctx, "tcp", target) })
}

func forwardOnce(dial func(context.Context) (net.Conn, error)) (string, error) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return "", err
	}
	ln.(*net.TCPListener).SetDeadline(time.Now().Add(30 * time.Second))
	go func() {
		a, err := ln.Accept()
		ln.Close()
		if err != nil {
			return
		}
		defer a.Close()
		ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		b, err := dial(ctx)
		cancel()
		if err != nil {
			return
		}
		defer b.Close()
		done := make(chan struct{}, 2)
		pipe := func(to, from net.Conn) { io.Copy(to, from); done <- struct{}{} }
		go pipe(a, b)
		go pipe(b, a)
		<-done
	}()
	return strconv.Itoa(ln.Addr().(*net.TCPAddr).Port), nil
}
