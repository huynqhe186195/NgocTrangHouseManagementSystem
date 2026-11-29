// P53 designer-panel capture: the room profile the designer shows when a room
// is selected, including the "Loại phòng" row that master prompt §7 asks for.
//
// Seeds one building with a laid-out floor whose rooms carry a room type and a
// direction, then opens /buildings/:id/floors/:fid/design, selects a room and
// screenshots at the four required widths.
//
// The password arrives through LANE_ADMIN_PASSWORD and is never written down.

import { chromium } from 'file:///C:/Users/Huynq/AppData/Local/npm-cache/_npx/e41f203b7505f1fb/node_modules/playwright/index.mjs';
import { mkdirSync } from 'node:fs';

const BASE = process.env.LANE_BASE ?? 'http://localhost:5273';
const API = `${BASE}/api/building-management`;
const OUT = 'D:/Dev/NgocTrangBuilding/Project/NgocTrangHouseManagementSystem/etc/captures/p53';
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
  description: 'Khu phòng ở tiêu chuẩn',
  status: 1,
});

// The first room carries a type, the second deliberately does not — the panel
// has to show the stored value for one and a dash for the other.
const typed = await api(t, 'POST', '/room', {
  floorId: floor.id,
  roomNumber: '101',
  name: 'Phòng 101',
  area: 24,
  capacity: 2,
  status: 2,
  description: null,
  roomType: 'Phòng tiêu chuẩn',
  direction: 4,
  monthlyRent: 3500000,
});
const untyped = await api(t, 'POST', '/room', {
  floorId: floor.id,
  roomNumber: '102',
  name: 'Phòng 102',
  area: 20,
  capacity: 2,
  status: 1,
  description: null,
  roomType: null,
  direction: null,
});

async function place(room, box) {
  await api(t, 'PUT', `/room/${room.id}/layout`, {
    ...box,
    shape: 1,
    rotationDegrees: 0,
    points: null,
  });
}

await place(typed, { x: 0.5, y: 0.5, width: 5.0, height: 4.2 });
await place(untyped, { x: 5.5, y: 0.5, width: 5.0, height: 4.2 });

await api(t, 'POST', `/floor/${floor.id}/layout-item`, {
  kind: 1,
  label: 'Hành lang',
  x: 0.5,
  y: 4.7,
  width: 10.0,
  height: 1.4,
});

console.log(`building ${building.id} floor ${floor.id} room ${typed.id}`);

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

  await page.goto(`${BASE}/buildings/${building.id}/floors/${floor.id}/design`);
  // The sidebar brand mark is also an svg, so the wait targets the canvas
  // itself — the aria-labelled region the designer draws into.
  await page.waitForSelector('[aria-label="Khu vực thiết kế sơ đồ tầng"]', { timeout: 20000 });
  await page.waitForTimeout(2500);

  // Putting the room on the canvas is what opens the profile panel. Dropping
  // is a drag, so the room is placed through the API above; selecting it here
  // means clicking its drawn hit rectangle, which carries the room number as
  // its accessible name. The left list has the same numbers, so scope to the
  // canvas region.
  const drawn = page.locator('[aria-label="Khu vực thiết kế sơ đồ tầng"] [role="button"][aria-label="101"]');
  await drawn.first().click({ force: true });
  await page.waitForTimeout(1200);

  await page.screenshot({
    path: `${OUT}/designer-room-type-${viewport.name}.png`,
    fullPage: true,
  });
  console.log(`captured designer-room-type-${viewport.name}.png`);

  // The second room deliberately has no type, so the same row must read "—".
  await page
    .locator('[aria-label="Khu vực thiết kế sơ đồ tầng"] [role="button"][aria-label="102"]')
    .first()
    .click({ force: true });
  await page.waitForTimeout(900);
  await page.screenshot({
    path: `${OUT}/designer-room-type-empty-${viewport.name}.png`,
    fullPage: true,
  });
  console.log(`captured designer-room-type-empty-${viewport.name}.png`);

  await ctx.close();
}

await browser.close();
console.log(`\nOPEN: ${BASE}/buildings/${building.id}/floors/${floor.id}/design`);
