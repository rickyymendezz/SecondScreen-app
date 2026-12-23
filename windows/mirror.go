package main

import (
	"errors"
	"fmt"
	"sync"
	"time"
)

// More pictures than this at the same time would only add delay.
const (
	maxPictures    = 4 // from taking a picture until the iPad has shown it
	maxCompressing = 2 // of these, still with the encoder
)

// screen is a display of the PC. One goroutine calls capture while another one
// calls next, so that the PC can take a picture while it compresses the one before.
type screen interface {
	// capture waits a moment for a change and hands the picture to the encoder.
	capture(want int) error
	// next waits a moment for a compressed picture.
	next() (compressed, error)
	info() screenInfo
	close()
}

// What capture may do, in the order of screen_windows.h.
const (
	wantChange   = iota
	wantAnything // even if nothing changed
	wantKeyframe // the same, and a picture that needs none before it
)

type screenOptions struct {
	extended                  bool // the extra display instead of the main one
	smooth                    bool // smaller pictures that are quicker to compress
	deviceWidth, deviceHeight int
}

type screenInfo struct {
	left, top, width, height int // where the display is on the desktop
	videoWidth, videoHeight  int
	isHEVC                   bool
}

type compressed struct {
	data    []byte
	header  []byte        // parameter sets, for an encoder that leaves them out of data
	took    time.Duration // from the screen until it was compressed
	changes int           // of the screen since the picture before
}

var (
	errUnchanged  = errors.New("the screen did not change")
	errScreenLost = errors.New("the screen changed its size or was locked")
)

// mirror sends the PC's screen to the iPad until it is stopped.
type mirror struct {
	open   func() (screen, error)
	send   func([]byte)
	status func(string)
	opened func(screenInfo)
	rate   func() int // most pictures a second
	after  *mirror    // Windows shows a screen only once to a program, so this one has to be over
	over   chan struct{}

	mu           sync.Mutex
	room         sync.Cond
	compressing  int
	sentAt       []time.Time // of the pictures that the iPad hasn't shown yet
	isLost       bool
	needKeyframe bool
	stopped      bool
	numbers      numbers
	shownTimes   []time.Time // in the last second
}

// numbers are for checking how smooth it is.
type numbers struct {
	since                 time.Time
	shown, bytes, changes int
	took, slowest, trip   time.Duration
	waited                time.Duration // for the iPad or the encoder
}

func newMirror(open func() (screen, error), send func([]byte), status func(string), opened func(screenInfo), rate func() int) *mirror {
	m := &mirror{open: open, send: send, status: status, opened: opened, rate: rate, over: make(chan struct{})}
	m.room.L = &m.mu
	m.numbers.since = time.Now()
	return m
}

func (m *mirror) run() {
	defer close(m.over)
	if m.after != nil {
		<-m.after.over
		m.after = nil
	}
	sequence := uint32(0)
	for !m.isStopped() {
		s, err := m.open()
		if err != nil {
			m.status(textCannot + err.Error() + ". Trying again.")
			time.Sleep(retryDelay)
			continue
		}
		m.opened(s.info())
		m.show(s, &sequence)
		s.close()
	}
}

// show sends pictures until the screen is lost or the mirror is stopped.
func (m *mirror) show(s screen, sequence *uint32) {
	m.mu.Lock()
	m.isLost, m.compressing = false, 0
	m.mu.Unlock()
	delivered := make(chan struct{})
	go func() {
		defer close(delivered)
		m.deliver(s, sequence)
		m.lose()
	}()
	m.capture(s)
	m.lose()
	<-delivered
}

func (m *mirror) lose() {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.isLost = true
	m.room.Broadcast()
}

func (m *mirror) capture(s screen) {
	want := wantKeyframe
	var next time.Time
	for {
		// A laptop's display can change 165 times a second, and a mouse moves even more often.
		// The iPad can't show that. A picture that comes late doesn't hold up the ones after it.
		gap := time.Second / time.Duration(m.rate()+m.rate()/30) // a little more, so that no picture of a 60 Hz display is left out
		if latest := time.Now().Add(-gap); next.Before(latest) {
			next = latest
		}
		time.Sleep(time.Until(next))
		next = next.Add(gap)
		keyframe, ok := m.waitForRoom()
		if !ok {
			return
		}
		if keyframe {
			want = wantKeyframe
		}
		switch s.capture(want) {
		case nil:
			want = wantChange
		case errUnchanged:
			m.compressed(nil)
		default:
			return
		}
	}
}

