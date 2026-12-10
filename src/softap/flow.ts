import { AppState } from 'react-native';
import {
  PTError,
  PTJoinStatus,
  PTLocationAccess,
  PTSessionStatus,
  PTTransport,
  type PTJoinResult,
  type PTSecurity,
  type PTWifiEntry,
} from '../EspProvToolkit.types';
import { PTException } from '../utils';
import {
  connectToESPDevice,
  createESPDevice,
  disconnectFromESPDevice,
  getCurrentLocationStatus,
  getCurrentNetworkSSID,
  isJoinByPrefixSupported,
  joinNetworkByPrefix,
  leaveNetworkByPrefix,
  provisionESPDevice,
  registerLocationStatusCallback,
  removeLocationStatusCallback,
  requestLocationPermission,
  scanWifiListOfESPDevice,
} from '../index';
import {
  abortable,
  isAborted,
  pause,
  untilActive,
  withinActiveTime,
  type Waiter,
} from './waiting';

// The device a walk-through talks to. `deviceNameUnknown`: Android joined the device's network
// but wouldn't say its name (no precise location); `deviceName` is then the prefix, a
// placeholder, and must not be used as the device's identity.
export type SoftapDeviceName = { deviceName: string; deviceNameUnknown?: true };

// Where a SoftAP walk-through is. Each step but idle, success and failure waits on the phone,
// the device or the user.
export type SoftapProvisioningState =
  // Nothing running: not started yet, or cancelled.
  | { step: 'idle' }
  // Asking for location (needed to read the Wi-Fi name) and reading the current network.
  | { step: 'starting' }
  // The system was asked to join the device's network and its answer hasn't come yet.
  | { step: 'askingSystem' }
  // The user joins the device's network in Settings; the walk-through goes on when the phone is on it.
  // `why` says why the system's join didn't get the phone there.
  | { step: 'joinByHand'; canAskSystem: boolean; why: JoinFallback }
  | ({ step: 'connecting' } & SoftapDeviceName)
  // `chosen` is the network the user picked, whose password comes next; none: the list shows.
  | ({
      step: 'choosingNetwork';
      networks: PTWifiEntry[];
      chosen?: PTWifiEntry;
    } & SoftapDeviceName)
  | ({ step: 'provisioning'; ssid: string } & SoftapDeviceName)
  | ({ step: 'success' } & SoftapDeviceName)
  | { step: 'failure'; error: PTException };

// Why the walk-through asks the user to join in Settings.
export type JoinFallback =
  // The system wasn't asked: join by prefix is off, or the phone can't.
  | { kind: 'not-asked' }
  // The system answered without getting the phone onto a device's network: UNAVAILABLE,
  // SYSTEM_ERROR (iOS's code in `systemCode`, for example 7 when the user cancelled), LEFT, or
  // JOINED onto a network that isn't a device's.
  | { kind: 'answered'; result: PTJoinResult }
  // No answer within the join's time with the app active (Android, when no device is found).
  | { kind: 'no-answer' }
  // The call failed: not supported (49) or refused by the system (50).
  | { kind: 'error'; error: PTException };

export interface Credentials {
  ssid: string;
  password: string;
}

export interface SoftapFlowOptions {
  // The start of the device's network name, e.g. "PROV_".
  devicePrefix: string;
  security: PTSecurity;
  proofOfPossession?: string;
  username?: string;
  // Ignored by the native side since 0.5.0; passed on only for createESPDevice's signature.
  softAPPassword?: string;
  // Ask the system to join the device's network before falling back to Settings.
  joinByPrefix: boolean;
  // A join with no answer after this long, counted while the app is active, is given up.
  joinTimeoutMs: number;
  // How often the network is read while the user joins it in Settings.
  pollIntervalMs: number;
  // Location was denied: the Wi-Fi name can't be read, so the Settings way can't see the device.
  // A returned promise is waited for before the system is asked to join, so the app's own alert
  // about it isn't covered by the system's join dialog.
  onLocationDenied?: () => void | Promise<void>;
}

export interface SoftapFlowIO {
  report(state: SoftapProvisioningState): void;
  // The user's network and password, given while choosingNetwork.
  credentials: Waiter<Credentials>;
}

// The old walk-through waited this long before connecting, as the app is often just back from
// Settings; kept until phone tests show it isn't needed.
const CONNECT_SETTLE_MS = 500;
// Location asked, and no answer after this long with the app active: no prompt is up, go on.
const LOCATION_WAIT_MS = 10_000;

