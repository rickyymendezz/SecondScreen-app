package main

import (
	"encoding/hex"
	"math"
	"slices"
	"sync"
	"testing"
	"time"
)

func TestPen(t *testing.T) {
	var mu sync.Mutex
	var sent []penSample
	accept := true
	p := newPen(func(one penSample) bool {
		mu.Lock()
		defer mu.Unlock()
		sent = append(sent, one)
		return accept
	})
	take := func() []penSample {
		mu.Lock()
		defer mu.Unlock()
		all := sent
		sent = nil
		return all
	}
	p.take(true)
	p.use(screenInfo{left: 100, top: 50, width: 2000, height: 1000})
	step := func(name, message string, want ...penSample) {
		t.Helper()
		b, err := hex.DecodeString(message)
		if err != nil {
			t.Fatal(err)
		}
		f := &fields{rest: b}
		p.receive(f)
		if got := take(); f.err != nil || len(f.rest) != 0 || !slices.Equal(got, want) {
			t.Errorf("%s: Windows got %v, want %v (%v)", name, got, want, f.err)
		}
	}
	const (
		clock   = "3ff0000000000000"
		middle  = "3f0000003f000000"
		upright = "3fc90fdb00000000"
		none    = "000000000000000000000000"
	)
	step("a move without a landing", "0301"+clock+"02"+middle+"3f000000"+upright)
	step("two samples at once", "0302"+clock+"01"+middle+"3f000000"+upright+clock+"02"+"3e8000003f000000"+"3f800000"+upright,
		penSample{1100, 550, 512, 0, 0, fingerDown}, penSample{600, 550, 1024, 0, 0, fingerHeld})
	time.Sleep(3 * repeatFingers)
	if got := take(); len(got) == 0 || got[0] != (penSample{600, 550, 1024, 0, 0, fingerHeld}) {
		t.Errorf("a pen that holds still: Windows got %v", got)
	}
	step("no pressure or tilt known", "0001"+clock+"02"+middle+none, penSample{1100, 550, plainPressure, 0, 0, fingerHeld})
	step("lifts", "0001"+clock+"03"+middle+none, penSample{1100, 550, plainPressure, 0, 0, fingerUp})
	time.Sleep(2 * repeatFingers)
	if got := take(); len(got) != 0 {
		t.Errorf("a pen that is gone: Windows got %v", got)
	}
	step("barely touches", "0101"+clock+"01"+middle+none, penSample{1100, 550, 1, 0, 0, fingerDown})
	step("the iPad takes it away", "0101"+clock+"04"+"0000000000000000"+none, penSample{1100, 550, 1, 0, 0, fingerUp})
	step("lands again", "0001"+clock+"01"+middle+none, penSample{1100, 550, plainPressure, 0, 0, fingerDown})
	p.lift()
	if got := take(); !slices.Equal(got, []penSample{{1100, 550, plainPressure, 0, 0, fingerUp}}) {
		t.Errorf("after the cable came out: Windows got %v", got)
	}
	step("down before the setting changes", "0001"+clock+"01"+middle+none, penSample{1100, 550, plainPressure, 0, 0, fingerDown})
	p.take(false)
	if got := take(); !slices.Equal(got, []penSample{{1100, 550, plainPressure, 0, 0, fingerUp}}) {
		t.Errorf("after the setting changed: Windows got %v", got)
	}
	step("still on its way", "0002"+clock+"02"+middle+none+clock+"01"+middle+none)
	p.take(true)
	for name, message := range map[string]string{
		"not a number": "0001" + clock + "01" + "7fc000003f000000" + none,
		"endless time": "0001" + "7ff0000000000000" + "01" + middle + none,
	} {
		b, _ := hex.DecodeString(message)
		f := &fields{rest: b}
		if p.receive(f); f.err == nil || len(take()) != 0 {
			t.Errorf("%s was accepted", name)
		}
	}
	accept = false
	step("Windows refuses", "0001"+clock+"01"+middle+none, penSample{1100, 550, plainPressure, 0, 0, fingerDown})
	accept = true
	step("so it has to land again", "0001"+clock+"02"+middle+none)
}

func TestTilt(t *testing.T) {
	for _, c := range []struct {
		altitude, azimuth float64
		x, y              int
	}{
		{90, 0, 0, 0}, {45, 0, 45, 0}, {45, 90, 0, 45}, {45, 180, -45, 0}, {30, 270, 0, -60}, {0, 0, 90, 0}, {0, 90, 0, 90}, {-10, 0, 0, 0},
	} {
		x, y := tilt(c.altitude*math.Pi/180, c.azimuth*math.Pi/180)
		if x != c.x || y != c.y {
			t.Errorf("altitude %v, azimuth %v: tilt %d %d, want %d %d", c.altitude, c.azimuth, x, y, c.x, c.y)
		}
	}
}

// The iPad may send its pen only after this program said that it takes it: older ones
// close the connection on a message that they don't know.
func TestSaysWhetherItTakesThePen(t *testing.T) {
	var sent []string
	h := &host{pen: newPen(func(penSample) bool { return true })}
	h.setPen(true) // nobody is connected
	h.session = &session{host: h, send: func(b []byte) { sent = append(sent, hex.EncodeToString(b)) }}
	h.setPen(false)
	h.setPen(true)
	if want := []string{"530e0000000100", "530e0000000101"}; !slices.Equal(sent, want) {
		t.Errorf("sent %v, want %v", sent, want)
	}
}
