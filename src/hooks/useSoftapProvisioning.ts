import { useCallback, useEffect, useRef, useState } from 'react';
import { AppState } from 'react-native';
import type { PTSecurity, PTWifiEntry } from '../EspProvToolkit.types';
import { getCurrentNetworkSSID } from '../index';
import {
  runSoftapProvisioning,
  type Credentials,
  type SoftapFlowOptions,
  type JoinFallback,
  type SoftapDeviceName,
  type SoftapProvisioningState,
} from '../softap/flow';
import { createWaiter, type Waiter } from '../softap/waiting';

export type { JoinFallback, SoftapDeviceName, SoftapProvisioningState };

export interface SoftapProvisioningOptions {
  // The start of the device's network name, e.g. "PROV_".
  devicePrefix: string;
  security: PTSecurity;
  proofOfPossession?: string;
  username?: string;
  /** @deprecated Ignored since 0.5.0: the session never joins, and the prefix join only joins open networks. */
  softAPPassword?: string;
  // Ask the system to join the device's network first, where the phone can. Default true.
  joinByPrefix?: boolean;
  // A join with no answer after this long, counted while the app is active, falls back to
  // Settings. Default 15000.
  joinTimeoutMs?: number;
  // How often the current network is read. Default 3000.
  pollIntervalMs?: number;
  // Called once per start when location is denied: the Wi-Fi name can't be read then. Return a
  // promise that settles once the user has answered your alert: the walk-through waits for it,
  // and for the app to be in front, before asking the system to join, so its dialog doesn't land
  // on top of yours.
  onLocationDenied?: () => void | Promise<void>;
  // Start on mount. Default true; otherwise call start().
  autoStart?: boolean;
}

export interface SoftapProvisioning {
  state: SoftapProvisioningState;
  // The phone's current Wi-Fi name, read every pollIntervalMs while the app is active.
  currentNetwork: string | undefined;
  // Starts the walk-through, or starts it again from the top: retry, or ask the system again.
  start(): void;
  // While choosingNetwork: picks the network whose password comes next; undefined goes back
  // to the list.
  chooseNetwork(network: PTWifiEntry | undefined): void;
  // While a network is chosen: sends it with the password to the device. The password is kept
  // nowhere.
  sendPassword(password: string): void;
  // Stops the walk-through: closes the session, leaves the device's network, and goes to idle.
  cancel(): void;
}

const DEFAULT_JOIN_TIMEOUT_MS = 15_000;
const DEFAULT_POLL_INTERVAL_MS = 3000;

// The phone has one Wi-Fi: a walk-through starts only once the one before has left its
// network, or that late leave could end the new one's join. Shared by every hook instance.
let lastRun: Promise<void> = Promise.resolve();

interface Run {
  controller: AbortController;
  credentials: Waiter<Credentials>;
}

/**
 * Walks through SoftAP provisioning: gets the phone onto the device's network (the system asks
 * the user, or the user joins it in Settings), opens the session, lists the networks the device
 * sees, and sends the chosen one with its password. With join by prefix on, the device's network
 * is left at the end, and on cancel, failure and unmount, whoever joined it.
 */
export function useSoftapProvisioning(
  options: SoftapProvisioningOptions
): SoftapProvisioning {
  const [state, setState] = useState<SoftapProvisioningState>({
    step: 'idle',
  });
  // The state as the commands see it; update() sets both.
  const stateRef = useRef(state);
  const runRef = useRef<Run | undefined>(undefined);
  // Options are read when a walk-through starts, so a new callback on each render is fine.
  const optionsRef = useRef(options);
  useEffect(() => {
    optionsRef.current = options;
  });
  const currentNetwork = useCurrentNetwork(
    options.pollIntervalMs ?? DEFAULT_POLL_INTERVAL_MS
  );

  const update = useCallback((next: SoftapProvisioningState) => {
    stateRef.current = next;
    setState(next);
  }, []);

  const start = useCallback(() => {
    runRef.current?.controller.abort();
    const run: Run = {
      controller: new AbortController(),
      credentials: createWaiter(),
    };
    runRef.current = run;
    const { signal } = run.controller;
    update({ step: 'starting' });
    const flowOptions = toFlowOptions(optionsRef.current, () =>
      optionsRef.current.onLocationDenied?.()
    );
    const io = {
      report: (next: SoftapProvisioningState) => {
        if (!signal.aborted) update(next);
      },
      credentials: run.credentials,
    };
    lastRun = lastRun.then(() =>
      signal.aborted
        ? undefined
        : runSoftapProvisioning(flowOptions, io, signal)
    );
  }, [update]);

  const cancel = useCallback(() => {
    runRef.current?.controller.abort();
    runRef.current = undefined;
    update({ step: 'idle' });
  }, [update]);

  const chooseNetwork = useCallback(
    (network: PTWifiEntry | undefined) => {
      const current = stateRef.current;
      if (current.step !== 'choosingNetwork') return;
      update({ ...current, chosen: network });
    },
    [update]
  );

  const sendPassword = useCallback((password: string) => {
    const current = stateRef.current;
    if (current.step !== 'choosingNetwork' || current.chosen === undefined) {
      return;
    }
    runRef.current?.credentials.give({ ssid: current.chosen.ssid, password });
  }, []);

  useEffect(() => {
    if (optionsRef.current.autoStart ?? true) start();
    // Leaving the screen stops the walk-through: the session closes and a joined network is left.
    return () => runRef.current?.controller.abort();
  }, [start]);

  return { state, currentNetwork, start, chooseNetwork, sendPassword, cancel };
}

function toFlowOptions(
  options: SoftapProvisioningOptions,
  onLocationDenied: () => void | Promise<void>
): SoftapFlowOptions {
  return {
    devicePrefix: options.devicePrefix,
    security: options.security,
    proofOfPossession: options.proofOfPossession,
    username: options.username,
    softAPPassword: options.softAPPassword,
    joinByPrefix: options.joinByPrefix ?? true,
    joinTimeoutMs: options.joinTimeoutMs ?? DEFAULT_JOIN_TIMEOUT_MS,
    pollIntervalMs: options.pollIntervalMs ?? DEFAULT_POLL_INTERVAL_MS,
    onLocationDenied,
  };
}

// The phone's current Wi-Fi name, read every intervalMs while the app is active; undefined
// when it can't be read.
function useCurrentNetwork(intervalMs: number): string | undefined {
  const [name, setName] = useState<string | undefined>(undefined);
  useEffect(() => {
    let stopped = false;
    const read = () => {
      if (AppState.currentState !== 'active') return;
      getCurrentNetworkSSID()
        .catch(() => undefined)
        .then((next) => {
          if (!stopped) setName(next);
        });
    };
    read();
    const timer = setInterval(read, intervalMs);
    return () => {
      stopped = true;
      clearInterval(timer);
    };
  }, [intervalMs]);
  return name;
}
