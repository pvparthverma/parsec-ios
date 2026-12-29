# Arcsecond

A native iPhone and iPad client for the PCs on your Parsec account, built with SwiftUI and Liquid Glass.

> Arcsecond is an independent, unofficial app for personal use. It isn't made by, endorsed by or affiliated with Parsec. It doesn't include Parsec's SDK. It speaks the same protocol as Parsec's web client, which Parsec can change at any time, and Parsec's terms apply to your account when you use it.

## What it does

- Signs in with your Parsec account, including two-factor codes
- Lists your computers, with a picture of each screen from your last visit
- Streams H.264 or HEVC video, decoded in hardware, with sound
- Works as a trackpad or by direct touch, with zoom, scrolling and right-click
- Types with the on-screen keyboard, plus a bar with Esc, Tab, Ctrl, Alt, Win, arrows and F-keys
- Accepts hardware keyboards, mice, trackpads and game controllers
- Switches displays, resolution, frame rate and bandwidth during a session

## Build it

You need Xcode 27 and a device or simulator running iOS 26 or later.

1. Open `Arcsecond.xcodeproj`.
2. Create `Config/Local.xcconfig`, which Git ignores, with your own values:

   ```
   DEVELOPMENT_TEAM = YOURTEAMID
   PRODUCT_BUNDLE_IDENTIFIER = com.example.arcsecond
   ```

   You can also pick your team in Xcode under **Signing & Capabilities**.
3. Choose your iPhone and press Run.

The PC needs the Parsec app installed, signed in to the same account, with hosting turned on.

## Gestures

| | Trackpad | Direct |
| --- | --- | --- |
| Click | Tap | Tap the item |
| Right-click | Tap with two fingers | Press and hold, or tap with two fingers |
| Drag | Tap then slide, or press and hold | Slide the item |
| Scroll | Slide two fingers | Slide two fingers |
| Zoom | Pinch | Pinch |
| Keyboard | Tap with three fingers | Tap with three fingers |

The glass button opens the session controls. Drag it to any corner.

## Try it without a PC

`fakepc-cli` is a stand-in for both the Parsec service and a PC. It draws a desktop that reacts to your input.

```sh
cd Packages/StreamKit
swift run fakepc-cli --sound
```

Then turn on the two `ARCSECOND_` environment variables in the Arcsecond scheme (**Run › Arguments**) and run a debug build in the simulator. Sign in with any email and the password `demo`. An email containing `2fa` also asks for the code `123456`.

Run the tests with `swift test` in `Packages/StreamKit`.

## How it's put together

| Folder | Contents |
| --- | --- |
| `Arcsecond` | The app: screens, session controls, input surface |
| `Packages/StreamKit/Sources/StreamKit` | Sign-in, signalling, WebRTC transport, video, audio and input |
| `Packages/StreamKit/Sources/FakePC` | The stand-in PC used by the tests and `fakepc-cli` |
| `Config` | Build settings |

## Privacy

- Your password goes to Parsec and is never stored. The sign-in token is kept in the Keychain on this device.
- Screen pictures stay on the device, encrypted while it's locked and left out of backups. You can turn them off in Settings.
- Signing out removes the token and the pictures from the device.
- There are no analytics and no servers of the app's own.

## Credits

The protocol was worked out with the help of [parsec-safari](https://github.com/ukamp/parsec-safari) and [lowlat](https://github.com/nomi-san/lowlat), both MIT licensed. The code here is original. Streaming uses Google's [WebRTC](https://webrtc.org), packaged by [stasel/WebRTC](https://github.com/stasel/WebRTC).
