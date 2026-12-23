package main

import (
	"math"
	"sync"
	"time"
)

// Windows drops a finger that it hears nothing about, and the iPad is silent
// about one that holds still. So fingers that are down are repeated.
const repeatFingers = 50 * time.Millisecond

const (
	fingerDown = iota
	fingerHeld
	fingerUp
)

type finger struct {
	id, x, y, state int
}

// fingers passes the iPad's touches on to Windows.
type fingers struct {
	send func([]finger) bool

	mu     sync.Mutex
	info   screenInfo
	down   []finger // in the order they landed
	repeat *time.Timer
}

func newFingers(send func([]finger) bool) *fingers {
	f := &fingers{send: send}
	f.repeat = time.AfterFunc(math.MaxInt64, func() {
		f.mu.Lock()
		defer f.mu.Unlock()
		f.pass()
	})
	return f
}

// On the iPad's side, a touch is one of these.
const (
	touchDown = iota + 1
	touchMove
	touchUp
	touchCancel // always for all fingers, and without positions
)

// receive takes a message about the fingers that changed.
func (f *fingers) receive(message *fields) {
	f.mu.Lock()
	defer f.mu.Unlock()
	message.take(8 + 4 + 4) // the iPad's clock and the size of its picture
	for range message.uint8() {
		id, phase, x, y := int(message.uint8()), message.uint8(), message.float32(), message.float32()
		if message.err != nil {
			return
		}
		f.change(id, phase, x, y)
	}
	f.pass()
}

func (f *fingers) change(id int, phase byte, x, y float32) {
	changed := finger{id, f.info.left + place(x, f.info.width), f.info.top + place(y, f.info.height), fingerHeld}
	for i := range f.down {
		if f.down[i].id != id {
			continue
		}
		switch phase {
		case touchMove:
			f.down[i] = changed
		case touchUp:
			changed.state = fingerUp
			f.down[i] = changed
		case touchCancel:
			f.down[i].state = fingerUp
		}
		return
	}
	if phase == touchDown && f.info.width > 0 {
		changed.state = fingerDown
		f.down = append(f.down, changed)
	}
}

func place(fraction float32, size int) int {
	return min(max(int(float64(fraction)*float64(size)), 0), size-1)
}

// pass tells Windows about all fingers and keeps those that are still down.
func (f *fingers) pass() {
	if len(f.down) == 0 {
		return
	}
	accepted := f.send(f.down)
	var still []finger
	for _, one := range f.down {
		if one.state != fingerUp && accepted {
			one.state = fingerHeld
			still = append(still, one)
		}
	}
	if f.down = still; len(still) > 0 {
		f.repeat.Reset(repeatFingers)
	}
}

func (f *fingers) use(info screenInfo) {
	f.lift()
	f.mu.Lock()
	defer f.mu.Unlock()
	f.info = info
}

// lift lets go of everything, for example when the cable comes out.
func (f *fingers) lift() {
	f.mu.Lock()
	defer f.mu.Unlock()
	for i := range f.down {
		f.down[i].state = fingerUp
	}
	f.pass()
}

// The choices for touch, in the order of the window.
const (
	touchFingers = iota // as fingers
	touchMouse          // for programs that only know a mouse, the first finger is the mouse
	touchOff
)

// touchStyle is how Windows gets the fingers.
type touchStyle struct {
	fingersSend func([]finger) bool
	mouseSend   func(finger) bool

	mu    sync.Mutex
	style int
	mouse int // the number of the finger that is the mouse, plus one, or 0
}

func (t *touchStyle) set(style int) {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.style, t.mouse = style, 0
}

func (t *touchStyle) send(all []finger) bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	switch t.style {
	case touchFingers:
		return t.fingersSend(all)
	case touchOff:
		return false
	}
	for _, one := range all {
		if t.mouse == 0 && one.state == fingerDown {
			t.mouse = one.id + 1
		}
		if one.id+1 != t.mouse {
			continue
		}
		if one.state == fingerUp {
			t.mouse = 0
		}
		return t.mouseSend(one)
	}
	return true
}
