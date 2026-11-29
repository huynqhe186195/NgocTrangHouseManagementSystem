// P54 capture: the header search and the notification bell.
//
// Seeds a storey with a maintenance room, a reserved room and a room under
// maintenance, so both controls have something real to show, then shoots:
//   - the empty search box
//   - the search box with a query and its results
//   - the bell with a count and the panel open
// at the four required widths.
//
// The password arrives through LANE_ADMIN_PASSWORD and is never written down.

import { chromium } from 'file:///C:/Users/Huynq/AppData/Local/npm-cache/_npx/e41f203b7505f1fb/node_modules/playwright/index.mjs';
import { mkdirSync } from 'node:fs';

const BASE = process.env.LANE_BASE ?? 'http://localhost:5273';
const API = `${BASE}/api/building-management`;
const OUT = 'D:/Dev/NgocTrangBuilding/Project/NgocTrangHouseManagementSystem/etc/captures/p54';
const PASS = process.env.LANE_ADMIN_PASSWORD;

mkdirSync(OUT, { recursive: true });
if (!PASS) {
  console.error('LANE_ADMIN_PASSWORD is not set');
  process.exit(1);
}

const VIEWPORTS = [
  { name: '1448x1086', width: 1448, height: 1086 },
  { name: '1280x800', width: 1280, height: 800 },
  { name: '1024x768', width: 1024, height: 768 },
  { name: '390x844', width: 390, height: 844 },
];

async function token() {
  const body = new URLSearchParams({
    grant_type: 'password',
    client_id: 'NgocTrangHouseManagementSystem_App',
    username: 'admin',
    password: PASS,
    scope: 'openid profile email roles NgocTrangHouseManagementSystem',
  });
  const res = await fetch(`${BASE}/connect/token`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body,
  });
  if (!res.ok) throw new Error(`token ${res.status}: ${await res.text()}`);
  return (await res.json()).access_token;
}

async function api(t, method, path, payload) {
  const res = await fetch(`${API}${path}`, {
    method,
    headers: {
      Authorization: `Bearer ${t}`,
      ...(payload ? { 'Content-Type': 'application/json' } : {}),
    },
    ...(payload ? { body: JSON.stringify(payload) } : {}),
  });
  const text = await res.text();
  if (!res.ok) throw new Error(`${method} ${path} -> ${res.status} ${text.slice(0, 300)}`);
  return text ? JSON.parse(text).data : null;
}

const t = await token();

const building = await api(t, 'POST', '/building', {
  name: 'Ngọc Trang Building',
  address: '123 Đường ABC, Phường XYZ, Quận 1, TP. Hồ Chí Minh',
  description: 'Tòa nhà cho thuê phòng trọ cao cấp.',
});

const floor = await api(t, 'POST', '/floor', {
  buildingId: building.id,
  floorNumber: 1,
  name: 'Tầng 1',
  description: null,
  status: 1,
});

// Status 4 = maintenance, 3 = reserved, 1 = available. The first two are what
// the bell reports; the third must not appear there.
for (const spec of [
  { roomNumber: '101', name: 'Phòng 101', status: 4, roomType: 'Phòng tiêu chuẩn' },
  { roomNumber: '102', name: 'Phòng 102', status: 3, roomType: null },
  { roomNumber: '103', name: 'Phòng 103', status: 1, roomType: null },
]) {
  await api(t, 'POST', '/room', {
    floorId: floor.id,
    roomNumber: spec.roomNumber,
    name: spec.name,
    area: 24,
    capacity: 2,
    status: spec.status,
    description: null,
    roomType: spec.roomType,
    direction: null,
    monthlyRent: 3500000,
  });
}

console.log(`building ${building.id} floor ${floor.id}`);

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
  page.on('console', (message) => {
    if (message.type() === 'error')
      console.log(`  [console] ${message.text()} @ ${message.location().url}`);
  });
  page.on('response', (response) => {
    if (response.status() >= 400) console.log(`  [${response.status()}] ${response.url()}`);
  });

  await page.goto(`${BASE}/login`);
  await page.fill('input[name="username"], input[type="text"]', 'admin');
  await page.fill('input[type="password"]', PASS);
  const remember = page.getByLabel(/ghi nhớ|remember/i);
  if (await remember.count()) await remember.first().check();
  await page.getByRole('button', { name: /đăng nhập|login/i }).click();
  await page.waitForURL((u) => !u.pathname.includes('/login'), { timeout: 20000 });
  await page.goto(`${BASE}/buildings`);
  await page.waitForSelector('[aria-label="Thanh điều hướng chính"], header', { timeout: 20000 });
  await page.waitForTimeout(2000);

  await page.screenshot({
    path: `${OUT}/shell-header-${viewport.name}.png`,
    fullPage: false,
  });
  console.log(`captured shell-header-${viewport.name}.png`);

  // The search box is hidden below md, so only the wide widths can shoot it.
  const search = page.getByRole('combobox', { name: 'Tìm kiếm tòa nhà, tầng, phòng' });
  if (await search.count()) {
    await search.click();
    await search.fill('phong');
    await page.waitForTimeout(900);
    await page.screenshot({
      path: `${OUT}/shell-search-${viewport.name}.png`,
      fullPage: false,
    });
    console.log(`captured shell-search-${viewport.name}.png`);
    await search.fill('');
    await page.keyboard.press('Escape');
  }

  const bell = page.getByRole('button', { name: /^Thông báo/ });
  await bell.click();
  await page.waitForTimeout(900);
  await page.screenshot({
    path: `${OUT}/shell-bell-${viewport.name}.png`,
    fullPage: false,
  });
  console.log(`captured shell-bell-${viewport.name}.png`);

  await ctx.close();
}

await browser.close();
console.log(`\nOPEN: ${BASE}/buildings`);
