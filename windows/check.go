package main

import (
	"fmt"
	"strings"
	"time"
)

// testScreen delivers pictures even if nothing changes.
type testScreen struct {
	screen
	want int
}

func (s testScreen) capture(want int) error { return s.screen.capture(max(want, s.want)) }

// checkScreen shows whether this PC can take pictures of its screen and compress
// them, how fast, and whether it gives the memory back.
func checkScreen(extended bool) {
	run := func(name string, smooth bool, want, seconds int) {
		fmt.Printf("\n%s. Memory %.0f MB\n", name, memoryInUse())
		open := func() (screen, error) {
			s, err := openScreen(screenOptions{extended: extended, smooth: smooth, deviceWidth: 1640, deviceHeight: 2360})
			fmt.Print(encodersTried())
			if err != nil {
				return nil, err
			}
			return testScreen{s, want}, nil
		}
		var m *mirror
		send := func(message []byte) {
			if message[1] == msgPicture {
				go m.shown()
			}
		}
		m = newMirror(open, send, func(text string) { fmt.Println(strings.TrimSpace(text)) }, func(screenInfo) {}, func() int { return 600 })
		go m.run()
		for range 2 {
			time.Sleep(time.Duration(seconds) * time.Second / 2)
			text, _ := m.report()
			fmt.Printf("%s Memory %.0f MB\n", text, memoryInUse())
		}
		m.stop()
		<-m.over
		time.Sleep(200 * time.Millisecond)
		fmt.Printf("Closed. Memory %.0f MB\n", memoryInUse())
	}
	if extended {
		extra := &extraScreen{state: extraDisplay, show: showExtraDisplay, hide: hideExtraDisplay, ownsDriver: ownsDriver()}
		states := []string{"has no driver", "is off", "is on"}
		fmt.Printf("The extra screen %s", states[extraDisplay()])
		extra.use(screenOptions{extended: true, deviceWidth: 1640, deviceHeight: 2360})
		fmt.Printf(", then %s", states[extraDisplay()])
		defer func() {
			extra.end()
			fmt.Printf("\nAt the end the extra screen %s\n", states[extraDisplay()])
		}()
	}
	run("Sharpest", false, wantAnything, 6)
	run("Smoothest", true, wantAnything, 6)
	// Complete pictures are large, so memory that isn't given back shows quickly.
	run("Sharpest, complete pictures", false, wantKeyframe, 8)
	keepBuffers(true)
	run("The same, with memory left to the encoder", false, wantKeyframe, 8)
	keepBuffers(false)
	for i := range 4 {
		run(fmt.Sprint("Opened again ", i+1), true, wantAnything, 2)
	}
}
