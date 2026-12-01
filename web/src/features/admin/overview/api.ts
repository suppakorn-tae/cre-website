import { useQuery } from '@tanstack/react-query';

import { browserApi } from '@/lib/api/client';
import type { components } from '@/lib/api/generated/schema';

export type AdminOverview = components['schemas']['AdminOverview'];
export type OverviewMonth = components['schemas']['AdminOverviewMonth'];

/** How often the page asks again, so "active now" stays current while it is open. */
export const REFRESH_MS = 60_000;

/** Totals across all users (never per user or project), refreshed every minute. */
export function useAdminOverview() {
  return useQuery({
    queryKey: ['admin-overview'],
    refetchInterval: REFRESH_MS,
    queryFn: async () => {
      const { data } = await browserApi().GET('/admin/overview');
      return data!;
    },
  });
}
