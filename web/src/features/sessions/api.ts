import createClient, { type Client } from 'openapi-fetch';

import { AuthApiError, ensureCsrf } from '@/features/auth/register/api';
import { CSRF_HEADER, readCsrfCookie } from '@/lib/api/client';
import type { components, paths } from '@/lib/api/generated/schema';

export type DeviceSession = components['schemas']['DeviceSession'];
export type DeviceSessionList = components['schemas']['DeviceSessionList'];

export { AuthApiError };

type Result<T> = { data?: T; error?: unknown; response: Response };

function unwrap<T>({ data, error, response }: Result<T>): T {
  if (response.ok) return data as T;
  const code = (error as { error?: { code?: string } } | undefined)?.error?.code ?? 'unknown';
  const retry = Number(response.headers.get('Retry-After'));
  throw new AuthApiError(
    response.status,
    code,
    {},
    Number.isFinite(retry) && retry > 0 ? retry : undefined,
  );
}

/** Calls of the devices page. `prepare` runs before each unsafe call (CSRF). */
export function createSessionsApi(client: Client<paths>, prepare: () => Promise<void>) {
  return {
    async list(): Promise<DeviceSessionList> {
      return unwrap(await client.GET('/account/sessions'));
    },
    async endOne(id: string): Promise<void> {
      await prepare();
      unwrap(
        await client.DELETE('/account/sessions/{session_id}', {
          params: { path: { session_id: id } },
        }),
      );
    },
    /** Returns how many other devices were signed out. */
    async endOthers(): Promise<number> {
      await prepare();
      return unwrap(await client.DELETE('/account/sessions/others')).ended;
    },
  };
}

function browserClient() {
  const client = createClient<paths>({ baseUrl: '/api/v1', credentials: 'include' });
  client.use({
    onRequest({ request }) {
      if (!['GET', 'HEAD', 'OPTIONS'].includes(request.method)) {
        const token = readCsrfCookie(document.cookie);
        if (token) request.headers.set(CSRF_HEADER, token);
      }
      return request;
    },
  });
  return client;
}

export const sessionsApi = createSessionsApi(browserClient(), ensureCsrf);
