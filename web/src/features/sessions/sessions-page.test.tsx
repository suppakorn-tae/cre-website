// @vitest-environment jsdom
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { http, HttpResponse } from 'msw';
import { setupServer } from 'msw/node';
import { NextIntlClientProvider } from 'next-intl';
import type { ReactNode } from 'react';
import { afterAll, afterEach, beforeAll, describe, expect, it, vi } from 'vitest';

import sessions from '../../../messages/th/sessions.json';
import ui from '../../../messages/th/ui.json';
import { SessionExpiryWatch } from '@/features/shell/SessionExpiryWatch';
import { authHandlers } from '@/mocks/auth';
import { resetMockSessions, sessionHandlers } from '@/mocks/sessions';

import { SessionsPage } from './SessionsPage';

// The page's client uses a relative base URL; Node's fetch needs an absolute one.
vi.mock('./api', async (importOriginal) => {
  const mod = await importOriginal<typeof import('./api')>();
  const { default: createClient } = await import('openapi-fetch');
  return {
    ...mod,
    sessionsApi: mod.createSessionsApi(
      createClient({ baseUrl: 'http://localhost/api/v1', fetch: (r: Request) => fetch(r) }),
      async () => {},
    ),
  };
});

const server = setupServer(...authHandlers, ...sessionHandlers);

beforeAll(() => {
  server.listen({ onUnhandledFrame: 'error' });
  // jsdom has no modal dialogs.
  HTMLDialogElement.prototype.showModal = function showModal(this: HTMLDialogElement) {
    this.setAttribute('open', '');
  };
  HTMLDialogElement.prototype.close = function close(this: HTMLDialogElement) {
    this.removeAttribute('open');
  };
});
afterEach(() => {
  cleanup();
  server.resetHandlers();
  resetMockSessions();
});
afterAll(() => server.close());

function wrap(
  children: ReactNode,
  client = new QueryClient({ defaultOptions: { queries: { retry: false } } }),
) {
  return (
    <QueryClientProvider client={client}>
      <NextIntlClientProvider locale="th" timeZone="Asia/Bangkok" messages={{ sessions, ui }}>
        {children}
      </NextIntlClientProvider>
    </QueryClientProvider>
  );
}

