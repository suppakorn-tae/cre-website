import { createOpenApiHttp } from 'openapi-msw';

import type { components, paths } from '@/lib/api/generated/schema';

type DeviceSession = components['schemas']['DeviceSession'];

const http = createOpenApiHttp<paths>({ baseUrl: '*/api/v1' });

const minutesAgo = (n: number) =>
  new Date(Date.now() - n * 60_000).toISOString().replace(/\.\d{3}Z$/, 'Z');

/** Three signed-in devices of the sample account; the first is this one. */
export function sampleSessions(): DeviceSession[] {
  return [
    {
      id: 'mockThisDevice00000001',
      browser: 'chrome',
      os: 'windows',
      network: '203.0.113.0/24',
      signed_in_at: minutesAgo(90),
      last_active_at: minutesAgo(0),
      expires_at: minutesAgo(-630),
      keep_logged_in: false,
      current: true,
    },
    {
      id: 'mockPhoneDevice0000002',
      browser: 'safari',
      os: 'ios',
      network: '2001:db8:1234::/48',
      signed_in_at: minutesAgo(3 * 24 * 60),
      last_active_at: minutesAgo(45),
      expires_at: minutesAgo(-27 * 24 * 60),
      keep_logged_in: true,
      current: false,
    },
    {
      id: 'mockLaptopDevice000003',
      browser: 'firefox',
      os: 'linux',
      network: null,
      signed_in_at: minutesAgo(300),
      last_active_at: minutesAgo(12),
      expires_at: minutesAgo(-420),
      keep_logged_in: false,
      current: false,
    },
  ];
}

let sessions = sampleSessions();

/** Restores the three sample devices (tests). */
export function resetMockSessions() {
  sessions = sampleSessions();
}

export const sessionHandlers = [
  http.get('/account/sessions', ({ response }) =>
    response(200).json({
      items: sessions,
      idle_timeout_seconds: 1800,
      remember_idle_timeout_seconds: 604_800,
    }),
  ),
  http.delete('/account/sessions/others', ({ response }) => {
    const ended = sessions.filter((s) => !s.current).length;
    sessions = sessions.filter((s) => s.current);
    return response(200).json({ ended });
  }),
  http.delete('/account/sessions/{session_id}', ({ params, response }) => {
    const target = sessions.find((s) => s.id === params.session_id);
    if (!target) {
      return response(404).json({ error: { code: 'not_found', message: 'no such session' } });
    }
    if (target.current) {
      return response(409).json({
        error: { code: 'current_session', message: 'use log out to end this session' },
      });
    }
    sessions = sessions.filter((s) => s.id !== target.id);
    return response(204).empty();
  }),
];
