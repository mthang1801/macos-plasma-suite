package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"net"
	"os"
	"os/signal"
	"slices"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/godbus/dbus/v5"
)

const (
	busName = "com.macosglass.IslandTrial"
	busPath = dbus.ObjectPath("/Driver")
)

// A driver not heard from for this long is gone: its plasmashell has ended.
const aliveFor = 3 * time.Second

type command struct {
	id      uint32
	command json.RawMessage
}

// controller hands commands to the driver widgets, which ask for them, and
// keeps what the helper notified.
type controller struct {
	mu                            sync.Mutex
	queues                        map[string][]command
	waiting                       map[uint32]chan string
	seen                          map[string]time.Time
	last                          uint32
	notified                      []notification
	observing, popup, unsupported bool
}

func newController(bus *dbus.Conn, address string) (*controller, error) {
	c := &controller{queues: map[string][]command{}, waiting: map[uint32]chan string{}, seen: map[string]time.Time{}, notified: []notification{}}
	if err := c.monitor(address); err != nil {
		return nil, err
	}
	err := bus.ExportMethodTable(map[string]any{"Next": c.Next, "Done": c.Done, "Run": c.Run, "Notified": c.Notified, "Observe": c.Observe, "Quiet": c.Quiet, "Popup": c.Popup}, busPath, busName)
	if err != nil {
		return nil, err
	}
	if r, err := bus.RequestName(busName, dbus.NameFlagDoNotQueue); err != nil || r != dbus.RequestNameReplyPrimaryOwner {
		return nil, errors.New("the name is taken")
	}
	return c, nil
}

// KWin sees even a popup that has gone by the time a picture is taken.
func (c *controller) Observe(event string) *dbus.Error {
	c.mu.Lock()
	defer c.mu.Unlock()
	switch event {
	case "ready":
		c.observing = true
	case "popup":
		c.popup = true
	default:
		c.unsupported = true
	}
	return nil
}

func (c *controller) Quiet() (bool, *dbus.Error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.observing && !c.unsupported && !c.popup, nil
}

func (c *controller) Popup() (bool, *dbus.Error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.observing && !c.unsupported && c.popup, nil
}

type notification struct {
	Summary string `json:"summary"`
	Body    string `json:"body"`
}

// monitor records both fields of "Island AI" notifications, on a connection of
// its own that sees the bus's traffic.
func (c *controller) monitor(address string) error {
	m, err := dbus.Connect(address)
	if err != nil {
		return err
	}
	rule := "type='method_call',interface='org.freedesktop.Notifications',member='Notify'"
	if err := m.BusObject().Call("org.freedesktop.DBus.Monitoring.BecomeMonitor", 0, []string{rule}, uint32(0)).Err; err != nil {
		return err
	}
	messages := make(chan *dbus.Message, 64)
	m.Eavesdrop(messages)
	go func() {
		for msg := range messages {
			if msg.Type != dbus.TypeMethodCall || len(msg.Body) < 5 || msg.Headers[dbus.FieldMember].Value() != "Notify" {
				continue
			}
			c.record(msg.Body)
		}
	}()
	return nil
}

func (c *controller) record(fields []any) {
	if fields[0] != "Island AI" {
		return
	}
	summary, _ := fields[3].(string)
	body, _ := fields[4].(string)
	c.mu.Lock()
	defer c.mu.Unlock()
	c.notified = append(c.notified, notification{summary, body})
}

func (c *controller) Notified() (string, *dbus.Error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	data, _ := json.Marshal(c.notified)
	return string(data), nil
}

// Next is a driver's question for what to do.
func (c *controller) Next(driver string) (string, *dbus.Error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.seen[driver] = time.Now()
	queue := c.queues[driver]
	if len(queue) == 0 {
		return "", nil
	}
	c.queues[driver] = queue[1:]
	data, _ := json.Marshal(map[string]any{"id": queue[0].id, "command": queue[0].command})
	return string(data), nil
}

func (c *controller) Done(driver string, id uint32, result string) *dbus.Error {
	c.mu.Lock()
	defer c.mu.Unlock()
	if ch := c.waiting[id]; ch != nil {
		ch <- result
		delete(c.waiting, id)
	}
	return nil
}

func (c *controller) alive() (names []string) {
	for name, at := range c.seen {
		if time.Since(at) < aliveFor {
			names = append(names, name)
		}
	}
	slices.Sort(names)
	return names
}

type answered struct {
	Driver string          `json:"driver"`
	Result json.RawMessage `json:"result"`
}

