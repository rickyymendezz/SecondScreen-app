// SecondScreen for Windows. It makes an iPad that is connected with a USB cable
// a touch screen for this PC: a copy of the main screen, or an extra one.
package main

import (
	"flag"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// The first sentence is the headline in the window, the rest goes below it.
const (
	textNoService    = "Install Apple Devices. It's free in the Microsoft Store. Open it once."
	textNoDevice     = "Connect the iPad with the cable. Unlock it. If it's already connected, unplug it and plug it in again."
	textAppNotOpen   = "Open SecondScreen on the iPad. The cable is connected."
	textOtherVersion = "The iPad has a different version. Install the matching SecondScreen app on it."
	textConnected    = "Connected to "
	textSending      = "Sending "
	textCannot       = "Can't "
)

func main() {
	first := flag.String("show", "", "what the iPad shows first: mirror or extend")
	hidden := flag.Bool("hidden", false, "start next to the clock, without the window")
	logFile := flag.String("log", "", "where the messages go")
	check := flag.Bool("check", false, "try taking and compressing pictures, without an iPad")
	quit := flag.Bool("quit", false, "end the SecondScreen that is open")
	install := flag.String("install-driver", "", "for the installer: the setup file of the display driver")
	remove := flag.Bool("remove-driver", false, "for the uninstaller: remove the display driver")
	flag.Parse()
	switch {
	case *quit:
		if !quitOther() {
			os.Exit(1)
		}
		return
	case *install != "":
		os.Exit(installDriver(*install))
	case *remove:
		os.Exit(removeDriver())
	}
	if *check {
		checkScreen(*first == "extend")
		return
	}
	if alreadyRunning() {
		if !showOther() {
			showMessage("SecondScreen is already open.")
		}
		return
	}

	file := settingsFile()
	if *logFile == "" {
		*logFile = filepath.Join(filepath.Dir(file), "log.txt")
	}
	os.MkdirAll(filepath.Dir(*logFile), 0o755)
	log, _ := os.Create(*logFile) // writing to no file does nothing
	var writing sync.Mutex
	say := func(text string) {
		writing.Lock()
		defer writing.Unlock()
		log.WriteString(time.Now().Format("15:04:05  ") + text + "\r\n")
	}

	now := loadSettings(file)
	switch *first {
	case "mirror":
		now.Content = showScreen
	case "extend":
		now.Content = showExtra
	}
	touch := &touchStyle{fingersSend: sendFingers, mouseSend: sendMouse}
	extra := &extraScreen{state: extraDisplay, show: showExtraDisplay, hide: hideExtraDisplay, ownsDriver: ownsDriver()}
	a := &app{touch: touch, file: file, log: say, show: showStatus, extra: extra, settings: now, waiting: textNoDevice}
	a.host = &host{
		dial: dialMux, status: onlyChanges(a.report), log: say,
		openScreen: func(options screenOptions) (screen, error) {
			extra.use(options)
			return openScreen(options)
		},
		fingers: newFingers(touch.send), pen: newPen(sendPen), content: now.Content, smooth: now.Picture == pictureSmoothest,
	}
	runWindow(now, *hidden, func(setting, choice int) {
		a.change(setting, choice)
		if setting == settingReady {
			go a.host.run()
			go a.measure()
		}
	})
	a.host.fingers.lift()
	a.host.pen.lift()
	extra.end()
}

// onlyChanges leaves out a text that is the same as the one before.
func onlyChanges(say func(string)) func(string) {
	var mu sync.Mutex
	last := ""
	return func(text string) {
		mu.Lock()
		defer mu.Unlock()
		if text != last {
			last = text
			say(text)
		}
	}
}
