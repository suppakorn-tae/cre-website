import { readFileSync } from 'node:fs';

import { BASE_URL } from '../../playwright.config';
import { expect, guardedContext, test } from '../../helpers/test';
import { authText, logInThroughUi, newUser } from './support';

const sessions = JSON.parse(
  readFileSync(new URL('../../../web/messages/th/sessions.json', import.meta.url), 'utf8'),
) as {
  listLabel: string;
  current: string;
  doneOne: string;
  confirmOne: { confirm: string };
};

// ASVS V7.5.2 on the full stack: one device signs out another, and the other
// device's next page sends it to log in with the "session ended" notice.
test('the devices page signs out another device', async ({ page, browser }) => {
  const who = await newUser('devices');
  const other = await guardedContext(browser, { baseURL: BASE_URL, ignoreHTTPSErrors: true });
  const phone = await other.newPage();
  try {
    await logInThroughUi(phone, who.email, who.password);
    await expect(phone).toHaveURL(/\/dashboard$/);
    await logInThroughUi(page, who.email, who.password);
    await expect(page).toHaveURL(/\/dashboard$/);

    await page.goto('/account');
    await page.getByRole('link', { name: /จัดการอุปกรณ์/ }).click();
    await expect(page).toHaveURL(/\/account\/devices$/);
    const rows = page.getByRole('list', { name: sessions.listLabel }).getByRole('listitem');
    await expect(rows).toHaveCount(2);
    await expect(rows.first()).toContainText(sessions.current);

    await rows.nth(1).getByRole('button').click();
    await page
      .getByRole('alertdialog')
      .getByRole('button', { name: sessions.confirmOne.confirm })
      .click();
    await expect(page.getByText(sessions.doneOne)).toBeVisible();
    await expect(rows).toHaveCount(1);

    // The other device is signed out at once.
    expect((await phone.request.get('/api/v1/auth/me')).status()).toBe(401);
    await phone.goto('/projects');
    await expect(phone).toHaveURL(/\/login\?expired=1$/);
    await expect(phone.getByText(authText('login.expiredTitle'))).toBeVisible();

    // This device is still signed in.
    expect((await page.request.get('/api/v1/auth/me')).status()).toBe(200);
  } finally {
    await other.close();
  }
});
