import { AppState } from 'react-native';

// Thrown into a flow whose signal was aborted; the flow's finally blocks still run.
export class Aborted extends Error {
  constructor() {
    super('aborted');
    this.name = 'Aborted';
  }
}

export function isAborted(error: unknown): boolean {
  return error instanceof Aborted;
}

// Resolves with the work's answer, or rejects with Aborted as soon as the signal aborts.
// The work itself goes on: a native call can't be stopped from JS.
export function abortable<T>(
  signal: AbortSignal,
  work: Promise<T>
): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    if (signal.aborted) {
      reject(new Aborted());
      return;
    }
    const onAbort = () => reject(new Aborted());
    signal.addEventListener('abort', onAbort);
    work.then(
      (value) => {
        signal.removeEventListener('abort', onAbort);
        resolve(value);
      },
      (error) => {
        signal.removeEventListener('abort', onAbort);
        reject(error);
      }
    );
  });
}

export function pause(ms: number, signal: AbortSignal): Promise<void> {
  return new Promise<void>((resolve, reject) => {
    if (signal.aborted) {
      reject(new Aborted());
      return;
    }
    const onAbort = () => {
      clearTimeout(timer);
      reject(new Aborted());
    };
    const timer = setTimeout(() => {
      signal.removeEventListener('abort', onAbort);
      resolve();
    }, ms);
    signal.addEventListener('abort', onAbort);
  });
}

// Resolves once the app is in front ('active'); at once when it already is.
export function untilActive(signal: AbortSignal): Promise<void> {
  return new Promise<void>((resolve, reject) => {
    if (signal.aborted) {
      reject(new Aborted());
      return;
    }
    if (AppState.currentState === 'active') {
      resolve();
      return;
    }
    const onAbort = () => {
      subscription.remove();
      reject(new Aborted());
    };
    const subscription = AppState.addEventListener('change', (next) => {
      if (next === 'active') {
        subscription.remove();
        signal.removeEventListener('abort', onAbort);
        resolve();
      }
    });
    signal.addEventListener('abort', onAbort);
  });
}

export type Answer<T> = { answered: true; value: T } | { answered: false };

// Waits for the work, but gives up after `ms` counted only while the app is active. A system
// dialog puts the app in the background (Android) or makes it inactive (iOS); the clock stops
// then, so the user can take as long as they like to answer it.
export function withinActiveTime<T>(
  signal: AbortSignal,
  ms: number,
  work: Promise<T>
): Promise<Answer<T>> {
  return new Promise<Answer<T>>((resolve, reject) => {
    if (signal.aborted) {
      reject(new Aborted());
      return;
    }
    let left = ms;
    let startedAt = 0;
    let timer: ReturnType<typeof setTimeout> | undefined;
    let settled = false;

    const runClock = () => {
      if (timer !== undefined) return;
      startedAt = Date.now();
      timer = setTimeout(
        () => finish(() => resolve({ answered: false })),
        left
      );
    };
    const stopClock = () => {
      if (timer === undefined) return;
      clearTimeout(timer);
      timer = undefined;
      left -= Date.now() - startedAt;
    };
    const finish = (settle: () => void) => {
      if (settled) return;
      settled = true;
      stopClock();
      subscription.remove();
      signal.removeEventListener('abort', onAbort);
      settle();
    };
    const onAbort = () => finish(() => reject(new Aborted()));

    const subscription = AppState.addEventListener('change', (next) => {
      if (next === 'active') runClock();
      else stopClock();
    });
    signal.addEventListener('abort', onAbort);
    if (AppState.currentState === 'active') runClock();
    work.then(
      (value) => finish(() => resolve({ answered: true, value })),
      (error) => finish(() => reject(error))
    );
  });
}

// An answer the flow waits for and the user gives later, such as the Wi-Fi password.
export interface Waiter<T> {
  wait(signal: AbortSignal): Promise<T>;
  // Gives the answer to the flow that is waiting; false when none is.
  give(value: T): boolean;
}

export function createWaiter<T>(): Waiter<T> {
  let pending: ((value: T) => void) | undefined;
  return {
    wait(signal) {
      return abortable(
        signal,
        new Promise<T>((resolve) => {
          pending = resolve;
        })
      );
    },
    give(value) {
      const resolve = pending;
      pending = undefined;
      resolve?.(value);
      return resolve !== undefined;
    },
  };
}
