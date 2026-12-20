# TV Remote for legacy Samsung TVs

*[Italiano](README.it.md)*

A macOS menu bar remote for 2010-2013 Samsung TVs, the ones controlled with the "legacy" protocol on TCP port 55000 (C, D, E and F series, "Orsay" Smart Hub). Handy when the physical remote is gone.

## Features

- D-pad and OK, Back, Exit, Info, Smart Hub, Tools, Source, power (off)
- Color keys A/B/C/D, volume, mute, channels, number pad
- Send text to the TV's text fields (logins, searches)
- TV discovery: SSDP plus a scan of port 55000 on the local /24 networks, and on any extra network you type (for TVs behind a VLAN or a repeater, where multicast does not pass)
- Mac keyboard while the panel is open: arrows, Return = OK, Esc/Backspace = Back, H = Smart Hub, T = Tools, I = Info, X = Exit, M = Mute, +/- = volume, PgUp/PgDn = channel, 0-9
- English or Italian interface, following the system language

## Build

The Xcode Command Line Tools are enough (`xcode-select --install`), macOS 14 or later:

```sh
./build.sh
```

The app is installed in `~/Applications/TV Remote.app`. It is signed ad-hoc: on first use macOS asks for local network access.

## First connection

Open the panel, click the gear icon, then **Find TVs** (or type the IP). On the first key the TV shows a popup to authorize the remote: confirm it with the physical remote.

No physical remote? Use an identity the TV already trusts. For example, if the TV is in Home Assistant with the `samsungtv` integration (legacy method), set name `HomeAssistant` and ID `ha.component.samsung`.

## Protocol

Every packet is `type (1 byte) + LE length + "iphone.iapp.samsung" + LE length + payload`.

- Authorization (type 0): `0x64 0x00` + name, ID and name in base64, each preceded by its length. Reply `0x64 0x00 0x01 0x00` = accepted, `0x64 0x00 0x00 0x00` = denied, `0x0a 0x00 …` = waiting for the popup.
- Key (type 0): `0x00 0x00 0x00` + `KEY_…` code in base64.
- Text (type 1): `0x01 0x00` + text in base64.

The connection stays open and reconnects on its own if the TV closes it.

## License

[MIT](LICENSE)
