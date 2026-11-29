// P49 room-detail capture.
//
// Seeds one room with rent, description and four equipment rows on the live
// lane, then screenshots /rooms/:roomId at the four widths the master prompt
// requires. The mockup this is checked against is Anh_1_nguyen_goc.png.
//
// The admin password arrives through LANE_ADMIN_PASSWORD, never written down.

import { chromium } from 'file:///C:/Users/Huynq/AppData/Local/npm-cache/_npx/e41f203b7505f1fb/node_modules/playwright/index.mjs';
import { mkdirSync } from 'node:fs';

const BASE = process.env.LANE_BASE ?? 'http://localhost:5273';
const API = `${BASE}/api/building-management`;
const OUT = 'D:/Dev/NgocTrangBuilding/Project/NgocTrangHouseManagementSystem/etc/captures/p49';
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
    throw new Error(`${method} ${path} -> ${res.status} ${text.slice(0, 300)}`);
  }
  return text ? JSON.parse(text).data : null;
}

const t = await token();

// ---- 1. A building, a floor and eight placed rooms -------------------------
const stamp = Date.now().toString().slice(-6);
const building = await api(t, 'POST', '/building', {
  name: `Ngoc Trang - P49 ${stamp}`,
  address: '12 Nguyen Trai, Quan 5',
  description: 'Toa nha dung cho anh chup P49.',
});

const floor = await api(t, 'POST', '/floor', {
  buildingId: building.id,
  floorNumber: 3,
  name: 'Tang 3',
  description: null,
  status: 1,
});

const ROOMS = [
  { number: '301', x: 1, y: 1, w: 5.4, h: 4.6, rent: 3200000, status: 1 },
  { number: '302', x: 6.4, y: 1, w: 4.2, h: 4.6, rent: 2900000, status: 2 },
  { number: '303', x: 10.6, y: 1, w: 4.6, h: 4.6, rent: 3500000, status: 1 },
  { number: '304', x: 15.2, y: 1, w: 6.0, h: 4.6, rent: 4000000, status: 3 },
  { number: '305', x: 1, y: 8.4, w: 4.4, h: 4.4, rent: 2700000, status: 1 },
  { number: '306', x: 5.4, y: 8.4, w: 4.4, h: 4.4, rent: 2800000, status: 2 },
  { number: '307', x: 12.6, y: 8.4, w: 4.4, h: 4.4, rent: 3300000, status: 5 },
  { number: '308', x: 17, y: 8.4, w: 4.2, h: 4.4, rent: 3100000, status: 1 },
];

const rooms = [];
for (const spec of ROOMS) {
  const created = await api(t, 'POST', '/room', {
    floorId: floor.id,
    roomNumber: spec.number,
    name: `Phong ${spec.number}`,
    area: Number((spec.w * spec.h).toFixed(1)),
    capacity: 2,
    status: spec.status,
    description: null,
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
  await api(t, 'PUT', `/room/${created.id}/rent`, { monthlyRent: spec.rent });
  rooms.push({ ...created, roomNumber: spec.number, monthlyRent: spec.rent });
}

console.log(`seeded ${rooms.length} rooms on floor ${floor.id}`);

// ---- 2. The storey's outer wall, so the locator draws a real plan ----------
const OUTER = [
  { x: 0.2, y: 0.2 }, { x: 21.4, y: 0.2 }, { x: 23.4, y: 3.2 },
  { x: 23.4, y: 13.2 }, { x: 21.4, y: 13.2 }, { x: 0.2, y: 13.2 },
  { x: 0.2, y: 0.2 },
];
await api(t, 'POST', `/floor/${floor.id}/layout-item`, {
  kind: 12,
  label: null,
  x: 0.2,
  y: 0.2,
  width: 23.2,
  height: 13,
  points: JSON.stringify(OUTER),
  thickness: 0.36,
  cornerRadius: 0,
});

const corridor = await api(t, 'POST', `/floor/${floor.id}/layout-item`, {
  kind: 1,
  label: 'Hanh lang chung',
  x: 1,
  y: 5.8,
  width: 20.4,
  height: 2.4,
});

const stair = await api(t, 'POST', `/floor/${floor.id}/layout-item`, {
  kind: 2,
  label: 'Cau thang',
  x: 9.8,
  y: 8.4,
  width: 2.8,
  height: 4.4,
});

const lift = await api(t, 'POST', `/floor/${floor.id}/layout-item`, {
  kind: 3,
  label: 'Thang may',
  x: 10.1,
  y: 6.1,
  width: 2.2,
  height: 1.8,
});

console.log(`wall + corridor ${corridor.id} + stair ${stair.id} + lift ${lift.id}`);

// ---- 3. The room the capture opens: 303 with rent, description, equipment -
const target = rooms.find((r) => r.roomNumber === '303');
if (!target) {
  throw new Error('room 303 was not created');
}

await api(t, 'PUT', `/room/${target.id}`, {
  floorId: floor.id,
  roomNumber: '303',
  name: 'Phong 303',
  area: 21.2,
  capacity: 2,
  status: 1,
  description:
    'Phong rong rai, thoang mat, co ban cong. Phu hop cho sinh vien va nguoi di lam. Vi tri gan cau thang, de di chuyen.',
});

for (const item of [
  { name: 'May lanh', category: 'Dien lanh', quantity: 1, condition: 1 },
  { name: 'Giuong', category: 'Noi that', quantity: 1, condition: 1 },
  { name: 'Tu quan ao', category: 'Noi that', quantity: 1, condition: 1 },
  { name: 'Ban hoc', category: 'Noi that', quantity: 1, condition: 1 },
  { name: 'Binh nong lanh', category: 'Thiet bi ve sinh', quantity: 1, condition: 1 },
]) {
  await api(t, 'POST', `/room/${target.id}/equipment`, {
    name: item.name,
    category: item.category,
    quantity: item.quantity,
    condition: item.condition,
    notes: null,
  });
}

console.log(`room ${target.roomNumber} (${target.id}) seeded`);

// ---- 4. Screenshots -------------------------------------------------------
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

  await page.goto(`${BASE}/rooms/${target.id}`);
  await page.waitForSelector('h1', { timeout: 20000 });
  await page.waitForTimeout(2500);
  await page.screenshot({
    path: `${OUT}/room-detail-${viewport.name}.png`,
    fullPage: true,
  });
  console.log(`captured room-detail-${viewport.name}.png`);

  await ctx.close();
}

await browser.close();
console.log(`\nOPEN: ${BASE}/rooms/${target.id}`);
