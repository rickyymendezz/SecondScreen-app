package main

import (
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"math"
)

// The messages that the SecondScreen app on the iPad sends and understands.
// Each one is a marker byte, a type byte, a 32-bit big-endian length and the
// payload.

const (
	protocolVersion = 6
	devicePort      = 47823

	marker        = 0x53
	messageHeader = 6
	messageLimit  = 32 << 20
)

const (
	msgHello        = 1
	msgFormat       = 2
	msgPicture      = 3
	msgPictureShown = 4
	msgNeedKeyframe = 5
	msgTouches      = 6
	msgShow         = 8
	msgLast         = 12 // the app also has messages that this program doesn't use
)

type message struct {
	kind    byte
	payload []byte
}

func readMessage(r io.Reader) (message, error) {
	var header [messageHeader]byte
	if _, err := io.ReadFull(r, header[:]); err != nil {
		return message{}, err
	}
	length := binary.BigEndian.Uint32(header[2:])
	if header[0] != marker || header[1] == 0 || header[1] > msgLast || length > messageLimit {
		return message{}, fmt.Errorf("unreadable message from the iPad (type %d, %d bytes)", header[1], length)
	}
	payload := make([]byte, length)
	_, err := io.ReadFull(r, payload)
	return message{header[1], payload}, err
}

func newMessage(kind byte, parts ...any) []byte {
	b := []byte{marker, kind, 0, 0, 0, 0}
	for _, part := range parts {
		switch v := part.(type) {
		case byte:
			b = append(b, v)
		case bool:
			if v {
				b = append(b, 1)
			} else {
				b = append(b, 0)
			}
		case uint32:
			b = binary.BigEndian.AppendUint32(b, v)
		case string: // length first
			b = append(binary.BigEndian.AppendUint32(b, uint32(len(v))), v...)
		case []byte: // the rest of the message
			b = append(b, v...)
		default:
			panic(fmt.Sprintf("message: unsupported %T", part))
		}
	}
	binary.BigEndian.PutUint32(b[2:], uint32(len(b)-messageHeader))
	return b
}

// fields reads a payload from the front. The first read past its end sets err,
// and everything after that returns zero.
type fields struct {
	rest []byte
	err  error
}

func (f *fields) take(n int) []byte {
	if f.err != nil || n < 0 || n > len(f.rest) {
		f.err = errors.New("message from the iPad is too short")
		return nil
	}
	part := f.rest[:n]
	f.rest = f.rest[n:]
	return part
}

func (f *fields) uint8() byte {
	if b := f.take(1); b != nil {
		return b[0]
	}
	return 0
}

func (f *fields) uint16() uint16 {
	if b := f.take(2); b != nil {
		return binary.BigEndian.Uint16(b)
	}
	return 0
}

func (f *fields) uint32() uint32 {
	if b := f.take(4); b != nil {
		return binary.BigEndian.Uint32(b)
	}
	return 0
}

func (f *fields) float32() float32 { return math.Float32frombits(f.uint32()) }

func (f *fields) text() string { return string(f.take(int(f.uint32()))) }
