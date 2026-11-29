// P55 floor-plan rail capture — the "Hướng" row reading the real column.
//
// The rail on /buildings/:b/floors/:f printed "Chưa cập nhật" for Hướng long
// after RoomDto gained a Direction column (P4.13), so the note under the facts
// block claimed the server held no direction at all. This script seeds one
// storey whose rooms deliberately cover both states — a room with a direction
// and a room without one — so the captures prove the row reads the stored value
// and still falls back to the dash when the owner has not set it.
//
// The admin password arrives through LANE_ADMIN_PASSWORD, never written down.

import { chromium } from 'file:///C:/Users/Huynq/AppData/Local/npm-cache/_npx/e41f203b7505f1fb/node_modules/playwright/index.mjs';
import { mkdirSync } from 'node:fs';

const BASE = process.env.LANE_BASE ?? 'http://localhost:5273';
const API = `${BASE}/api/building-management`;
const OUT =
  'D:/Dev/NgocTrangBuilding/Project/NgocTrangHouseManagementSystem/etc/captures/p55';
const PASS = process.env.LANE_ADMIN_PASSWORD;
const USER = 'admin';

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
    username: USER,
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
  if (!res.ok) {
    throw new Error(`${method} ${path} -> ${res.status} ${text.slice(0, 400)}`);
  }
  return text ? JSON.parse(text).data : null;
}

// ---- 1. One building, one storey ----------------------------------------
const t = await token();
const building = await api(t, 'POST', '/building', {
  name: 'Ngọc Trang Building',
  address: '12 Nguyễn Trãi, Quận 5',
  description: 'Tòa nhà dùng cho ảnh chụp P55.',
});

const floor = await api(t, 'POST', '/floor', {
  buildingId: building.id,
  floorNumber: 1,
  name: 'Tầng 1',
  description: null,
  status: 1,
});

// ---- 2. Rooms covering both states --------------------------------------
// Server enum: North=1, NorthEast=2, East=3, SouthEast=4, South=5,
// SouthWest=6, West=7, NorthWest=8.
const ROOMS = [
  {
    number: '101',
    name: 'Phòng 101',
    x: 0.2,
    y: 0.2,
    w: 5,
    h: 4.5,
    area: 22.5,
    status: 1,
    direction: 3,
  },
  {
    number: '102',
    name: 'Phòng 102',
    x: 5.4,
    y: 0.2,
    w: 5,
    h: 4.5,
    area: 22.5,
    status: 1,
    direction: null,
  },
  {
    number: '103',
    name: 'Phòng 103',
    x: 0.2,
    y: 5,
    w: 5,
    h: 4.5,
    area: 22.5,
    status: 2,
    direction: 8,
  },
  {
    number: '104',
    name: 'Phòng 104',
    x: 5.4,
    y: 5,
    w: 5,
    h: 4.5,
    area: 22.5,
    status: 3,
    direction: 5,
  },
];

for (const spec of ROOMS) {
  const created = await api(t, 'POST', '/room', {
    floorId: floor.id,
    roomNumber: spec.number,
    name: spec.name,
    area: spec.area,
    capacity: 2,
    status: spec.status,
    description: null,
    direction: spec.direction,
  });
  await api(t, 'PUT', `/room/${created.id}/layout`, {
    x: spec.x,
    y: spec.y,
    width: spec.w,
    height: spec.h,
    shape: 1,
    rotationDegrees: 0,
    points: null,
  });
}

// Prove the column really round-trips before any pixel is trusted.
const stored = await api(t, 'GET', '/room');
for (const spec of ROOMS) {
  const row = stored.find((room) => room.roomNumber === spec.number);
  if (!row) throw new Error(`room ${spec.number} was not read back`);
  if ((row.direction ?? null) !== spec.direction) {
    throw new Error(
      `room ${spec.number} direction is ${row.direction}, expected ${spec.direction}`,
    );
  }
}
console.log(
  `seeded 4 rooms on floor 1; directions ${ROOMS.map((r) => `${r.number}=${r.direction}`).join(' ')}`,
);

// ---- 3. Screenshots ------------------------------------------------------
const browser = await chromium.launch({
  executablePath: 'C:/Program Files/Google/Chrome/Application/chrome.exe',
  args: ['--ignore-certificate-errors'],
});

const shots = [
  { slug: 'with-direction', room: /Phòng 101/ },
  { slug: 'without-direction', room: /Phòng 102/ },
];

for (const viewport of VIEWPORTS) {
  const ctx = await browser.newContext({
    viewport: { width: viewport.width, height: viewport.height },
    ignoreHTTPSErrors: true,
  });
  const page = await ctx.newPage();
  page.on('console', (message) => {
    if (message.type() === 'error') console.log(`  [console] ${message.text()}`);
  });

  await page.goto(`${BASE}/login`);
  await page.fill('input[name="username"], input[type="text"]', USER);
  await page.fill('input[type="password"]', PASS);
  const remember = page.getByLabel(/ghi nhớ|remember/i);
  if (await remember.count()) await remember.first().check();
  await page.getByRole('button', { name: /đăng nhập|login/i }).click();
  await page.waitForURL((url) => !url.pathname.includes('/login'), { timeout: 20000 });

  await page.goto(`${BASE}/buildings/${building.id}/floors/${floor.id}`);
  // The brand mark and the icon font are SVGs too, so wait for the plan's own
  // accessible name rather than the first <svg> on the page.
  await page.waitForSelector('svg[aria-label="Sơ đồ mặt bằng tầng"]', { timeout: 20000 });

  for (const shot of shots) {
    await page.getByRole('button', { name: shot.room }).first().click();
    await page.waitForTimeout(1200);

    // Read the row back out of the DOM, so the report can state what the
    // picture is supposed to show without anyone eyeballing it.
    const facts = await page
      .locator('dl')
      .first()
      .innerText()
      .catch(() => '');
    const match = /Hướng\s*\n?\s*(.+)/.exec(facts);
    console.log(`  ${viewport.name} ${shot.slug}: Hướng = ${match ? match[1].trim() : '?'}`);

    // Below xl the rail sits under the plan, so bring it into the frame.
    await page.locator('dl').first().scrollIntoViewIfNeeded().catch(() => {});

    await page.screenshot({
      path: `${OUT}/rail-${shot.slug}-${viewport.name}.png`,
      fullPage: true,
    });
    console.log(`captured rail-${shot.slug}-${viewport.name}.png`);
  }

  await ctx.close();
}

await browser.close();
console.log(`\nOPEN: ${BASE}/buildings/${building.id}/floors/${floor.id}`);
