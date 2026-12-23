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
	return C.extra_show(C.int(deviceWidth), C.int(deviceHeight)) != 0
}
func hideExtraDisplay() bool { return C.extra_hide() != 0 }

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
			hideExtraDisplay()
			break
		}
	}
	return result
}

func removeDriver() int { return int(C.driver_remove()) }
