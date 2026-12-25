package main

import (
	"bytes"
	"context"
	"encoding/hex"
	"errors"
	"net"
	"path/filepath"
	"slices"
	"sync"
	"testing"
	"time"
)

func waitFor(t *testing.T, what string, done func() bool) {
	t.Helper()
	for end := time.Now().Add(5 * time.Second); !done(); time.Sleep(2 * time.Millisecond) {
		if time.Now().After(end) {
			t.Fatalf("timed out waiting for %s", what)
		}
	}
}

// These bytes come from the iPad app's own code.
func TestMatchesTheDeviceApp(t *testing.T) {
	if got := hex.EncodeToString(newMessage(msgShow, byte(1))); got != "53080000000101" {
		t.Errorf("show = %s", got)
	}
}

func TestBrokenInputIsRefused(t *testing.T) {
	for _, in := range []string{"000800000000", "530800000005aa", "5308ffffffff"} {
		b, _ := hex.DecodeString(in)
		if _, err := readMessage(bytes.NewReader(b)); err == nil {
			t.Errorf("%s was accepted", in)
		}
	}
	if m, err := readMessage(bytes.NewReader([]byte{marker, 200, 0, 0, 0, 1, 7})); err != nil || len(m.payload) != 1 {
		t.Errorf("a message from a newer app: %v, %v", m, err)
	}
	s := &session{host: &host{log: func(string) {}, fingers: newFingers(func([]finger) bool { return true }), pen: newPen(func(penSample) bool { return true })}, send: func([]byte) {}}
	if err := s.receive(message{200, []byte{7}}); err != nil {
		t.Error("an unknown message ended the connection:", err)
	}
	for _, m := range []message{{msgTouches, nil}, {msgTouches, make([]byte, 16)}, {msgTouches, append(make([]byte, 16), 1, 0)}, {msgPen, nil}, {msgPen, []byte{3, 1, 0}}, {msgPen, []byte{3, 0}}} {
		if s.receive(m) == nil {
			t.Errorf("message %v was accepted", m)
		}
	}
}

type rig struct {
	*fakeService
	host *host

	mu       sync.Mutex
	statuses []string
}

func (r *rig) status() string {
	r.mu.Lock()
	defer r.mu.Unlock()
	if len(r.statuses) == 0 {
		return ""
	}
	return r.statuses[len(r.statuses)-1]
}

func newRig(t *testing.T) *rig {
	r := &rig{fakeService: newFakeService(t)}
	r.host = &host{
		dial: r.dial, log: func(string) {}, fingers: newFingers(func([]finger) bool { return true }), pen: newPen(func(penSample) bool { return true }),
		openScreen: func(screenOptions) (screen, error) { return nil, errors.New("open a screen in a test") },
		status: func(s string) {
			r.mu.Lock()
			defer r.mu.Unlock()
			if len(s) < len(textCannot) || s[:len(textCannot)] != textCannot {
				r.statuses = append(r.statuses, s)
			}
		},
	}
	go r.host.run()
	return r
}

func (d *fakeDevice) shown() int {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.shows
}

func TestConnects(t *testing.T) {
	r := newRig(t)
	waitFor(t, "no device", func() bool { return r.status() == textNoDevice })
	r.plugIn(9, &fakeDevice{kind: "Network", open: true})
	d := newFakeDevice()
	d.open = false
	r.plugIn(4, d)
	waitFor(t, "app not open", func() bool { return r.status() == textAppNotOpen })
	d.setOpen(true)
	waitFor(t, "connected", func() bool { return r.status() == "Connected to iPad." && d.shown() == 1 })
	if slices.Contains(r.askedFor(), 9) {
		t.Error("asked for a device that is only on Wi-Fi")
	}
	r.host.choose(showExtra, false)
	waitFor(t, "the other choice", func() bool { return d.shown() == 2 })
}

