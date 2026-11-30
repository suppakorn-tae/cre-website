import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect, test, type BrowserContext, type Page } from '@playwright/test';

// Regenerates the images of the README "Glimpse" section in docs/screenshots:
//   pnpm --dir e2e run screenshots:readme
// The web app runs on the mock api (MSW), so the data is the sample project set
// of web/src/**/mocks.ts: made-up projects, no real person's data. The clock is
// fixed, motion is off and the Next dev indicator is hidden, so two runs give the
// same pixels. Each screen is captured at 2x and downscaled to WebP.

const OUT = resolve(dirname(fileURLToPath(import.meta.url)), '../../docs/screenshots');
const PROJECT = '0193a5c2-7b1e-7c3a-9d4f-000000000001';
const V3 = '0193a5c2-0000-7000-8000-000000000103';
const VERSION = `/projects/${PROJECT}/versions/${V3}`;

// 2026-11-20 10:00 in Bangkok. Same value for every screen.
const NOW = new Date('2026-11-20T03:00:00Z');
const SIZE_BUDGET = 240 * 1024;

type Screen = {
  name: string;
  path: string;
  /** Text that shows the page has loaded its data. */
  ready: string;
  /** Output width in px (the capture is 2x the viewport). */
  width: number;
  viewport: { width: number; height: number };
  mobile?: boolean;
  /** Runs once the page is ready, before the shot. */
  prepare?: (page: Page) => Promise<void>;
};

const DESKTOP = { width: 1280, height: 800 };

const SCREENS: Screen[] = [
  {
    name: 'dashboard',
    path: '/dashboard',
    ready: 'การกระจายระดับความเสี่ยง',
    width: 1600,
    viewport: DESKTOP,
  },
  {
    name: 'projects',
    path: '/projects',
    ready: 'โครงการทั้งหมด (25)',
    width: 1600,
    viewport: DESKTOP,
  },
  {
    name: 'assessment',
    path: `${VERSION}/assess`,
    ready: 'EC-MG-1',
    width: 1600,
    viewport: DESKTOP,
  },
  {
    name: 'results',
    path: `${VERSION}/results`,
    ready: 'ผลการประเมินความเสี่ยง – v3',
    width: 1600,
    viewport: DESKTOP,
    prepare: (page) => page.evaluate(() => window.scrollTo(0, 260)),
  },
  {
    name: 'heatmap',
    path: `${VERSION}/results`,
    ready: 'ผลการประเมินความเสี่ยง – v3',
    width: 1600,
    viewport: DESKTOP,
    prepare: async (page) => {
      await page.getByRole('tab', { name: 'Heat Map' }).click();
      await page.evaluate(() => window.scrollTo(0, 260));
    },
  },
  {
    name: 'mobile',
    path: `${VERSION}/results`,
    ready: 'ผลการประเมินความเสี่ยง – v3',
    width: 780,
    viewport: { width: 390, height: 844 },
    mobile: true,
  },
];

/**
 * Re-encodes a PNG as WebP at `width` px wide, with the browser's own encoder, so
 * no image library is needed. Steps the quality down until the file fits the budget.
 */
async function toWebp(helper: Page, png: Buffer, width: number): Promise<Buffer> {
  const b64 = await helper.evaluate(
    async ({ data, width, budget }) => {
      const bitmap = await createImageBitmap(
        await (await fetch(`data:image/png;base64,${data}`)).blob(),
      );
      const height = Math.round((bitmap.height * width) / bitmap.width);
      const canvas = new OffscreenCanvas(width, height);
      const ctx = canvas.getContext('2d');
      if (!ctx) throw new Error('no 2d context');
      ctx.imageSmoothingQuality = 'high';
      ctx.drawImage(bitmap, 0, 0, width, height);
      let blob = new Blob();
      for (const quality of [0.92, 0.86, 0.8, 0.74, 0.68, 0.6, 0.5]) {
        blob = await canvas.convertToBlob({ type: 'image/webp', quality });
        if (blob.size <= budget) break;
      }
      const bytes = new Uint8Array(await blob.arrayBuffer());
      let bin = '';
      for (let i = 0; i < bytes.length; i += 0x8000) {
        bin += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
      }
      return btoa(bin);
    },
    { data: png.toString('base64'), width, budget: SIZE_BUDGET },
  );
  return Buffer.from(b64, 'base64');
}

async function shoot(context: BrowserContext, helper: Page, screen: Screen, theme: string) {
  const page = await context.newPage();
  await page.clock.setFixedTime(NOW);
  await page.emulateMedia({ reducedMotion: 'reduce', colorScheme: theme as 'light' | 'dark' });
  await page.addInitScript((value) => {
    try {
      window.localStorage.setItem('cre-theme', value);
    } catch {
      /* storage blocked: the data-theme check below then fails */
    }
  }, theme);
  await page.goto(screen.path);
  await expect(page.getByText(screen.ready).and(page.locator(':visible')).first()).toBeVisible();
  await expect(page.locator('html')).toHaveAttribute('data-theme', theme);
  // The Next dev indicator is not part of the product.
  await page.addStyleTag({ content: 'nextjs-portal { display: none !important; }' });
  await screen.prepare?.(page);
  await page.evaluate(() => document.fonts.ready);
  await page.waitForTimeout(600);
  const png = await page.screenshot({ animations: 'disabled', caret: 'hide' });
  await page.close();
  const webp = await toWebp(helper, png, screen.width);
  writeFileSync(`${OUT}/${screen.name}-${theme}.webp`, webp);
  return webp.length;
}

test.describe.configure({ mode: 'serial' });
mkdirSync(OUT, { recursive: true });

for (const screen of SCREENS) {
  test(`readme screenshot: ${screen.name}`, async ({ browser }) => {
    test.setTimeout(120_000);
    const context = await browser.newContext({
      viewport: screen.viewport,
      deviceScaleFactor: 2,
      isMobile: screen.mobile ?? false,
      hasTouch: screen.mobile ?? false,
      locale: 'th-TH',
      timezoneId: 'Asia/Bangkok',
    });
    const helper = await context.newPage();
    for (const theme of ['light', 'dark']) {
      const bytes = await shoot(context, helper, screen, theme);
      expect(bytes, `${screen.name}-${theme}.webp`).toBeLessThanOrEqual(250 * 1024);
    }
    await context.close();
  });
}
