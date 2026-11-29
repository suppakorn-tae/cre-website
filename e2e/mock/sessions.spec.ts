import { readFileSync } from 'node:fs';

import AxeBuilder from '@axe-core/playwright';

import { expectNoViolations } from '../helpers/a11y';
import { expect, test } from '../helpers/test';

// The signed-in devices page (ASVS V7.5.2) on the mock api: three sample
// devices, this one first. Texts come from the catalogue, not copied here.
const t = JSON.parse(
  readFileSync(new URL('../../web/messages/th/sessions.json', import.meta.url), 'utf8'),
) as {
  title: string;
  listLabel: string;
  current: string;
  doneOne: string;
  onlyThis: string;
  signOutOthers: string;
  confirmOne: { confirm: string };
  confirmOthers: { confirm: string };
};

const rows = (page: import('@playwright/test').Page) =>
  page.getByRole('list', { name: t.listLabel }).getByRole('listitem');

test('the account page links to the devices page', async ({ page }) => {
  await page.goto('/account');
  await page.getByRole('link', { name: /จัดการอุปกรณ์/ }).click();
  await expect(page).toHaveURL(/\/account\/devices$/);
  await expect(page.getByRole('heading', { level: 1, name: t.title })).toBeVisible();
});

test('lists the devices and signs out one, then all others', async ({ page }) => {
  await page.goto('/account/devices');
  await expect(rows(page)).toHaveCount(3);
  await expect(rows(page).first()).toContainText(t.current);
  await expect(rows(page).first().getByRole('button')).toHaveCount(0);
  await expectNoViolations(page, 'devices');

  await page.getByRole('button', { name: 'ออกจากระบบ Safari บน iOS' }).click();
  const dialog = page.getByRole('alertdialog');
  await expect(dialog).toContainText('Safari บน iOS');
  await dialog.getByRole('button', { name: t.confirmOne.confirm }).click();
  await expect(page.getByText(t.doneOne)).toBeVisible();
  await expect(rows(page)).toHaveCount(2);

  await page.getByRole('button', { name: t.signOutOthers }).click();
  await page
    .getByRole('alertdialog')
    .getByRole('button', { name: t.confirmOthers.confirm })
    .click();
  await expect(page.getByText('ออกจากระบบอุปกรณ์อื่น 1 เครื่องแล้ว')).toBeVisible();
  await expect(rows(page)).toHaveCount(1);
  await expect(page.getByText(t.onlyThis)).toBeVisible();
});

test('dark mode: no white fills and no contrast problem', async ({ page }) => {
  await page.addInitScript(() => {
    try {
      window.localStorage.setItem('cre-theme', 'dark');
    } catch {
      /* storage blocked: the data-theme check then fails */
    }
  });
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await page.goto('/account/devices');
  await expect(rows(page)).toHaveCount(3);
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark');
  const { violations } = await new AxeBuilder({ page }).withRules(['color-contrast']).analyze();
  expect(violations.map((v) => v.nodes.map((n) => n.target.join(' ')))).toEqual([]);
  const white = await page.evaluate(
    () =>
      [...document.querySelectorAll<HTMLElement>('main *')].filter(
        (el) =>
          el.checkVisibility() && getComputedStyle(el).backgroundColor === 'rgb(255, 255, 255)',
      ).length,
  );
  expect(white).toBe(0);
});
