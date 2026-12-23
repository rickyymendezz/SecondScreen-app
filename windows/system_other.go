//go:build !windows

package main

import (
	"errors"
	"net"
)

// For trying the program on a Mac.
func dialMux() (net.Conn, error) { return net.Dial("unix", "/var/run/usbmuxd") }

func alreadyRunning() bool { return false }

func keepAwake() (end func()) { return func() {} }

func openScreen(screenOptions) (screen, error) {
	return nil, errors.New("show this computer's screen: only Windows can do that")
}

func sendFingers([]finger) bool { return false }
func sendPen(penSample) bool    { return false }
func sendMouse(finger) bool     { return false }

func keepBuffers(bool)      {}
func memoryInUse() float64  { return 0 }
func encodersTried() string { return "" }

func showOther() bool                { return false }
func showMessage(string)             {}
func showStatus(status)              {}
func extraDisplay() int              { return extraMissing }
func showExtraDisplay(_, _ int) bool { return false }
func hideExtraDisplay() bool         { return true }
func ownsDriver() bool               { return false }
func installDriver(string) int       { return 1 }
func removeDriver() int              { return 1 }
func quitOther() bool                { return true }

func runWindow(_ settings, _ bool, changed func(setting, choice int)) {
	changed(settingReady, 0)
	select {}
}
