import createClient from 'openapi-fetch';
import { setupServer } from 'msw/node';
import { afterAll, afterEach, beforeAll, describe, expect, it } from 'vitest';

import type { paths } from '@/lib/api/generated/schema';
import { authHandlers } from '@/mocks/auth';
import { resetMockSessions, sampleSessions, sessionHandlers } from '@/mocks/sessions';

import { createSessionsApi, type DeviceSession } from './api';
import { classifyEndFailure, idleNote, isActiveNow, orderSessions } from './sessions';

const server = setupServer(...authHandlers, ...sessionHandlers);
beforeAll(() => server.listen({ onUnhandledFrame: 'error' }));
afterEach(() => {
  server.resetHandlers();
  resetMockSessions();
});
afterAll(() => server.close());

const api = createSessionsApi(
  createClient<paths>({ baseUrl: 'http://localhost/api/v1', fetch: (request) => fetch(request) }),
  async () => {},
);

const at = (iso: string, extra: Partial<DeviceSession> = {}): DeviceSession => ({
  ...sampleSessions()[1],
  last_active_at: iso,
  ...extra,
});

describe('devices page helpers', () => {
  it('puts this device first, then the most recently used', () => {
    const order = orderSessions([
      at('2026-11-29T01:00:00Z', { id: 'old' }),
      at('2026-11-29T00:00:00Z', { id: 'this', current: true }),
      at('2026-11-29T03:00:00Z', { id: 'new' }),
    ]).map((s) => s.id);
    expect(order).toEqual(['this', 'new', 'old']);
  });

  it('counts a device seen in the last two minutes as in use', () => {
    const now = Date.parse('2026-11-29T03:00:00Z');
    expect(isActiveNow(at('2026-11-29T02:59:00Z'), now)).toBe(true);
    expect(isActiveNow(at('2026-11-29T02:57:00Z'), now)).toBe(false);
  });

  it('shows the idle timeouts in minutes and days', () => {
    expect(
      idleNote({ idle_timeout_seconds: 1800, remember_idle_timeout_seconds: 604_800 }),
    ).toEqual({ minutes: 30, days: 7 });
  });

  it('tells a device that is already gone from other failures', () => {
    expect(classifyEndFailure({ status: 404 })).toBe('gone');
    expect(classifyEndFailure({ status: 429 })).toBe('rateLimited');
    expect(classifyEndFailure({ status: 500 })).toBe('other');
    expect(classifyEndFailure(new TypeError('offline'))).toBe('other');
  });
});

describe('sessions api against the MSW mocks', () => {
  it('lists the devices with the idle timeouts', async () => {
    const list = await api.list();
    expect(list.items).toHaveLength(3);
    expect(list.items.filter((s) => s.current)).toHaveLength(1);
    expect(list.idle_timeout_seconds).toBe(1800);
  });

  it('signs out one other device, then reports it gone', async () => {
    await api.endOne('mockPhoneDevice0000002');
    expect((await api.list()).items.map((s) => s.id)).not.toContain('mockPhoneDevice0000002');
    const error = await api.endOne('mockPhoneDevice0000002').catch((e) => e);
    expect(classifyEndFailure(error)).toBe('gone');
  });

  it('refuses to sign out this device', async () => {
    const error = await api.endOne('mockThisDevice00000001').catch((e) => e);
    expect(error).toMatchObject({ status: 409, code: 'current_session' });
  });

  it('signs out every other device and keeps this one', async () => {
    expect(await api.endOthers()).toBe(2);
    const left = (await api.list()).items;
    expect(left).toHaveLength(1);
    expect(left[0].current).toBe(true);
  });
});