// One walk-through, from finding the device's network to the device's Wi-Fi being set. Never
// rejects: the outcome is reported. Aborting stops it, closes the session and leaves the
// device's network; nothing is reported after an abort.
export async function runSoftapProvisioning(
  options: SoftapFlowOptions,
  io: SoftapFlowIO,
  signal: AbortSignal
): Promise<void> {
  const { devicePrefix } = options;
  let sessionDevice: string | undefined;
  let outcome: SoftapProvisioningState | undefined;
  try {
    io.report({ step: 'starting' });
    await askForLocation(options, signal);

    const device = await findDeviceNetwork(options, io, signal);
    const { deviceName } = device;

    io.report({ step: 'connecting', ...device });
    await pause(CONNECT_SETTLE_MS, signal);
    sessionDevice = deviceName;
    await abortable(
      signal,
      createESPDevice(
        deviceName,
        PTTransport.TRANSPORT_SOFTAP,
        options.security,
        options.proofOfPossession,
        options.softAPPassword,
        options.username
      )
    );
    const status = await abortable(signal, connectToESPDevice(deviceName));
    if (status !== PTSessionStatus.CONNECTED) {
      throw new PTException(PTError.SESSION_NOT_ESTABLISHED);
    }
    const networks = await abortable(
      signal,
      scanWifiListOfESPDevice(deviceName)
    );

    io.report({ step: 'choosingNetwork', ...device, networks });
    // The password goes straight into the call and is kept nowhere else.
    const { ssid, password } = await io.credentials.wait(signal);
    io.report({ step: 'provisioning', ...device, ssid });
    await abortable(signal, provisionESPDevice(deviceName, ssid, password));
    outcome = { step: 'success', ...device };
  } catch (error) {
    if (!signal.aborted && !isAborted(error)) {
      outcome = { step: 'failure', error: asPTException(error) };
    }
  } finally {
    // The device's network is left at the walk-through's end, after the password was sent:
    // leaving earlier would take the phone off the device before it answered.
    if (sessionDevice !== undefined) disconnectQuietly(sessionDevice);
    // Left whoever joined: a join from a run whose app was killed has the phone on the device
    // already, and would otherwise stay (iOS keeps it a day). Leave only touches the app's own
    // joins: iOS removes only configurations this app added, Android only withdraws its request.
    if (canJoinByPrefix(options)) await leaveQuietly(devicePrefix);
  }
  if (outcome !== undefined && !signal.aborted) io.report(outcome);
}

// Finds the device's network: the one the phone is on, one the system joins, or one the user
// joins in Settings.
async function findDeviceNetwork(
  options: SoftapFlowOptions,
  io: SoftapFlowIO,
  signal: AbortSignal
): Promise<SoftapDeviceName> {
  const { devicePrefix } = options;
  // Already on the device's network, whoever joined it: nothing to ask. It is still left at
  // the end, in case an earlier run of the app joined it.
  const current = await readNetworkName(signal);
  if (isDeviceNetwork(current, devicePrefix)) return { deviceName: current };
  const canAskSystem = canJoinByPrefix(options);
  let why: JoinFallback = { kind: 'not-asked' };
  if (canAskSystem) {
    io.report({ step: 'askingSystem' });
    const asked = await askSystemToJoin(options, signal);
    if (asked.joined !== undefined) return asked.joined;
    why = asked.why;
  }
  io.report({ step: 'joinByHand', canAskSystem, why });
  return { deviceName: await waitForDeviceNetwork(options, signal) };
}

// Join by prefix is on and this phone can do it.
function canJoinByPrefix(options: SoftapFlowOptions): boolean {
  try {
    return options.joinByPrefix && isJoinByPrefixSupported();
  } catch {
    return false;
  }
}

// Asks the system once to join the device's network. Gives the device's name when the phone
// joined it, and otherwise why not: declined, nothing found, an error, or no answer in time.
async function askSystemToJoin(
  options: SoftapFlowOptions,
  signal: AbortSignal
): Promise<
  | { joined: SoftapDeviceName; why?: undefined }
  | { joined?: undefined; why: JoinFallback }
