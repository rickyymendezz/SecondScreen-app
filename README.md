# SecondScreen

Use an iPad as a touch screen for a computer, over a USB-C cable. No account, and nothing on screen leaves the cable.

This repository holds the desktop programs. They need the SecondScreen app on the iPad, which is separate and not on the App Store yet.

| Folder | What it is | State |
| --- | --- | --- |
| [mac](mac) | App for macOS 14 or later | Mirror and Extend work on one Apple silicon Mac |
| [windows](windows) | Program for Windows 10 (version 1809 or later) and Windows 11 | Mirror and Extend work on one Windows 11 PC |

## On a Mac

1. Download the newest `SecondScreen-….dmg` from the [releases page](https://github.com/rickyymendezz/SecondScreen-app/releases) and open it.
2. Drag SecondScreen onto Applications, then open it from there.
3. Allow Screen Recording for the picture and Accessibility for touch. If macOS asks to quit and reopen the app, let it.
4. Connect the iPad with the cable, unlock it, tap Trust if it asks, and open SecondScreen on it.
5. Choose Mirror or Extend, the frame rate, a sharper or a smoother picture, and how touch works.

Closing the window keeps the iPad running. To quit, click the two rectangles in the menu bar and choose Quit.

## On Windows

1. Install Apple Devices from the Microsoft Store and open it once.
2. Download the newest `SecondScreen-…-Setup.exe` from the [releases page](https://github.com/rickyymendezz/SecondScreen-app/releases) and open it. The installer isn't signed yet, so Windows may warn that it doesn't know the publisher. To install it anyway, click More info, then Run anyway.
3. Connect the iPad with the cable, unlock it, tap Trust if it asks, and open SecondScreen on it.
4. Choose Mirror or Extend, the frame rate, a sharper or a smoother picture, and how touch works.

Closing the window keeps the iPad running. To quit, right-click the icon next to the clock.

Extend needs the open source [Virtual Display Driver](https://github.com/VirtualDrivers/Virtual-Display-Driver), which is a separate project. The installer adds it. Windows asks first whether you trust it.

If the iPad isn't found, unplug it and plug it in again while Apple Devices is open.

## Limits

- Tried on one PC with AMD graphics. The iPad app needs a PC that can compress HEVC video in hardware.
- On Windows, programs that run as administrator ignore touches from the iPad.

## License

You can read this code, but it isn't open source: copying, changing or selling it needs permission. The published programs are free to install and use. See [LICENSE](LICENSE).

The Virtual Display Driver in `windows/installer/display` is a separate project with its own [MIT license](windows/installer/display/LICENSE.txt).
