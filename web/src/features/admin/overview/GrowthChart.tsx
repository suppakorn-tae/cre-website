'use client';

import * as VisuallyHidden from '@radix-ui/react-visually-hidden';
import { useTranslations } from 'next-intl';
import { useCallback, useId, useState } from 'react';

import { formatNumber } from '@/lib/format/locale';

import type { OverviewMonth } from './api';
import styles from './overview.module.css';
import { growthAxis, monthLong, monthShort, SERIES, seriesTotal, type Series } from './rules';

const HEIGHT = 260;
const M = { left: 40, right: 12, top: 16, bottom: 36 };
const DEFAULT_WIDTH = 640;
const COLOUR: Record<Series, string> = {
  new_users: styles.barUsers,
  new_projects: styles.barProjects,
  new_versions: styles.barVersions,
};

function useBoxWidth(): [(node: HTMLElement | null) => void, number] {
  const [width, setWidth] = useState(DEFAULT_WIDTH);
  const ref = useCallback((node: HTMLElement | null) => {
    if (!node) return;
    const update = () => setWidth(Math.round(node.getBoundingClientRect().width) || DEFAULT_WIDTH);
    update();
    const observer = new ResizeObserver(update);
    observer.observe(node);
    return () => observer.disconnect();
  }, []);
  return [ref, width];
}

/** New accounts, projects and versions per month: grouped bars, with the same data as a table for screen readers. */
export function GrowthChart({ months }: { months: OverviewMonth[] }) {
  const t = useTranslations('admin-overview.growth');
  const titleId = useId();
  const [boxRef, boxWidth] = useBoxWidth();
  const axis = growthAxis(months);
  const plotW = Math.max(boxWidth - M.left - M.right, 1);
  const plotH = HEIGHT - M.top - M.bottom;
  const slot = plotW / Math.max(months.length, 1);
  const barW = Math.max(2, Math.min(14, (slot * 0.7) / SERIES.length));
  const y = (v: number) => M.top + plotH - (v / axis.top) * plotH;
  // Narrow screens label every other month.
  const every = slot < 36 ? 2 : 1;

  return (
    <section aria-labelledby={titleId} className={styles.card}>
      <h2 id={titleId} className={styles.cardTitle}>
        {t('title')}
      </h2>
      <p className={styles.cardNote}>{t('note')}</p>
      <ul className={styles.keys}>
        {SERIES.map((s) => (
          <li key={s}>
            <span className={`${styles.key} ${COLOUR[s]}`} aria-hidden="true" />
            {t(`series.${s}`)} · {formatNumber(seriesTotal(months, s))}
          </li>
        ))}
      </ul>
      <div ref={boxRef} className={styles.plot}>
        <svg
          width={boxWidth}
          height={HEIGHT}
          viewBox={`0 0 ${boxWidth} ${HEIGHT}`}
          aria-hidden="true"
          focusable="false"
        >
          {axis.ticks.map((tick) => (
            <g key={tick}>
              <line
                x1={M.left}
                x2={M.left + plotW}
                y1={y(tick)}
                y2={y(tick)}
                className={styles.grid}
              />
              <text x={M.left - 8} y={y(tick) + 4} textAnchor="end" className={styles.axis}>
                {formatNumber(tick)}
              </text>
            </g>
          ))}
          {months.map((m, i) => {
            const group = barW * SERIES.length;
            const x0 = M.left + slot * i + (slot - group) / 2;
            return (
              <g key={m.month}>
                {SERIES.map((s, j) => (
                  <rect
                    key={s}
                    x={x0 + j * barW}
                    y={y(m[s])}
                    width={Math.max(barW - 1, 1)}
                    height={M.top + plotH - y(m[s])}
                    rx={2}
                    className={COLOUR[s]}
                  />
                ))}
                {i % every === (months.length - 1) % every && (
                  <text
                    x={M.left + slot * (i + 0.5)}
                    y={HEIGHT - M.bottom + 18}
                    textAnchor="middle"
                    className={styles.axis}
                  >
                    {monthShort(m.month)}
                  </text>
                )}
              </g>
            );
          })}
        </svg>
      </div>
      <VisuallyHidden.Root asChild>
        <table>
          <caption>{t('tableCaption')}</caption>
          <thead>
            <tr>
              <th scope="col">{t('month')}</th>
              {SERIES.map((s) => (
                <th key={s} scope="col">
                  {t(`series.${s}`)}
                </th>
              ))}
            </tr>
          </thead>
          <tbody>
            {months.map((m) => (
              <tr key={m.month}>
                <th scope="row">{monthLong(m.month)}</th>
                {SERIES.map((s) => (
                  <td key={s}>{formatNumber(m[s])}</td>
                ))}
              </tr>
            ))}
          </tbody>
        </table>
      </VisuallyHidden.Root>
    </section>
  );
}
