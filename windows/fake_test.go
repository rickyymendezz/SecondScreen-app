package main

import (
	"bufio"
	"encoding/binary"
	"fmt"
	"io"
	"net"
	"sync"
	"testing"
)

// fakeService stands in for Apple's USB service, with fake iPads plugged into it.
type fakeService struct {
	net.Listener
	mu       sync.Mutex
	watchers []net.Conn
	devices  map[int]*fakeDevice
	asked    []int
}

func newFakeService(t *testing.T) *fakeService {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	s := &fakeService{Listener: l, devices: map[int]*fakeDevice{}}
	t.Cleanup(func() { l.Close() })
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go s.serve(c)
		}
	}()
	return s
}

func (s *fakeService) dial() (net.Conn, error) { return net.Dial("tcp", s.Addr().String()) }

func reply(w io.Writer, body string) {
	packet := binary.LittleEndian.AppendUint32(nil, uint32(16+len(body)))
	packet = append(packet, 1, 0, 0, 0, 8, 0, 0, 0, 1, 0, 0, 0)
	w.Write(append(packet, body...))
}

// The two kinds of packet as Apple's service writes them.
func result(number int) string {
	return fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>MessageType</key>
	<string>Result</string>
	<key>Number</key>
	<integer>%d</integer>
</dict>
</plist>
`, number)
}

func attached(id int, kind string) string {
	return fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>DeviceID</key>
	<integer>%d</integer>
	<key>MessageType</key>
	<string>Attached</string>
	<key>Properties</key>
	<dict>
		<key>ConnectionSpeed</key>
		<integer>480000000</integer>
		<key>ConnectionType</key>
		<string>%s</string>
		<key>DeviceID</key>
		<integer>%d</integer>
		<key>EscapedFullServiceName</key>
		<string>a &amp; b</string>
		<key>NetworkAddress</key>
		<data>
		HAIAAA==
		</data>
		<key>SerialNumber</key>
		<string>fake</string>
	</dict>
</dict>
</plist>
`, id, kind, id)
}

func (s *fakeService) serve(c net.Conn) {
	m, err := readMux(c)
	if err != nil {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if m["MessageType"] == "Listen" {
		reply(c, result(0))
		for id, d := range s.devices {
			reply(c, attached(id, d.kind))
		}
		s.watchers = append(s.watchers, c)
		return
	}
	id := m["DeviceID"].(int)
	s.asked = append(s.asked, id)
	d := s.devices[id]
	switch {
	case m["PortNumber"] != 0xCFBA: // 47823 is 0xBACF; the service wants its two bytes swapped
		reply(c, result(4))
	case d == nil:
		reply(c, result(2))
	case !d.isOpen():
		reply(c, result(3))
	default:
		reply(c, result(0))
		go d.accept(c)
		return
	}
	c.Close()
}

func (s *fakeService) plugIn(id int, d *fakeDevice) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.devices[id] = d
	for _, w := range s.watchers {
		reply(w, attached(id, d.kind))
	}
}

func (s *fakeService) pull(id int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	d := s.devices[id]
	delete(s.devices, id)
	for _, w := range s.watchers {
		reply(w, fmt.Sprintf(`<plist version="1.0"><dict><key>MessageType</key><string>Detached</string><key>DeviceID</key><integer>%d</integer></dict></plist>`, id))
	}
	d.lose()
}

func (s *fakeService) askedFor() []int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]int(nil), s.asked...)
}

// fakeDevice does what the SecondScreen app on the iPad does.
type fakeDevice struct {
	kind    string // "USB" or "Network"
	version uint16

	mu    sync.Mutex
	open  bool
	conn  net.Conn
	shows int // how often it was told to show a picture
}

func newFakeDevice() *fakeDevice {
	return &fakeDevice{kind: "USB", version: protocolVersion, open: true}
}

func (d *fakeDevice) isOpen() bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.open
}

func (d *fakeDevice) setOpen(open bool) {
	d.mu.Lock()
	d.open = open
	d.mu.Unlock()
	if !open {
		d.lose()
	}
}

func (d *fakeDevice) lose() {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.conn != nil {
		d.conn.Close()
		d.conn = nil
	}
}

func (d *fakeDevice) write(b []byte) {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.conn != nil {
		d.conn.Write(b)
	}
}

func (d *fakeDevice) accept(c net.Conn) {
	d.lose()
	d.mu.Lock()
	d.conn = c
	d.mu.Unlock()
	hello := binary.BigEndian.AppendUint16(nil, d.version)
	hello = append(binary.BigEndian.AppendUint32(hello, 4), "iPad"...)
	hello = append(hello, 0, 0, 0x06, 0x68, 0, 0, 0x09, 0x38)
	d.write(newMessage(msgHello, hello))
	r := bufio.NewReader(c)
	for {
		m, err := readMessage(r)
		if err != nil {
			return
		}
		if m.kind == msgShow && len(m.payload) == 1 && m.payload[0] == 1 {
			d.mu.Lock()
			d.shows++
			d.mu.Unlock()
		}
	}
}
