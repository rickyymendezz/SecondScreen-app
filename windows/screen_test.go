package main

import (
	"bytes"
	"encoding/binary"
	"math"
	"reflect"
	"slices"
	"sync"
	"testing"
	"time"
)

func TestUnpack(t *testing.T) {
	h264 := []byte{0, 0, 0, 1, 0x09, 0x10, 0, 0, 0, 1, 0x67, 1, 2, 0, 0, 0, 1, 0x68, 3, 0, 0, 1, 0x65, 9, 9, 9, 0, 0, 1, 0x65, 8}
	sets, picture, keyframe := unpack(h264, false)
	if !reflect.DeepEqual(sets, [][]byte{{0x67, 1, 2}, {0x68, 3}}) || !keyframe {
		t.Errorf("H.264 sets %x, keyframe %v", sets, keyframe)
	}
	if want := []byte{0, 0, 0, 4, 0x65, 9, 9, 9, 0, 0, 0, 2, 0x65, 8}; !bytes.Equal(picture, want) {
		t.Errorf("H.264 picture %x, want %x", picture, want)
	}
	hevc := []byte{0, 0, 1, 0x40, 1, 7, 0, 0, 1, 0x42, 1, 7, 0, 0, 1, 0x44, 1, 7, 0, 0, 1, 0x26, 1, 5}
	sets, picture, keyframe = unpack(hevc, true)
	if len(sets) != 3 || !keyframe || !bytes.Equal(picture, []byte{0, 0, 0, 3, 0x26, 1, 5}) {
		t.Errorf("HEVC sets %x, picture %x, keyframe %v", sets, picture, keyframe)
	}
	if sets, picture, keyframe = unpack([]byte{0, 0, 0, 1, 2, 1, 4}, true); len(sets) != 0 || keyframe || len(picture) != 7 {
		t.Errorf("a picture that needs the one before: sets %x, picture %x, keyframe %v", sets, picture, keyframe)
	}
	if sets, picture, _ = unpack([]byte("no start code"), true); sets != nil || picture != nil {
		t.Error("made something out of nothing")
	}
}

// touches builds the iPad's message, in fractions of the picture.
func touches(phase byte, fingers ...[3]float32) *fields {
	b := make([]byte, 16, 100)
	b = append(b, byte(len(fingers)))
	for _, f := range fingers {
		b = append(b, byte(f[0]), phase)
		b = binary.BigEndian.AppendUint32(b, math.Float32bits(f[1]))
		b = binary.BigEndian.AppendUint32(b, math.Float32bits(f[2]))
	}
	return &fields{rest: b}
}

func TestFingers(t *testing.T) {
	var mu sync.Mutex
	var sent [][]finger
	accept := true
	f := newFingers(func(all []finger) bool {
		mu.Lock()
		defer mu.Unlock()
		sent = append(sent, slices.Clone(all))
		return accept
	})
	last := func() []finger {
		mu.Lock()
		defer mu.Unlock()
		if len(sent) == 0 {
			return nil
		}
		one := sent[len(sent)-1]
		sent = nil
		return one
	}
	f.use(screenInfo{left: 100, top: 50, width: 2000, height: 1000})
	step := func(name string, message *fields, want ...finger) {
		t.Helper()
		f.receive(message)
		if got := last(); !slices.Equal(got, want) {
			t.Errorf("%s: Windows got %v, want %v", name, got, want)
		}
	}
	step("first lands", touches(touchDown, [3]float32{0, .5, .5}), finger{0, 1100, 550, fingerDown})
	step("second lands", touches(touchDown, [3]float32{1, 1, 1}), finger{0, 1100, 550, fingerHeld}, finger{1, 2099, 1049, fingerDown})
	step("first moves", touches(touchMove, [3]float32{0, .25, .5}), finger{0, 600, 550, fingerHeld}, finger{1, 2099, 1049, fingerHeld})
	time.Sleep(3 * repeatFingers)
	if got := last(); !slices.Equal(got, []finger{{0, 600, 550, fingerHeld}, {1, 2099, 1049, fingerHeld}}) {
		t.Errorf("fingers that hold still: Windows got %v", got)
	}
	step("first lifts", touches(touchUp, [3]float32{0, .25, .5}), finger{0, 600, 550, fingerUp}, finger{1, 2099, 1049, fingerHeld})
	step("the iPad takes all away", touches(touchCancel, [3]float32{1, 0, 0}), finger{1, 2099, 1049, fingerUp})
	step("a move of a finger that isn't down", touches(touchMove, [3]float32{1, 0, 0}))
	step("beside the picture", touches(touchDown))

	step("lands again", touches(touchDown, [3]float32{0, 0, 0}), finger{0, 100, 50, fingerDown})
	f.lift()
	if got := last(); !slices.Equal(got, []finger{{0, 100, 50, fingerUp}}) {
		t.Errorf("after the cable came out: Windows got %v", got)
	}
	accept = false
	step("Windows refuses", touches(touchDown, [3]float32{0, 0, 0}), finger{0, 100, 50, fingerDown})
	accept = true
	step("so it has to land again", touches(touchMove, [3]float32{0, 0, 0}))
}

