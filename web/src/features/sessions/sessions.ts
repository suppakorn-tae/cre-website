import type { DeviceSession } from './api';

export const DEVICES_PATH = '/account/devices';

/** A device counts as in use when it was seen within this many milliseconds. */
export const ACTIVE_NOW_MS = 2 * 60_000;

/** This device first, then the others by last use, newest first. */
export function orderSessions(items: DeviceSession[]): DeviceSession[] {
  return [...items].sort((a, b) => {
    if (a.current !== b.current) return a.current ? -1 : 1;
    return Date.parse(b.last_active_at) - Date.parse(a.last_active_at);
  });
}

/** True when the device was used in the last two minutes (the api writes last use once a minute). */
export function isActiveNow(session: DeviceSession, now: number = Date.now()): boolean {
  return now - Date.parse(session.last_active_at) < ACTIVE_NOW_MS;
}

/** The idle timeouts for the note under the title: whole minutes and whole days. */
export function idleNote(list: {
  idle_timeout_seconds: number;
  remember_idle_timeout_seconds: number;
}) {
  return {
    minutes: Math.max(1, Math.round(list.idle_timeout_seconds / 60)),
    days: Math.max(1, Math.round(list.remember_idle_timeout_seconds / 86_400)),
  };
}

export type EndFailure = 'gone' | 'rateLimited' | 'other';

/** 404: the device already signed out (or timed out); 429: too many tries. */
export function classifyEndFailure(error: unknown): EndFailure {
  const status = (error as { status?: number } | null)?.status;
  if (status === 404) return 'gone';
  if (status === 429) return 'rateLimited';
  return 'other';
}
