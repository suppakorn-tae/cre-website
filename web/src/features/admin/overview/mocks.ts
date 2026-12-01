import { type HttpHandler } from 'msw';
import { createOpenApiHttp } from 'openapi-msw';

import type { paths } from '@/lib/api/generated/schema';

import type { AdminOverview } from './api';

// Feature-local mock of the admin overview; `AdminOverviewMocks` adds it to the running worker.
const http = createOpenApiHttp<paths>({ baseUrl: '*/api/v1' });

/** The 12 months that end with the month of `now` (Bangkok), oldest first. */
function lastMonths(now: Date): string[] {
  const bkk = new Date(now.getTime() + 7 * 3_600_000);
  const out: string[] = [];
  for (let i = 11; i >= 0; i--) {
    const d = new Date(Date.UTC(bkk.getUTCFullYear(), bkk.getUTCMonth() - i, 1));
    out.push(`${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, '0')}`);
  }
  return out;
}

const USERS = [0, 0, 1, 2, 1, 3, 2, 4, 3, 5, 4, 3];
const PROJECTS = [0, 0, 1, 1, 2, 2, 3, 2, 4, 3, 4, 2];
const VERSIONS = [0, 0, 2, 3, 4, 5, 7, 6, 9, 8, 10, 6];

export function seedOverview(now = new Date()): AdminOverview {
  const growth = lastMonths(now).map((month, i) => ({
    month,
    new_users: USERS[i],
    new_projects: PROJECTS[i],
    new_versions: VERSIONS[i],
  }));
  return {
    user_count: 31,
    active_user_count: 4,
    active_window_minutes: 15,
    project_count: 24,
    version_count: 60,
    versions_per_project: 2.5,
    growth,
    generated_at: now.toISOString(),
  };
}

export const adminOverviewHandlers: HttpHandler[] = [
  http.get('/admin/overview', ({ response }) => response(200).json(seedOverview())),
];