func TestOneFingerAsMouse(t *testing.T) {
	var got []finger
	touch := &touchStyle{mouseSend: func(f finger) bool { got = append(got, f); return true }}
	touch.set(touchMouse)
	a, b := finger{id: 0, x: 1}, finger{id: 1, x: 2}
	with := func(f finger, state int) finger { f.state = state; return f }
	touch.send([]finger{with(a, fingerDown)})
	touch.send([]finger{with(a, fingerHeld), with(b, fingerDown)})
	touch.send([]finger{with(a, fingerUp), with(b, fingerHeld)})
	touch.send([]finger{with(b, fingerHeld)})
	touch.send([]finger{with(b, fingerUp)})
	touch.send([]finger{with(b, fingerDown)})
	want := []finger{with(a, fingerDown), with(a, fingerHeld), with(a, fingerUp), with(b, fingerDown)}
	if !slices.Equal(got, want) {
		t.Errorf("the mouse did %v, want %v", got, want)
	}
}

// fakeScreen changes as fast as it is asked, and is lost after some pictures.
type fakeScreen struct {
	pictures int
	asked    chan bool // whether a keyframe was wanted
	encoder  chan bool
}

func newFakeScreen(pictures int, asked chan bool) *fakeScreen {
	return &fakeScreen{pictures, asked, make(chan bool, maxCompressing)}
}

func (s *fakeScreen) info() screenInfo {
	return screenInfo{width: 200, height: 100, videoWidth: 200, videoHeight: 100}
}
func (s *fakeScreen) close() {}
func (s *fakeScreen) capture(want int) error {
	if s.pictures == 0 {
		for len(s.encoder) > 0 { // let them out before the end
			time.Sleep(time.Millisecond)
		}
		time.Sleep(20 * time.Millisecond)
		return errScreenLost
	}
	s.pictures--
	s.asked <- want == wantKeyframe
	s.encoder <- want == wantKeyframe
	return nil
}
func (s *fakeScreen) next() (compressed, error) {
	select {
	case keyframe := <-s.encoder:
		if keyframe {
			return compressed{data: []byte{0, 0, 1, 0x67, 1, 0, 0, 1, 0x68, 2, 0, 0, 1, 0x65, 3}}, nil
		}
		return compressed{data: []byte{0, 0, 1, 0x41, 4}}, nil
	case <-time.After(5 * time.Millisecond):
		return compressed{}, errUnchanged
	}
}

