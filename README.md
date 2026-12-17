# Recess

A small macOS menu bar utility to temporarily pause the Buffalo AirStation (WSR-3200AX4S, Arcadyan firmware) Kids Timer for 1, 2, or 6 hours, or resume it immediately.

## Build and install

Requires macOS 26 or later and Swift 6.2.

```sh
./build.sh --install
```

The app is installed to `~/Applications/Recess.app`. Your router password is stored in the macOS Keychain under service `local.recess`.

## Notes

- Tested against Buffalo WSR-3200AX4S firmware 1.47.
- The router UI does not expose the remaining temporary-pause duration via CGI, so Recess tracks the expected end time locally when you trigger a pause from the app.
