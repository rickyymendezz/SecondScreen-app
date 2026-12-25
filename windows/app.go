package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// The settings in the window, in the order that the window knows them by.
const (
	settingContent = iota
	settingRate
	settingPicture
	settingTouch
	settingCount
)

const settingReady = -1 // the window is open

// settings are kept between runs. Each number is the position of a choice.
type settings struct {
	Content content `json:"content"`
	Rate    int     `json:"rate"`
	Picture int     `json:"picture"`
	Touch   int     `json:"touch"`
}

var rates = []int{60, 30}

const (
	pictureSharpest = iota
	pictureSmoothest
)

func settingsFile() string {
	folder, err := os.UserConfigDir()
	if err != nil {
		return ""
	}
	return filepath.Join(folder, "SecondScreen", "settings.json")
}

func loadSettings(file string) settings {
	var first, s settings
	data, err := os.ReadFile(file)
	if err != nil || json.Unmarshal(data, &s) != nil ||
		s.Content < showScreen || s.Content > showExtra || s.Rate < 0 || s.Rate >= len(rates) ||
		s.Picture < pictureSharpest || s.Picture > pictureSmoothest || s.Touch < 0 || s.Touch > touchOff {
		return first
	}
	return s
}

func (s settings) save(file string) error {
	data, _ := json.Marshal(s)
	if err := os.MkdirAll(filepath.Dir(file), 0o755); err != nil {
		return err
	}
	return os.WriteFile(file, data, 0o644)
}

// What the window shows at the top.
type status struct {
	headline, detail string
	state, action    int
}

const (
	stateWaiting = iota
	stateConnected
	stateProblem
)

const (
	actionNone = iota
	actionAppleDevices
	actionDisplayDriver
)

// app connects the window with everything else.
type app struct {
	host  *host
	touch *touchStyle
	file  string
	log   func(string)
	show  func(status)
	extra *extraScreen

	mu        sync.Mutex
	settings  settings
	connected string // what the iPad is called, or nothing
	waiting   string
	picture   string // what is being sent, or why nothing is
	speed     float64
	shown     status
}

const (
	extraMissing = iota
	extraNotExtended
	extraReady
)

func (a *app) change(setting, choice int) {
	a.mu.Lock()
	switch setting {
	case settingContent:
		a.settings.Content = content(choice)
		a.picture, a.speed = "", 0
	case settingRate:
		a.settings.Rate = choice
	case settingPicture:
		a.settings.Picture = choice
	case settingTouch:
		a.settings.Touch = choice
	}
	now := a.settings
	a.mu.Unlock()

	a.host.setRate(rates[now.Rate])
	if setting == settingReady || setting == settingTouch {
		a.host.fingers.lift()
		a.touch.set(now.Touch)
		a.host.setPen(now.Touch == touchFingers)
	}
	if setting == settingReady || setting == settingContent || setting == settingPicture {
		a.host.choose(now.Content, now.Picture == pictureSmoothest)
	}
	if setting != settingReady {
		if err := now.save(a.file); err != nil {
			a.log("Can't save the settings: " + err.Error())
		}
	}
	a.refresh()
}

// report takes a text from the host.
func (a *app) report(text string) {
	a.log(text)
	a.mu.Lock()
	switch {
	case strings.HasPrefix(text, textConnected):
		a.connected, a.picture = strings.TrimSuffix(strings.TrimPrefix(text, textConnected), "."), ""
	case strings.HasPrefix(text, textSending), strings.HasPrefix(text, textCannot):
		a.picture = text
	default:
		a.connected, a.waiting = "", text
	}
	a.speed = 0
	a.mu.Unlock()
	a.refresh()
}

// measure keeps the number in the window up to date, and the log useful.
func (a *app) measure() {
	for i := 1; ; i++ {
		time.Sleep(time.Second)
		speed := a.host.speed()
		a.mu.Lock()
		a.speed = speed
		isConnected := a.connected != ""
		a.mu.Unlock()
		a.extra.check(isConnected, time.Now())
		a.refresh()
		if i%10 == 0 {
			if text, perSecond := a.host.report(); perSecond >= 5 {
				a.log(text)
			}
		}
	}
}

func (a *app) refresh() {
	a.mu.Lock()
	now := a.status()
	changed := now != a.shown
	a.shown = now
	a.mu.Unlock()
	if changed {
		a.show(now)
	}
}

func (a *app) status() status {
	if a.connected == "" {
		headline, detail, _ := strings.Cut(a.waiting, ". ")
		now := status{headline: strings.TrimSuffix(headline, "."), detail: detail}
		if a.waiting == textNoService {
			now.action = actionAppleDevices
		}
		return now
	}
	now := status{headline: "Connected to " + a.connected, state: stateConnected}
	switch {
	case a.settings.Content == showExtra && a.extra.state() == extraMissing:
		now.detail, now.state, now.action = "Extend needs the free Virtual Display Driver.", stateProblem, actionDisplayDriver
	case a.settings.Content == showExtra && strings.HasPrefix(a.picture, textCannot) && a.extra.state() == extraNotExtended:
		now.detail, now.state = "Press Windows + P and choose Extend, so that Windows uses the extra screen.", stateProblem
	case strings.HasPrefix(a.picture, textCannot):
		now.detail, now.state = a.picture, stateProblem
	case a.picture == "":
		now.detail = "Starting the picture."
	case a.speed < 1:
		now.detail = strings.TrimPrefix(a.picture, textSending) + "\nNothing is moving."
	default:
		now.detail = fmt.Sprintf("%s\n%.0f pictures a second right now.", strings.TrimPrefix(a.picture, textSending), a.speed)
	}
	return now
}
