package main

/*
#cgo CXXFLAGS: -std=c++17 -O2 -Wall -Wextra -DWINVER=0x0A00 -D_WIN32_WINNT=0x0A00
#cgo LDFLAGS: -static -ld3d11 -ldxgi -lmfplat -lmfuuid -lole32 -luuid -lstrmiids -lgdi32 -luser32
#include "screen_windows.h"
*/
import "C"

import (
	"errors"
	"runtime"
	"time"
	"unsafe"
)

// openScreen starts taking pictures of the main display, or of the extra one.
func openScreen(want screenOptions) (screen, error) {
	runtime.LockOSThread()
	options := C.ScreenOptions{
		device_width: C.int(want.deviceWidth), device_height: C.int(want.deviceHeight),
		scale: 1, bits_per_second: 50_000_000,
	}
	if want.extended {
		options.extended = 1
	}
	if want.smooth { // the same numbers as on the Mac
		options.scale, options.bits_per_second, options.fast = 0.75, 30_000_000, 1
	}
	var info C.ScreenInfo
	var problem [200]C.char
	s := C.screen_open(&options, &info, &problem[0], C.int(len(problem)))
	if s == nil {
		runtime.UnlockOSThread()
		return nil, errors.New(C.GoString(&problem[0]))
	}
	return &windowsScreen{s, screenInfo{
		left: int(info.left), top: int(info.top), width: int(info.width), height: int(info.height),
		videoWidth: int(info.video_width), videoHeight: int(info.video_height), isHEVC: info.is_hevc != 0,
	}}, nil
}

func keepBuffers(keep bool) {
	number := C.int(0)
	if keep {
		number = 1
	}
	C.screen_keep_buffers(number)
}

func encodersTried() string { return C.GoString(C.screen_tried()) }

type windowsScreen struct {
	screen *C.Screen
	about  screenInfo
}

func (s *windowsScreen) info() screenInfo { return s.about }

func (s *windowsScreen) capture(want int) error {
	return outcome(C.screen_capture(s.screen, C.ScreenWant(want)))
}

func (s *windowsScreen) next() (compressed, error) {
	var picture C.ScreenPicture
	if err := outcome(C.screen_next(s.screen, &picture)); err != nil {
		return compressed{}, err
	}
	return compressed{
		data:    C.GoBytes(unsafe.Pointer(picture.data), picture.size),
		header:  C.GoBytes(unsafe.Pointer(picture.header), picture.header_size),
		took:    time.Duration(float64(picture.encode_ms) * float64(time.Millisecond)),
		changes: int(picture.changes),
	}, nil
}

func outcome(result C.ScreenResult) error {
	switch result {
	case C.SCREEN_PICTURE:
		return nil
	case C.SCREEN_UNCHANGED:
		return errUnchanged
	}
	return errScreenLost
}

func (s *windowsScreen) close() {
	C.screen_close(s.screen)
	runtime.UnlockOSThread()
}

func toWindows(f finger) C.Finger {
	return C.Finger{id: C.uint32_t(f.id), x: C.int(f.x), y: C.int(f.y), state: C.FingerState(f.state)}
}

func sendFingers(all []finger) bool {
	list := make([]C.Finger, len(all))
	for i, one := range all {
		list[i] = toWindows(one)
	}
	return C.send_fingers(&list[0], C.int(len(list))) != 0
}

func sendPen(one penSample) bool {
	return C.send_pen(&C.PenSample{
		x: C.int(one.x), y: C.int(one.y), pressure: C.int(one.pressure),
		tilt_x: C.int(one.tiltX), tilt_y: C.int(one.tiltY), state: C.FingerState(one.state),
	}) != 0
}

func sendMouse(one finger) bool {
	f := toWindows(one)
	return C.send_mouse(f.x, f.y, f.state) != 0
}
