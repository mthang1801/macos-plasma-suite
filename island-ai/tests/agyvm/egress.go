package main

import (
	"bufio"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

const bridgeDir = "/tmp/egress"

// The test origin keeps its private key in this process. Only the temporary
// public certificate and the proxy socket are visible inside bubblewrap.
func certificate() (tls.Certificate, error) {
	pub, key, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return tls.Certificate{}, err
	}
	now := time.Now()
	leaf := x509.Certificate{
		SerialNumber: big.NewInt(1), DNSNames: []string{"model.test"},
		NotBefore: now.Add(-time.Minute), NotAfter: now.Add(time.Hour),
		KeyUsage:    x509.KeyUsageDigitalSignature,
		ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	der, err := x509.CreateCertificate(rand.Reader, &leaf, &leaf, pub, key)
	if err != nil {
		return tls.Certificate{}, err
	}
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}, os.WriteFile(bridgeDir+"/origin.der", der, 0600)
}

func origin(conn net.Conn, cert tls.Certificate, interrupt func() error) error {
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(4 * time.Second))
	server := tls.Server(conn, &tls.Config{Certificates: []tls.Certificate{cert}, MinVersion: tls.VersionTLS13})
	req, err := http.ReadRequest(bufio.NewReader(server))
	if err != nil {
		return err
	}
	defer req.Body.Close()
	if req.Host != "model.test" || req.Method != "GET" || server.ConnectionState().ServerName != "model.test" {
		return errors.New("wrong synthetic request")
	}
	if req.RequestURI == "/interrupt" {
		// Simulate losing the listener while both sides are waiting on TLS.
		// The proxy must tear down this active tunnel before the timeout.
		if err := interrupt(); err != nil {
			return err
		}
		conn.SetReadDeadline(time.Now().Add(time.Second))
		_, err = server.Read(make([]byte, 1))
		if err != io.EOF && err != io.ErrUnexpectedEOF {
			return errors.New("orphaned upstream")
		}
		return nil
	}
	if req.RequestURI != "/sample" {
		return errors.New("unknown request")
	}
	_, err = io.WriteString(server, "HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\npong")
	return err
}

func usage(role string) {
	var u syscall.Rusage
	if syscall.Getrusage(syscall.RUSAGE_SELF, &u) == nil {
		fmt.Printf("ISLAND_ACP %s cpu_us=%d peak_rss_kib=%d\n", role, (u.Utime.Nano()+u.Stime.Nano())/1000, u.Maxrss)
	}
}

// Unprivileged outer guest process. No network adapter, real DNS, CLI,
// provider endpoints or persistent storage are part of this scenario.
func runEgress() error {
	if !offline() {
		return errors.New("unexpected network")
	}
	if err := os.Mkdir(bridgeDir, 0700); err != nil {
		return err
	}
	defer os.RemoveAll(bridgeDir)
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	start := time.Now()
	cert, err := certificate()
	if err != nil {
		return err
	}
	l, err := net.Listen("unix", bridgeDir+"/proxy")
	if err != nil {
		return err
	}
	var resolutions, dials, served atomic.Int32
	var origins sync.WaitGroup
	p := fixtureProxy{
		resolve: func() []netip.Addr {
			// The same approved name now points to a local address on the next call.
			if resolutions.Add(1) != 2 {
				return []netip.Addr{netip.MustParseAddr("192.0.2.1")}
			}
			return []netip.Addr{netip.MustParseAddr("127.0.0.1")}
		},
		open: func(_ netip.AddrPort) net.Conn {
			dials.Add(1)
			a, b := net.Pipe()
			origins.Go(func() {
				if origin(b, cert, l.Close) == nil {
					served.Add(1)
				}
			})
			return a
		},
	}
	serving, stop := context.WithCancel(ctx)
	done := make(chan error, 1)
	go func() { done <- serve(serving, l, p.connect) }()
	fmt.Printf("ISLAND_ACP origin_proxy_ready_us=%d\n", time.Since(start).Microseconds())
	run := func(mode string) error {
		cmd := sandbox(ctx, false, mode)
		cmd.Stdout = os.Stdout
		return cmd.Run()
	}
	err = run("egress")
	stop()
	serveErr := <-done
	origins.Wait()
	if err != nil {
		return err
	}
	if !errors.Is(serveErr, net.ErrClosed) {
		return errors.New("listener failure not observed")
	}
	if resolutions.Load() != 3 || dials.Load() != 2 || served.Load() != 2 {
		return errors.New("unexpected connection count")
	}
	if _, err := os.Lstat(bridgeDir + "/proxy"); !os.IsNotExist(err) {
		return errors.New("stale proxy")
	}
	if err := run("missing"); err != nil {
		return err
	}
	fmt.Println("ISLAND_ACP resolutions=3 tunnels=2 tls_requests=2 interrupted=closed proxy_absent=blocked")
	usage("supervisor")
	return ctx.Err()
}

