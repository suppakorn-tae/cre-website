import { keepPreviousData, useQuery, useQueryClient } from '@tanstack/react-query';

import { browserApi } from '@/lib/api/client';
import type { components } from '@/lib/api/generated/schema';

import { limitState, type LimitState } from './limit';

export const PANEL_PAGE_SIZE = 10;

export type DashboardSummary = components['schemas']['DashboardSummary'];
export type DashboardProjectItem = components['schemas']['DashboardProjectItem'];

const keys = {
  summary: ['dashboard', 'summary'] as const,
  projects: (q: string, page: number) => ['dashboard', 'projects', q, page] as const,
  allProjects: ['dashboard', 'projects', 'all'] as const,
  top: ['dashboard', 'top-indicators'] as const,
  islands: ['dashboard', 'islands'] as const,
  islandNames: ['dashboard', 'islands', 'names'] as const,
  names: ['dashboard', 'indicator-names'] as const,
};

/** KPI cards, level distribution and H/VH per project, all from stored results. */
export function useDashboard() {
  return useQuery({
    queryKey: keys.summary,
    queryFn: async () => (await browserApi().GET('/dashboard')).data!,
  });
}

/** Panel of the projects card; `q` searches name, nickname and island (code or Thai name). */
export function useProjectsPanel(q: string, page: number, enabled: boolean) {
  const queryClient = useQueryClient();
  return useQuery({
    queryKey: keys.projects(q, page),
    enabled,
    placeholderData: keepPreviousData,
    queryFn: async () => {
      const data = (
        await browserApi().GET('/dashboard/panels/projects', {
          params: { query: { q: q || undefined, page, page_size: PANEL_PAGE_SIZE } },
        })
      ).data!;
      // Without a search the total is every project the user owns, so the panel already says
      // how full the account is. Hand that to the limit hooks instead of asking again.
      if (!q) queryClient.setQueryData(LIMIT_KEY, limitState(data.page.total, data.max_projects));
      return data;
    },
  });
}

const ALL_PAGE_SIZE = 100; // the contract maximum

/** Reads page after page until `total` items are in, so nothing is dropped past the first page. */
export async function collectPages<T>(
  fetchPage: (page: number) => Promise<{ items: T[]; page: { total: number } }>,
): Promise<T[]> {
  const all: T[] = [];
  for (let page = 1; ; page++) {
    const res = await fetchPage(page);
    all.push(...res.items);
    if (res.items.length === 0 || all.length >= res.page.total) return all;
  }
}

/** Every project, for fields the island rows do not carry (value, version). */
export function useAllProjects(enabled: boolean) {
  return useQuery({
    queryKey: keys.allProjects,
    enabled,
    queryFn: () =>
      collectPages(
        async (page) =>
          (
            await browserApi().GET('/dashboard/panels/projects', {
              params: { query: { page, page_size: ALL_PAGE_SIZE } },
            })
          ).data!,
      ),
  });
}

export function useTopIndicatorsPanel(enabled: boolean) {
  return useQuery({
    queryKey: keys.top,
    enabled,
    queryFn: async () => (await browserApi().GET('/dashboard/panels/top-indicators')).data!.items,
  });
}

/** Island codes for the islands card note. Best effort: any failure just means no note. */
export function useIslandNames(enabled: boolean) {
  return useQuery({
    queryKey: keys.islandNames,
    enabled,
    queryFn: async () => {
      try {
        return (await browserApi().GET('/dashboard/panels/islands')).data?.items ?? [];
      } catch {
        return [];
      }
    },
  });
}

export function useIslandsPanel(enabled: boolean) {
  return useQuery({
    queryKey: keys.islands,
    enabled,
    queryFn: async () => (await browserApi().GET('/dashboard/panels/islands')).data!.items,
  });
}

/** Thai names of indicators and factors, so the Top 10 shows words, not codes. */
export function useIndicatorNames(enabled: boolean) {
  return useQuery({
    queryKey: keys.names,
    enabled,
    staleTime: Infinity,
    queryFn: async () => {
      const { data } = await browserApi().GET('/catalogue');
      const indicators = new Map<string, string>();
      const factors = new Map<string, string>();
      for (const d of data?.dimensions ?? []) {
        for (const f of d.factors) {
          factors.set(f.code, f.name);
          for (const i of f.indicators) indicators.set(i.code, i.name);
        }
      }
      return { indicators, factors };
    },
  });
}

const LIMIT_KEY = ['projects', 'limit'] as const;

/**
 * How many projects the user owns out of the most they may own. One row is enough: the page
 * meta carries the total and the list carries the limit. Undefined until it has loaded, and
 * after a failure, so the create link then stays usable and the server answer decides. It is
 * undefined for an admin too: `max_projects` is null, there is no limit and nothing to show.
 * With `fromPanel` it asks nothing: the projects panel on the same page fills it in (see
 * `useProjectsPanel`), as /projects does. Use `fromPanel` only where that panel is mounted.
 */
export function useProjectLimit({
  enabled = true,
  fromPanel = false,
}: { enabled?: boolean; fromPanel?: boolean } = {}): LimitState | undefined {
  return (
    useQuery({
      queryKey: LIMIT_KEY,
      enabled: enabled && !fromPanel,
      queryFn: async () => {
        const { data } = await browserApi().GET('/projects', {
          params: { query: { page: 1, page_size: 1 } },
        });
        return (data && limitState(data.total, data.max_projects)) ?? null;
      },
    }).data ?? undefined
  );
}
