// P56 capture — the "Vị trí" free-text note, end to end.
//
// Three screens read the new column: the room form writes it, the floor-plan
// rail shows it beside Hướng, and both the tenant search pane and the room
// detail pane print it. This script seeds one storey whose rooms cover both
// states (a note, and none), asserts the column survives a round trip through
// GET /room, then shoots each screen after reading the rendered row back out of
// the DOM — so the log states what each picture is supposed to show.
//
// It also posts a deliberately sloppy room type ("  Phòng   tiêu  chuẩn ") and
// reads it back, which is the "chuẩn hóa loại phòng" half of the change.
//
// The admin password arrives through LANE_ADMIN_PASSWORD, never written down.

import { chromium } from 'file:///C:/Users/Huynq/AppData/Local/npm-cache/_npx/e41f203b7505f1fb/node_modules/playwright/index.mjs';
import { mkdirSync } from 'node:fs';

const BASE = process.env.LANE_BASE ?? 'http://localhost:5273';
const API = `${BASE}/api/building-management`;
const OUT =
  'D:/Dev/NgocTrangBuilding/Project/NgocTrangHouseManagementSystem/etc/captures/p56';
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

// ---- 1. One building, one storey, four rooms -----------------------------
const t = await token();
const building = await api(t, 'POST', '/building', {
  name: 'Ngọc Trang Building',
  address: '12 Nguyễn Trãi, Quận 5',
  description: 'Tòa nhà dùng cho ảnh chụp P56.',
});

const floor = await api(t, 'POST', '/floor', {
  buildingId: building.id,
  floorNumber: 1,
  name: 'Tầng 1',
  description: null,
  status: 1,
});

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
    locationNote: 'Gần cầu thang, view nội khu',
    roomType: '  Phòng   tiêu  chuẩn ',
    rent: 3500000,
  },
  {
    number: '102',
    name: 'Phòng 102',
    x: 5.4,
    y: 0.2,
    w: 5,
    h: 4.5,
    area: 24,
    status: 1,
    direction: 3,
    locationNote: null,
    roomType: 'Phòng gia đình',
    rent: 4500000,
  },
];

const created = [];
for (const spec of ROOMS) {
  const room = await api(t, 'POST', '/room', {
    floorId: floor.id,
    roomNumber: spec.number,
    name: spec.name,
    area: spec.area,
    capacity: 2,
    status: spec.status,
    description: null,
    roomType: spec.roomType,
    locationNote: spec.locationNote,
    direction: spec.direction,
  });
  await api(t, 'PUT', `/room/${room.id}/layout`, {
    x: spec.x,
    y: spec.y,
    width: spec.w,
    height: spec.h,
    shape: 1,
    rotationDegrees: 0,
    points: null,
  });
  await api(t, 'PUT', `/room/${room.id}/rent`, { monthlyRent: spec.rent });
  created.push(room);
}

// Prove both columns really round-trip before any pixel is trusted.
const stored = await api(t, 'GET', '/room');
for (const spec of ROOMS) {
  const row = stored.find((room) => room.roomNumber === spec.number);
  if (!row) throw new Error(`room ${spec.number} was not read back`);
  if ((row.locationNote ?? null) !== (spec.locationNote ?? null)) {
    throw new Error(
      `room ${spec.number} locationNote is ${row.locationNote}, expected ${spec.locationNote}`,
    );
  }
  if (row.roomType !== spec.roomType.trim().replace(/\s+/g, ' ')) {
    throw new Error(
      `room ${spec.number} roomType is "${row.roomType}", which is not the normalized form of "${spec.roomType}"`,
    );
  }
  console.log(`  ${spec.number}: Vị trí = ${row.locationNote ?? '(trống)'} | Loại = ${row.roomType}`);
}
console.log(`seeded ${ROOMS.length} rooms on floor 1`);

// ---- 2. Screenshots ------------------------------------------------------
const browser = await chromium.launch({
  executablePath: 'C:/Program Files/Google/Chrome/Application/chrome.exe',
  args: ['--ignore-certificate-errors'],
});

async function login(page) {
  await page.goto(`${BASE}/login`);
  await page.fill('input[name="username"], input[type="text"]', USER);
  await page.fill('input[type="password"]', PASS);
  const remember = page.getByLabel(/ghi nhớ|remember/i);
  if (await remember.count()) await remember.first().check();
  await page.getByRole('button', { name: /đăng nhập|login/i }).click();
  await page.waitForURL((url) => !url.pathname.includes('/login'), { timeout: 20000 });
}