// A fake client uses the same HTTPS_PROXY interface as a worker would.
// Its only TCP listener is a loopback bridge in the worker's network namespace.
func exerciseBridge(missing bool) error {
	start := time.Now()
	if _, err := os.Stat("/bin/agy"); !os.IsNotExist(err) {
		return errors.New("CLI exposed")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	done := make(chan error, 1)
	var bridges, absent atomic.Int32
	go func() {
		done <- serve(ctx, l, func(ctx context.Context, c net.Conn) {
			up, err := new(net.Dialer).DialContext(ctx, "unix", "/link/proxy")
			if err != nil {
				if errors.Is(err, os.ErrNotExist) {
					absent.Add(1)
				}
				return
			}
			bridges.Add(1)
			relay(ctx, c, c, up)
		})
	}()
	defer func() { cancel(); <-done }()
	if err := os.Setenv("HTTPS_PROXY", "http://"+l.Addr().String()); err != nil {
		return err
	}
	raw, err := os.ReadFile("/link/origin.der")
	if err != nil {
		return err
	}
	cert, err := x509.ParseCertificate(raw)
	if err != nil {
		return err
	}
	roots := x509.NewCertPool()
	roots.AddCert(cert)
	var code atomic.Int32
	tr := &http.Transport{
		Proxy: http.ProxyFromEnvironment, DisableKeepAlives: true,
		TLSClientConfig: &tls.Config{RootCAs: roots, MinVersion: tls.VersionTLS13},
		OnProxyConnectResponse: func(_ context.Context, _ *url.URL, _ *http.Request, res *http.Response) error {
			code.Store(int32(res.StatusCode))
			return nil
		},
	}
	defer tr.CloseIdleConnections()
	ready := time.Since(start)
	request, err := http.NewRequestWithContext(ctx, "GET", "https://model.test/sample", nil)
	if err != nil {
		return err
	}
	response, err := tr.RoundTrip(request)
	if missing {
		if err == nil || ctx.Err() != nil || bridges.Load() != 0 || absent.Load() != 1 {
			return errors.New("missing proxy fallback")
		}
		return nil
	}
	if err != nil {
		return err
	}
	defer response.Body.Close()
	body, err := io.ReadAll(io.LimitReader(response.Body, 5))
	if err != nil || code.Load() != 200 || response.StatusCode != 200 || string(body) != "pong" || response.TLS == nil || !response.TLS.PeerCertificates[0].Equal(cert) {
		return errors.New("TLS origin mismatch")
	}
	fmt.Printf("ISLAND_ACP bridge_ready_us=%d response_us=%d\n", ready.Microseconds(), time.Since(start).Microseconds())
	if c, err := net.DialTimeout("tcp4", "192.0.2.1:443", time.Second); err == nil {
		c.Close()
		return errors.New("direct connection")
	} else if !errors.Is(err, syscall.ENETUNREACH) {
		return err
	}
	for _, tc := range []struct {
		url    string
		status int32
	}{
		{"https://other.test/sample", 403},
		{"https://model.test/sample", 502},
		{"https://model.test/interrupt", 200},
	} {
		req, err := http.NewRequestWithContext(ctx, "GET", tc.url, nil)
		if err != nil {
			return err
		}
		code.Store(0)
		res, err := tr.RoundTrip(req)
		if err == nil {
			res.Body.Close()
			return errors.New("unexpected response")
		}
		if code.Load() != tc.status || ctx.Err() != nil {
			return errors.New("unexpected CONNECT status or timeout")
		}
	}
	if bridges.Load() != 4 {
		return errors.New("bridge count")
	}
	fmt.Println("ISLAND_ACP TLS=verified direct=unreachable forbidden=blocked rebind=blocked")
	usage("worker")
	return nil
}
