import type { Metadata } from 'next';
import { getTranslations } from 'next-intl/server';

import { AdminOverviewMocks } from '@/features/admin/overview/AdminOverviewMocks';
import { OverviewPage } from '@/features/admin/overview/OverviewPage';

export async function generateMetadata(): Promise<Metadata> {
  const t = await getTranslations('admin-overview.meta');
  return { title: t('title') };
}

export default function AdminOverviewRoute() {
  return (
    <AdminOverviewMocks>
      <OverviewPage />
    </AdminOverviewMocks>
  );
}
