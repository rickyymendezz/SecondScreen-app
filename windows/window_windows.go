package main

/*
#cgo CXXFLAGS: -DUNICODE
#cgo LDFLAGS: -lgdiplus -lcomctl32 -ldwmapi -lshell32
#include <stdlib.h>
#include "window_windows.h"
*/
import "C"

import (
	"runtime"
	"unsafe"
)

// Windows sends the messages for a window to the thread that made it.
func init() { runtime.LockOSThread() }

var windowCallback func(setting, choice int)

//export windowChanged
func windowChanged(setting, choice C.int) { windowCallback(int(setting), int(choice)) }

// runWindow shows the window until the person quits. It first calls changed
// with setting -1, when the window is ready.
func runWindow(now settings, hidden bool, changed func(setting, choice int)) {
	windowCallback = changed
	list := [settingCount]C.int{C.int(now.Content), C.int(now.Rate), C.int(now.Picture), C.int(now.Touch)}
	hide := C.int(0)
	if hidden {
		hide = 1
	}
	C.window_run(&list[0], hide)
}

func showStatus(s status) {
	headline, detail := C.CString(s.headline), C.CString(s.detail)
	defer C.free(unsafe.Pointer(headline))
	defer C.free(unsafe.Pointer(detail))
	C.window_status(headline, detail, C.State(s.state), C.Action(s.action))
}

func showOther() bool { return C.window_show_other() != 0 }

func showMessage(text string) {
	c := C.CString(text)
	defer C.free(unsafe.Pointer(c))
	C.window_message(c)
}

func quitOther() bool { return C.window_quit_other() != 0 }
