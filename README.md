# 🚀 ESP Provisioning Toolkit

> **Note**: This project is actively maintained and supports both iOS and Android platforms! 🛠️

## 🌟 Features

- **Cross-Platform Support** 📱
  - Full support for both iOS and Android
  - Consistent API across platforms
  - Unified error handling and reporting

- **Robust Error Handling** 🛡️
  - Detailed error messages and codes
  - Platform-specific error details
  - Easy error recovery mechanisms
  - Comprehensive error documentation

- **Fully Async API** 🔄
  - Wraps closures and handles multiple callback invocations
  - Clean and modern Swift-based implementation

- **Nitro Architecture** ⚡
  - Direct Swift execution without Objective-C intermediaries
  - Optimized performance and reduced overhead

- **New Architecture Compatible** 🏗️
  - Supports synchronous JS execution
  - Future-proof design

- **Layered API Design** 🎯
  - Direct native API access for maximum control
  - Separated hooks for modular usage
  - High-level hooks for quick implementation
  - Documentation coming soon

- **Multiple Provisioning Methods** 📡
  - SoftAP support
  - BLE support
  - Security levels 0, 1, and 2

- **Enhanced Stability** 🛡️
  - Patches and workarounds for Espressif library limitations
  - Improved reliability and performance

## 📦 Installation

### Prerequisites

- React Native 0.78.0 or higher
- iOS: Xcode 14.0 or higher
- Android: Android Studio with NDK support
- Node.js 16 or higher

### Adding the Package

```bash
pnpm add react-native-esp-prov-toolkit
# or
npm install react-native-esp-prov-toolkit
```

### Installing Peer Dependencies

```bash
pnpm add react-native-nitro-modules@^0.35.9
# or
npm install react-native-nitro-modules@^0.35.9
```

### iOS Setup

1. Run pod install:
```bash
cd ios && pod install
```

2. Add the following capabilities to your Xcode project:
   - Hotspot Configuration
   - Access WiFi Information

3. Add the following keys to your `Info.plist`:
```xml
<key>NSBluetoothAlwaysUsageDescription</key>
<string>Connect with BLE Compatible devices for Provisioning</string>
<key>NSBluetoothPeripheralUsageDescription</key>
<string>Connect with BLE Compatible devices for Provisioning</string>
<key>NSLocalNetworkUsageDescription</key>
<string>This app needs access to your local network to discover ESP devices</string>
<key>NSLocationWhenInUseUsageDescription</key>
<string>We need this to access WiFi iface</string>
```

### Android Setup

1. Add the following to your `android/build.gradle`:
```gradle
allprojects {
    repositories {
        // ... other repositories
        maven { url 'https://jitpack.io' }
    }
}
```

2. Add the following permissions to your `AndroidManifest.xml`:
```xml
<!-- Request legacy Bluetooth permissions on older devices. -->
<uses-permission android:name="android.permission.BLUETOOTH"
    android:maxSdkVersion="30" />
<uses-permission android:name="android.permission.BLUETOOTH_ADMIN"
    android:maxSdkVersion="30" />

<!-- BLE -->
<uses-permission android:name="android.permission.BLUETOOTH_SCAN" />
<uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />

<!-- Needed for SSID monitoring and Wifi Scanning & Configuring -->
<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" />
<!-- Android 12+ only shows the location dialog when both are asked -->
<uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION" />
<uses-permission android:name="android.permission.ACCESS_WIFI_STATE" />
<uses-permission android:name="android.permission.CHANGE_WIFI_STATE" />
<!-- Joining the device's network, and the SDK's network callbacks -->
<uses-permission android:name="android.permission.CHANGE_NETWORK_STATE" />
<uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />
```

3. Allow plain HTTP to the device (`192.168.4.1`). Espressif's SoftAP transport uses HTTP, and release builds refuse it by default; every request to the device then fails. Either set `android:usesCleartextTraffic="true"` on `<application>`, or allow the device's address in a network security config.

## 🚀 Basic Usage

### SoftAP Provisioning Example

`useSoftapProvisioning` walks the user through SoftAP provisioning. It runs as one cancellable flow:

