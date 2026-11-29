// P50 tenant room-detail capture.
//
// Seeds one building with three floors, eight placed rooms on floor 2, an
// outer wall, corridor, stair and lift, then gives room 203 rent, description,
// eight equipment rows and six generated photos. Screenshots
// /search?room=<id> at the four widths the master prompt requires; the mockup
// it is checked against is Anh_2_nguyen_goc.png.
//
// The photos are generated gradients, not real room photography — the point is
// to exercise the gallery layout, and the report says so.
//
// The admin password arrives through LANE_ADMIN_PASSWORD, never written down.

import { chromium } from 'file:///C:/Users/Huynq/AppData/Local/npm-cache/_npx/e41f203b7505f1fb/node_modules/playwright/index.mjs';
import { mkdirSync } from 'node:fs';
import { deflateSync } from 'node:zlib';

const BASE = process.env.LANE_BASE ?? 'http://localhost:5273';
const API = `${BASE}/api/building-management`;
const OUT = 'D:/Dev/NgocTrangBuilding/Project/NgocTrangHouseManagementSystem/etc/captures/p50';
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

// ---- A minimal PNG encoder, so the gallery has real bytes to paint ---------
const CRC_TABLE = new Uint32Array(256);
for (let n = 0; n < 256; n += 1) {
  let c = n;
  for (let k = 0; k < 8; k += 1) {
    c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  }
  CRC_TABLE[n] = c >>> 0;
}

function crc32(buf) {
  let c = 0xffffffff;
  for (const byte of buf) {
    c = CRC_TABLE[(c ^ byte) & 0xff] ^ (c >>> 8);
  }
  return (c ^ 0xffffffff) >>> 0;
}

function chunk(type, data) {
  const length = Buffer.alloc(4);
  length.writeUInt32BE(data.length);
  const typeBuf = Buffer.from(type, 'ascii');
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(Buffer.concat([typeBuf, data])));
  return Buffer.concat([length, typeBuf, data, crc]);
}

function makePng(width, height, painter) {
  const stride = width * 3 + 1;
  const raw = Buffer.alloc(stride * height);
  for (let y = 0; y < height; y += 1) {
    raw[y * stride] = 0;
    for (let x = 0; x < width; x += 1) {
      const [r, g, b] = painter(x, y, width, height);
      const offset = y * stride + 1 + x * 3;
      raw[offset] = r;
      raw[offset + 1] = g;
      raw[offset + 2] = b;
    }
  }
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0);
  ihdr.writeUInt32BE(height, 4);
  ihdr[8] = 8; // bit depth
  ihdr[9] = 2; // truecolour
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk('IHDR', ihdr),
    chunk('IDAT', deflateSync(raw, { level: 9 })),
    chunk('IEND', Buffer.alloc(0)),
  ]);
}

/** A wall, a floor and a bright window — enough to read as a room at a glance. */
function roomPainter(seed) {
  return (x, y, w, h) => {
    const inWindow = x > w * 0.46 && x < w * 0.82 && y > h * 0.14 && y < h * 0.56;
    if (inWindow) {
      const t = (x - w * 0.46) / (w * 0.36);
      return [232 - t * 24, 240 - t * 16, 250];
    }
    if (y > h * 0.68) {
      const t = (y - h * 0.68) / (h * 0.32);
      return [176 - t * 20 + seed * 3, 152 - t * 18 + seed * 2, 128 - t * 14];
    }
    const t = y / h;
    return [230 - t * 22, 228 - t * 20 + seed * 2, 222 - t * 18];
  };
}

// ---- API ------------------------------------------------------------------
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

// ---- 1. One building, three floors ----------------------------------------
const stamp = Date.now().toString().slice(-6);
const building = await api(t, 'POST', '/building', {
  name: `Ngoc Trang Building ${stamp}`,
  address: '12 Nguyen Trai, Quan 5',
  description: 'Toa nha dung cho anh chup P50.',
});

async function makeFloor(floorNumber) {
  return api(t, 'POST', '/floor', {
    buildingId: building.id,
    floorNumber,
    name: `Tầng ${floorNumber}`,
    description: null,
    status: 1,
  });
}

const floor1 = await makeFloor(1);
const floor2 = await makeFloor(2);
const floor3 = await makeFloor(3);

