// Re-shoots an already seeded tenant room without seeding anything again.
// Pass the room id in P50_ROOM_ID and the lane admin password in
// LANE_ADMIN_PASSWORD (read from the lane output, never written down).

import { chromium } from 'file:///C:/Users/Huynq/AppData/Local/npm-cache/_npx/e41f203b7505f1fb/node_modules/playwright/index.mjs';
import { mkdirSync } from 'node:fs';

const BASE = process.env.LANE_BASE ?? 'http://localhost:5273';
const OUT = 'D:/Dev/NgocTrangBuilding/Project/NgocTrangHouseManagementSystem/etc/captures/p50';
const PASS = process.env.LANE_ADMIN_PASSWORD;
const ROOM_ID = process.env.P50_ROOM_ID;
const USER = 'admin';

if (!PASS) {
  console.error('LANE_ADMIN_PASSWORD is not set');
  process.exit(1);
}
if (!ROOM_ID) {
  console.error('P50_ROOM_ID is not set');
  process.exit(1);
}

mkdirSync(OUT, { recursive: true });

const VIEWPORTS = [
  { name: '1448x1086', width: 1448, height: 1086 },
  { name: '1280x800', width: 1280, height: 800 },
  { name: '1024x768', width: 1024, height: 768 },
  { name: '390x844', width: 390, height: 844 },
];

const browser = await chromium.launch({
  executablePath: 'C:/Program Files/Google/Chrome/Application/chrome.exe',
  args: ['--ignore-certificate-errors'],
});

for (const viewport of VIEWPORTS) {
  const ctx = await browser.newContext({
    viewport: { width: viewport.width, height: viewport.height },
    ignoreHTTPSErrors: true,
  });
  const page = await ctx.newPage();

  await page.goto(`${BASE}/login`);
  await page.fill('input[name="username"], input[type="text"]', USER);
  await page.fill('input[type="password"]', PASS);
  const remember = page.getByLabel(/ghi nhớ|remember/i);
  if (await remember.count()) await remember.first().check();
  await page.getByRole('button', { name: /đăng nhập|login/i }).click();
  await page.waitForURL((u) => !u.pathname.includes('/login'), { timeout: 20000 });

  await page.goto(`${BASE}/search?room=${ROOM_ID}`);
  await page.waitForSelector('h1', { timeout: 20000 });
  await page.waitForTimeout(3000);
  await page.screenshot({ path: `${OUT}/tenant-room-${viewport.name}.png`, fullPage: true });
  console.log(`captured tenant-room-${viewport.name}.png`);

  await ctx.close();
}

await browser.close();