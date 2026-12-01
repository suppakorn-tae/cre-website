import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { NextIntlClientProvider } from 'next-intl';
import type { ReactNode } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { describe, expect, it } from 'vitest';

import overviewMessages from '../../../../messages/th/admin-overview.json';
import shell from '../../../../messages/th/shell.json';
import ui from '../../../../messages/th/ui.json';
import { AdminNavMenu } from '@/features/shell/AdminNav';

import { GrowthChart } from './GrowthChart';
import { seedOverview } from './mocks';
import { OverviewPage } from './OverviewPage';
import { growthAxis, monthLong, monthShort, seriesTotal } from './rules';

const NOW = new Date('2026-12-01T03:00:00Z'); // 10:00 in Bangkok

function render(node: ReactNode, data?: ReturnType<typeof seedOverview>) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  if (data) client.setQueryData(['admin-overview'], data);
  return renderToStaticMarkup(
    <NextIntlClientProvider
      locale="th"
      timeZone="Asia/Bangkok"
      messages={{ 'admin-overview': overviewMessages, shell, ui }}
    >
      <QueryClientProvider client={client}>{node}</QueryClientProvider>
    </NextIntlClientProvider>,
  );
}

describe('growth rules', () => {
  it('rounds the axis to a step that fits the largest bar', () => {
    const months = seedOverview(NOW).growth; // largest bar 10
    expect(growthAxis(months)).toEqual({ top: 20, ticks: [0, 5, 10, 15, 20] });
    expect(growthAxis([]).top).toBe(4);
    const big = [{ month: '2026-12', new_users: 1234, new_projects: 0, new_versions: 0 }];
    expect(growthAxis(big).top).toBeGreaterThanOrEqual(1234);
  });

  it('labels months in Thai with the Buddhist year', () => {
    expect(monthShort('2026-12')).toBe('ธ.ค.');
    expect(monthLong('2026-12')).toBe('ธันวาคม 2569');
    expect(monthShort('2026-01')).toBe('ม.ค.');
  });

  it('adds up a series', () => {
    const months = seedOverview(NOW).growth;
    expect(seriesTotal(months, 'new_users')).toBe(28);
    expect(months).toHaveLength(12);
    expect(months[11].month).toBe('2026-12');
    expect(months[0].month).toBe('2026-01');
  });
});

describe('OverviewPage', () => {
  it('shows the four totals, the active window and the average per project', () => {
    const html = render(<OverviewPage />, seedOverview(NOW));
    for (const text of ['ผู้ใช้ทั้งหมด', 'กำลังใช้งานตอนนี้', 'โครงการ', 'เวอร์ชันการประเมิน']) {
      expect(html).toContain(text);
    }
    expect(html).toContain('>31<');
    expect(html).toContain('>4<');
    expect(html).toContain('>24<');
    expect(html).toContain('>60<');
    expect(html).toContain('ใช้งานภายใน 15 นาทีที่ผ่านมา');
    expect(html).toContain('เฉลี่ย 2.50 เวอร์ชันต่อโครงการ');
    expect(html).toContain('แสดงเฉพาะจำนวนรวม');
  });

  it('shows a loading state before the data', () => {
    const html = render(<OverviewPage />);
    expect(html).toContain('role="status"');
    expect(html).toContain('กำลังโหลดภาพรวม');
  });

  it('has no English-only text or spec codes', () => {
    const html = render(<OverviewPage />, seedOverview(NOW));
    expect(html).not.toMatch(/\b(UC|FR|BR|NFR)-\d/);
    expect(html).not.toMatch(/>(Users|Projects|Versions|Active)</);
  });
});

describe('GrowthChart', () => {
  it('draws three bars a month and keeps the numbers in a table for screen readers', () => {
    const html = render(<GrowthChart months={seedOverview(NOW).growth} />);
    expect(html.match(/<rect/g)).toHaveLength(36);
    expect(html).toContain('<caption>');
    expect(html.match(/<tr>/g)).toHaveLength(13); // header + 12 months
    expect(html).toContain('ธันวาคม 2569');
    expect(html).toContain('ผู้ใช้ใหม่ · 28');
  });
});

describe('admin menu', () => {
  it('marks the overview only on /admin itself', () => {
    const onHome = render(<AdminNavMenu pathname="/admin" />);
    expect(onHome).toMatch(/aria-current="page"[^>]*>(?:(?!<li).)*ภาพรวม/);
    expect(onHome.match(/aria-current="page"/g)).toHaveLength(1);
    const onUsers = render(<AdminNavMenu pathname="/admin/users" />);
    expect(onUsers).not.toMatch(/aria-current="page"[^>]*>(?:(?!<li).)*ภาพรวม/);
    expect(onUsers.match(/aria-current="page"/g)).toHaveLength(1);
  });
});
