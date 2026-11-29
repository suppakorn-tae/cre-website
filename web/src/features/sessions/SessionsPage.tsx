'use client';

import {
  IconArrowLeft,
  IconDeviceDesktop,
  IconDeviceMobile,
  IconLogout,
} from '@tabler/icons-react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import Link from 'next/link';
import { useTranslations } from 'next-intl';
import { useRef, useState } from 'react';

import { Alert, Button, ConfirmDialog, Icon, Skeleton } from '@/components/ui';
import { ACCOUNT_PATH } from '@/features/account/account';
import { formatDateTime } from '@/lib/format/locale';
import '@/styles/tokens.css';

import { sessionsApi, type DeviceSession } from './api';
import { classifyEndFailure, idleNote, isActiveNow, orderSessions } from './sessions';

const QUERY_KEY = ['account', 'sessions'];

type Notice = { tone: 'success' | 'error'; text: string };

/** "Signed-in devices" page under the account settings: list and sign out other devices. */
export function SessionsPage() {
  const t = useTranslations('sessions');
  const queryClient = useQueryClient();
  const list = useQuery({ queryKey: QUERY_KEY, queryFn: sessionsApi.list });
  const [confirming, setConfirming] = useState<DeviceSession | 'others' | null>(null);
  const [notice, setNotice] = useState<Notice | null>(null);
  const heading = useRef<HTMLHeadingElement>(null);

  const deviceName = (s: DeviceSession) =>
    t('device', { browser: t(`browsers.${s.browser}`), os: t(`os.${s.os}`) });

  const failure = (error: unknown): Notice => {
    const kind = classifyEndFailure(error);
    return {
      tone: 'error',
      text: kind === 'gone' ? t('gone') : kind === 'rateLimited' ? t('rateLimited') : t('failed'),
    };
  };
  const refresh = () => queryClient.invalidateQueries({ queryKey: QUERY_KEY });
  // The button that opened the dialog is gone once the list is refreshed, so
  // focus would fall to the page. Move it to the page heading (the list sits
  // right below it) after a sign-out went through.
  const settle = async (failed: boolean) => {
    setConfirming(null);
    await refresh();
    if (!failed) heading.current?.focus();
  };

  const endOne = useMutation({
    mutationFn: (id: string) => sessionsApi.endOne(id),
    onMutate: () => setNotice(null),
    onSuccess: () => setNotice({ tone: 'success', text: t('doneOne') }),
    onError: (error) => setNotice(failure(error)),
    onSettled: (_data, error) => settle(error !== null),
  });
  const endOthers = useMutation({
    mutationFn: sessionsApi.endOthers,
    onMutate: () => setNotice(null),
    onSuccess: (count) => setNotice({ tone: 'success', text: t('doneOthers', { count }) }),
    onError: (error) => setNotice(failure(error)),
    onSettled: (_data, error) => settle(error !== null),
  });

  const items = list.data ? orderSessions(list.data.items) : [];
  const others = items.filter((s) => !s.current);
  const note = list.data ? idleNote(list.data) : null;

  return (
    <div className="mx-auto box-border flex max-w-200 flex-col gap-6 text-body text-text">
      <header>
        <Link
          href={ACCOUNT_PATH}
          className="focus-ring inline-flex items-center gap-1 text-small text-primary no-underline"
        >
          <Icon icon={IconArrowLeft} size={16} />
          {t('back')}
        </Link>
        <h1
          ref={heading}
          tabIndex={-1}
          className="m-0 mt-2 text-h1 font-semibold text-navy-900 outline-none"
        >
          {t('title')}
        </h1>
        <p className="m-0 mt-1 text-h3 text-text-secondary">{t('subtitle')}</p>
      </header>

      {/* Always mounted: a live region that appears together with its text is
          missed by some screen readers. */}
      <div aria-live="polite" aria-atomic="true">
        {notice && (
          <Alert tone={notice.tone} role="status">
            {notice.text}
          </Alert>
        )}
      </div>

      {list.isPending && (
        <div className="flex flex-col gap-4" role="status" aria-label={t('loading')}>
          <Skeleton height={96} />
          <Skeleton height={96} />
        </div>
      )}
      {list.isError && (
        <Alert
          tone="error"
          action={
            <Button variant="secondary" size="sm" onClick={() => list.refetch()}>
              {t('retry')}
            </Button>
          }
        >
          {t('loadFailed')}
        </Alert>
      )}

      {list.data && (
        <section className="box-border flex flex-col gap-4 rounded-card border border-border bg-surface p-6">
          {note && <p className="m-0 text-text-secondary">{t('idleNote', note)}</p>}
          <ul className="m-0 flex list-none flex-col gap-3 p-0" aria-label={t('listLabel')}>
            {items.map((s) => (
              <SessionRow
                key={s.id}
                session={s}
                name={deviceName(s)}
                busy={endOne.isPending && endOne.variables === s.id}
                onEnd={() => setConfirming(s)}
              />
            ))}
          </ul>
          {others.length === 0 ? (
            <p className="m-0 text-caption text-text-muted">{t('onlyThis')}</p>
          ) : (
            <div className="flex">
              <Button
                variant="secondary"
                disabled={endOthers.isPending}
                onClick={() => setConfirming('others')}
              >
                {t('signOutOthers')}
              </Button>
            </div>
          )}
        </section>
      )}

      <ConfirmDialog
        open={confirming !== null}
        destructive
        title={confirming === 'others' ? t('confirmOthers.title') : t('confirmOne.title')}
        confirmLabel={
          confirming === 'others' ? t('confirmOthers.confirm') : t('confirmOne.confirm')
        }
        confirmIcon={<Icon icon={IconLogout} size={20} />}
        cancelLabel={t('cancel')}
        onCancel={() => setConfirming(null)}
        onConfirm={() => {
          if (confirming === 'others') endOthers.mutate();
          else if (confirming) endOne.mutate(confirming.id);
        }}
      >
        <p className="m-0">
          {confirming === 'others'
            ? t('confirmOthers.text', { count: others.length })
            : confirming
              ? t('confirmOne.text', { device: deviceName(confirming) })
              : null}
        </p>
      </ConfirmDialog>
    </div>
  );
}

