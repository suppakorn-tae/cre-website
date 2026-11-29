import { expectNoViolations } from '../helpers/a11y';
import { expect, test, type Page } from '../helpers/test';

// The project and version limits (IO-281) on the mock api. The mock answers with the limit
// set in localStorage (`cre-mock-max-projects`, `cre-mock-max-versions`), so the at-limit state
// needs no dozens of rows. See web/src/mocks/limits.ts.
const PROJECT = '0193a5c2-7b1e-7c3a-9d4f-000000000001';
const PROJECT_HINT = /สร้างโครงการใหม่ไม่ได้ เพราะมีโครงการครบ 3 โครงการแล้ว/;
// At the limit the add control is a button (a link would open on a middle click); below it, a link.
const addControl = (page: Page) =>
  page
    .locator('main')
    .locator('a, button')
    .filter({ hasText: /^เพิ่มโครงการ$/ });
const VERSION_HINT = /สร้างเวอร์ชันใหม่ไม่ได้ เพราะโครงการนี้มีเวอร์ชันครบ 3 เวอร์ชันแล้ว/;

for (const theme of ['light', 'dark'] as const) {
  test.describe(`${theme} theme`, () => {
    test.use({ colorScheme: theme });
    test.beforeEach(async ({ page }) => {
      await page.addInitScript((t) => localStorage.setItem('cre-theme', t), theme);
    });

    for (const path of ['/dashboard', '/projects']) {
      test(`${path}: at the project limit the add link is off, focusable and described`, async ({
        page,
      }) => {
        await page.addInitScript(() => localStorage.setItem('cre-mock-max-projects', '3'));
        await page.goto(path);
        const add = addControl(page);
        await expect(add).toHaveAttribute('aria-disabled', 'true', { timeout: 20_000 });
        // A button: a middle click has no link to open.
        expect(await add.evaluate((el) => el.tagName)).toBe('BUTTON');
        await expect(page.locator('main a[href="/projects/new"]')).toHaveCount(0);
        const popup = page.waitForEvent('popup', { timeout: 1_000 }).catch(() => null);
        await add.click({ button: 'middle', force: true });
        expect(await popup).toBeNull();
        expect(page.context().pages()).toHaveLength(1);
        // The count and the hint are in the page; a screen reader reads the hint with the link.
        await expect(page.locator('main').getByText(/\/ 3 โครงการ$/)).toBeVisible();
        await expect(add).toHaveAccessibleDescription(PROJECT_HINT);
        await expect(add).toHaveAccessibleDescription(/ลบโครงการที่ไม่ใช้/);
        // Not removed: it takes focus, and Enter does not leave the page.
        await add.focus();
        await expect(add).toBeFocused();
        await page.keyboard.press('Enter');
        // `force`: Playwright treats aria-disabled as not clickable and would wait forever.
        await add.click({ force: true });
        await expect(page).toHaveURL(new RegExp(`${path}$`));
        await expectNoViolations(page, `${theme} ${path} at the project limit`);
      });
    }

    test('/projects at the limit: the first row does not move, no extra limit request', async ({
      page,
    }) => {
      await page.addInitScript(() => {
        localStorage.setItem('cre-mock-max-projects', '3');
        // Log every request, to prove the page asks for no limit of its own.
        const w0 = window as unknown as { __urls: string[] };
        w0.__urls = [];
        const realFetch = window.fetch.bind(window);
        window.fetch = async (input, init) => {
          w0.__urls.push(input instanceof Request ? input.url : String(input));
          return realFetch(input, init);
        };
        // Record the top of the first project row on every frame, and when the hint shows.
        const w = window as unknown as { __tops: number[]; __hintAt: number };
        w.__tops = [];
        w.__hintAt = -1;
        const tick = () => {
          // The table and the cards are both in the page; one of them is hidden.
          const row = [...document.querySelectorAll('main tbody tr, main article')].find(
            (el) => (el as HTMLElement).offsetParent !== null,
          );
          if (row) w.__tops.push(Math.round(row.getBoundingClientRect().top));
          if (w.__hintAt < 0 && document.getElementById('project-limit-hint')) {
            w.__hintAt = w.__tops.length;
          }
          requestAnimationFrame(tick);
        };
        requestAnimationFrame(tick);
      });
      await page.goto('/projects');
      await expect(page.locator('#project-limit-hint')).toBeVisible({ timeout: 20_000 });
      await expect(
        page.locator('main tbody tr:visible, main article:visible').first(),
      ).toBeVisible();
      await page.waitForTimeout(500);
      const { tops, hintAt } = await page.evaluate(() => {
        const w = window as unknown as { __tops: number[]; __hintAt: number };
        return { tops: w.__tops, hintAt: w.__hintAt };
      });
      expect(tops.length).toBeGreaterThan(0);
      // The limit comes with the project list: no GET /projects?page_size=1 on this page.
      const urls = await page.evaluate(() => (window as unknown as { __urls: string[] }).__urls);
      expect(urls.some((u) => u.includes('/dashboard/panels/projects'))).toBe(true);
      expect(urls.filter((u) => /\/api\/v1\/projects(\?|$)/.test(u))).toEqual([]);
      // Every frame has the row at one position: before the hint, when it shows, and after.
      expect(new Set(tops).size, `row tops ${[...new Set(tops)]} (hint at frame ${hintAt})`).toBe(
        1,
      );
    });

    test('below the project limit the add link works and shows the count', async ({ page }) => {
      await page.goto('/projects');
      const add = addControl(page);
      await expect(page.locator('main').getByText(/^\d+ \/ 50 โครงการ$/)).toBeVisible({
        timeout: 20_000,
      });
      await expect(add).not.toHaveAttribute('aria-disabled', 'true');
      await expect(add).not.toHaveAttribute('aria-describedby', /.+/);
      await add.click();
      await expect(page).toHaveURL(/\/projects\/new$/);
    });

    for (const tab of ['overview', 'versions'] as const) {
      test(`${tab}: at the version limit the new version action is off, focusable and described`, async ({
        page,
      }) => {
        await page.addInitScript(() => localStorage.setItem('cre-mock-max-versions', '3'));
        await page.goto(`/projects/${PROJECT}${tab === 'versions' ? '?tab=versions' : ''}`);
        const action =
          tab === 'versions'
            ? page.getByRole('button', { name: 'เวอร์ชันใหม่', exact: true })
            : page.getByRole('button', { name: 'สร้างเวอร์ชันใหม่', exact: true });
        await expect(action).toHaveAttribute('aria-disabled', 'true', { timeout: 20_000 });
        await expect(page.getByText('3 / 3 เวอร์ชัน').first()).toBeVisible();
        await expect(action).toHaveAccessibleDescription(VERSION_HINT);
        await action.focus();
        await expect(action).toBeFocused();
        await action.click({ force: true });
        await expect(page.getByRole('alertdialog')).toHaveCount(0);
        await expectNoViolations(page, `${theme} ${tab} at the version limit`);
      });
    }

    test('below the version limit the new version action opens the dialog', async ({ page }) => {
      await page.goto(`/projects/${PROJECT}?tab=versions`);
      const action = page.getByRole('button', { name: 'เวอร์ชันใหม่', exact: true });
      await expect(page.getByText('3 / 36 เวอร์ชัน')).toBeVisible({ timeout: 20_000 });
      await expect(action).not.toHaveAttribute('aria-disabled', 'true');
      await action.click();
      await expect(page.getByRole('alertdialog')).toBeVisible();
    });
  });
}

