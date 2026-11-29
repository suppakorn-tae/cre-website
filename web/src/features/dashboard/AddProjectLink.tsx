'use client';

import { IconInfoCircle, IconPlus } from '@tabler/icons-react';
import Link from 'next/link';
import { useTranslations } from 'next-intl';

import { Icon } from '@/components/ui';
import { formatNumber } from '@/lib/format/locale';

import { useProjectLimit } from './api';
import styles from './dashboard.module.css';

/** Id of the hint that tells why "add project" is off; the disabled link points at it. */
export const PROJECT_LIMIT_HINT_ID = 'project-limit-hint';

/**
 * Primary "add project" link. With `compactOnPhone` it shrinks to a 44px icon
 * button below 600px; the label stays in the page for screen readers. With
 * `withLimit` it also shows "n / max" and, at the limit, turns into a button
 * with `aria-disabled` that opens nothing, stays in the tab order and is
 * described by `ProjectLimitHint`, which the page puts below its header.
 */
export function AddProjectLink({
  label,
  compactOnPhone,
  withLimit,
  limitFromPanel,
}: {
  label: string;
  compactOnPhone?: boolean;
  withLimit?: boolean;
  /** The projects panel on this page supplies the limit, so no request of its own. */
  limitFromPanel?: boolean;
}) {
  const t = useTranslations('projects.limit');
  const limit = useProjectLimit({ enabled: withLimit, fromPanel: limitFromPanel });
  const off = limit?.atLimit === true;
  const className = compactOnPhone ? `${styles.addLink} ${styles.addCompact}` : styles.addLink;
  const content = (
    <>
      <Icon icon={IconPlus} size={20} />
      <span className={compactOnPhone ? styles.addText : undefined}>{label}</span>
    </>
  );
  // At the limit this is a button, not a link: a link would still open "/projects/new" on a
  // middle or Ctrl click, whatever `onClick` does. A button stays focusable and described.
  const link = off ? (
    <button
      type="button"
      className={className}
      aria-disabled="true"
      aria-describedby={PROJECT_LIMIT_HINT_ID}
    >
      {content}
    </button>
  ) : (
    <Link href="/projects/new" className={className}>
      {content}
    </Link>
  );
  if (!withLimit) return link;
  return (
    <div className={styles.addGroup}>
      {/* The box keeps its width while the count loads, so the header does not move. */}
      <span className={styles.limitCount} data-at-limit={off || undefined}>
        {limit && t('count', { count: formatNumber(limit.count), max: formatNumber(limit.max) })}
      </span>
      {link}
    </div>
  );
}

/** Says why "add project" is off and how to get a slot back. An empty slot below the limit. */
export function ProjectLimitHint({ fromPanel }: { fromPanel?: boolean }) {
  const t = useTranslations('projects.limit');
  const limit = useProjectLimit({ fromPanel });
  // The slot keeps its line while the limit loads and below it, so the hint appearing does
  // not push the page down.
  return (
    <div className={styles.limitHintSlot}>
      {limit?.atLimit && (
        <p id={PROJECT_LIMIT_HINT_ID} className={styles.limitHint}>
          <Icon icon={IconInfoCircle} size={18} />
          <span>{t('hint', { max: formatNumber(limit.max) })}</span>
        </p>
      )}
    </div>
  );
}