function SessionRow({
  session,
  name,
  busy,
  onEnd,
}: {
  session: DeviceSession;
  name: string;
  busy: boolean;
  onEnd: () => void;
}) {
  const t = useTranslations('sessions');
  const mobile = session.os === 'ios' || session.os === 'android';
  return (
    <li
      className="box-border flex flex-wrap items-center gap-3 rounded-control border border-border bg-card p-4"
      data-current={session.current || undefined}
    >
      <span className="grid size-control-md flex-none place-items-center rounded-pill bg-subtle text-text">
        <Icon icon={mobile ? IconDeviceMobile : IconDeviceDesktop} size={20} />
      </span>
      <div className="flex min-w-0 flex-[1_1_12rem] flex-col gap-1 [overflow-wrap:anywhere]">
        <div className="flex flex-wrap items-center gap-2">
          <strong>{name}</strong>
          {session.current && (
            <span className="rounded-pill bg-success-bg px-2 text-caption text-success">
              {t('current')}
            </span>
          )}
          {session.keep_logged_in && (
            <span className="rounded-pill bg-subtle px-2 text-caption text-text-secondary">
              {t('remembered')}
            </span>
          )}
        </div>
        <span className="text-small text-text-secondary">
          {isActiveNow(session)
            ? t('activeNow')
            : t('lastActive', { time: formatDateTime(session.last_active_at) })}
          {' · '}
          {t('signedIn', { time: formatDateTime(session.signed_in_at) })}
        </span>
        <span className="text-caption text-text-muted">
          {session.network ? t('network', { network: session.network }) : t('networkUnknown')}
        </span>
      </div>
      {!session.current && (
        <Button
          variant="secondary"
          size="sm"
          disabled={busy}
          aria-label={t('signOutLabel', { device: name })}
          onClick={onEnd}
        >
          {t('signOut')}
        </Button>
      )}
    </li>
  );
}
