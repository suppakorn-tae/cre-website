'use client';

import {
  IconBuildingFactory2,
  IconClipboardList,
  IconUserCheck,
  IconUsers,
} from '@tabler/icons-react';
import { useTranslations } from 'next-intl';

import { Button, Icon, KpiCard, Skeleton } from '@/components/ui';
import { formatDateTime, formatNumber } from '@/lib/format/locale';

import { useAdminOverview } from './api';
import { GrowthChart } from './GrowthChart';
import styles from './overview.module.css';

/** Admin home: totals across all users and growth per month. Never per user or project. */
export function OverviewPage() {
  const t = useTranslations('admin-overview');
  const overview = useAdminOverview();
  const data = overview.data;

  return (
    <div className={styles.page}>
      <header className={styles.pageHead}>
        <h1 className={styles.title}>{t('title')}</h1>
        <p className={styles.subtitle}>
          {data ? t('subtitle', { time: formatDateTime(data.generated_at) }) : t('subtitleLoading')}
        </p>
      </header>

      {overview.isPending && (
        <div role="status" aria-label={t('loading')} className={styles.skeletons}>
          <Skeleton height={112} />
          <Skeleton height={320} />
        </div>
      )}

      {overview.isError && (
        <div role="alert" className={styles.error}>
          <p>{t('loadFailed')}</p>
          <Button variant="secondary" size="sm" onClick={() => overview.refetch()}>
            {t('retry')}
          </Button>
        </div>
      )}

      {data && (
        <>
          <div className={styles.kpis}>
            <KpiCard
              icon={<Icon icon={IconUsers} size={20} />}
              label={t('kpi.users')}
              value={formatNumber(data.user_count)}
              unit={t('kpi.usersUnit')}
              note={t('kpi.usersNote')}
            />
            <KpiCard
              icon={<Icon icon={IconUserCheck} size={20} />}
              tone="orange"
              label={t('kpi.active')}
              value={formatNumber(data.active_user_count)}
              unit={t('kpi.usersUnit')}
              note={t('kpi.activeNote', { minutes: data.active_window_minutes })}
            />
            <KpiCard
              icon={<Icon icon={IconBuildingFactory2} size={20} />}
              label={t('kpi.projects')}
              value={formatNumber(data.project_count)}
              unit={t('kpi.projectsUnit')}
              note={t('kpi.projectsNote')}
            />
            <KpiCard
              icon={<Icon icon={IconClipboardList} size={20} />}
              label={t('kpi.versions')}
              value={formatNumber(data.version_count)}
              unit={t('kpi.versionsUnit')}
              note={t('kpi.versionsNote', {
                average: formatNumber(data.versions_per_project, undefined, {
                  minimumFractionDigits: 2,
                  maximumFractionDigits: 2,
                }),
              })}
            />
          </div>
          <GrowthChart months={data.growth} />
          <p className={styles.privacy}>{t('privacy')}</p>
        </>
      )}
    </div>
  );
}
