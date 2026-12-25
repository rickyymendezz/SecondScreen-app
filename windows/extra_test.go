package main

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestExtraScreen(t *testing.T) {
	state, moves := extraNotExtended, 0
	newScreen := func(ownsDriver bool) *extraScreen {
		return &extraScreen{ownsDriver: ownsDriver, state: func() int { return state },
			show: func(width, height int) bool {
				if width != 1640 || height != 2360 {
					t.Errorf("shown for %d x %d", width, height)
				}
				state, moves = extraReady, moves+1
				return true
			},
			hide: func() bool { state, moves = extraNotExtended, moves+1; return true },
		}
	}
	expect := func(name string, wantState, wantMoves int) {
		t.Helper()
		if state != wantState || moves != wantMoves {
			t.Errorf("%s: state %d after %d changes, want %d after %d", name, state, moves, wantState, wantMoves)
		}
		moves = 0
	}
	extend := screenOptions{extended: true, deviceWidth: 1640, deviceHeight: 2360}
	start := time.Now()

	e := newScreen(false)
	e.use(extend)
	e.use(extend) // again after the display was lost for a moment
	expect("extend", extraReady, 1)
	e.check(false, start)
	e.check(false, start.Add(4*time.Second))
	e.check(true, start.Add(5*time.Second))
	e.check(false, start.Add(6*time.Second))
	e.check(false, start.Add(10*time.Second))
	expect("a loose cable", extraReady, 0)
	e.check(false, start.Add(11*time.Second))
	expect("the iPad is gone", extraNotExtended, 1)
	e.use(extend)
	e.use(screenOptions{})
	expect("back to mirror", extraNotExtended, 2)
	e.use(extend)
	e.end()
	e.use(extend) // the picture may still be running
	expect("quit", extraNotExtended, 2)

	state = extraReady // the person extended to it in Windows
	e = newScreen(false)
	e.use(screenOptions{})
	e.end()
	expect("a display that was never used here", extraReady, 0)
	e = newScreen(false)
	e.use(extend)
	expect("it was on already", extraReady, 0)
	e.use(screenOptions{})
	expect("then mirror", extraNotExtended, 1)
	e.use(extend)
	expect("then extend", extraReady, 1)
	e.end()
	expect("then quit", extraNotExtended, 1)
	state = extraReady
	e = newScreen(true)
	e.use(screenOptions{})
	expect("the display that came with the installer", extraNotExtended, 1)

	state = extraMissing
	e = newScreen(false)
	e.use(extend)
	e.end()
	expect("no driver", extraMissing, 0)
}

func TestCorner(t *testing.T) {
	file := filepath.Join(t.TempDir(), "new", "extra-screen.json")
	if got := loadCorner(file); got != (corner{}) {
		t.Errorf("without a file: %v", got)
	}
	want := corner{-2360, 40}
	if err := want.save(file); err != nil {
		t.Fatal(err)
	}
	if got := loadCorner(file); got != want {
		t.Errorf("got %v, want %v", got, want)
	}
	os.WriteFile(file, []byte(`{"x": 5, "y": "?"}`), 0o644)
	if got := loadCorner(file); got != (corner{}) {
		t.Errorf("a broken file: %v", got)
	}
}
