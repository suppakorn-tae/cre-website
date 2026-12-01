import { defaultLocale, timeZone } from '@/lib/i18n/config';

import type { OverviewMonth } from './api';

export type Series = 'new_users' | 'new_projects' | 'new_versions';
export const SERIES: Series[] = ['new_users', 'new_projects', 'new_versions'];

/** Axis top and five ticks for the largest bar: a round step, at least 1. */
export function growthAxis(months: OverviewMonth[]): { top: number; ticks: number[] } {
  const max = Math.max(0, ...months.flatMap((m) => SERIES.map((s) => m[s])));
  const unit =
    [1, 2, 5, 10, 20, 25, 50, 100, 200, 250, 500].find((u) => u * 4 >= max) ??
    Math.ceil(max / 400) * 100;
  return { top: unit * 4, ticks: [0, 1, 2, 3, 4].map((i) => i * unit) };
}

/** The first day of a YYYY-MM month, as a date for formatting. */
export function monthDate(month: string): Date {
  const [y, m] = month.split('-').map(Number);
  return new Date(Date.UTC(y, m - 1, 1, 12));
}

/** Total of one series over the months. */
export function seriesTotal(months: OverviewMonth[], s: Series): number {
  return months.reduce((sum, m) => sum + m[s], 0);
}

// The same calendar as formatDate (Buddhist era for th); lib/format has no month-only format.
const MONTH_TAG = { th: 'th-TH-u-ca-buddhist', en: 'en-GB-u-ca-gregory' } as const;

/** "ธ.ค." for the axis. */
export function monthShort(month: string): string {
  return new Intl.DateTimeFormat(MONTH_TAG[defaultLocale], { month: 'short', timeZone }).format(
    monthDate(month),
  );
}

/** "ธันวาคม 2569" for the table. */
export function monthLong(month: string): string {
  return new Intl.DateTimeFormat(MONTH_TAG[defaultLocale], {
    month: 'long',
    year: 'numeric',
    timeZone,
  }).format(monthDate(month));
}
