# ESP32 + SwiftUI BLE Wi-Fi Provisioning (Lite)

A minimal iOS app and ESP32 firmware that put a new device on Wi-Fi over Bluetooth LE.
The phone sends the network name and password over an encrypted session, the device joins the network, and the app shows its IP address.

![Demo: scan, connect, send Wi-Fi details, device online](docs/media/demo.gif)

- **Firmware:** one C file on ESP-IDF's own `wifi_provisioning` (BLE, Security 1). Made and tested for the original ESP32.
- **iOS app:** one SwiftUI screen. Swift 6, iOS 17+. The only dependency is SwiftProtobuf.
- No cloud, no accounts, no analytics. MIT license.

This is the free, small version of the [BLE Provisioning Kit](https://oleksin2.gumroad.com/l/ble-provisioning-kit). See [Full kit](#full-kit) for what the paid kit adds.

## Requirements

- An ESP32 board (tested on an ESP32 DevKit, ESP32-D0WD-V3)
- ESP-IDF 5.x, or PlatformIO
- Xcode 16+ and an iPhone with iOS 17+ (Bluetooth LE does not work in the iOS Simulator)
- A 2.4 GHz Wi-Fi network (ESP32 chips do not use 5 GHz)

## Quick start

### 1. Flash the firmware

With ESP-IDF:

```bash
cd firmware
idf.py set-target esp32
idf.py erase-flash flash monitor
```

Or with PlatformIO:

```bash
cd firmware
pio run -e esp32 -t erase -t upload -t monitor
```

The log should end with:

```
lite: Advertising as PROV_A1B2C3. Open the app to set it up.
```

### 2. Run the app

1. Open `ios/BLEProvisioningLite.xcodeproj` in Xcode.
2. Select the `BLEProvisioningLite` target › Signing & Capabilities › pick your Team. Change the bundle ID if Xcode asks.
3. Connect your iPhone, pick it as the run destination and press Run.

### 3. Set up the device

1. Tap **Scan for Devices**, then tap your `PROV_…` device. Wait for "secure session ready".
2. Type the network name and password, then tap **Send to Device**.
3. The app shows "Your device is online" and its IP address. The serial log shows `Online. IP address: …`.

A wrong password or network name shows an error, and you can fix it and send again without a reboot.
The device saves the Wi-Fi details and joins that network on every boot.
To set it up again, erase it: `idf.py erase-flash flash` (or `pio run -e esp32 -t erase -t upload`).

## How it works

- The firmware starts `wifi_provisioning` with the BLE scheme only when it has no saved Wi-Fi details.
  It advertises as `PROV_` + the end of its MAC address, with its own service UUID.
- Each provisioning endpoint (`prov-session`, `prov-config`, …) is a BLE characteristic. The app finds them by their
  user description and sends a request by writing to the characteristic, then reads the answer back.
- Security 1: an X25519 key exchange mixed with the proof-of-possession code (PoP), then AES-256-CTR.
  The Wi-Fi password is encrypted between the app and the device.
- After the device is online, the firmware stops provisioning and frees the Bluetooth memory.

| File | Job |
| --- | --- |
| `firmware/main/main.c` | The whole firmware: provisioning, Wi-Fi join and reconnect |
| `ios/Core/Provisioner.swift` | Bluetooth: scan, connect, find endpoints, send requests |
| `ios/Core/Security1.swift` | The Security 1 handshake and AES-CTR |
| `ios/Core/WiFiConfig.swift` | The `prov-config` messages: set, apply, status |
| `ios/App/SetupModel.swift` | Screen state. The view never touches Bluetooth |
| `ios/App/ContentView.swift` | The one screen |

### Change the code or UUID

The PoP (`abcd1234`) and the service UUID are in two places, and they must match:

- `firmware/main/main.c`: `POP` and `s_service_uuid` (the UUID bytes are stored in reverse order)
- `ios/Core/Provisioner.swift`: `pop` and `serviceUUID`

Make your own UUID with `uuidgen`.

## Security note

**Lite is for learning and prototypes, not for products you ship.**

- Security 1 with a fixed PoP lets someone who records the Bluetooth traffic try PoP codes offline.
  Use Security 2 (SRP6a) and a different code for each device in a real product.
- Every device running this firmware uses the same code `abcd1234`.

## Troubleshooting

| Problem | First thing to check |
| --- | --- |
| App lists no device | Log says `Advertising as …`? If it says `Wi-Fi details found`, erase the flash |
| "The device refused the code" | App and firmware use the same PoP? |
| "Wrong Wi-Fi password" | Check the password. Letters are case-sensitive |
| "Network not found" | Is the network 2.4 GHz? Is the device close enough to the router? |
| Upload fails | Hold BOOT, tap RESET, release BOOT, upload again. Close other serial monitors |

## Full kit

The [BLE Provisioning Kit](https://oleksin2.gumroad.com/l/ble-provisioning-kit) is the complete, tested version for products you ship. It adds:

- **Security 2** (SRP6a + AES-256-GCM) with a proof-of-possession code, plus notes for a different code per device
- **ESP32, ESP32-S3 and ESP32-C3**, each tested on real boards with an iPhone 16 Pro
- **Wi-Fi network list:** the device scans and the user picks a network, no typing of names
- **Five-screen app:** Scan → Device → Wi-Fi Network → Password → Done, with dark mode and Dynamic Type
- **Clear errors** for wrong password, network not found, wrong code, Bluetooth off or denied, and lost connection
- **Device info endpoint:** name, firmware version and MAC, and an example for adding your own endpoint
- **Factory reset:** hold BOOT for 5 seconds
- **Rebrand in one file:** `kit-config.json` sets the app name, color, device name, code and UUID on both sides
- **`ProvisioningCore` Swift package:** one actor with an async API and typed errors, ready to add to your own app
- **23 unit tests**, including the full flow against a simulated device
- **Docs:** quick start, rebranding, protocol, FAQ and troubleshooting, and a hardware test list
- **License** for unlimited personal and commercial products, and 12 months of 1.x updates

## License

MIT, see [LICENSE](LICENSE). The ESP-IDF `.proto` files and the Swift code made from them keep their Apache 2.0 license,
see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
