# SecondScreen for Windows

Makes an iPad on a USB-C cable a touch screen for this PC: a copy of the main screen, or an extra one.

## Build and test

You need Go 1.24 or later and, for the Windows program, the MinGW-w64 C++ compiler.

- Tests: `go test ./...`
- Icon and manifest, only after changing them: `x86_64-w64-mingw32-windres -O coff -o rsrc_windows_amd64.syso SecondScreen.rc`
- Windows program: `CGO_ENABLED=1 GOOS=windows GOARCH=amd64 CC=x86_64-w64-mingw32-gcc CXX=x86_64-w64-mingw32-g++ go build -trimpath -ldflags="-s -w -H windowsgui" -o SecondScreen.exe .`
- Installer, which needs NSIS and the program from the step before: `makensis installer/SecondScreen.nsi`
- On a PC without an iPad, `SecondScreen.exe -check > check.txt` tries taking and compressing pictures. Add `-show extend` for the extra screen.

## How it works

1. `usbmux.go` asks Apple's USB service on this PC (Apple Devices or iTunes, at 127.0.0.1:27015) which iPads are on the cable and opens a connection to the app on the first one.
2. `session.go` waits for the app's hello and starts sending the screen that was chosen.
3. `screen_windows.cpp` takes and compresses the pictures, and `mirror.go` sends them. Both happen at the same time: while one picture is compressed, the next one is taken. Smoothest makes the pictures three quarters as wide and high, and asks the encoder for speed.
4. `fingers.go` with `input_windows.cpp` passes touches on to Windows, and `pen.go` does the same for a pen, with its pressure and tilt.
5. `window_windows.cpp` is the window and the icon next to the clock, and `app.go` connects it with the rest.

The extra screen is found by its adapter's name, because Windows renumbers displays. `extra.go` puts it on the desktop only while the iPad shows it, so that no window gets lost there. Mirror, a pulled cable and Quit turn it off, and Windows moves its windows to another display.

## The installer

`installer/SecondScreen.nsi` installs the program for everyone on the PC and, for the extra screen, the [Virtual Display Driver](https://github.com/VirtualDrivers/Virtual-Display-Driver). The driver's files in `installer/display` are the unchanged, signed ones from that project, with its MIT license. `vdd_settings.xml` is ours and holds the sizes of the iPads.

- Windows itself asks whether to trust the driver's publisher. The installer doesn't answer for the person.
- A driver that was there before stays as it is, also when SecondScreen is uninstalled.
- `installer/try-installer.ps1` tries all of it on a throwaway computer. GitHub runs it for every pull request that changes this folder.

While something moves, the log says every ten seconds how many pictures the iPad showed, how often the screen changed, and where the time went.

Settings and the messages of the last run are in `%APPDATA%\SecondScreen`.
