# SecondScreen for Mac

Uses an iPad or iPhone as a second screen for a Mac over a USB-C cable, with touch. No account, no subscription. It makes no network connections.

This is the source of the Mac app, version 1.1.0. It needs the SecondScreen app on the iPad or iPhone, which is not part of this repository.

## Build

You need macOS 14 or later and Xcode 16 or later.

1. Open `SecondScreen.xcodeproj` in Xcode.
2. Click the blue SecondScreen project, then Signing & Capabilities, and choose your team. A free Apple Account works. Add it in Xcode > Settings > Accounts.
3. Choose **SecondScreen Mac** and **My Mac**, then press Run. The SecondScreen window opens, and two overlapping rectangles appear in the menu bar.

To check that it compiles, without signing:

```bash
xcodebuild -project SecondScreen.xcodeproj -scheme "SecondScreen Mac" -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
```

To make the download, you need a paid Apple Developer team, its "Developer ID Application" certificate and Xcode signed in to its account. Then run `./make-download.sh TEAM_ID NEW_FOLDER`. It signs the app, has Apple check it and puts it in a disk image.

## Allow

- **Screen Recording** is needed to send the picture. Press the button in the SecondScreen window, allow it in System Settings, then quit and reopen the app.
- **Accessibility** is needed for touch. Without it, the picture still works.

macOS ties both to the app's signature. If you change the team, you may have to allow them again.

## Use

Open SecondScreen on both devices and connect the cable. They find each other. The first time, unlock the iPad and tap Trust.

The **SecondScreen** window on the Mac shows what is being sent and has all the choices below. It opens when you start the app. Closing it leaves the app running. To get it back, open the app again, or click the two rectangles in the menu bar and choose **Settings…**. The menu has the same choices, and Quit.

The window ignores the keyboard, so typing meant for another app cannot change a setting. A choice works at once and is kept.

**On the iPad** (Display in the menu)

- **Mirror** shows a copy of the main display.
- **Extend** gives the device a screen of its own. Drag windows onto it, and place it in System Settings > Displays. It goes away about 5 seconds after the cable is unplugged. It is always the shape of the device held sideways. If it does not work, the app goes back to Mirror and says so.

**Frame rate**

60 or 30 pictures a second, at most. A still screen sends nothing new.

**Picture**

- **Sharpest** uses every pixel of the device.
- **Smoothest** uses three quarters of them each way. It is a little softer, a little smoother and reacts a little faster.

**Touch**

**Live**, the default, is for buttons and faders. The Mac's mouse button goes down when a finger lands, stays down while it holds or moves, and goes up when it lifts. A Mac has one pointer, so only one finger holds at a time: a new finger takes over from the last, unless that one is moving a fader. Two fingers scroll if they land together and then move together. Live has no right click; use Scroll for that.

A soft dot shows where each finger is. The mouse pointer is left out of the picture while you touch, until the mouse moves.

**Scroll** is for pages and documents:

| Finger action | On the Mac |
| --- | --- |
| Tap | Click |
| Double tap | Double click |
| Move one finger, or two | Scroll. A flick keeps going, and a touch stops it |
| Hold still for half a second, until a ring shows, then lift | Right click |
| Hold until the ring shows, then move | Click and drag, to move windows or select text |

**Off** ignores the fingers.

## How it works

- `Core` holds the message format, the USB link, gestures and frame pacing. Its tests run with `swift test` inside that folder.
- `MacApp` captures the main display, or a virtual one made for the device, compresses it to HEVC in hardware and sends it through the USB service built into macOS.
- The app on the device shows each frame at once and sends every finger back. The Mac decides what the fingers mean.
- At most three frames are on their way at any moment. When the device falls behind, frames are skipped before compression, so delay does not build up.

## Limits

- **Extend** uses a private macOS interface, because there is no public way to make a display without hardware. A macOS update can break it, and the Mac app can't go into the Mac App Store.
- One device at a time, and only over the cable.
- The picture has no sound.