// deliver sends what comes out of the encoder.
func (m *mirror) deliver(s screen, sequence *uint32) {
	info, isFirst := s.info(), true
	for {
		picture, err := s.next()
		if m.isOver() {
			return
		}
		if err == errUnchanged {
			continue
		}
		if err != nil {
			return
		}
		sets, data, isKeyframe := unpack(picture.data, info.isHEVC)
		if isKeyframe {
			if len(sets) == 0 {
				sets, _, _ = unpack(picture.header, info.isHEVC)
			}
			format := []any{uint32(info.videoWidth), uint32(info.videoHeight), byte(len(sets))}
			for _, set := range sets {
				format = append(format, string(set))
			}
			m.send(newMessage(msgFormat, format...))
		} else if isFirst {
			return // an encoder that starts without a full picture would leave the iPad black
		}
		if isFirst {
			isFirst = false
			codec := "H.264"
			if info.isHEVC {
				codec = "HEVC"
			}
			m.status(fmt.Sprintf(textSending+"%d x %d, %s.", info.videoWidth, info.videoHeight, codec))
		}
		*sequence++
		m.compressed(&picture)
		m.send(newMessage(msgPicture, *sequence, isKeyframe, data))
	}
}

// waitForRoom waits until there is room for another picture, and takes it. It
// returns false when the screen is lost or the mirror is stopped.
func (m *mirror) waitForRoom() (keyframe, ok bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	start := time.Now()
	for (m.compressing >= maxCompressing || m.compressing+len(m.sentAt) >= maxPictures) && !m.stopped && !m.isLost {
		m.room.Wait()
	}
	m.numbers.waited += time.Since(start)
	m.compressing++
	keyframe, m.needKeyframe = m.needKeyframe, false
	return keyframe, !m.stopped && !m.isLost
}

// compressed is for when a picture is on its way to the iPad, or nil if there was none after all.
func (m *mirror) compressed(picture *compressed) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.compressing--
	if picture != nil {
		m.sentAt = append(m.sentAt, time.Now())
		m.numbers.bytes += len(picture.data)
		m.numbers.changes += picture.changes
		m.numbers.took += picture.took
		m.numbers.slowest = max(m.numbers.slowest, picture.took)
	}
	m.room.Signal()
}

// shown is for when the iPad says that it handed a picture to its display.
func (m *mirror) shown() {
	m.mu.Lock()
	defer m.mu.Unlock()
	if len(m.sentAt) > 0 {
		m.numbers.trip += time.Since(m.sentAt[0])
		m.sentAt = m.sentAt[1:]
	}
	m.numbers.shown++
	m.shownTimes = append(m.recent(), time.Now())
	m.room.Signal()
}

func (m *mirror) keyframe() {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.needKeyframe = true
}

func (m *mirror) stop() {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.stopped = true
	m.room.Broadcast()
}

func (m *mirror) isStopped() bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.stopped
}

func (m *mirror) isOver() bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.stopped || m.isLost
}

// recent leaves out what is older than a second.
func (m *mirror) recent() []time.Time {
	for len(m.shownTimes) > 0 && time.Since(m.shownTimes[0]) > time.Second {
		m.shownTimes = m.shownTimes[1:]
	}
	return m.shownTimes
}

// speed is how many pictures the iPad showed in the last second.
func (m *mirror) speed() float64 {
	m.mu.Lock()
	defer m.mu.Unlock()
	return float64(len(m.recent()))
}

// report tells how smooth it was since the last report.
func (m *mirror) report() (text string, perSecond float64) {
	m.mu.Lock()
	n := m.numbers
	m.numbers = numbers{since: time.Now()}
	m.mu.Unlock()
	seconds := time.Since(n.since).Seconds()
	if n.shown == 0 {
		return "No pictures since the last time.", 0
	}
	each := func(d time.Duration) float64 { return d.Seconds() * 1000 / float64(n.shown) }
	return fmt.Sprintf("In the last %.0f s: %.1f pictures a second of %.1f changes, %.1f ms to compress (slowest %.0f), %.1f ms until shown, %.0f %% of the time without room, %.1f Mbit/s.",
		seconds, float64(n.shown)/seconds, float64(n.changes)/seconds, each(n.took), n.slowest.Seconds()*1000,
		each(n.trip), 100*n.waited.Seconds()/seconds, float64(n.bytes)*8/1e6/seconds), float64(n.shown) / seconds
}
