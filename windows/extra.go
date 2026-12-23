package main

import (
	"sync"
	"time"
)

// How long the extra display stays after the iPad is gone, so that a loose
// cable doesn't move all windows around.
const extraPatience = 5 * time.Second

// extraScreen puts the extra display on the desktop only while the iPad shows it.
// Otherwise windows could get lost on a display that nobody sees.
type extraScreen struct {
	state      func() int
	show       func(deviceWidth, deviceHeight int) bool
	hide       func() bool
	ownsDriver bool // the driver came with this program, so nothing else needs the display

	mu         sync.Mutex
	isOver     bool
	isOurs     bool // this program has used it, so it may take it off the desktop
	unusedFrom time.Time
}

// use is for right before the iPad shows a screen.
func (e *extraScreen) use(options screenOptions) {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.unusedFrom = time.Time{}
	if e.isOver {
		return
	}
	if !options.extended {
		e.remove()
		return
	}
	// It may be on already, because Windows remembers it or the person chose it there.
	isOn := e.state() == extraReady || e.state() == extraNotExtended && e.show(options.deviceWidth, options.deviceHeight)
	e.isOurs = isOn || e.isOurs
}

// check is called regularly.
func (e *extraScreen) check(isConnected bool, now time.Time) {
	e.mu.Lock()
	defer e.mu.Unlock()
	switch {
	case isConnected:
		e.unusedFrom = time.Time{}
	case e.unusedFrom.IsZero():
		e.unusedFrom = now
	case now.Sub(e.unusedFrom) >= extraPatience:
		e.remove()
	}
}

func (e *extraScreen) end() {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.isOver = true
	e.remove()
}

func (e *extraScreen) remove() {
	if (e.isOurs || e.ownsDriver) && e.state() == extraReady && e.hide() {
		e.isOurs = false
	}
}