func TestMirror(t *testing.T) {
	sent, asked := make(chan message, 100), make(chan bool, 100)
	screens := []*fakeScreen{newFakeScreen(6, asked), newFakeScreen(1, asked)}
	m := newMirror(func() (screen, error) {
		if len(screens) == 0 {
			select {}
		}
		s := screens[0]
		screens = screens[1:]
		return s, nil
	}, func(b []byte) {
		one, err := readMessage(bytes.NewReader(b))
		if err != nil {
			t.Error(err)
		}
		sent <- one
	}, func(string) {}, func(screenInfo) {}, func() int { return 60 })
	go m.run()
	take := func(kind byte, payload ...byte) {
		t.Helper()
		select {
		case got := <-sent:
			if got.kind != kind || !bytes.Equal(got.payload, payload) {
				t.Errorf("the iPad got %d %x, want %d %x", got.kind, got.payload, kind, payload)
			}
		case <-time.After(5 * time.Second):
			t.Fatal("nothing arrived")
		}
	}
	format := []byte{0, 0, 0, 200, 0, 0, 0, 100, 2, 0, 0, 0, 2, 0x67, 1, 0, 0, 0, 2, 0x68, 2}
	take(msgFormat, format...)
	take(msgPicture, 0, 0, 0, 1, 1, 0, 0, 0, 2, 0x65, 3)
	take(msgPicture, 0, 0, 0, 2, 0, 0, 0, 0, 2, 0x41, 4)
	take(msgPicture, 0, 0, 0, 3, 0, 0, 0, 0, 2, 0x41, 4)
	take(msgPicture, 0, 0, 0, 4, 0, 0, 0, 0, 2, 0x41, 4)
	time.Sleep(50 * time.Millisecond)
	if len(sent) != 0 {
		t.Error("more than four pictures were on their way")
	}
	m.keyframe()
	m.shown()
	take(msgFormat, format...)
	take(msgPicture, 0, 0, 0, 5, 1, 0, 0, 0, 2, 0x65, 3)
	m.shown()
	take(msgPicture, 0, 0, 0, 6, 0, 0, 0, 0, 2, 0x41, 4)
	m.shown() // the screen is lost now, and a new one starts with a full picture
	take(msgFormat, format...)
	take(msgPicture, 0, 0, 0, 7, 1, 0, 0, 0, 2, 0x65, 3)
	m.mu.Lock()
	shown := m.numbers.shown
	m.mu.Unlock()
	if shown != 3 {
		t.Errorf("counted %d pictures", shown)
	}
	m.stop()
}

// slowEncoder needs longer for a picture than a 60 Hz display gives it, but it can work on two.
type slowEncoder struct {
	fakeScreen
	ready chan time.Time
}

func (s *slowEncoder) capture(int) error {
	const change = time.Second / 60
	time.Sleep(change - time.Duration(time.Now().UnixNano())%change)
	s.ready <- time.Now().Add(28 * time.Millisecond)
	return nil
}

func (s *slowEncoder) next() (compressed, error) {
	select {
	case at := <-s.ready:
		time.Sleep(time.Until(at))
		return compressed{data: []byte{0, 0, 1, 0x67, 1, 0, 0, 1, 0x68, 2, 0, 0, 1, 0x65, 3}}, nil
	case <-time.After(5 * time.Millisecond):
		return compressed{}, errUnchanged
	}
}

func TestSlowEncoderKeepsUp(t *testing.T) {
	var m *mirror
	send := func(b []byte) {
		if b[1] == msgPicture {
			go m.shown()
		}
	}
	m = newMirror(func() (screen, error) { return &slowEncoder{ready: make(chan time.Time, 10)}, nil }, send, func(string) {}, func(screenInfo) {}, func() int { return 60 })
	go m.run()
	time.Sleep(time.Second)
	if _, perSecond := m.report(); perSecond < 50 {
		t.Errorf("%.0f pictures a second; one at a time would be 30", perSecond)
	}
	next := newMirror(func() (screen, error) { return &slowEncoder{ready: make(chan time.Time, 10)}, nil }, func([]byte) {}, func(string) {}, func(screenInfo) {}, func() int { return 60 })
	next.after = m
	go next.run()
	m.stop()
	next.stop()
	select {
	case <-next.over:
	case <-time.After(5 * time.Second):
		t.Error("the next one never ended")
	}
}
