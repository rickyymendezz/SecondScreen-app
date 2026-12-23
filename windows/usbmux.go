package main

import (
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"math/bits"
	"net"
	"time"
)

// Apple's USB service opens connections to an app on an iPad or iPhone over the
// cable. It comes with the Apple Devices app or iTunes on Windows and is part of
// macOS. Each packet is a 16-byte little-endian header (total length, version,
// kind, tag) followed by a property list.

var errAppNotOpen = errors.New("the app is not open on the device")

const muxHeader, muxLimit = 16, 4 << 20

func writeMux(w io.Writer, message dict) error {
	message["ProgName"], message["ClientVersionString"] = "SecondScreen", "SecondScreen 1"
	body := writePlist(message)
	packet := make([]byte, 0, muxHeader+len(body))
	for _, v := range []uint32{uint32(muxHeader + len(body)), 1, 8, 1} {
		packet = binary.LittleEndian.AppendUint32(packet, v)
	}
	_, err := w.Write(append(packet, body...))
	return err
}

func readMux(r io.Reader) (dict, error) {
	header := make([]byte, muxHeader)
	if _, err := io.ReadFull(r, header); err != nil {
		return nil, err
	}
	length := binary.LittleEndian.Uint32(header)
	if length <= muxHeader || length > muxLimit {
		return nil, fmt.Errorf("USB service: packet of %d bytes", length)
	}
	body := make([]byte, length-muxHeader)
	if _, err := io.ReadFull(r, body); err != nil {
		return nil, err
	}
	return readPlist(body)
}

func readResult(r io.Reader) error {
	reply, err := readMux(r)
	if err != nil {
		return err
	}
	number, ok := reply["Number"].(int)
	switch {
	case reply["MessageType"] != "Result" || !ok:
		return errors.New("USB service: unexpected reply")
	case number == 3:
		return errAppNotOpen
	case number != 0:
		return fmt.Errorf("USB service: refused with %d", number)
	}
	return nil
}

// connectDevice opens a connection to a port on the device.
func connectDevice(dial func() (net.Conn, error), device int, port uint16) (net.Conn, error) {
	c, err := dial()
	if err != nil {
		return nil, err
	}
	c.SetDeadline(time.Now().Add(5 * time.Second))
	// The service expects the port in network byte order.
	if err = writeMux(c, dict{"MessageType": "Connect", "DeviceID": device, "PortNumber": int(bits.ReverseBytes16(port))}); err == nil {
		err = readResult(c)
	}
	if err != nil {
		c.Close()
		return nil, err
	}
	c.SetDeadline(time.Time{})
	return c, nil
}

// watchDevices reports devices coming and going on the cable until the service
// closes the connection. Devices that are only on Wi-Fi are left out.
func watchDevices(dial func() (net.Conn, error), ready func(), changed func(device int, attached bool)) error {
	c, err := dial()
	if err != nil {
		return err
	}
	defer c.Close()
	if err := writeMux(c, dict{"MessageType": "Listen"}); err != nil {
		return err
	}
	if err := readResult(c); err != nil {
		return err
	}
	ready()
	for {
		m, err := readMux(c)
		if err != nil {
			return err
		}
		id, ok := m["DeviceID"].(int)
		if !ok {
			continue
		}
		switch m["MessageType"] {
		case "Attached":
			if p, _ := m["Properties"].(dict); p["ConnectionType"] != "Network" {
				changed(id, true)
			}
		case "Detached":
			changed(id, false)
		}
	}
}
