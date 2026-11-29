'use client';

import { useQueryClient } from '@tanstack/react-query';
import { useEffect } from 'react';

import { SESSION_EXPIRED_PATH } from './login-path';

/** True for an api answer of 401 (ApiError or AuthApiError both carry `status`). */
export function isUnauthenticated(error: unknown): boolean {
  return (
    typeof error === 'object' && error !== null && (error as { status?: unknown }).status === 401
  );
}

const assign = (path: string) => window.location.assign(path);

/**
 * On a signed-in page, a 401 from any query or mutation means the api ended
 * the session: it was idle too long, or it was signed out from another
 * device. Send the user to log in, where a notice says why, instead of
 * leaving a page that no longer works.
 */
export function SessionExpiryWatch({ go = assign }: { go?: (path: string) => void }) {
  const queryClient = useQueryClient();
  useEffect(() => {
    let sent = false;
    const check = (error: unknown) => {
      if (sent || !isUnauthenticated(error)) return;
      sent = true;
      go(SESSION_EXPIRED_PATH);
    };
    const offQueries = queryClient.getQueryCache().subscribe((event) => {
      if (event.type === 'updated' && event.action.type === 'error') check(event.action.error);
    });
    const offMutations = queryClient.getMutationCache().subscribe((event) => {
      if (event.type === 'updated' && event.action.type === 'error') check(event.action.error);
    });
    return () => {
      offQueries();
      offMutations();
    };
  }, [queryClient, go]);
  return null;
}
