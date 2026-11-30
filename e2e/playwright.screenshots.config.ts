import { defineConfig } from '@playwright/test';

// README screenshots: the web app alone on the mock api (MSW), as the mock
// smoke specs run it, but as the sample user, not the admin. This config is not
// part of `pnpm test` or `pnpm test:mock`; run it with `pnpm run screenshots:readme`.
const PORT = Number(process.env.E2E_SHOTS_PORT ?? 3110);
const BASE_URL = `http://localhost:${PORT}`;

export default defineConfig({
  testDir: './screenshots',
  testMatch: '*.spec.ts',
  fullyParallel: false,
  workers: 1,
  retries: 0,
  reporter: 'list',
  use: { baseURL: BASE_URL },
  webServer: {
    command: `pnpm --dir ../web exec next dev -p ${PORT}`,
    url: `${BASE_URL}/healthz`,
    env: { NEXT_PUBLIC_API_MOCKS: '1' },
    reuseExistingServer: !process.env.CI,
    timeout: 120_000,
  },
});
