import { NitroModules } from 'react-native-nitro-modules';
import type { EspProvToolkit } from './EspProvToolkit.nitro';
import {
  PTSecurity,
  PTTransport,
  PTSessionStatus,
  PTError,
  PTLocationAccess,
  PTJoinStatus,
} from './EspProvToolkit.types';
import type {
  PTDevice,
  PTWifiEntry,
  PTJoinResult,
} from './EspProvToolkit.types';
import { PTException } from './utils';
import { useLocationPermissions } from './hooks/useLocationPermissions';

const EspProvToolkitHybridObject =
  NitroModules.createHybridObject<EspProvToolkit>('EspProvToolkit');

interface NativeAnswer {
  success: boolean;
  error?: number;
  systemCode?: number;
  message?: string;
}

function throwIfFailed(result: NativeAnswer): void {
  if (!result.success && result.error) {
    throw new PTException(result.error as PTError, {
      systemCode: result.systemCode,
      message: result.message,
    });
  }
}

async function handleError<T>(promise: Promise<NativeAnswer & T>): Promise<T> {
  const result = await promise;
  throwIfFailed(result);
  return result as T;
}

export async function searchForESPDevices(
  devicePrefix: string,
  transport: PTTransport,
  security: PTSecurity
): Promise<string[]> {
  const result = await handleError(
    EspProvToolkitHybridObject.searchForESPDevices(
      devicePrefix,
      transport,
      security
    )
  );
  return result.deviceNames || [];
}

export function stopSearchingForESPDevices(): void {
  EspProvToolkitHybridObject.stopSearchingForESPDevices();
}

/**
 * Creates (or replaces) the device the other calls refer to by name.
 * `softAPPassword` is ignored since 0.5.0: the session never joins the device's
 * network, and joinNetworkByPrefix() only joins open networks. Join a device whose
 * network has a password in Settings.
 */
export async function createESPDevice(
  deviceName: string,
  transport: PTTransport,
  security: PTSecurity,
  proofOfPossession?: string,
  softAPPassword?: string,
  username?: string
): Promise<void> {
  await handleError(
    EspProvToolkitHybridObject.createESPDevice(
      deviceName,
      transport,
      security,
      proofOfPossession,
      softAPPassword,
      username
    )
  );
}

export function doesESPDeviceExist(deviceName: string): boolean {
  return EspProvToolkitHybridObject.doesESPDeviceExist(deviceName);
}

export function getESPDevice(deviceName: string): PTDevice | undefined {
  try {
    const result = EspProvToolkitHybridObject.getESPDevice(deviceName);
    return result.success ? result.result : undefined;
  } catch {
    return undefined;
  }
}

export async function scanWifiListOfESPDevice(
  deviceName: string
): Promise<PTWifiEntry[]> {
  const result = await handleError(
    EspProvToolkitHybridObject.scanWifiListOfESPDevice(deviceName)
  );
  return result.networks || [];
}

export async function connectToESPDevice(
  deviceName: string
): Promise<PTSessionStatus> {
  const result = await handleError(
    EspProvToolkitHybridObject.connectToESPDevice(deviceName)
  );
  return result.status!;
}

export function disconnectFromESPDevice(deviceName: string): void {
  throwIfFailed(EspProvToolkitHybridObject.disconnectFromESPDevice(deviceName));
}

export async function provisionESPDevice(
  deviceName: string,
  ssid: string,
  password: string
): Promise<void> {
  await handleError(
    EspProvToolkitHybridObject.provisionESPDevice(deviceName, ssid, password)
  );
}

export function isESPDeviceSessionEstablished(deviceName: string): boolean {
  const result =
    EspProvToolkitHybridObject.isESPDeviceSessionEstablished(deviceName);
  if (!result.success && result.error) {
    throw new PTException(result.error);
  }
  return result.result!;
}

export async function sendDataToESPDevice(
  deviceName: string,
  path: string,
  data: string
): Promise<string> {
  const result = await handleError(
    EspProvToolkitHybridObject.sendDataToESPDevice(deviceName, path, data)
  );
  return result.str!;
}

export function getIPv4AddressOfESPDevice(
  deviceName: string
): string | undefined {
  const result =
    EspProvToolkitHybridObject.getIPv4AddressOfESPDevice(deviceName);
  if (!result.success && result.error) {
    throw new PTException(result.error);
  }
  return result.str;
}

export async function getCurrentNetworkSSID(): Promise<string | undefined> {
  const result = await handleError(
    EspProvToolkitHybridObject.getCurrentNetworkSSID()
  );
  return result.str;
}

export function requestLocationPermission(): void {
  EspProvToolkitHybridObject.requestLocationPermission();
}

export function registerLocationStatusCallback(
  callback: (access: PTLocationAccess) => boolean
): number {
  return EspProvToolkitHybridObject.registerLocationStatusCallback(callback);
}

export function removeLocationStatusCallback(id: number): boolean {
  return EspProvToolkitHybridObject.removeLocationStatusCallback(id);
}

export function getCurrentLocationStatus(): PTLocationAccess {
  return EspProvToolkitHybridObject.getCurrentLocationStatus();
}

/**
 * Whether this phone can join a network by name prefix: iOS (not the simulator),
 * and Android 10 and newer, except phones that keep two Wi-Fi connections at once.
 */
export function isJoinByPrefixSupported(): boolean {
  return EspProvToolkitHybridObject.isJoinByPrefixSupported();
}

/**
 * Asks the system to join any network whose name starts with `prefix`, and
 * resolves with what the OS answered. It never retries and has no timeout:
 * the caller decides both, and ends a join it no longer wants with
 * leaveNetworkByPrefix. A new join first ends a pending one, which resolves
 * LEFT.
 *
 * Throws PTException JOIN_NOT_SUPPORTED where isJoinByPrefixSupported() is
 * false, and JOIN_FAILED when the system refuses the request itself.
 */
export async function joinNetworkByPrefix(
  prefix: string
): Promise<PTJoinResult> {
  const answer = await handleError(
    EspProvToolkitHybridObject.joinNetworkByPrefix(prefix)
  );
  return answer.result!;
}

/**
 * Ends a join by prefix: a pending join resolves LEFT. iOS removes every Wi-Fi
 * configuration this app added whose name starts with `prefix`; Android
 * withdraws the request and unbinds the app from the network. Safe to call
 * with nothing joined.
 *
 * When the app had the phone on a matching network, it answers once the phone
 * is off it (at most 3 s), so a reading of the Wi-Fi name right after it doesn't
 * see the device any more.
 */
export async function leaveNetworkByPrefix(prefix: string): Promise<void> {
  await handleError(EspProvToolkitHybridObject.leaveNetworkByPrefix(prefix));
}

// Export enums as values
export {
  PTSecurity,
  PTTransport,
  PTSessionStatus,
  PTLocationAccess,
  PTError,
  PTJoinStatus,
};

// Export types
export type { PTWifiEntry, PTDevice, PTJoinResult };

// export hooks
export { useLocationPermissions };
export { useSoftapProvisioning } from './hooks/useSoftapProvisioning';
export type {
  JoinFallback,
  SoftapDeviceName,
  SoftapProvisioning,
  SoftapProvisioningOptions,
  SoftapProvisioningState,
} from './hooks/useSoftapProvisioning';
export { getErrorDescription, PTException } from './utils';
export type { PTErrorDetails } from './utils';