1. **Starting:** asks for location if it wasn't asked yet (reading the Wi-Fi name needs it), and reads the current network. When location is denied it calls `onLocationDenied`; if that returns a promise, the walk-through waits until it settles and the app is in front before going on, so the system's join dialog doesn't land on top of your alert (a rejected promise counts as settled). A phone already on a network that starts with `devicePrefix` goes straight to connecting.
2. **Asking the system** (where `isJoinByPrefixSupported()`): `joinNetworkByPrefix(devicePrefix)`, and the user answers the system's prompt. A decline, "unavailable", an error, or no answer within `joinTimeoutMs` of the app being active falls back to step 3, and so does a join onto a network whose name was read and doesn't start with `devicePrefix`. The wait stops while a system dialog covers the app, since Android's dialog never answers when no device is found.
   - **Name unknown (Android):** without precise location (location off, denied, or approximate only) Android hides every network name, so a join can't say which device it reached. The hook trusts the join, since the request matches only names that start with `devicePrefix` and the session doesn't need the name. `deviceName` is then `devicePrefix`, a placeholder, and the states that carry it also have `deviceNameUnknown: true`. Callers that use the device name as an identity (claiming the device, matching it in discovery) must not rely on it then, and should ask for precise location instead.
3. **Join by hand:** the user joins the device's network in Settings; the hook reads the network every `pollIntervalMs` while the app is active and goes on once the phone is on it. `start()` asks the system again.
4. **Connecting**, then **choosing a network** from the ones the device sees: `chooseNetwork(network)` picks one, `chooseNetwork(undefined)` goes back to the list, and `sendPassword(password)` sends it. The password is kept nowhere.
5. **Provisioning**, then **success** or **failure**. When `joinByPrefix` is on and the phone supports it, `leaveNetworkByPrefix(devicePrefix)` runs at the end, on success, `cancel()`, failure and unmount, whoever joined: a join left over from a run whose app was killed is removed too (iOS keeps one for a day). It touches only the app's own joins: iOS removes only configurations this app added, and Android only withdraws its own request, so a network the user joined in Settings stays. It is never left earlier, as that would take the phone off the device mid-walk-through. `start()` retries from the top.

```typescript
import { Alert, AppState, Linking } from 'react-native';
import { useSoftapProvisioning, PTSecurity } from 'react-native-esp-prov-toolkit';

function ProvisionScreen() {
  const { state, currentNetwork, start, chooseNetwork, sendPassword, cancel } =
    useSoftapProvisioning({
      devicePrefix: 'PROV_',
      security: PTSecurity.SECURITY_0,
      // Optional: proofOfPossession, username,
      // joinByPrefix (default true), joinTimeoutMs (default 15000),
      // pollIntervalMs (default 3000), autoStart (default true)
      // Settles once the user has answered, so the join dialog comes after this alert.
      onLocationDenied: () =>
        new Promise<void>((resolve) =>
          Alert.alert(
            'Location',
            'Location is needed to read the Wi-Fi name.',
            [
              {
                text: 'Settings',
                // Settled once the user is back from Settings, not when Settings opens.
                onPress: () => {
                  const back = AppState.addEventListener('change', (next) => {
                    if (next === 'active') {
                      back.remove();
                      resolve();
                    }
                  });
                  Linking.openSettings();
                },
              },
              { text: 'OK', onPress: () => resolve() },
            ],
            { cancelable: true, onDismiss: () => resolve() }
          )
        ),
    });

  switch (state.step) {
    case 'idle': // not started (autoStart: false), or cancelled: call start()
    case 'starting': // asking for location, reading the network
    case 'askingSystem': // the system's join prompt is up
    case 'joinByHand': // join in Settings; state.canAskSystem: start() asks the system again
      // state.why (JoinFallback): not-asked, no-answer, answered (the PTJoinResult, with iOS's
      // systemCode, e.g. 7 when the user cancelled) or error (a PTException)
    case 'connecting': // state.deviceName; state.deviceNameUnknown: it is only the prefix
    case 'choosingNetwork': // state.networks; state.chosen: the network whose password comes next
    case 'provisioning': // state.ssid
    case 'success': // state.deviceName
    case 'failure': // state.error: a PTException; start() retries
  }
}
```

The example app's `SoftapProvScreen` is a full screen built on it.

**Changed in 0.5.0:**
- `useSoftapProvisioning` takes one options object instead of 9 positional parameters, and returns `{ state, currentNetwork, start, chooseNetwork, sendPassword, cancel }`. `provState`, `provError`, `provisionDevice`, `reset`, `deviceName`, `currentNetworkSSID` and `wifiList` are gone: they are in `state` now. `scanInterval` is `pollIntervalMs`; `promptTimeoutMs` is gone, as `onLocationDenied` is called once per start.
- `useSoftAPDevice` and `useProvisionDevice` are removed. Use `getCurrentNetworkSSID()` and the device calls below directly.
- New type exports: `SoftapProvisioningOptions`, `SoftapProvisioning`, `SoftapProvisioningState`, `SoftapDeviceName`.
- `useLocationPermissions` is unchanged.
- `softAPPassword` (in `createESPDevice` and the hook) is ignored: the session never joins the device's network, and `joinNetworkByPrefix()` only joins open networks. A device whose network has a password is joined in Settings.

