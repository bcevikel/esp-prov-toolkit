import { AppState } from 'react-native';
import { NitroModules } from 'react-native-nitro-modules';
import {
  PTError,
  PTJoinStatus,
  PTLocationAccess,
  PTSecurity,
  PTSessionStatus,
} from '../../EspProvToolkit.types';
import {
  runSoftapProvisioning,
  type Credentials,
  type SoftapFlowOptions,
  type SoftapProvisioningState,
} from '../flow';
import { createWaiter } from '../waiting';

// The native object behind the toolkit's calls: one object, filled with mocks below, that
// index.tsx takes when it loads.
jest.mock('react-native-nitro-modules', () => {
  const native = {};
  return { NitroModules: { createHybridObject: () => native } };
});
// Only AppState is used; the real react-native index doesn't load under this Babel config.
jest.mock('react-native', () => ({
  AppState: { currentState: 'active', addEventListener: jest.fn() },
}));

const NATIVE_CALLS = [
  'getCurrentLocationStatus',
  'requestLocationPermission',
  'registerLocationStatusCallback',
  'removeLocationStatusCallback',
  'getCurrentNetworkSSID',
  'isJoinByPrefixSupported',
  'joinNetworkByPrefix',
  'leaveNetworkByPrefix',
  'createESPDevice',
  'connectToESPDevice',
  'scanWifiListOfESPDevice',
  'provisionESPDevice',
  'disconnectFromESPDevice',
] as const;
const mockNative = NitroModules.createHybridObject(
  'EspProvToolkit'
) as unknown as Record<(typeof NATIVE_CALLS)[number], jest.Mock>;
for (const call of NATIVE_CALLS) mockNative[call] = jest.fn();

const PREFIX = 'REACT_';
const DEVICE = 'REACT_73E484';
const HOME = 'Home Wi-Fi';
const NETWORKS = [{ ssid: HOME, rssi: -40, auth: 3 }];

const options: SoftapFlowOptions = {
  devicePrefix: PREFIX,
  security: PTSecurity.SECURITY_0,
  joinByPrefix: true,
  joinTimeoutMs: 15_000,
  pollIntervalMs: 3000,
};

// AppState as the flow sees it: a state to set and listeners to tell.
const appListeners = new Set<(state: string) => void>();
function setAppState(next: 'active' | 'background' | 'inactive') {
  (AppState as { currentState: string }).currentState = next;
  for (const listener of [...appListeners]) listener(next);
}

let network: string | undefined;
function answerJoin(result: {
  status: PTJoinStatus;
  name?: string;
  systemCode?: number;
}) {
  mockNative.joinNetworkByPrefix.mockResolvedValue({ success: true, result });
}

beforeEach(() => {
  jest.useFakeTimers();
  jest.resetAllMocks();
  appListeners.clear();
  (AppState as { currentState: string }).currentState = 'active';
  (AppState.addEventListener as jest.Mock).mockImplementation(
    (_type: string, listener: (state: string) => void) => {
      appListeners.add(listener);
      return { remove: () => appListeners.delete(listener) };
    }
  );
  network = HOME;
  mockNative.getCurrentLocationStatus.mockReturnValue(PTLocationAccess.GRANTED);
  mockNative.getCurrentNetworkSSID.mockImplementation(async () =>
    network === undefined
      ? { success: false, error: PTError.RUNTIME_UNKNOWN_ERROR }
      : { success: true, str: network }
  );
  mockNative.isJoinByPrefixSupported.mockReturnValue(true);
  mockNative.leaveNetworkByPrefix.mockResolvedValue({ success: true });
  mockNative.createESPDevice.mockResolvedValue({ success: true });
  mockNative.connectToESPDevice.mockResolvedValue({
    success: true,
    status: PTSessionStatus.CONNECTED,
  });
  mockNative.scanWifiListOfESPDevice.mockResolvedValue({
    success: true,
    networks: NETWORKS,
  });
  mockNative.provisionESPDevice.mockResolvedValue({ success: true });
  mockNative.disconnectFromESPDevice.mockReturnValue({ success: true });
});

afterEach(() => {
  jest.useRealTimers();
});

// Runs a walk-through and records every state it reports.
function startFlow(flowOptions: SoftapFlowOptions = options) {
  const states: SoftapProvisioningState[] = [];
  const credentials = createWaiter<Credentials>();
  const controller = new AbortController();
  const done = runSoftapProvisioning(
    flowOptions,
    { report: (state) => states.push(state), credentials },
    controller.signal
  );
  const steps = () => states.map((state) => state.step);
  const last = (): SoftapProvisioningState =>
    states[states.length - 1] ?? { step: 'idle' };
  return { states, steps, last, credentials, controller, done };
}

async function settle(ms = 0) {
  await jest.advanceTimersByTimeAsync(ms);
}

