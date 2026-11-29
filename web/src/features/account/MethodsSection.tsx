'use client';

import { IconLock, IconUnlink } from '@tabler/icons-react';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { useTranslations } from 'next-intl';
import { useState } from 'react';

import { Alert, Button, ConfirmDialog, FieldError, GoogleMark, Icon } from '@/components/ui';
import { LoginPasswordField } from '@/features/auth/login/LoginPasswordField';

import { canUnlinkGoogle, classifyUnlinkFailure } from './account';
import styles from './account.module.css';
import { accountApi, AuthApiError, type Account } from './api';
import { useFailureText } from './useFailureText';

/** Sign-in methods: e-mail + password, and Google link / unlink (UC-04 1d-1f). */
export function MethodsSection({ account }: { account: Account }) {
  const t = useTranslations('account.methods');
  const tUi = useTranslations('ui');
  const failureText = useFailureText();
  const queryClient = useQueryClient();
  const methods = account.sign_in_methods;
  // Linking and unlinking both ask for the current password first (ASVS V7.5.1).
  const [prompt, setPrompt] = useState<'link' | 'unlink' | null>(null);
  const [password, setPassword] = useState('');
  const [promptError, setPromptError] = useState<string>();
  const [done, setDone] = useState(false);

  function closePrompt() {
    setPrompt(null);
    setPassword('');
    setPromptError(undefined);
  }

  /** The wrong password and the rate limit stay in the dialog; the rest go to the page. */
  function onPromptError(e: unknown): boolean {
    if (!(e instanceof AuthApiError)) return false;
    const kind = classifyUnlinkFailure(e);
    if (kind === 'passwordIncorrect') setPromptError(t('passwordIncorrect'));
    else if (kind === 'rate_limited') setPromptError(failureText(e));
    else return false;
    return true;
  }

  const link = useMutation({
    mutationFn: () => accountApi.startGoogle('link', methods.password ? password : undefined),
    onSuccess: (url) => window.location.assign(url),
    onError: (e) => {
      if (!onPromptError(e)) closePrompt();
    },
  });
  const linkBusy = link.isPending || link.isSuccess;

  const unlink = useMutation({
    mutationFn: () => accountApi.unlinkGoogle(password),
    onMutate: () => setDone(false),
    onSuccess: (next) => {
      queryClient.setQueryData(['account'], next);
      closePrompt();
      setDone(true);
    },
    onError: (e) => {
      if (!onPromptError(e)) closePrompt();
    },
  });

  const busy = linkBusy || unlink.isPending;

  function openPrompt(kind: 'link' | 'unlink') {
    link.reset();
    unlink.reset();
    setPassword('');
    setPromptError(undefined);
    setPrompt(kind);
  }

  function confirm() {
    if (busy || !prompt) return;
    if (methods.password && password === '') {
      setPromptError(t('passwordRequired'));
      return;
    }
    setPromptError(undefined);
    if (prompt === 'link') link.mutate();
    else unlink.mutate();
  }

  function errorText(): string | undefined {
    if (link.isError) return failureText(link.error, t('linkFailed'));
    if (!unlink.isError) return undefined;
    if (
      unlink.error instanceof AuthApiError &&
      classifyUnlinkFailure(unlink.error) === 'passwordRequired'
    ) {
      return t('unlinkPasswordRequired');
    }
    return failureText(unlink.error, t('unlinkFailed'));
  }
  const error = errorText();
  const unlinkable = canUnlinkGoogle(methods);

  return (
    <section className={styles.card} aria-labelledby="account-methods">
      <h2 id="account-methods" className={styles.cardTitle}>
        {t('title')}
      </h2>
      <p className={styles.muted}>{t('subtitle')}</p>
      {error && <Alert tone="error">{error}</Alert>}
      {done && !error && <Alert tone="success">{t('unlinkDone')}</Alert>}
      <ul className={styles.methodList}>
        {methods.password && (
          <li className={styles.method}>
            <span className={styles.methodMark}>
              <Icon icon={IconLock} size={20} />
            </span>
            <div className={styles.methodText}>
              <strong>{t('password')}</strong>
              <span className={styles.okState}>● {t('active')}</span>
            </div>
          </li>
        )}
        <li className={styles.method}>
          <span className={styles.methodMark}>
            <GoogleMark size={20} />
          </span>
          <div className={styles.methodText}>
            <strong>{t('google')}</strong>
            {methods.google ? (
              <span className={styles.okState}>
                ● {methods.password ? t('linked') : t('linkedAs', { email: account.email })}
              </span>
            ) : (
              <span className={styles.mutedState}>{t('notLinked')}</span>
            )}
          </div>
          {methods.google ? (
            <Button
              variant="secondary"
              size="sm"
              disabled={!unlinkable || unlink.isPending}
              aria-describedby={unlinkable ? undefined : 'google-only-reason'}
              icon={<Icon icon={IconUnlink} size={16} />}
              onClick={() => openPrompt('unlink')}
            >
              {t('unlink')}
            </Button>
          ) : (
            <Button
              variant="secondary"
              size="sm"
              disabled={linkBusy}
              icon={<GoogleMark size={16} />}
              onClick={() => openPrompt('link')}
            >
              {linkBusy ? t('linking') : t('link')}
            </Button>
          )}
        </li>
      </ul>
      {methods.google && !unlinkable && (
        <p id="google-only-reason" className={styles.mutedSmall}>
          {t('unlinkOnlyMethod')}
        </p>
      )}
      <ConfirmDialog
        open={prompt !== null}
        destructive={prompt === 'unlink'}
        icon={prompt === 'link' ? <GoogleMark size={20} /> : <Icon icon={IconUnlink} size={20} />}
        confirmIcon={
          prompt === 'link' ? <GoogleMark size={16} /> : <Icon icon={IconUnlink} size={16} />
        }
        closeLabel={tUi('close')}
        title={prompt === 'link' ? t('linkTitle') : t('unlinkTitle')}
        confirmLabel={prompt === 'link' ? t('linkConfirm') : t('unlink')}
        cancelLabel={t('unlinkCancel')}
        onConfirm={confirm}
        onCancel={() => {
          if (!busy) closePrompt();
        }}
      >
        {prompt === 'link' ? (
          <p>{t('linkText')}</p>
        ) : (
          <>
            <p>{t('unlinkText1')}</p>
            <p>{t('unlinkText2')}</p>
          </>
        )}
        {methods.password && (
          <div className={styles.verify}>
            <p className={styles.mutedSmall}>{t('verify')}</p>
            <LoginPasswordField
              label={t('currentPassword')}
              value={password}
              onChange={(v) => {
                setPassword(v);
                setPromptError(undefined);
              }}
            />
          </div>
        )}
        {promptError && <FieldError>{promptError}</FieldError>}
      </ConfirmDialog>
    </section>
  );
}