Without the hook, the provisioning process follows these steps:
1. Join the ESP device's SoftAP network: from your phone's WiFi settings, or with `joinNetworkByPrefix()` (see below). Since 0.5.0 the session never joins it by itself.
2. Create the device and connect to it (`createESPDevice`, `connectToESPDevice`).
3. Scan for the WiFi networks the device sees (`scanWifiListOfESPDevice`).
4. Send the chosen network and its password (`provisionESPDevice`), then disconnect, and leave the network if you joined it.

## 📚 API Reference

### Core Functions

#### Device Management
```typescript
// Search for ESP devices with given prefix
searchForESPDevices(
  devicePrefix: string,
  transport: PTTransport,
  security: PTSecurity
): Promise<string[]>

// Create a new ESP device instance
createESPDevice(
  deviceName: string,
  transport: PTTransport,
  security: PTSecurity,
  proofOfPossession?: string,
  softAPPassword?: string, // ignored since 0.5.0, see above
  username?: string
): Promise<void>

// Check if a device exists
doesESPDeviceExist(deviceName: string): boolean

// Get device information
getESPDevice(deviceName: string): PTDevice | undefined
```

#### Joining the device's network
```typescript
// Whether this phone can join a network by name prefix: iOS (not the simulator), and
// Android 10+ except phones that keep two Wi-Fi connections at once.
isJoinByPrefixSupported(): boolean

// Asks the system once to join any network whose name starts with `prefix`, and resolves
// with what the OS answered. No retries and no timeout: the caller decides both, and ends
// a join it no longer wants with leaveNetworkByPrefix(). A new join first ends a pending
// one, which resolves LEFT. Throws PTException JOIN_NOT_SUPPORTED (49) where
// isJoinByPrefixSupported() is false, and JOIN_FAILED (50) when the system refuses the
// request itself.
joinNetworkByPrefix(prefix: string): Promise<PTJoinResult>

// Ends a join: a pending one resolves LEFT. iOS removes every Wi-Fi configuration this app
// added whose name starts with `prefix` (also after an app killed mid-join); Android
// withdraws the request and unbinds the app from the network. Safe with nothing joined.
// When the app had the phone on a matching network, it answers once the phone is off it
// (at most 3 s), so a reading of the Wi-Fi name right after it doesn't see the device.
leaveNetworkByPrefix(prefix: string): Promise<void>
```

- **iOS:** `NEHotspotConfiguration(ssidPrefix:)`, kept for a day. Apply's answer only means "stored", so the toolkit then reads the current network every 300 ms until it matches (JOINED), the join is left (LEFT), or a native backstop of 2 minutes (UNAVAILABLE, and the configuration is removed so iOS doesn't join the device later by itself). An apply error is SYSTEM_ERROR with the raw `NEHotspotConfigurationError` code in `systemCode` (for example 7: the user said no; 11: unknown, also when no matching network is around). Code 13 (already associated) goes on to read the network.
- **Android:** a network request with a prefix pattern and no internet capability. JOINED binds the whole process to the network, so the device's HTTP traffic goes there; `name` is missing when Android won't say (no precise location). Cancel, or nothing found, is UNAVAILABLE. A dialog that says "no device found" tells the app nothing: the request stays open until the app leaves.

#### Connection Management
```typescript
// Connect to an ESP device and open its session. For SoftAP the phone must already be on
// the device's network: since 0.5.0 it never asks the OS to join one. A disconnect while it
// runs wins: it answers DISCONNECTED (also when it would have failed) and the session stays
// closed.
connectToESPDevice(deviceName: string): Promise<PTSessionStatus>

// Disconnect from an ESP device. Also ends a connect still running (see above): at once on
// iOS; on Android that connect answers DISCONNECTED only when the SDK's own tries end, up to
// about 15 s later.
// The joined network: Android keeps it, and the next connect uses it again. On iOS,
// Espressif's disconnect also removes a Wi-Fi configuration named after the device, which
// may take the phone off a network joined by prefix (not measured): read the network, or
// join again, before connecting again.
disconnectFromESPDevice(deviceName: string): void

// Whether the device's session opened and was not closed since (a disconnect or a failed
// connect closes it)
isESPDeviceSessionEstablished(deviceName: string): boolean
```

#### WiFi Operations
```typescript
// Scan for available WiFi networks
scanWifiListOfESPDevice(deviceName: string): Promise<PTWifiEntry[]>

// Provision device with WiFi credentials
provisionESPDevice(
  deviceName: string,
  ssid: string,
  password: string
): Promise<PTProvisionStatus>

// Get current network SSID. Throws PTException RUNTIME_UNKNOWN_ERROR (44) on both
// platforms when the name can't be read (no Wi-Fi, or no location permission).
getCurrentNetworkSSID(): Promise<string | undefined>

// Get device's IPv4 address
getIPv4AddressOfESPDevice(deviceName: string): string | undefined
```