// ---- 2. Rooms -------------------------------------------------------------
const ROOMS = [
  { floor: floor2, number: '201', x: 1, y: 1, w: 5.0, h: 4.4, rent: 3200000, status: 3 },
  { floor: floor2, number: '202', x: 6.2, y: 1, w: 4.2, h: 4.4, rent: 3000000, status: 5 },
  { floor: floor2, number: '203', x: 10.6, y: 1, w: 4.6, h: 4.4, rent: 3500000, status: 1 },
  { floor: floor2, number: '204', x: 15.4, y: 1, w: 5.6, h: 4.4, rent: 4000000, status: 2 },
  { floor: floor2, number: '205', x: 1, y: 8.2, w: 4.4, h: 4.4, rent: 2700000, status: 1 },
  { floor: floor2, number: '206', x: 5.6, y: 8.2, w: 4.4, h: 4.4, rent: 2900000, status: 4 },
  { floor: floor2, number: '207', x: 12.4, y: 8.2, w: 4.6, h: 4.4, rent: 3300000, status: 1 },
  { floor: floor2, number: '208', x: 17.2, y: 8.2, w: 4.4, h: 4.4, rent: 3400000, status: 1 },
  { floor: floor1, number: '101', x: 1, y: 1, w: 6.0, h: 5.0, rent: 3100000, status: 1 },
  { floor: floor1, number: '102', x: 7.2, y: 1, w: 6.0, h: 5.0, rent: 3100000, status: 2 },
  { floor: floor3, number: '301', x: 1, y: 1, w: 6.0, h: 5.0, rent: 3600000, status: 1 },
  { floor: floor3, number: '302', x: 7.2, y: 1, w: 6.0, h: 5.0, rent: 3600000, status: 1 },
];

const rooms = [];
for (const spec of ROOMS) {
  const created = await api(t, 'POST', '/room', {
    floorId: spec.floor.id,
    roomNumber: spec.number,
    name: `Phòng ${spec.number}`,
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
  rooms.push(created);
}

console.log(`seeded ${rooms.length} rooms across 3 floors`);

// ---- 3. Floor 2's outline, corridor, stair and lift ------------------------
for (const floor of [floor1, floor2, floor3]) {
  const outer = [
    { x: 0.2, y: 0.2 },
    { x: 21.8, y: 0.2 },
    { x: 22.8, y: 3.4 },
    { x: 22.8, y: 13.0 },
    { x: 21.8, y: 13.0 },
    { x: 0.2, y: 13.0 },
    { x: 0.2, y: 0.2 },
  ];
  await api(t, 'POST', `/floor/${floor.id}/layout-item`, {
    kind: 12,
    label: null,
    x: 0.2,
    y: 0.2,
    width: 22.6,
    height: 12.8,
    points: JSON.stringify(outer),
    thickness: 0.36,
    cornerRadius: 0,
  });
  await api(t, 'POST', `/floor/${floor.id}/layout-item`, {
    kind: 1,
    label: 'Hành lang',
    x: 1,
    y: 5.8,
    width: 20.4,
    height: 2.0,
  });
  await api(t, 'POST', `/floor/${floor.id}/layout-item`, {
    kind: 2,
    label: 'Cầu thang',
    x: 9.8,
    y: 8.2,
    width: 2.2,
    height: 4.4,
  });
  await api(t, 'POST', `/floor/${floor.id}/layout-item`, {
    kind: 3,
    label: 'Thang máy',
    x: 10.6,
    y: 6.0,
    width: 1.8,
    height: 1.6,
  });
}

console.log('floor outlines + corridor + stair + lift seeded');

// ---- 4. The room the capture opens ---------------------------------------
const target = rooms.find((r) => r.roomNumber === '203');
if (!target) {
  throw new Error('room 203 was not created');
}

await api(t, 'PUT', `/room/${target.id}`, {
  floorId: floor2.id,
  roomNumber: '203',
  name: 'Phòng A203',
  area: 22,
  capacity: 2,
  status: 1,
  description:
    'Phòng rộng rãi, thoáng mát, có ban công hướng Đông Nam. Phù hợp cho sinh viên và người đi làm. Vị trí gần cầu thang, thuận tiện di chuyển.',
});

for (const item of [
  { name: 'Máy lạnh', category: 'Điện lạnh' },
  { name: 'Giường nệm', category: 'Nội thất' },
  { name: 'Tủ quần áo', category: 'Nội thất' },
  { name: 'Bàn học', category: 'Nội thất' },
  { name: 'Bàn làm việc', category: 'Nội thất' },
  { name: 'Ban công', category: 'Kết cấu' },
  { name: 'Nhà vệ sinh riêng', category: 'Thiết bị vệ sinh' },
  { name: 'Wifi miễn phí', category: 'Tiện ích' },
]) {
  await api(t, 'POST', `/room/${target.id}/equipment`, {
    name: item.name,
    category: item.category,
    quantity: 1,
    condition: 1,
    notes: null,
  });
}

for (let index = 0; index < 6; index += 1) {
  const png = makePng(720, 540, roomPainter(index));
  await api(t, 'POST', `/room/${target.id}/upload-photo`, {
    base64Content: png.toString('base64'),
    fileName: `phong-a203-${index + 1}.png`,
  });
}

console.log(`room ${target.roomNumber} (${target.id}) seeded with 8 amenities and 6 photos`);

// ---- 5. Screenshots -------------------------------------------------------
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

  await page.goto(`${BASE}/search?room=${target.id}`);
  await page.waitForSelector('h1', { timeout: 20000 });
  await page.waitForTimeout(3000);
  await page.screenshot({
    path: `${OUT}/tenant-room-${viewport.name}.png`,
    fullPage: true,
  });
  console.log(`captured tenant-room-${viewport.name}.png`);

  await ctx.close();
}

await browser.close();
console.log(`\nOPEN: ${BASE}/search?room=${target.id}`);