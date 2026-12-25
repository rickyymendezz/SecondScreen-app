package main

import (
	"errors"
	"math"
	"sync"
	"time"
)

// penSample is what the pen did at one moment.
type penSample struct {
	x, y         int // in pixels, on the whole desktop
	pressure     int // 0 to 1024
	tiltX, tiltY int // in degrees, to the right and towards the person
	state        int // the same as for a finger
}

// What the iPad knows about its pen.
const (
	penHasPressure = 1 << iota
	penHasTilt
)

// Like a real pen that is pressed neither lightly nor hard.
const plainPressure = 512

// pen passes the iPad's pen on to Windows.
type pen struct {
	send func(penSample) bool

	mu     sync.Mutex
	taken  bool // otherwise the iPad was told to send a finger instead
	info   screenInfo
	last   penSample
	isDown bool
	repeat *time.Timer
}

func newPen(send func(penSample) bool) *pen {
	p := &pen{send: send}
	p.repeat = time.AfterFunc(math.MaxInt64, func() {
		p.mu.Lock()
		defer p.mu.Unlock()
		if p.isDown {
			p.pass(p.last)
		}
	})
	return p
}

// receive takes a message with everything the pen did since the one before.
func (p *pen) receive(message *fields) {
	p.mu.Lock()
	defer p.mu.Unlock()
	knows := message.uint8()
	count := message.uint8()
	if count == 0 && message.err == nil {
		message.err = errors.New("pen message from the iPad without a sample")
	}
	for range count {
		clock := math.Float64frombits(uint64(message.uint32())<<32 | uint64(message.uint32()))
		phase, x, y := message.uint8(), message.float32(), message.float32()
		pressure, altitude, azimuth := message.float32(), message.float32(), message.float32()
		for _, value := range []float64{clock, float64(x), float64(y), float64(pressure), float64(altitude), float64(azimuth)} {
			if message.err == nil && (math.IsNaN(value) || math.IsInf(value, 0)) {
				message.err = errors.New("pen message from the iPad with an impossible number")
			}
		}
		if message.err != nil {
			return
		}
		if !p.taken {
			continue // it was on its way when the iPad was told
		}
		sample := penSample{
			x: p.info.left + place(x, p.info.width), y: p.info.top + place(y, p.info.height), pressure: plainPressure,
		}
		if knows&penHasPressure != 0 {
			// Windows takes 0 for a pen that knows no pressure.
			sample.pressure = max(place(pressure, 1025), 1)
		}
		if knows&penHasTilt != 0 {
			sample.tiltX, sample.tiltY = tilt(float64(altitude), float64(azimuth))
		}
		p.change(phase, sample)
	}
}

func (p *pen) change(phase byte, sample penSample) {
	switch {
	case phase == touchDown && !p.isDown && p.info.width > 0:
		sample.state = fingerDown
	case phase == touchMove && p.isDown:
		sample.state = fingerHeld
	case phase == touchUp && p.isDown:
		sample.state = fingerUp
	case phase == touchCancel:
		p.up()
		return
	default:
		return
	}
	p.pass(sample)
}

// pass tells Windows. Like a finger, a pen that holds still has to be repeated.
func (p *pen) pass(sample penSample) {
	accepted := p.send(sample)
	p.isDown = accepted && sample.state != fingerUp
	sample.state = fingerHeld
	p.last = sample
	if p.isDown {
		p.repeat.Reset(repeatFingers)
	}
}

func (p *pen) up() {
	if p.isDown {
		p.last.state = fingerUp
		p.pass(p.last)
	}
}

func (p *pen) take(taken bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.up()
	p.taken = taken
}

func (p *pen) use(info screenInfo) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.up()
	p.info = info
}

// lift takes the pen off, for example when the cable comes out.
func (p *pen) lift() {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.up()
}

// tilt turns the iPad's angles into those of Windows. The altitude is 0 for a pen that lies flat
// and a quarter turn for an upright one. The azimuth is where its end points: 0 is right, a
// quarter turn is towards the person.
func tilt(altitude, azimuth float64) (x, y int) {
	if !(altitude >= 0 && altitude <= math.Pi/2+0.001) {
		return 0, 0
	}
	// Not quite flat, or a rounding error would count as a full tilt.
	flat, upright := math.Cos(altitude), max(math.Sin(altitude), 0.001)
	degrees := func(part float64) int { return int(math.Round(math.Atan2(flat*part, upright) * 180 / math.Pi)) }
	return degrees(math.Cos(azimuth)), degrees(math.Sin(azimuth))
}