#### Location Permissions
```typescript
// Request location permission
requestLocationPermission(): void

// Get current location permission status
getCurrentLocationStatus(): PTLocationAccess

// Register callback for location status changes
registerLocationStatusCallback(
  callback: (access: PTLocationAccess) => boolean
): number

// Remove location status callback
removeLocationStatusCallback(id: number): boolean
```

### Enums and Types

```typescript
enum PTSecurity {
  SECURITY_0 = 0,
  SECURITY_1 = 1,
  SECURITY_2 = 2
}

enum PTTransport {
  TRANSPORT_SOFTAP = 0,
  TRANSPORT_BLE = 1
}

enum PTSessionStatus {
  CONNECTED = 0,
  CHECK_MANUALLY = 1, // deprecated: not returned since 0.5.0, a failed connect throws
  DISCONNECTED = 2
}

enum PTProvisionStatus {
  SUCCESS = 0,
  CONFIG_APPLIED = 1
}

enum PTLocationAccess {
  GRANTED = 0,
  DENIED = 1,
  NOT_DETERMINED = 2
}

enum PTJoinStatus {
  JOINED = 0,       // on a network whose name starts with the prefix; see name
  UNAVAILABLE = 1,  // Android onUnavailable; iOS: the 2-minute backstop
  SYSTEM_ERROR = 2, // iOS: apply failed; see systemCode
  LEFT = 3          // ended by leaveNetworkByPrefix() or a new join
}

interface PTJoinResult {
  status: PTJoinStatus;
  name?: string;       // JOINED: the network's name, when the OS lets it be read
  systemCode?: number; // SYSTEM_ERROR: the raw NEHotspotConfigurationError code
}
```

### Error Handling

All API functions throw `PTException` with specific error codes that can be translated to human-readable messages using `getErrorDescription(error: PTError): string`.

`PTException` has:
- `code`: the `PTError`. An error the toolkit doesn't know is `ESP_NATIVE_UNKNOWN_ERROR` (4).
- `description`: `getErrorDescription(code)`.
- `systemCode`: the OS's own error code behind it, when there is one. iOS only, for errors from the device's HTTP transport (for example -1001 timed out, -1004 can't connect).
- `nativeMessage`: the native error's message, when there is one.

## 🚧 Current Status

- ✅ iOS support available
- ✅ Android support available
- 🔄 Active maintenance and updates

## 🤔 Why Workarounds Instead of Fixes?

The Espressif libraries present some architectural challenges:
- Limited access to internal components (private/fileprivate)
- Architectural limitations that prevent direct fixes
- No ability to extend certain critical components

We've implemented workarounds to ensure stability and functionality. However, if there's community interest, we're open to creating a new branch where we can:
- Rewrite the iOS/Android libraries from scratch
- Implement proper fixes at the root level
- Create a more maintainable and extensible solution

## ⚠️ Known Problems

- **Bluetooth Adapter Issues** 📱
  - Hangs when Bluetooth adapter is killed from settings during operation (both iOS and Android)
  - iOS: Prompts and hangs if Bluetooth is off in settings
  - Android: Fails with native error if Bluetooth is off in settings
  - Connect → Disconnect → Connect cycles can cause failures due to Bluetooth adapter object reuse

### Solutions and Best Practices

1. **Prevent Hangs** ⏱️
   - Race every operation's promise with a timeout to prevent hanging
   - Example:
   ```typescript
   const timeout = new Promise((_, reject) => 
     setTimeout(() => reject(new Error('Operation timed out')), 5000)
   );
   await Promise.race([operation, timeout]);
   ```

2. **Device Instance Management** 🔄
   - Create new device instances for each provisioning cycle
   - Follow this pattern: Create → Connect → Scan → Provision
   - Do not reuse device instances after completing operations
   - Always include the create step in each cycle

## 📋 TODO

- **CI/CD Improvements** 🔄
  - Fix iOS CI pipeline
  - Add CI jobs for example project testing
    - Install and run example project on iOS
    - Install and run example project on Android

- **Bluetooth Enhancements** 📱
  - Add BLE adapter status check
    - Raise appropriate exceptions when adapter is off
  - Improve BLE permission error handling in iOS
  - Fix permission annotations on Android 

## 🔮 Future Plans

- Community-driven improvements
- Potential ground-up rewrite based on community interest

## 📝 License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## 🤝 Contributing

Contributions are welcome! Please feel free to submit a Pull Request.

---

*This project is actively maintained and developed. Stay tuned for updates!* 🎉