func TestCableLossAndReconnect(t *testing.T) {
	r, d := newRig(t), newFakeDevice()
	for round := 1; round <= 10; round++ {
		start := time.Now()
		r.plugIn(1, d)
		waitFor(t, "connection", func() bool { return d.shown() == round })
		if took := time.Since(start); took > time.Second+500*time.Millisecond {
			t.Errorf("round %d took %v", round, took)
		}
		r.pull(1)
	}
}

func TestOtherVersionIsNotTriedAgainAndAgain(t *testing.T) {
	r, d := newRig(t), newFakeDevice()
	d.version = protocolVersion + 1
	r.plugIn(1, d)
	waitFor(t, "message", func() bool { return r.status() == textOtherVersion })
	time.Sleep(1500 * time.Millisecond)
	if asked := r.askedFor(); len(asked) != 1 || d.shown() != 0 {
		t.Errorf("asked %v, shows %v", asked, d.shown())
	}
}

func TestServiceComesAndGoes(t *testing.T) {
	missing := true
	var mu sync.Mutex
	s := newFakeService(t)
	last := make(chan string, 100)
	h := &host{log: func(string) {}, fingers: newFingers(func([]finger) bool { return true }), pen: newPen(func(penSample) bool { return true }), status: func(s string) { last <- s }, dial: func() (net.Conn, error) {
		mu.Lock()
		defer mu.Unlock()
		if missing {
			return nil, context.DeadlineExceeded
		}
		return s.dial()
	}}
	go h.run()
	if got := <-last; got != textNoService {
		t.Errorf("status %q", got)
	}
	mu.Lock()
	missing = false
	mu.Unlock()
	waitFor(t, "service", func() bool { return <-last == textNoDevice })
}

func TestSettingsAreKept(t *testing.T) {
	file := filepath.Join(t.TempDir(), "new", "settings.json")
	if got := loadSettings(file); got != (settings{}) {
		t.Errorf("without a file: %v", got)
	}
	want := settings{Content: showExtra, Rate: 1, Picture: pictureSmoothest, Touch: touchOff}
	if err := want.save(file); err != nil {
		t.Fatal(err)
	}
	if got := loadSettings(file); got != want {
		t.Errorf("got %v, want %v", got, want)
	}
	settings{Rate: 7}.save(file)
	if got := loadSettings(file); got != (settings{}) {
		t.Errorf("a broken file gave %v", got)
	}
}

func TestStatus(t *testing.T) {
	a := &app{log: func(string) {}, show: func(status) {}, extra: &extraScreen{state: func() int { return extraMissing }}}
	for _, step := range []struct {
		text string
		want status
	}{
		{textNoService, status{"Install Apple Devices", "It's free in the Microsoft Store. Open it once.", stateWaiting, actionAppleDevices}},
		{"Connected to St. Anna's iPad.", status{"Connected to St. Anna's iPad", "Starting the picture.", stateConnected, actionNone}},
		{textSending + "10 x 20, HEVC.", status{"Connected to St. Anna's iPad", "10 x 20, HEVC.\nNothing is moving.", stateConnected, actionNone}},
		{textCannot + "do it.", status{"Connected to St. Anna's iPad", "Can't do it.", stateProblem, actionNone}},
	} {
		a.report(step.text)
		if a.shown != step.want {
			t.Errorf("%s\n got %q\nwant %q", step.text, a.shown, step.want)
		}
	}
	a.settings.Content = showExtra
	if got := a.status(); got.action != actionDisplayDriver {
		t.Errorf("without the driver: %q", got)
	}
}

func TestFrameRate(t *testing.T) {
	for _, rate := range []int{60, 30} {
		asked := make(chan bool, 1000)
		m := newMirror(func() (screen, error) { return newFakeScreen(1000, asked), nil }, func([]byte) {}, func(string) {}, func(screenInfo) {}, func() int { return rate })
		go m.run()
		for end := time.Now().Add(time.Second); time.Now().Before(end); time.Sleep(time.Millisecond) {
			m.shown()
		}
		m.stop()
		if got := len(asked); rate == 30 && (got < 25 || got > 34) || rate == 60 && got < 60 {
			t.Errorf("at %d: %d pictures in a second", rate, got)
		}
	}
}
