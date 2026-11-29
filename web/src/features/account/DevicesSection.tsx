import { IconChevronRight, IconDevices } from '@tabler/icons-react';
import Link from 'next/link';
import { useTranslations } from 'next-intl';

import { Icon } from '@/components/ui';
import { DEVICES_PATH } from '@/features/sessions/sessions';

import styles from './account.module.css';

/** Link to the signed-in devices page. */
export function DevicesSection() {
  const t = useTranslations('account.devices');
  return (
    <section className={styles.card} aria-labelledby="account-devices">
      <h2 id="account-devices" className={styles.cardTitle}>
        {t('title')}
      </h2>
      <p className={styles.muted}>{t('text')}</p>
      <div className={styles.actions}>
        <Link
          href={DEVICES_PATH}
          className="focus-ring box-border inline-flex h-control-md items-center gap-2 rounded-control border border-border bg-card px-4 font-semibold text-text no-underline hover:bg-subtle"
        >
          <Icon icon={IconDevices} size={20} />
          {t('open')}
          <Icon icon={IconChevronRight} size={16} />
        </Link>
      </div>
    </section>
  );
}