for (const viewport of VIEWPORTS) {
  const ctx = await browser.newContext({
    viewport: { width: viewport.width, height: viewport.height },
    ignoreHTTPSErrors: true,
  });
  const page = await ctx.newPage();
  page.on('console', (message) => {
    if (message.type() === 'error') console.log(`  [console] ${message.text()}`);
  });

  await login(page);
  await page.goto(`${BASE}/buildings/${building.id}/floors/${floor.id}`);
  // The brand mark and the icon font are SVGs too, so wait for the plan's own
  // accessible name rather than the first <svg> on the page.
  await page.waitForSelector('svg[aria-label="Sơ đồ mặt bằng tầng"]', { timeout: 20000 });

  // (a) Rail with a note, and (b) rail without one.
  for (const shot of [
    { slug: 'rail-note', room: /Phòng 101/ },
    { slug: 'rail-blank', room: /Phòng 102/ },
  ]) {
    await page.getByRole('button', { name: shot.room }).first().click();
    await page.waitForTimeout(1200);

    const facts = await page.locator('dl').first().innerText().catch(() => '');
    const note = /Vị trí\s*\n?\s*(.+)/.exec(facts);
    const dir = /Hướng\s*\n?\s*(.+)/.exec(facts);
    console.log(
      `  ${viewport.name} ${shot.slug}: Vị trí = ${note ? note[1].trim() : '?'} | Hướng = ${dir ? dir[1].trim() : '?'}`,
    );

    await page.locator('dl').first().scrollIntoViewIfNeeded().catch(() => {});
    await page.screenshot({
      path: `${OUT}/${shot.slug}-${viewport.name}.png`,
      fullPage: true,
    });
    console.log(`captured ${shot.slug}-${viewport.name}.png`);
  }

  // (c) The form, opened on the room whose type was typed sloppily: the field
  // shows what the server stored, i.e. the normalized spelling.
  await page.goto(`${BASE}/rooms/${created[0].id}`);
  await page.waitForTimeout(1000);
  const edit = page.getByRole('button', { name: /Chỉnh sửa/ }).first();
  if (await edit.count()) {
    await edit.click();
    await page.waitForTimeout(900);
    const formRoomType = await page
      .locator('input[placeholder="Ví dụ: Phòng tiêu chuẩn"]')
      .inputValue()
      .catch(() => '?');
    const formNote = await page
      .locator('input[placeholder="Ví dụ: Gần cầu thang, view nội khu"]')
      .inputValue()
      .catch(() => '?');
    console.log(
      `  ${viewport.name} form: Loại phòng = "${formRoomType}" | Vị trí = "${formNote}"`,
    );
    // The dialog is position:fixed, so a full-page shot would draw it once at
    // the viewport and then show the page underneath it further down.
    await page.screenshot({
      path: `${OUT}/form-${viewport.name}.png`,
      fullPage: false,
    });
    console.log(`captured form-${viewport.name}.png`);
    const cancel = page.getByRole('button', { name: /^Huỷ$/ });
    if (await cancel.count()) await cancel.first().click();
    await page.waitForTimeout(400);
  }

  // (d) Room detail pane, which prints Vị trí beside Loại phòng.
  await page.goto(`${BASE}/rooms/${created[0].id}`);
  await page.waitForTimeout(1200);
  {
    const text = await page.locator('body').innerText().catch(() => '');
    console.log(
      `  ${viewport.name} detail: ${text.includes('Gần cầu thang, view nội khu') ? 'note visible' : 'NOTE MISSING'}`,
    );
    await page.screenshot({
      path: `${OUT}/detail-note-${viewport.name}.png`,
      fullPage: true,
    });
    console.log(`captured detail-note-${viewport.name}.png`);
  }

  // (e) Tenant search pane, which lists the note beside Loại phòng.
  await page.goto(`${BASE}/search?room=${created[0].id}`);
  await page.waitForTimeout(1600);
  const paneText = await page.locator('body').innerText().catch(() => '');
  console.log(
    `  ${viewport.name} search: ${paneText.includes('Gần cầu thang, view nội khu') ? 'note visible' : 'NOTE MISSING'}`,
  );
  await page.screenshot({
    path: `${OUT}/search-note-${viewport.name}.png`,
    fullPage: true,
  });
  console.log(`captured search-note-${viewport.name}.png`);

  await ctx.close();
}

await browser.close();
console.log(`\nOPEN: ${BASE}/buildings/${building.id}/floors/${floor.id}`);
