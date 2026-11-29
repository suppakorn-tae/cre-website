import { expect, test, type Page } from '../helpers/test';

// Linking and unlinking Google ask for the current password first (ASVS V7.5.1), on the mock api.
// The mock keeps "Google is linked" in sessionStorage, so the link survives the trip to Google.

const PASSWORD = 'รหัสผ่านทดสอบ-2569';
const CONFIRM_LINK = 'ยืนยันและไปที่ Google';

test.beforeEach(async ({ page }) => {
  await page.route('https://accounts.google.com/**', (route) =>
    route.fulfill({ contentType: 'text/html', body: '<!doctype html><title>Google</title>' }),
  );
});

const linkDialog = (page: Page) => page.getByRole('alertdialog', { name: 'เชื่อมต่อบัญชี Google?' });
const unlinkDialog = (page: Page) =>
  page.getByRole('alertdialog', { name: 'ยกเลิกการเชื่อมต่อ Google?' });

async function linkWithPassword(page: Page) {
  await page.getByRole('button', { name: 'เชื่อมต่อบัญชี Google' }).click();
  const dialog = linkDialog(page);
  await expect(dialog).toBeVisible();
  // Empty password: stopped in the browser, nothing sent.
  await dialog.getByRole('button', { name: CONFIRM_LINK }).click();
  await expect(dialog.getByText('กรุณากรอกรหัสผ่านปัจจุบัน')).toBeVisible();
  // Wrong password: the dialog stays open and Google is not reached.
  await dialog.getByLabel('รหัสผ่านปัจจุบัน').fill('ไม่ใช่รหัสผ่าน');
  await dialog.getByRole('button', { name: CONFIRM_LINK }).click();
  await expect(dialog.getByText('รหัสผ่านไม่ถูกต้อง')).toBeVisible();
  await expect(page).toHaveURL(/\/account/);
  // Right password: on to Google.
  await dialog.getByLabel('รหัสผ่านปัจจุบัน').fill(PASSWORD);
  await dialog.getByRole('button', { name: CONFIRM_LINK }).click();
  await page.waitForURL(/accounts\.google\.com/);
}

async function unlinkWithPassword(page: Page) {
  await page.getByRole('button', { name: 'ยกเลิกการเชื่อมต่อ' }).first().click();
  const dialog = unlinkDialog(page);
  await expect(dialog).toBeVisible();
  await dialog.getByLabel('รหัสผ่านปัจจุบัน').fill('ไม่ใช่รหัสผ่าน');
  await dialog.getByRole('button', { name: 'ยกเลิกการเชื่อมต่อ', exact: true }).click();
  await expect(dialog.getByText('รหัสผ่านไม่ถูกต้อง')).toBeVisible();
  await dialog.getByLabel('รหัสผ่านปัจจุบัน').fill(PASSWORD);
  await dialog.getByRole('button', { name: 'ยกเลิกการเชื่อมต่อ', exact: true }).click();
  await expect(page.getByText('ยกเลิกการเชื่อมต่อ Google แล้ว')).toBeVisible();
  await expect(page.getByRole('button', { name: 'เชื่อมต่อบัญชี Google' })).toBeVisible();
}

test('linking and unlinking Google need the current password', async ({ page }) => {
  await page.goto('/account');
  await linkWithPassword(page);
  await page.goto('/account');
  await expect(page.getByRole('button', { name: 'ยกเลิกการเชื่อมต่อ' }).first()).toBeEnabled();
  await unlinkWithPassword(page);
});

test('the password dialog is readable in dark mode', async ({ page }) => {
  await page.emulateMedia({ colorScheme: 'dark' });
  await page.goto('/account');
  await page.getByRole('button', { name: 'เชื่อมต่อบัญชี Google' }).click();
  const dialog = linkDialog(page);
  await expect(dialog).toBeVisible();
  await dialog.getByRole('button', { name: CONFIRM_LINK }).click();
  await expect(dialog.getByText('กรุณากรอกรหัสผ่านปัจจุบัน')).toBeVisible();
  const [bg, fg] = await dialog.evaluate((el) => {
    const s = getComputedStyle(el);
    return [s.backgroundColor, s.color];
  });
  const lum = (c: string) => {
    const [r, g, b] = (c.match(/\d+(\.\d+)?/g) ?? ['255', '255', '255']).slice(0, 3).map(Number);
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
  };
  expect(lum(bg)).toBeLessThan(110);
  expect(lum(fg)).toBeGreaterThan(150);
});
