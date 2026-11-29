import { cookies } from 'next/headers';
import { notFound, redirect } from 'next/navigation';
import { connection } from 'next/server';
import { cache } from 'react';

import { SESSION_COOKIES } from '@/lib/api/client';
import { ApiError } from '@/lib/api/errors';
import type { components } from '@/lib/api/generated/schema';
import { serverApi } from '@/lib/api/server';
import { assertNoMocksInProduction, isMockMode, mockRole } from '@/lib/mocks/mock-mode';

import type { ShellVariant } from './AppShell';
import { LOGIN_PATH, SESSION_EXPIRED_PATH } from './login-path';

export type AuthSession = components['schemas']['AuthSession'];

export type GuardResult =
  { status: 'ok'; session: AuthSession } | { status: 'unauthenticated' } | { status: 'forbidden' };

/**
 * Decides what to do with a request from the answer of `GET /auth/me`.
 * A 401 means no (or an expired) session. Any other failure is rethrown so
 * the error boundary shows it instead of wrongly signing the user out.
 */
export async function evaluateGuard(
  fetchSession: () => Promise<AuthSession>,
  { requireAdmin }: { requireAdmin: boolean },
): Promise<GuardResult> {
  let session: AuthSession;
  try {
    session = await fetchSession();
  } catch (error) {
    if (error instanceof ApiError && error.status === 401) return { status: 'unauthenticated' };
    throw error;
  }
  if (requireAdmin && session.user.role !== 'admin') return { status: 'forbidden' };
  return { status: 'ok', session };
}

/**
 * Turns a guard result into a redirect or a 404, or returns the session.
 * A request that brought a session cookie the api refused had a session that
 * ended (idle, or signed out elsewhere): the log-in page then says so.
 */
export function enforceGuard(result: GuardResult, hadSessionCookie = false): AuthSession {
  if (result.status === 'unauthenticated') {
    redirect(hadSessionCookie ? SESSION_EXPIRED_PATH : LOGIN_PATH);
  }
  // A non-admin gets the same 404 as an unknown page, so the admin area
  // does not reveal that it exists.
  if (result.status === 'forbidden') notFound();
  return result.session;
}

/** The session of mock mode: the sample user, or the admin with `CRE_MOCK_ROLE=admin`. */
export async function mockSession(): Promise<AuthSession> {
  const { mockAdminSession, mockAuthSession } = await import('@/mocks/auth');
  return mockRole() === 'admin' ? mockAdminSession : mockAuthSession;
}

/** Server-side guard for the `(app)` and `(admin)` layouts. */
export async function requireSession(options: { requireAdmin: boolean }): Promise<AuthSession> {
  // The session is per request: opt out of prerendering before fetching,
  // otherwise Next flags the fetch's random values during prerender.
  await connection();
  // Mock mode has no api for the server to ask (MSW runs in the browser only),
  // so the mock session stands in. A production server refuses it.
  assertNoMocksInProduction();
  if (isMockMode()) return enforceGuard(await evaluateGuard(mockSession, options));
  const api = await serverApi();
  const result = await evaluateGuard(async () => {
    const { data } = await api.GET('/auth/me');
    if (!data) throw new ApiError(500, 'unknown', 'empty session answer');
    return data;
  }, options);
  if (result.status !== 'unauthenticated') return enforceGuard(result);
  // Only a refused request reads the cookies: was there a session that ended?
  const jar = await cookies();
  return enforceGuard(
    result,
    SESSION_COOKIES.some((name) => jar.has(name)),
  );
}

/**
 * One session check per request, shared by everything that needs the session:
 * the account control, the guard and the page title. Share this, not
 * `requireSession`, so a second reader does not call `/auth/me` again.
 */
export const sessionFor = cache((variant: ShellVariant) =>
  requireSession({ requireAdmin: variant === 'admin' }),
);