> {
  const { devicePrefix } = options;
  let joined: SoftapDeviceName | undefined;
  let why: JoinFallback = { kind: 'no-answer' };
  try {
    // Android's dialog never answers when no device is found, even after its cancel button:
    // only a leave ends the request, so a join with no answer is given up after a while.
    const end = await withinActiveTime(
      signal,
      options.joinTimeoutMs,
      joinNetworkByPrefix(devicePrefix)
    );
    if (end.answered) {
      why = { kind: 'answered', result: end.value };
      if (end.value.status === PTJoinStatus.JOINED) {
        // Android can't always say the name; then the current network tells it.
        const name = end.value.name ?? (await readNetworkName(signal));
        if (name === undefined) {
          // Without precise location Android hides every name. Trust the join: its request
          // matches only the prefix, and the session doesn't need the name. The prefix stands in.
          joined = { deviceName: devicePrefix, deviceNameUnknown: true };
        } else if (isDeviceNetwork(name, devicePrefix)) {
          joined = { deviceName: name };
        }
        // A name that was read and doesn't match: not the device's network.
      }
    }
  } catch (error) {
    if (isAborted(error)) throw error;
    // Not supported (49) or refused by the system (50): the Settings way.
    why = { kind: 'error', error: asPTException(error) };
  } finally {
    // A join that didn't join leaves: that ends a pending request, closing Android's dialog,
    // and removes the configuration iOS keeps.
    if (joined === undefined) await leaveQuietly(devicePrefix);
  }
  return joined !== undefined ? { joined } : { why };
}

// Reads the network until the phone is on the device's, while the app is in front: the user
// joins it in Settings and comes back.
async function waitForDeviceNetwork(
  options: SoftapFlowOptions,
  signal: AbortSignal
): Promise<string> {
  for (;;) {
    await untilActive(signal);
    const name = await readNetworkName(signal);
    if (isDeviceNetwork(name, options.devicePrefix)) return name;
    await pause(options.pollIntervalMs, signal);
  }
}

// Reading the Wi-Fi name needs location, so it is asked for first. Denied is not an end: the
// system's join works without it.
async function askForLocation(
  options: SoftapFlowOptions,
  signal: AbortSignal
): Promise<void> {
  try {
    let access = getCurrentLocationStatus();
    if (access === PTLocationAccess.NOT_DETERMINED) {
      requestLocationPermission();
      access = await waitForLocationAnswer(signal);
    }
    if (access === PTLocationAccess.DENIED) {
      await tellLocationDenied(options, signal);
    }
  } catch (error) {
    if (isAborted(error)) throw error;
    // The location calls failed: go on, the readings will tell.
  }
}

// Tells the app location was denied, and waits until it has told the user (its promise settles)
// and the app is in front again. Otherwise the system's join dialog would land on top of the
// app's alert, or be asked while the user is in Settings, where iOS refuses it (14) and Android
// doesn't show it. A rejected promise counts as done: a bug in the app's alert mustn't stop the
// walk-through. The readings after this see location if the user turned it on meanwhile.
async function tellLocationDenied(
  options: SoftapFlowOptions,
  signal: AbortSignal
): Promise<void> {
  const told = options.onLocationDenied?.();
  if (told === undefined) return;
  await abortable(
    signal,
    Promise.resolve(told).catch(() => undefined)
  );
  await untilActive(signal);
}

async function waitForLocationAnswer(
  signal: AbortSignal
): Promise<PTLocationAccess> {
  let callbackId: number | undefined;
  let subscription: { remove(): void } | undefined;
  try {
    const answer = new Promise<PTLocationAccess>((resolve) => {
      const take = (access: PTLocationAccess) => {
        if (access !== PTLocationAccess.NOT_DETERMINED) resolve(access);
      };
      callbackId = registerLocationStatusCallback((access) => {
        take(access);
        return true;
      });
      // Android tells the answer when the app is back in front; read it then too.
      subscription = AppState.addEventListener('change', (next) => {
        if (next === 'active') take(getCurrentLocationStatus());
      });
    });
    const end = await withinActiveTime(signal, LOCATION_WAIT_MS, answer);
    return end.answered ? end.value : getCurrentLocationStatus();
  } finally {
    subscription?.remove();
    if (callbackId !== undefined) removeLocationStatusCallback(callbackId);
  }
}

// The current Wi-Fi name, or undefined when it can't be read (no Wi-Fi, no location).
function readNetworkName(signal: AbortSignal): Promise<string | undefined> {
  return abortable(
    signal,
    getCurrentNetworkSSID().catch(() => undefined)
  );
}

function isDeviceNetwork(
  name: string | undefined,
  devicePrefix: string
): name is string {
  return name !== undefined && name.startsWith(devicePrefix);
}

function disconnectQuietly(deviceName: string): void {
  try {
    disconnectFromESPDevice(deviceName);
  } catch {
    // Already closed, or never opened.
  }
}

async function leaveQuietly(devicePrefix: string): Promise<void> {
  try {
    await leaveNetworkByPrefix(devicePrefix);
  } catch {
    // Nothing joined to leave.
  }
}

function asPTException(error: unknown): PTException {
  if (error instanceof PTException) return error;
  return new PTException(PTError.RUNTIME_UNKNOWN_ERROR, {
    message: error instanceof Error ? error.message : String(error),
  });
}