test('an admin has no limit: no count, no hint, the add and new version actions stay on', async ({
  page,
}) => {
  await page.addInitScript(() => {
    localStorage.setItem('cre-mock-max-projects', 'none');
    localStorage.setItem('cre-mock-max-versions', 'none');
  });
  await page.goto('/projects');
  const add = addControl(page);
  await expect(add).toBeVisible({ timeout: 20_000 });
  await expect(add).not.toHaveAttribute('aria-disabled', 'true');
  await expect(page.locator('main').getByText(/\/ \d+ โครงการ$/)).toHaveCount(0);
  await page.goto(`/projects/${PROJECT}?tab=versions`);
  const action = page.getByRole('button', { name: 'เวอร์ชันใหม่', exact: true });
  await expect(action).toBeVisible({ timeout: 20_000 });
  await expect(action).not.toHaveAttribute('aria-disabled', 'true');
  await expect(page.getByText(/\/ \d+ เวอร์ชัน/)).toHaveCount(0);
});

test('a create refused by the server still shows its message (stale page)', async ({ page }) => {
  // The page loads below the limit; the limit is reached before the create is sent.
  await page.goto(`/projects/${PROJECT}?tab=versions`);
  await expect(page.getByText('3 / 36 เวอร์ชัน')).toBeVisible({ timeout: 20_000 });
  await page.evaluate(() => localStorage.setItem('cre-mock-max-versions', '3'));
  await page.getByRole('button', { name: 'เวอร์ชันใหม่', exact: true }).click();
  await page
    .getByRole('alertdialog')
    .getByRole('button', { name: 'สร้างเวอร์ชันใหม่', exact: true })
    .click();
  await expect(
    page.getByText(/สร้างเวอร์ชันใหม่ไม่ได้ เพราะโครงการนี้มีเวอร์ชันครบจำนวนสูงสุดแล้ว/),
  ).toBeVisible();
});
