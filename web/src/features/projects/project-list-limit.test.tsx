// @vitest-environment jsdom
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { cleanup, render, screen } from '@testing-library/react';
import { setupServer } from 'msw/node';
import { NextIntlClientProvider } from 'next-intl';
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';

import common from '../../../messages/th/common.json';
import dashboard from '../../../messages/th/dashboard.json';
import projects from '../../../messages/th/projects.json';
import ui from '../../../messages/th/ui.json';

vi.mock('@/lib/api/client', async (importOriginal) => {
  const original = await importOriginal<typeof import('@/lib/api/client')>();
  const client = original.createApiClient({
    baseUrl: 'http://localhost/api/v1',
    // Resolve fetch per call: MSW patches it after this module loads.
    fetch: (input) => globalThis.fetch(input),
  });
  return { ...original, browserApi: () => client };
});
vi.mock('next/link', () => ({
  default: ({ href, ...rest }: { href: string } & Record<string, unknown>) => (
    <a href={href} {...rest} />
  ),
}));
vi.mock('next/navigation', () => ({ useRouter: () => ({ push: vi.fn(), replace: vi.fn() }) }));

import { dashboardHandlers } from '../dashboard/mocks';
import { ProjectList } from './ProjectList';
import { projectHandlers, resetProjectStore } from './mocks';

const server = setupServer(...dashboardHandlers, ...projectHandlers);
const calls: string[] = [];

beforeAll(() => {
  server.events.on('request:start', ({ request }) => {
    const url = new URL(request.url);
    calls.push(url.pathname.replace('/api/v1', '') + url.search);
  });
  server.listen({ onUnhandledFrame: 'error' });
});
afterAll(() => server.close());
beforeEach(() => resetProjectStore());
afterEach(() => {
  cleanup();
  calls.length = 0;
  localStorage.clear();
});

function mount() {
  render(
    <QueryClientProvider client={new QueryClient()}>
      <NextIntlClientProvider locale="th" messages={{ common, dashboard, projects, ui }}>
        <ProjectList />
      </NextIntlClientProvider>
    </QueryClientProvider>,
  );
}

describe('/projects and the project limit', () => {
  it('takes the limit from the projects panel and makes no extra limit request', async () => {
    localStorage.setItem('cre-mock-max-projects', '3');
    mount();
    // The count and the limit both come from the panel answer.
    expect(await screen.findByText(/^\d+ \/ 3 โครงการ$/)).toBeTruthy();
    expect(calls.some((c) => c.startsWith('/dashboard/panels/projects'))).toBe(true);
    // No GET /projects at all: that was the page_size=1 call used only for the limit.
    expect(calls.filter((c) => c.startsWith('/projects'))).toEqual([]);
  });
});
