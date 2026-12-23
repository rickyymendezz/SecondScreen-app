package main

import (
	"net"
	"slices"
	"sync"
	"sync/atomic"
	"time"
)

const retryDelay = time.Second

// content is what the iPad shows.
type content int

const (
	showScreen content = iota
	showExtra          // the display that only exists for the iPad
)

// host finds the iPad on the cable, shows something on it and starts again
// whenever the connection is lost.
type host struct {
	dial       func() (net.Conn, error) // reaches Apple's USB service
	openScreen func(screenOptions) (screen, error)
	fingers    *fingers
	pen        *pen
	status     func(string)
	log        func(string)

	choice  sync.Mutex // guards the next five
	content content
	takePen bool // otherwise the iPad's pen is a finger
	smooth  bool
	session *session
	last    *mirror      // also after its session
	rate    atomic.Int32 // most pictures a second

	mu        sync.Mutex
	noService bool
	devices   []int // in the order they were plugged in
	current   net.Conn
	inUse     int
	changed   chan struct{}
}

func (h *host) run() {
	h.changed = make(chan struct{}, 1)
	go h.watch()
	refusals := 0
	for {
		// A change is on its way at the start and right after a cable is pulled, so
		// nothing is said before that has had its chance.
		select {
		case <-h.changed:
		case <-time.After(retryDelay):
		}
		h.mu.Lock()
		noService, devices := h.noService, slices.Clone(h.devices)
		h.mu.Unlock()
		switch {
		case noService:
			h.status(textNoService)
		case len(devices) == 0:
			h.status(textNoDevice)
		case h.try(devices):
			refusals = 0
		default:
			if refusals++; refusals > 1 {
				h.status(textAppNotOpen)
			}
		}
	}
}

func (h *host) watch() {
	for {
		watchDevices(h.dial, func() { h.update(func() { h.noService = false }) }, func(id int, attached bool) {
			h.update(func() {
				h.devices = slices.DeleteFunc(h.devices, func(d int) bool { return d == id })
				if attached {
					h.devices = append(h.devices, id)
				} else if h.current != nil && h.inUse == id {
					h.current.Close()
				}
			})
		})
		h.update(func() { h.noService, h.devices = true, nil })
		time.Sleep(retryDelay)
	}
}

func (h *host) update(change func()) {
	h.mu.Lock()
	change()
	h.mu.Unlock()
	select {
	case h.changed <- struct{}{}:
	default:
	}
}

// try uses the first device that has the app open, for as long as it stays
// connected. It reports whether there was one.
func (h *host) try(devices []int) bool {
	for _, id := range devices {
		conn, err := connectDevice(h.dial, id, devicePort)
		if err != nil {
			continue
		}
		h.mu.Lock()
		attached := slices.Contains(h.devices, id)
		if attached {
			h.current, h.inUse = conn, id
		}
		h.mu.Unlock()
		if attached {
			if err := h.serveDevice(conn); err != nil {
				h.log("The connection ended: " + err.Error() + ".")
			}
		}
		conn.Close()
		h.update(func() { h.current = nil })
		return true
	}
	return false
}

func (h *host) setRate(rate int) { h.rate.Store(int32(rate)) }

// choose changes what the iPad shows, now and after every new connection.
func (h *host) choose(what content, smooth bool) {
	h.choice.Lock()
	defer h.choice.Unlock()
	h.content, h.smooth = what, smooth
	if h.session != nil {
		h.session.show(what, smooth)
	}
}

func (h *host) setPen(take bool) {
	h.choice.Lock()
	defer h.choice.Unlock()
	h.takePen = take
	h.pen.take(take)
	if h.session != nil {
		h.session.sayPen(take)
	}
}

func (h *host) begin(s *session) {
	h.choice.Lock()
	defer h.choice.Unlock()
	h.session = s
	s.show(h.content, h.smooth)
	s.sayPen(h.takePen)
}

func (h *host) end(s *session) {
	h.choice.Lock()
	defer h.choice.Unlock()
	h.session = nil
	s.end()
}

func (h *host) mirror() *mirror {
	h.choice.Lock()
	defer h.choice.Unlock()
	if h.session == nil {
		return nil
	}
	return h.session.currentMirror()
}

func (h *host) speed() float64 {
	if m := h.mirror(); m != nil {
		return m.speed()
	}
	return 0
}

func (h *host) report() (text string, perSecond float64) {
	if m := h.mirror(); m != nil {
		return m.report()
	}
	return "", 0
}
