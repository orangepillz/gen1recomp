# Switch 2 controller helper for macOS

This project-local Swift package enables Nintendo Switch 2 controllers for
gen1recomp on macOS. It is based on the MIT-licensed
[`caqlayan/procon2-mac`](https://github.com/caqlayan/procon2-mac) helper and
contains hardware-tested changes for the Switch 2 Pro Controller.

The package lives under `tools/` because it is a host-side input adapter, not
a bundled game runtime. SwiftPM writes its generated output to `.build/`,
which is ignored by this directory's `.gitignore`.

## Normal use

From the gen1recomp repository root:

```sh
scripts/run-bluetooth.sh
```

The launcher builds this package on demand, starts `procon2 game`, launches
Pokémon Yellow with the local UDP receiver enabled, and stops the helper when
the game exits. Put the controller in pairing mode by holding its small sync
button until the player LEDs sweep. Keep the sticks centered for the first
second while the game calibrates them.

No DriverKit extension, virtual system controller, administrator access, or
paid Apple Developer account is required for this game-specific Bluetooth
path.

For a wired controller, `scripts/run.sh` invokes `procon2 enable`
automatically when this package has already been built.

## Manual build and diagnostics

```sh
swift build -c release --package-path tools/procon2-mac
tools/procon2-mac/.build/release/procon2 enable
tools/procon2-mac/.build/release/procon2 ble
tools/procon2-mac/.build/release/procon2 game
```

`game` connects through CoreBluetooth and streams decoded controller state to
gen1recomp over UDP on `127.0.0.1:29869`. The game only listens on that port
when launched with `POKEPORT_BLE_GAMEPAD=1`.

## Hardware-specific protocol details

The tested Switch 2 Pro Controller exposes continuous 112-byte input reports
on characteristic `7492866C-EC3E-4619-8258-32755FFCC0F9`. Those reports use
the USB-style leading payload: button bits at bytes 2-4 and packed 12-bit
sticks at bytes 5-10. Shorter BLE reports use Nintendo's alternate BLE layout
and are decoded separately.

USB VID/PID is `057E:2069`. Wired mode requires Nintendo's 17-command
initialization handshake before the HID interface begins reporting.

## Attribution

The vendored helper retains its upstream MIT license in `LICENSE`. Protocol
work also builds on the community projects credited in the source comments,
including NSW2-controller-enabler, Switch2-Controllers, and BlueRetro.
