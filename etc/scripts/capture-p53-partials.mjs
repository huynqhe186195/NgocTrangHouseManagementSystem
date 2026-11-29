// P53 PARTIAL-fix capture: the two states the PARTIAL list named that the
// happy-path harnesses never reach.
//
//   1. A storey where only SOME rooms have coordinates. Before this pass the
//      thumbnail drew the placed rooms and said nothing, so the drawing
//      understated the floor. The fix prints "N/M phòng có toạ độ" under the
//      frame; this capture is what proves it renders.
//   2. A building with no photograph. The only entry point was the pill that
//      reads "Thay đổi ảnh", which makes no sense with nothing to replace.
//
// Both are real renders of real app branches against a real server.
//
// The admin password arrives through LANE_ADMIN_PASSWORD, never written down.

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

// One building, no photograph. `hasPhoto` stays false for the whole capture.
const building = await api(t, 'POST', '/building', {
  name: 'Ngọc Trang Building',
  address: '123 Đường ABC, Phường XYZ, Quận 1, TP. Hồ Chí Minh',
  description:
    'Tòa nhà cho thuê phòng trọ cao cấp, đầy đủ tiện nghi, an ninh 24/7.',
});
console.log(`building ${building.id}`);

// Storey 1 — fully designed, so the thumbnail still draws the whole floor.
const full = await api(t, 'POST', '/floor', {
  buildingId: building.id,
  floorNumber: 1,
  name: 'Tầng 1',
  description: 'Khu phòng ở tiêu chuẩn',
  status: 1,
});

// Storey 2 — six of eight rooms placed. Two are left without coordinates,
// which is what a half-drawn floor actually looks like in the product: the
// rooms exist and are counted, they simply have no position yet.
const partial = await api(t, 'POST', '/floor', {
  buildingId: building.id,
  floorNumber: 2,
  name: 'Tầng 2',
  description: 'Đang thiết kế sơ đồ',
  status: 1,
});

async function makeRoom(floor, number, status) {
  return api(t, 'POST', '/room', {
    floorId: floor.id,
    roomNumber: number,
    name: `Phòng ${number}`,
    area: 20,
    capacity: 2,
    status,
    description: null,
    roomType: 'Phòng tiêu chuẩn',
    direction: 4,
  });
}

async function place(room, box) {
  await api(t, 'PUT', `/room/${room.id}/layout`, {
    ...box,
    shape: 1,
    rotationDegrees: 0,
    points: null,
  });
}

// Floor 1: 8 rooms, all placed, two rows either side of a corridor.
for (let index = 0; index < 8; index += 1) {
  const room = await makeRoom(full, `10${index + 1}`, index === 2 ? 1 : 2);
  const row = index < 4 ? 0 : 1;
  const column = index % 4;
  await place(room, {
    x: 0.5 + column * 4.2,
    y: row === 0 ? 0.5 : 6.5,
    width: 4.0,
    height: 4.2,
  });
}
await api(t, 'POST', `/floor/${full.id}/layout-item`, {
  kind: 1,
  label: 'Hành lang',
  x: 0.5,
  y: 4.9,
  width: 16.0,
  height: 1.4,
});

// Floor 2: 8 rooms, only the first six placed.
const partialRooms = [];
for (let index = 0; index < 8; index += 1) {
  partialRooms.push(await makeRoom(partial, `20${index + 1}`, index === 1 ? 3 : 2));
}
for (let index = 0; index < 6; index += 1) {
  const row = index < 3 ? 0 : 1;
  const column = index % 3;
  await place(partialRooms[index], {
    x: 0.5 + column * 4.2,
    y: row === 0 ? 0.5 : 6.5,
    width: 4.0,
    height: 4.2,
  });
}
await api(t, 'POST', `/floor/${partial.id}/layout-item`, {
  kind: 1,
  label: 'Hành lang',
  x: 0.5,
  y: 4.9,
  width: 12.2,
  height: 1.4,
});

console.log(`half-designed storey has ${6} of ${partialRooms.length} rooms placed`);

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
    if (response.status() >= 400)
      console.log(`  [${response.status()}] ${response.url()}`);
  });

  await page.goto(`${BASE}/login`);
  await page.fill('input[name="username"], input[type="text"]', 'admin');
  await page.fill('input[type="password"]', PASS);
  const remember = page.getByLabel(/ghi nhớ|remember/i);
  if (await remember.count()) await remember.first().check();
  await page.getByRole('button', { name: /đăng nhập|login/i }).click();
  await page.waitForURL((u) => !u.pathname.includes('/login'), { timeout: 20000 });

  await page.goto(`${BASE}/buildings/${building.id}`);
  await page.waitForSelector('h2', { timeout: 20000 });
  await page.waitForTimeout(2500);
  await page.screenshot({
    path: `${OUT}/partial-rooms-${viewport.name}.png`,
    fullPage: true,
  });
  console.log(`captured partial-rooms-${viewport.name}.png`);

  await ctx.close();
}

await browser.close();
console.log(`\nOPEN: ${BASE}/buildings/${building.id}`);