describe('runSoftapProvisioning', () => {
  it('skips the join when the phone is already on the device network, and leaves it once done', async () => {
    network = DEVICE;
    const flow = startFlow();
    await settle(1000);
    expect(mockNative.joinNetworkByPrefix).not.toHaveBeenCalled();
    expect(flow.last()).toEqual({
      step: 'choosingNetwork',
      deviceName: DEVICE,
      networks: NETWORKS,
    });

    flow.credentials.give({ ssid: HOME, password: 'secret' });
    await flow.done;
    expect(mockNative.provisionESPDevice).toHaveBeenCalledWith(
      DEVICE,
      HOME,
      'secret'
    );
    expect(flow.steps()).toEqual([
      'starting',
      'connecting',
      'choosingNetwork',
      'provisioning',
      'success',
    ]);
    expect(mockNative.disconnectFromESPDevice).toHaveBeenCalledWith(DEVICE);
    // A join left over from a run whose app was killed is left too.
    expect(mockNative.leaveNetworkByPrefix).toHaveBeenCalledTimes(1);
    expect(mockNative.leaveNetworkByPrefix).toHaveBeenCalledWith(PREFIX);
    const provisioned =
      mockNative.provisionESPDevice.mock.invocationCallOrder[0]!;
    const left = mockNative.leaveNetworkByPrefix.mock.invocationCallOrder[0]!;
    expect(left).toBeGreaterThan(provisioned);
    // The password is in no reported state.
    expect(JSON.stringify(flow.states)).not.toContain('secret');
  });

  it('leaves nothing when join by prefix is off', async () => {
    network = DEVICE;
    const flow = startFlow({ ...options, joinByPrefix: false });
    await settle(1000);
    flow.credentials.give({ ssid: HOME, password: 'secret' });
    await flow.done;
    expect(flow.last().step).toBe('success');
    expect(mockNative.leaveNetworkByPrefix).not.toHaveBeenCalled();
  });

  it('joins by prefix, provisions, then leaves the joined network once done', async () => {
    answerJoin({ status: PTJoinStatus.JOINED, name: DEVICE });
    const flow = startFlow();
    await settle(1000);
    expect(mockNative.joinNetworkByPrefix).toHaveBeenCalledWith(PREFIX);
    expect(flow.steps()).toEqual([
      'starting',
      'askingSystem',
      'connecting',
      'choosingNetwork',
    ]);
    expect(mockNative.leaveNetworkByPrefix).not.toHaveBeenCalled();

    flow.credentials.give({ ssid: HOME, password: 'secret' });
    await flow.done;
    expect(flow.last()).toEqual({ step: 'success', deviceName: DEVICE });
    expect(mockNative.leaveNetworkByPrefix).toHaveBeenCalledTimes(1);
    const provisioned =
      mockNative.provisionESPDevice.mock.invocationCallOrder[0]!;
    const left = mockNative.leaveNetworkByPrefix.mock.invocationCallOrder[0]!;
    expect(left).toBeGreaterThan(provisioned);
  });

  it('reads the name when the join says none', async () => {
    answerJoin({ status: PTJoinStatus.JOINED });
    mockNative.joinNetworkByPrefix.mockImplementation(async () => {
      network = DEVICE;
      return { success: true, result: { status: PTJoinStatus.JOINED } };
    });
    const flow = startFlow();
    await settle(1000);
    expect(flow.last()).toMatchObject({
      step: 'choosingNetwork',
      deviceName: DEVICE,
    });
  });

  it('trusts a join whose name Android hides, and says the name is unknown', async () => {
    // Without precise location: no name in the answer, and the network can't be read.
    answerJoin({ status: PTJoinStatus.JOINED });
    network = undefined;
    const flow = startFlow();
    await settle(1000);
    expect(flow.last()).toEqual({
      step: 'choosingNetwork',
      deviceName: PREFIX,
      deviceNameUnknown: true,
      networks: NETWORKS,
    });
    expect(mockNative.createESPDevice).toHaveBeenCalledWith(
      PREFIX,
      expect.anything(),
      expect.anything(),
      undefined,
      undefined,
      undefined
    );
    // The join is kept until the end.
    expect(mockNative.leaveNetworkByPrefix).not.toHaveBeenCalled();

    flow.credentials.give({ ssid: HOME, password: 'secret' });
    await flow.done;
    expect(flow.last()).toEqual({
      step: 'success',
      deviceName: PREFIX,
      deviceNameUnknown: true,
    });
    expect(mockNative.leaveNetworkByPrefix).toHaveBeenCalledTimes(1);
  });

  it('does not trust a join onto a network whose name was read and is not the device', async () => {
    answerJoin({ status: PTJoinStatus.JOINED });
    const flow = startFlow();
    await settle(0);
    expect(flow.last()).toMatchObject({
      step: 'joinByHand',
      why: { kind: 'answered' },
    });
    expect(mockNative.leaveNetworkByPrefix).toHaveBeenCalledTimes(1);
    flow.controller.abort();
    await flow.done;
  });

  it('falls back to Settings after a declined join, and goes on once the phone is on the device', async () => {
    answerJoin({ status: PTJoinStatus.UNAVAILABLE });
    const flow = startFlow();
    await settle(0);
    expect(flow.last()).toEqual({
      step: 'joinByHand',
      canAskSystem: true,
      why: {
        kind: 'answered',
        result: expect.objectContaining({ status: PTJoinStatus.UNAVAILABLE }),
      },
    });
    expect(mockNative.leaveNetworkByPrefix).toHaveBeenCalledTimes(1);

    // The user is in Settings: no readings count while the app is away.
    setAppState('background');
    network = DEVICE;
    await settle(10_000);
    expect(flow.last().step).toBe('joinByHand');
    setAppState('active');
    await settle(1000);
    expect(flow.last()).toMatchObject({
      step: 'choosingNetwork',
      deviceName: DEVICE,
    });

    flow.controller.abort();
    await flow.done;
    // Left at the end too: it removes only the app's own joins, never the user's.
    expect(mockNative.leaveNetworkByPrefix).toHaveBeenCalledTimes(2);
  });

  it('falls back to Settings after an iOS error or a refused request', async () => {
    answerJoin({ status: PTJoinStatus.SYSTEM_ERROR, systemCode: 7 });
    let flow = startFlow();
    await settle(0);
    expect(flow.last()).toEqual({
      step: 'joinByHand',
      canAskSystem: true,
      why: {
        kind: 'answered',
        result: expect.objectContaining({
          status: PTJoinStatus.SYSTEM_ERROR,
          systemCode: 7,
        }),
      },
    });
    flow.controller.abort();
    await flow.done;

    mockNative.joinNetworkByPrefix.mockResolvedValue({
      success: false,
      error: PTError.JOIN_FAILED,
    });
    flow = startFlow();
    await settle(0);
    expect(flow.last()).toEqual({
      step: 'joinByHand',
      canAskSystem: true,
      why: {
        kind: 'error',
        error: expect.objectContaining({ code: PTError.JOIN_FAILED }),
      },
    });
    flow.controller.abort();
    await flow.done;
  });

  it('gives up on an unanswered join after the wait with the app active, not while a dialog is up', async () => {
    mockNative.joinNetworkByPrefix.mockReturnValue(new Promise(() => {}));
    const flow = startFlow();
    await settle(0);
    expect(flow.last().step).toBe('askingSystem');

    // Android's dialog puts the app in the background: the clock stops.
    setAppState('background');
    await settle(120_000);
    expect(flow.last().step).toBe('askingSystem');
    expect(mockNative.leaveNetworkByPrefix).not.toHaveBeenCalled();

    setAppState('active');
    await settle(14_000);
    expect(flow.last().step).toBe('askingSystem');
    await settle(1000);
    expect(flow.last()).toEqual({
      step: 'joinByHand',
      canAskSystem: true,
      why: { kind: 'no-answer' },
    });
    expect(mockNative.leaveNetworkByPrefix).toHaveBeenCalledTimes(1);

    flow.controller.abort();
    await flow.done;
  });

  it('goes straight to Settings where the phone cannot join by prefix', async () => {
    mockNative.isJoinByPrefixSupported.mockReturnValue(false);
    const flow = startFlow();
    await settle(0);
    expect(mockNative.joinNetworkByPrefix).not.toHaveBeenCalled();
    expect(flow.last()).toEqual({
      step: 'joinByHand',
      canAskSystem: false,
      why: { kind: 'not-asked' },
    });
    flow.controller.abort();
    await flow.done;
  });

  it('closes the session and leaves when aborted, and reports nothing more', async () => {
    answerJoin({ status: PTJoinStatus.JOINED, name: DEVICE });
    const flow = startFlow();
    await settle(1000);
    expect(flow.last().step).toBe('choosingNetwork');
    const reported = flow.states.length;

    flow.controller.abort();
    await flow.done;
    expect(mockNative.disconnectFromESPDevice).toHaveBeenCalledWith(DEVICE);
    expect(mockNative.leaveNetworkByPrefix).toHaveBeenCalledTimes(1);
    expect(flow.states.length).toBe(reported);
  });

  it('leaves a pending join when aborted while asking the system', async () => {
    mockNative.joinNetworkByPrefix.mockReturnValue(new Promise(() => {}));
    const flow = startFlow();
    await settle(0);
    flow.controller.abort();
    await flow.done;
    // Once for the pending join, once at the walk-through's end.
    expect(mockNative.leaveNetworkByPrefix).toHaveBeenCalledTimes(2);
    expect(flow.last().step).toBe('askingSystem');
  });

  it('reports a failed connect with its code, and leaves', async () => {
    answerJoin({ status: PTJoinStatus.JOINED, name: DEVICE });
    mockNative.connectToESPDevice.mockResolvedValue({
      success: false,
      error: PTError.SESSION_INIT_ERROR,
    });
    const flow = startFlow();
    await settle(1000);
    await flow.done;
    const last = flow.last();
    expect(last.step).toBe('failure');
    expect(last.step === 'failure' && last.error.code).toBe(
      PTError.SESSION_INIT_ERROR
    );
    expect(mockNative.leaveNetworkByPrefix).toHaveBeenCalledTimes(1);
  });

  it('asks for location first and tells once when it is denied', async () => {
    network = DEVICE;
    mockNative.getCurrentLocationStatus.mockReturnValue(
      PTLocationAccess.NOT_DETERMINED
    );
    let tell: ((access: PTLocationAccess) => boolean) | undefined;
    mockNative.registerLocationStatusCallback.mockImplementation((callback) => {
      tell = callback;
      return 1;
    });
    const onLocationDenied = jest.fn();
    const flow = startFlow({ ...options, onLocationDenied });
    await settle(0);
    expect(mockNative.requestLocationPermission).toHaveBeenCalledTimes(1);
    expect(mockNative.getCurrentNetworkSSID).not.toHaveBeenCalled();

    mockNative.getCurrentLocationStatus.mockReturnValue(
      PTLocationAccess.DENIED
    );
    tell?.(PTLocationAccess.DENIED);
    await settle(1000);
    expect(onLocationDenied).toHaveBeenCalledTimes(1);
    expect(mockNative.removeLocationStatusCallback).toHaveBeenCalledWith(1);
    expect(flow.last().step).toBe('choosingNetwork');
    flow.controller.abort();
    await flow.done;
  });

  // The app's alert about location, as a promise the test settles.
  function deniedWithAlert() {
    mockNative.getCurrentLocationStatus.mockReturnValue(
      PTLocationAccess.DENIED
    );
    let close: (() => void) | undefined;
    let fail: ((error: Error) => void) | undefined;
    const onLocationDenied = jest.fn(
      () =>
        new Promise<void>((resolve, reject) => {
          close = resolve;
          fail = reject;
        })
    );
    answerJoin({ status: PTJoinStatus.JOINED, name: DEVICE });
    const flow = startFlow({ ...options, onLocationDenied });
    return {
      flow,
      onLocationDenied,
      close: () => close?.(),
      fail: (error: Error) => fail?.(error),
    };
  }

  it("waits for the app's location alert before asking the system to join", async () => {
    const { flow, onLocationDenied, close } = deniedWithAlert();
    await settle(60_000);
    expect(onLocationDenied).toHaveBeenCalledTimes(1);
    expect(mockNative.getCurrentNetworkSSID).not.toHaveBeenCalled();
    expect(mockNative.joinNetworkByPrefix).not.toHaveBeenCalled();
    expect(flow.steps()).toEqual(['starting']);

    close();
    await settle(1000);
    expect(mockNative.joinNetworkByPrefix).toHaveBeenCalledWith(PREFIX);
    expect(flow.last().step).toBe('choosingNetwork');
    flow.controller.abort();
    await flow.done;
  });

  it('after the alert, waits for the app to be in front before joining', async () => {
    // The user tapped Settings: the alert is done while the app is in the background.
    const { flow, close } = deniedWithAlert();
    await settle(0);
    setAppState('background');
    close();
    await settle(10_000);
    expect(mockNative.joinNetworkByPrefix).not.toHaveBeenCalled();

    setAppState('active');
    await settle(1000);
    expect(mockNative.joinNetworkByPrefix).toHaveBeenCalledWith(PREFIX);
    flow.controller.abort();
    await flow.done;
  });

  it('stops while the location alert is up when cancelled, and joins nothing', async () => {
    const { flow } = deniedWithAlert();
    await settle(1000);
    flow.controller.abort();
    await flow.done;
    expect(mockNative.joinNetworkByPrefix).not.toHaveBeenCalled();
    expect(mockNative.createESPDevice).not.toHaveBeenCalled();
    expect(flow.steps()).toEqual(['starting']);
  });

  it('goes on when the location alert fails', async () => {
    const { flow, fail } = deniedWithAlert();
    await settle(0);
    fail(new Error('alert broke'));
    await settle(1000);
    expect(mockNative.joinNetworkByPrefix).toHaveBeenCalledWith(PREFIX);
    flow.controller.abort();
    await flow.done;
  });
});
