# Recess

A small macOS menu bar utility to temporarily pause the Buffalo AirStation (WSR-3200AX4S, Arcadyan firmware) Kids Timer for 1, 2, or 6 hours, or resume it immediately.

## Build and install

Requires macOS 27 or later and Swift 6.4.

```sh
./build.sh --install
```

The app is installed to `~/Applications/Recess.app`. Your router password is stored in the macOS Keychain under service `local.recess`.

## URL scheme (Shortcuts / Siri)

Recess registers the `recess://` URL scheme so you can trigger it from Apple Shortcuts (and invoke the shortcut by name with Siri):

- Pause for 1–12 hours: `recess://pause?hours=1` (e.g. `1`, `2`, `6`)
- Resume immediately: `recess://resume`

## Notes

- Tested against Buffalo WSR-3200AX4S firmware 1.47.
- The router UI does not expose the remaining temporary-pause duration via CGI, so Recess tracks the expected end time locally when you trigger a pause from the app.
