package main

import (
	"bufio"
	"errors"
	"io"
	"net"
	"sync"
)

// serveDevice shows something on the iPad at the other end of conn, until the
// connection ends.
func (h *host) serveDevice(conn net.Conn) error {
	outgoing := newQueue()
	defer outgoing.close()
	go func() {
		defer conn.Close()
		for m := outgoing.next(); m != nil; m = outgoing.next() {
			if _, err := conn.Write(m); err != nil {
				return
			}
		}
	}()

	reader := bufio.NewReaderSize(conn, 256<<10)
	hello, err := readMessage(reader)
	if err != nil {
		return err
	}
	f := fields{rest: hello.payload}
	version, name, width, height := f.uint16(), f.text(), f.uint32(), f.uint32()
	if hello.kind != msgHello || f.err != nil {
		return errors.New("the iPad did not say hello")
	}
	if version != protocolVersion {
		h.status(textOtherVersion)
		_, err := io.Copy(io.Discard, reader) // trying again would only make the iPad flicker
		return err
	}

	s := &session{
		host: h, send: outgoing.add, width: int(width), height: int(height),
	}
	h.status(textConnected + name + ".")
	h.begin(s)
	defer h.end(s)
	defer keepAwake()()
	for {
		m, err := readMessage(reader)
		if err != nil {
			return err
		}
		if err := s.receive(m); err != nil {
			return err
		}
	}
}

// session is one connected iPad.
type session struct {
	host          *host
	send          func([]byte)
	width, height int // of the iPad

	mu     sync.Mutex
	mirror *mirror
}

func (s *session) show(what content, smooth bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.stopMirror()
	s.send(newMessage(msgShow, byte(1)))
	options := screenOptions{extended: what == showExtra, smooth: smooth, deviceWidth: s.width, deviceHeight: s.height}
	open := func() (screen, error) { return s.host.openScreen(options) }
	use := func(info screenInfo) {
		s.host.fingers.use(info)
		s.host.pen.use(info)
	}
	s.mirror = newMirror(open, s.send, s.host.status, use, func() int { return int(s.host.rate.Load()) })
	s.mirror.after, s.host.last = s.host.last, s.mirror
	go s.mirror.run()
}

// sayPen tells the iPad whether it may send its pen as a pen. An app that doesn't know this
// message skips it.
func (s *session) sayPen(take bool) { s.send(newMessage(msgPenReady, take)) }

func (s *session) stopMirror() {
	if s.mirror != nil {
		s.mirror.stop()
		s.mirror = nil
	}
	s.host.fingers.lift()
	s.host.pen.lift()
}

func (s *session) receive(m message) error {
	f := fields{rest: m.payload}
	switch m.kind {
	case msgPictureShown:
		if m := s.currentMirror(); m != nil {
			m.shown()
		}
	case msgNeedKeyframe:
		if m := s.currentMirror(); m != nil {
			m.keyframe()
		}
	case msgTouches:
		s.host.fingers.receive(&f)
	case msgPen:
		s.host.pen.receive(&f)
	}
	return f.err
}

func (s *session) currentMirror() *mirror {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.mirror
}

func (s *session) end() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.stopMirror()
}
