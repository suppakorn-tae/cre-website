import { HttpResponse, http as mswHttp, type HttpHandler } from 'msw';

import type { components } from '@/lib/api/generated/schema';
import { MAX_VERSIONS_FLAG, MOCK_MAX_VERSIONS, mockLimit } from '@/mocks/limits';

type Project = components['schemas']['Project'];
type VersionSummary = components['schemas']['VersionSummary'];

/** First project of the projects mock store (features/projects/mocks.ts), so list to detail works. */
export const mockProjectId = '0193a5c2-7b1e-7c3a-9d4f-000000000001';

export const mockProject: Project = {
  id: mockProjectId,
  name: 'ท่าเรือเกาะเต่า ระยะที่ 2',
  nickname: 'TK2',
  island_code: 'koh_tao',
  island_other: null,
  type_code: 'pier',
  type_other: null,
  start_date: '2025-12-01',
  end_date: '2027-11-30',
  value_baht: 48_500_000,
  progress_pct: 45,
  description: 'ขยายท่าเทียบเรือโดยสาร',
  expected_progress_pct: 48,
  version_count: 3,
  latest_version_no: 3,
  latest_version_id: '0193a5c2-0000-7000-8000-000000000103',
  created_at: '2026-10-28T03:00:00Z',
  updated_at: '2026-11-10T03:00:00Z',
};

const version = (no: number, rest: Partial<VersionSummary>): VersionSummary => ({
  id: `0193a5c2-0000-7000-8000-00000000010${no}`,
  project_id: mockProjectId,
  version_no: no,
  status: 'submitted',
  editable: false,
  created_at: '2026-10-28T03:00:00Z',
  submitted_at: null,
  progress_at_submit: null,
  high_count: null,
  very_high_count: null,
  average_rm: null,
  scored_count: null,
  level_counts: null,
  strategies_chosen: null,
  strategies_needed: null,
  ...rest,
});

/** Newest first, as the api answers. */
export const mockVersions = (): VersionSummary[] => [
  version(3, {
    editable: true,
    created_at: '2026-11-10T03:00:00Z',
    submitted_at: '2026-11-14T09:40:00Z',
    progress_at_submit: 45,
    high_count: 11,
    very_high_count: 2,
    average_rm: 2.71,
    scored_count: 55,
    level_counts: { VL: 8, L: 14, M: 20, H: 11, VH: 2 },
    strategies_chosen: 2,
    strategies_needed: 13,
  }),
  version(2, {
    created_at: '2026-11-02T03:00:00Z',
    submitted_at: '2026-11-05T04:20:00Z',
    progress_at_submit: 40,
    high_count: 14,
    very_high_count: 4,
    average_rm: 3.03,
    scored_count: 55,
    level_counts: { VL: 5, L: 12, M: 20, H: 14, VH: 4 },
    strategies_chosen: 6,
    strategies_needed: 18,
  }),
  version(1, { status: 'draft' }),
];

/** Project detail handler for tests; the running app gets projects from the projects mocks. */
export function createProjectHandlers(): HttpHandler[] {
  return [
    mswHttp.get('*/api/v1/projects/:projectId', ({ params }) =>
      params.projectId === mockProjectId
        ? HttpResponse.json(mockProject)
        : HttpResponse.json(
            { error: { code: 'not_found', message: 'not found' } },
            { status: 404 },
          ),
    ),
  ];
}

/**
 * Version handlers for any project id: each project starts with the same
 * three sample versions, and create and delete change that project's list.
 */
export function createVersionHandlers(): HttpHandler[] {
  const lists = new Map<string, VersionSummary[]>();
  const listFor = (projectId: string) => lists.get(projectId) ?? mockVersions();
  return [
    mswHttp.get('*/api/v1/projects/:projectId/versions', ({ params }) =>
      HttpResponse.json({
        items: listFor(String(params.projectId)),
        max_versions: mockLimit(MAX_VERSIONS_FLAG, MOCK_MAX_VERSIONS),
      }),
    ),
    mswHttp.post('*/api/v1/projects/:projectId/versions', ({ params }) => {
      const projectId = String(params.projectId);
      const versions = listFor(projectId);
      const max = mockLimit(MAX_VERSIONS_FLAG, MOCK_MAX_VERSIONS);
      if (max !== null && versions.length >= max) {
        return HttpResponse.json(
          { error: { code: 'version_limit_reached', message: 'version limit reached' } },
          { status: 409 },
        );
      }
      const no = Math.max(0, ...versions.map((v) => v.version_no)) + 1;
      const created = {
        ...version(no, {
          status: 'draft',
          editable: true,
          project_id: projectId,
          created_at: new Date().toISOString(),
        }),
        submission_no: 0,
        value_baht: mockProject.value_baht,
        start_date: mockProject.start_date,
        end_date: mockProject.end_date,
      };
      lists.set(projectId, [created, ...versions.map((v) => ({ ...v, editable: false }))]);
      return HttpResponse.json(created, { status: 201 });
    }),
    mswHttp.delete('*/api/v1/projects/:projectId/versions/:versionId', ({ params }) => {
      const projectId = String(params.projectId);
      if (listFor(projectId).length <= 1) {
        return HttpResponse.json(
          { error: { code: 'last_version', message: 'a project keeps at least one version' } },
          { status: 409 },
        );
      }
      lists.set(
        projectId,
        listFor(projectId).filter((v) => v.id !== params.versionId),
      );
      return new HttpResponse(null, { status: 204 });
    }),
  ];
}
