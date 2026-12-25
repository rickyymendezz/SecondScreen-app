package main

/*
#cgo LDFLAGS: -lsetupapi -lnewdev
#include <stdlib.h>
#include "display_windows.h"
*/
import "C"

import (
	"os"
	"path/filepath"
	"syscall"
	"time"
	"unsafe"
)

func extraDisplay() int { return int(C.extra_state()) }

func showExtraDisplay(deviceWidth, deviceHeight int) bool {
	at := loadCorner(cornerFile())
	return C.extra_show(C.int(deviceWidth), C.int(deviceHeight), C.int(at.X), C.int(at.Y)) != 0
}

// hideExtraDisplay remembers where the display was, because Windows forgets it.
func hideExtraDisplay() bool {
	var x, y C.int
	wasOn := C.extra_place(&x, &y) != 0
	if C.extra_hide() == 0 {
		return false
	}
	if wasOn {
		corner{int(x), int(y)}.save(cornerFile())
	}
	return true
}

// The installer leaves this file next to the program when the driver came with it.
const ownDriverFile = "driver-installed"

func ownsDriver() bool {
	program, err := os.Executable()
	if err != nil {
		return false
	}
	_, err = os.Stat(filepath.Join(filepath.Dir(program), ownDriverFile))
	return err == nil
}

// installDriver is for the installer. It returns a Windows error code.
func installDriver(setupFile string) int {
	full, err := filepath.Abs(setupFile)
	if err != nil {
		return 1
	}
	name, err := syscall.UTF16PtrFromString(full)
	if err != nil {
		return 1
	}
	result := int(C.driver_install((*C.wchar_t)(unsafe.Pointer(name))))
	// Windows puts a new display on the desktop. It should only be there while the iPad shows it.
	for i := 0; i < 20 && result == 0; i++ {
		time.Sleep(500 * time.Millisecond)
		if extraDisplay() == extraReady {
			time.Sleep(time.Second)
			C.extra_hide()
			break
		}
	}
	return result
}

func removeDriver() int { return int(C.driver_remove()) }