// answer passes on what comes from one driver, and closes if that driver stops
// asking with the command still untaken: its panel is gone. One that took it is
// waited for, however long it is busy.
func (c *controller) answer(name string, id uint32, from chan string) <-chan string {
	out := make(chan string, 1)
	go func() {
		defer close(out)
		for {
			select {
			case result := <-from:
				out <- result
				return
			case <-time.After(100 * time.Millisecond):
			}
			c.mu.Lock()
			i := slices.IndexFunc(c.queues[name], func(q command) bool { return q.id == id })
			gone := i >= 0 && time.Since(c.seen[name]) >= aliveFor
			if gone {
				c.queues[name] = slices.Delete(c.queues[name], i, i+1)
				delete(c.waiting, id)
			}
			_, wanted := c.waiting[id]
			c.mu.Unlock()
			if gone || !wanted && len(from) == 0 {
				return
			}
		}
	}()
	return out
}

// Run has the driver target run a command and gives its result: "" is the first
// driver there is, "*" all of them.
func (c *controller) Run(target, what string, timeoutMS uint32) (string, *dbus.Error) {
	fail := func(word string) (string, *dbus.Error) { return "", dbus.NewError(busName+".Error."+word, []any{word}) }
	if !json.Valid([]byte(what)) {
		return fail("Command")
	}
	timeout := time.After(time.Duration(timeoutMS) * time.Millisecond)
	// A driver asks several times a second: one that is not there is known soon.
	present := time.After(min(time.Duration(timeoutMS)*time.Millisecond, aliveFor))
	var names []string
	for {
		c.mu.Lock()
		names = c.alive()
		c.mu.Unlock()
		if target != "" && target != "*" {
			names = slices.DeleteFunc(names, func(n string) bool { return n != target })
		}
		if len(names) > 0 {
			break
		}
		select {
		case <-present:
			return fail("NoDriver")
		case <-time.After(20 * time.Millisecond):
		}
	}
	if target != "*" {
		names = names[:1]
	}
	all := []answered{}
	channels := make([]chan string, len(names))
	ids := make([]uint32, len(names))
	c.mu.Lock()
	for i, name := range names {
		c.last++
		ids[i], channels[i] = c.last, make(chan string, 1)
		c.waiting[c.last] = channels[i]
		c.queues[name] = append(c.queues[name], command{c.last, json.RawMessage(what)})
	}
	c.mu.Unlock()
	for i, name := range names {
		select {
		case result, ok := <-c.answer(name, ids[i], channels[i]):
			if !ok { // gone before it took the command
				if target != "*" {
					return fail("NoDriver")
				}
				continue
			}
			if !json.Valid([]byte(result)) {
				result = `{"error":"unreadable"}`
			}
			all = append(all, answered{name, json.RawMessage(result)})
		case <-timeout:
			// Not to be run later by a driver that comes back.
			c.mu.Lock()
			for j, n := range names {
				c.queues[n] = slices.DeleteFunc(c.queues[n], func(q command) bool { return q.id == ids[j] })
				delete(c.waiting, ids[j])
			}
			c.mu.Unlock()
			return fail("NoAnswer")
		}
	}
	if target != "*" {
		return string(all[0].Result), nil
	}
	data, _ := json.Marshal(all)
	return string(data), nil
}

// runUI sends args, an operation and key=value pairs, to a driver.
func runUI(bus *dbus.Conn, target string, timeout time.Duration, args []string) (string, error) {
	if len(args) == 0 {
		return "", errors.New("no command")
	}
	what := map[string]string{"op": args[0]}
	for _, a := range args[1:] {
		key, value, ok := strings.Cut(a, "=")
		if !ok {
			return "", errors.New("not key=value: " + a)
		}
		what[key] = value
	}
	data, _ := json.Marshal(what)
	var result string
	call := bus.Object(busName, busPath).Call(busName+".Run", 0, target, string(data), uint32(timeout.Milliseconds()))
	if err := call.Store(&result); err != nil {
		return "", err
	}
	var object struct{ Error string }
	if json.Unmarshal([]byte(result), &object) == nil && object.Error != "" {
		return result, errors.New(object.Error)
	}
	return result, nil
}

func serve() error {
	address := os.Getenv("DBUS_SESSION_BUS_ADDRESS")
	bus, err := dbus.ConnectSessionBus()
	if err != nil {
		return err
	}
	defer bus.Close()
	if _, err := newController(bus, address); err != nil {
		return err
	}
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGINT, syscall.SIGTERM)
	<-stop
	return nil
}

// upstream answers PING with PONG on every connection.
func upstream(l net.Listener) {
	for {
		c, err := l.Accept()
		if err != nil {
			return
		}
		go func() {
			defer c.Close()
			_ = c.SetDeadline(time.Now().Add(20 * time.Second))
			if line, err := bufio.NewReader(c).ReadString('\n'); err == nil && line == "PING\n" {
				_, _ = c.Write([]byte("PONG\n"))
			}
		}()
	}
}
