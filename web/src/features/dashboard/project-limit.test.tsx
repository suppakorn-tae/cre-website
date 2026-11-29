// @vitest-environment jsdom
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { cleanup, render, screen, waitFor } from '@testing-library/react';
import { NextIntlClientProvider } from 'next-intl';
import { afterEach, describe, expect, it, vi } from 'vitest';

import projects from '../../../messages/th/projects.json';

let answer: { total: number; max_projects: number | null } = { total: 2, max_projects: 3 };
const requests: string[] = [];
vi.mock('@/lib/api/client', () => ({
  browserApi: () => ({
    GET: async (path: string) => {
      requests.push(path);
      return { data: answer };
    },
  }),
}));
vi.mock('next/link', () => ({
  default: ({ href, ...rest }: { href: string } & Record<string, unknown>) => (
    <a href={href} {...rest} />
  ),
}));

import { AddProjectLink, ProjectLimitHint } from './AddProjectLink';

afterEach(() => {
  cleanup();
  requests.length = 0;
});

function mount(withLimit = true) {
  render(
    <QueryClientProvider client={new QueryClient()}>
      <NextIntlClientProvider locale="th" messages={{ projects }}>
        <AddProjectLink label="เพิ่มโครงการ" withLimit={withLimit} />
        <ProjectLimitHint />
      </NextIntlClientProvider>
    </QueryClientProvider>,
  );
  // A link below the limit, a button at it: find the control by its name either way.
  return () =>
    screen.getByRole(screen.queryByRole('button') ? 'button' : 'link', { name: 'เพิ่มโครงการ' });
}

describe('add project link and the project limit', () => {
  it('below the limit: shows n / max and an enabled link', async () => {
    answer = { total: 2, max_projects: 3 };
    const control = mount();
    expect(await screen.findByText('2 / 3 โครงการ')).toBeTruthy();
    const link = control();
    expect(link.tagName).toBe('A');
    expect(link.getAttribute('aria-disabled')).toBeNull();
    expect(link.getAttribute('aria-describedby')).toBeNull();
    expect(screen.queryByText(/สร้างโครงการใหม่ไม่ได้/)).toBeNull();
  });

  it.each([
    ['at', 3],
    ['above', 5],
  ])(
    '%s the limit: a button with aria-disabled, focusable and described by the hint',
    async (_n, total) => {
      answer = { total, max_projects: 3 };
      const control = mount();
      await screen.findByText(`${total} / 3 โครงการ`);
      await waitFor(() => expect(control().getAttribute('aria-disabled')).toBe('true'));
      const button = control();
      const hint = screen.getByText(/สร้างโครงการใหม่ไม่ได้ เพราะมีโครงการครบ 3 โครงการแล้ว/);
      expect(hint.closest('p')?.textContent).toContain('ลบโครงการที่ไม่ใช้');
      expect(button.getAttribute('aria-describedby')).toBe(hint.closest('p')!.id);
      // Not a link, so a middle or Ctrl click has nothing to open. Still in the tab order.
      expect(button.tagName).toBe('BUTTON');
      expect(button.getAttribute('type')).toBe('button');
      expect(button.getAttribute('href')).toBeNull();
      expect(screen.queryByRole('link', { name: 'เพิ่มโครงการ' })).toBeNull();
      expect(button.getAttribute('tabindex')).not.toBe('-1');
      button.focus();
      expect(document.activeElement).toBe(button);
    },
  );

  it('admin (max_projects null): no chip, no hint, an enabled link however many projects', async () => {
    answer = { total: 40, max_projects: null };
    const control = mount();
    await waitFor(() => expect(requests).toEqual(['/projects']));
    const link = control();
    expect(link.tagName).toBe('A');
    expect(link.getAttribute('aria-disabled')).toBeNull();
    expect(link.getAttribute('aria-describedby')).toBeNull();
    expect(screen.queryByText(/\/ \d+ โครงการ/)).toBeNull();
    expect(screen.queryByText(/สร้างโครงการใหม่ไม่ได้/)).toBeNull();
  });

  it('the count and the hint share one limit request', async () => {
    answer = { total: 3, max_projects: 3 };
    mount();
    await screen.findByText(/สร้างโครงการใหม่ไม่ได้/);
    expect(requests).toEqual(['/projects']);
  });

  it('without withLimit it is a plain link and asks nothing', () => {
    answer = { total: 3, max_projects: 3 };
    const link = mount(false)();
    expect(link.getAttribute('aria-disabled')).toBeNull();
    expect(screen.queryByText(/\/ \d+ โครงการ/)).toBeNull();
  });
});
