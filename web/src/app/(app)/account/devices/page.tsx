import type { Metadata } from 'next';
import { getTranslations } from 'next-intl/server';

import { SessionsPage } from '@/features/sessions/SessionsPage';

export async function generateMetadata(): Promise<Metadata> {
  const t = await getTranslations('sessions.meta');
  return { title: t('title') };
}

export default function Page() {
  return <SessionsPage />;
}