describe('SessionsPage', () => {
  it('lists the devices with this one first and no button on it', async () => {
    render(wrap(<SessionsPage />));
    const list = await screen.findByRole('list', { name: sessions.listLabel });
    const rows = within(list).getAllByRole('listitem');
    expect(rows).toHaveLength(3);
    expect(rows[0].textContent).toContain('Chrome บน Windows');
    expect(rows[0].textContent).toContain(sessions.current);
    expect(within(rows[0]).queryByRole('button')).toBeNull();
    expect(rows[1].textContent).toContain('Firefox บน Linux');
    expect(rows[2].textContent).toContain('Safari บน iOS');
    expect(rows[2].textContent).toContain(sessions.remembered);
    expect(rows[2].textContent).toContain('2001:db8:1234::/48');
    expect(screen.getByText(/30 นาที/)).toBeTruthy();
  });

  it('signs out one other device after a confirmation', async () => {
    render(wrap(<SessionsPage />));
    fireEvent.click(await screen.findByRole('button', { name: 'ออกจากระบบ Safari บน iOS' }));
    const dialog = await screen.findByRole('alertdialog', { hidden: true });
    fireEvent.click(
      within(dialog).getByRole('button', { name: sessions.confirmOne.confirm, hidden: true }),
    );
    expect(await screen.findByText(sessions.doneOne)).toBeTruthy();
    await waitFor(() => expect(screen.getAllByRole('listitem')).toHaveLength(2));
    expect(screen.queryByText('Safari บน iOS')).toBeNull();
  });

  it('moves focus to the page heading after a sign-out removed the button', async () => {
    render(wrap(<SessionsPage />));
    const button = await screen.findByRole('button', { name: 'ออกจากระบบ Safari บน iOS' });
    button.focus();
    fireEvent.click(button);
    const dialog = await screen.findByRole('alertdialog', { hidden: true });
    fireEvent.click(
      within(dialog).getByRole('button', { name: sessions.confirmOne.confirm, hidden: true }),
    );
    await waitFor(() => expect(screen.getAllByRole('listitem')).toHaveLength(2));
    const heading = screen.getByRole('heading', { level: 1, name: sessions.title });
    await waitFor(() => expect(document.activeElement).toBe(heading));
  });

  it('moves focus to the page heading after signing out all other devices', async () => {
    render(wrap(<SessionsPage />));
    fireEvent.click(await screen.findByRole('button', { name: sessions.signOutOthers }));
    const dialog = await screen.findByRole('alertdialog', { hidden: true });
    fireEvent.click(
      within(dialog).getByRole('button', { name: sessions.confirmOthers.confirm, hidden: true }),
    );
    await screen.findByText(sessions.onlyThis);
    const heading = screen.getByRole('heading', { level: 1, name: sessions.title });
    await waitFor(() => expect(document.activeElement).toBe(heading));
  });

  it('keeps focus where it was when the sign-out fails', async () => {
    server.use(
      http.delete('http://localhost/api/v1/account/sessions/:id', () =>
        HttpResponse.json({ error: { code: 'internal', message: 'x' } }, { status: 500 }),
      ),
    );
    render(wrap(<SessionsPage />));
    fireEvent.click(await screen.findByRole('button', { name: 'ออกจากระบบ Safari บน iOS' }));
    const dialog = await screen.findByRole('alertdialog', { hidden: true });
    fireEvent.click(
      within(dialog).getByRole('button', { name: sessions.confirmOne.confirm, hidden: true }),
    );
    expect(await screen.findByText(sessions.failed)).toBeTruthy();
    const heading = screen.getByRole('heading', { level: 1, name: sessions.title });
    expect(document.activeElement).not.toBe(heading);
  });

  it('announces the result in a live region that is mounted from the start', async () => {
    const { container } = render(wrap(<SessionsPage />));
    await screen.findByRole('list', { name: sessions.listLabel });
    const region = container.querySelector('[aria-live="polite"]');
    expect(region).not.toBeNull();
    expect(region?.textContent).toBe('');
    fireEvent.click(await screen.findByRole('button', { name: 'ออกจากระบบ Safari บน iOS' }));
    const dialog = await screen.findByRole('alertdialog', { hidden: true });
    fireEvent.click(
      within(dialog).getByRole('button', { name: sessions.confirmOne.confirm, hidden: true }),
    );
    expect(await screen.findByText(sessions.doneOne)).toBeTruthy();
    // The same element that was there before the result arrived holds it.
    expect(container.querySelector('[aria-live="polite"]')).toBe(region);
    expect(region?.textContent).toContain(sessions.doneOne);
  });

  it('signs out all other devices', async () => {
    render(wrap(<SessionsPage />));
    fireEvent.click(await screen.findByRole('button', { name: sessions.signOutOthers }));
    const dialog = await screen.findByRole('alertdialog', { hidden: true });
    expect(dialog.textContent).toContain('2 เครื่อง');
    fireEvent.click(
      within(dialog).getByRole('button', { name: sessions.confirmOthers.confirm, hidden: true }),
    );
    expect(await screen.findByText('ออกจากระบบอุปกรณ์อื่น 2 เครื่องแล้ว')).toBeTruthy();
    expect(await screen.findByText(sessions.onlyThis)).toBeTruthy();
  });
});

describe('SessionExpiryWatch', () => {
  it('sends the user to log in on a 401, once', async () => {
    const go = vi.fn();
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    render(wrap(<SessionExpiryWatch go={go} />, client));
    const fail = () => Promise.reject(Object.assign(new Error('401'), { status: 401 }));
    await client.fetchQuery({ queryKey: ['a'], queryFn: fail }).catch(() => {});
    await client.fetchQuery({ queryKey: ['b'], queryFn: fail }).catch(() => {});
    expect(go).toHaveBeenCalledTimes(1);
    expect(go).toHaveBeenCalledWith('/login?expired=1');
  });

  it('ignores other failures', async () => {
    const go = vi.fn();
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    render(wrap(<SessionExpiryWatch go={go} />, client));
    const fail = () => Promise.reject(Object.assign(new Error('403'), { status: 403 }));
    await client.fetchQuery({ queryKey: ['a'], queryFn: fail }).catch(() => {});
    expect(go).not.toHaveBeenCalled();
  });
});
