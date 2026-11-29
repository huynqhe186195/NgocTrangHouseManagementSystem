// P51 floor-plan capture.
//
// Seeds one building with three storeys and, on floor 2, the layout
// Anh_4_nguyen_goc.png draws: four rooms across the top, a corridor, then
// bedrooms, a stair, a shared WC and two more rooms along the bottom, with a
// chamfered corner on the right. Room 203 gets rent, equipment and a photo so
// the inspector rail is populated. Screenshots /buildings/:b/floors/:f at the
// four widths the master prompt requires.
//
// The photo is a generated gradient, not room photography — it exercises the
// rail's photograph slot, and the report says so.
//
// The admin password arrives through LANE_ADMIN_PASSWORD, never written down.

import { chromium } from 'file:///C:/Users/Huynq/AppData/Local/npm-cache/_npx/e41f203b7505f1fb/node_modules/playwright/index.mjs';
import { mkdirSync } from 'node:fs';
import { deflateSync } from 'node:zlib';

const BASE = process.env.LANE_BASE ?? 'http://localhost:5273';
const API = `${BASE}/api/building-management`;
const OUT = 'D:/Dev/NgocTrangBuilding/Project/NgocTrangHouseManagementSystem/etc/captures/p51';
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

// ---- A minimal PNG encoder, so the rail has real bytes to paint -----------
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
  ihdr[8] = 8;
  ihdr[9] = 2;
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk('IHDR', ihdr),
    chunk('IDAT', deflateSync(raw, { level: 9 })),
    chunk('IEND', Buffer.alloc(0)),
  ]);
}

/** A bright room with a window wall — enough to read as a photograph slot. */
function roomPainter(x, y, w, h) {
  const inWindow = x > w * 0.3 && x < w * 0.86 && y > h * 0.12 && y < h * 0.52;
  if (inWindow) {
    const t = (x - w * 0.3) / (w * 0.56);
    return [225 - t * 20, 236 - t * 12, 248];
  }
  if (y > h * 0.7) {
    const t = (y - h * 0.7) / (h * 0.3);
    return [186 - t * 18, 160 - t * 16, 134 - t * 12];
  }
  const wall = x < w * 0.12 || x > w * 0.93;
  if (wall) {
    return [244, 240, 233];
  }
  const t = y / h;
  return [234 - t * 20, 231 - t * 18, 226 - t * 16];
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
    throw new Error(`${method} ${path} -> ${res.status} ${text.slice(0, 400)}`);
  }
  return text ? JSON.parse(text).data : null;
}

// ---- 1. Building and three storeys --------------------------------------
const t = await token();
const building = await api(t, 'POST', '/building', {
  name: 'Ngọc Trang Building',
  address: '12 Nguyễn Trãi, Quận 5',
  description: 'Tòa nhà dùng cho ảnh chụp P51.',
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

// ---- 2. The mockup's floor: two rows of rooms around a corridor ----------
// Numbers stay numeric because the server pairs a room's number with its
// storey; the mockup's "A201" lives in the room's name. The envelope is the
// mockup's 15.8 x 12.4 m, so the plan keeps the mockup's proportions instead
// of stretching into a wide letterbox.
const ROOMS = [
  { number: '201', name: 'Phòng A201', x: 0.2, y: 0.2, w: 4.2, h: 5.2, area: 25, status: 1 },
  { number: '202', name: 'Phòng A202', x: 4.4, y: 0.2, w: 3.8, h: 5.2, area: 20, status: 2 },
  { number: '203', name: 'Phòng A203', x: 8.2, y: 0.2, w: 4.2, h: 5.2, area: 22, status: 1 },
  {
    number: '204',
    name: 'Phòng A204',
    x: 12.4,
    y: 0.2,
    w: 3.6,
    h: 5.2,
    area: 28,
    status: 2,
    shape: 2,
    points: [
      { x: 0, y: 0 },
      { x: 3.4, y: 0 },
      { x: 3.6, y: 5.2 },
      { x: 0, y: 5.2 },
    ],
  },
  { number: '205', name: 'Phòng A205', x: 0.2, y: 7.8, w: 3.6, h: 4.8, area: 18, status: 1 },
  { number: '206', name: 'Phòng A206', x: 3.8, y: 7.8, w: 3.0, h: 4.8, area: 20, status: 2 },
  { number: '207', name: 'Phòng A207', x: 11.8, y: 7.8, w: 2.1, h: 4.8, area: 22, status: 1 },
  {
    number: '208',
    name: 'Phòng A208',
    x: 13.9,
    y: 7.8,
    w: 2.1,
    h: 4.8,
    area: 24,
    status: 3,
    shape: 2,
    points: [
      { x: 0, y: 0 },
      { x: 2.1, y: 0 },
      { x: 2.1, y: 4.4 },
      { x: 1.1, y: 4.8 },
      { x: 0, y: 4.8 },
    ],
  },
];

const rooms = [];
for (const spec of ROOMS) {
  const created = await api(t, 'POST', '/room', {
    floorId: floor2.id,
    roomNumber: spec.number,
    name: spec.name,
    area: spec.area,
    capacity: 2,
    status: spec.status,
    description: null,
  });
  await api(t, 'PUT', `/room/${created.id}/layout`, {
    x: spec.x,
    y: spec.y,
    width: spec.w,
    height: spec.h,
    shape: spec.shape ?? 1,
    rotationDegrees: 0,
    points: spec.points ? JSON.stringify(spec.points) : null,
  });
  rooms.push(created);
}
console.log(`seeded ${rooms.length} rooms on floor 2`);

// ---- 3. Outer wall, corridor, stair and shared WC ------------------------
const OUTER_WALL = [
  { x: 0, y: 0 },
  { x: 15.8, y: 0 },
  { x: 16.2, y: 5.2 },
  { x: 16.2, y: 11.6 },
  { x: 15.2, y: 12.6 },
  { x: 0, y: 12.6 },
  { x: 0, y: 0 },
];

function boxOf(points, thickness) {
  const xs = points.map((p) => p.x);
  const ys = points.map((p) => p.y);
  const pad = thickness / 2;
  return {
    x: Math.min(...xs) - pad,
    y: Math.min(...ys) - pad,
    width: Math.max(0.5, Math.max(...xs) - Math.min(...xs) + pad * 2),
    height: Math.max(0.5, Math.max(...ys) - Math.min(...ys) + pad * 2),
  };
}

const OUTER_THICKNESS = 0.34;
await api(t, 'POST', `/floor/${floor2.id}/layout-item`, {
  kind: 12,
  label: null,
  ...boxOf(OUTER_WALL, OUTER_THICKNESS),
  points: JSON.stringify(OUTER_WALL),
  thickness: OUTER_THICKNESS,
  cornerRadius: 0,
});

const ITEMS = [
  { kind: 1, label: 'Hành lang chung', x: 0.2, y: 5.4, width: 16.0, height: 2.4 },
  { kind: 2, label: 'Cầu thang', x: 6.8, y: 7.8, width: 2.8, height: 4.8 },
  { kind: 5, label: 'Khu vệ sinh chung', x: 9.6, y: 7.8, width: 2.2, height: 4.8 },
];

for (const item of ITEMS) {
  await api(t, 'POST', `/floor/${floor2.id}/layout-item`, item);
}
console.log('outer wall, corridor, stair and shared WC seeded');

// Furniture, because the mockup draws each room furnished: a bed along the
// window wall upstairs, a desk downstairs, a plant in the corner. It also
// proves the plan paints furniture over the room's floor.
const FURNITURE = [];
for (const spec of ROOMS) {
  const room = rooms.find((candidate) => candidate.roomNumber === spec.number);
  if (!room) continue;
  const upstairs = spec.y < 5.4;
  FURNITURE.push(
    upstairs
      ? { kind: 13, label: null, x: spec.x + 0.3, y: spec.y + 0.25, width: 1.7, height: 2.1 }
      : { kind: 15, label: null, x: spec.x + 0.3, y: spec.y + 0.3, width: 1.4, height: 0.6 },
    {
      kind: 11,
      label: null,
      x: spec.x + spec.w - 0.85,
      y: spec.y + spec.h - 0.9,
      width: 0.6,
      height: 0.6,
    },
  );
}

for (const item of FURNITURE) {
  await api(t, 'POST', `/floor/${floor2.id}/layout-item`, item);
}
console.log(`seeded ${FURNITURE.length} furniture pieces`);

// Empty neighbouring storeys, so the Tầng picker has something to switch to.
for (const floor of [floor1, floor3]) {
  await api(t, 'POST', `/floor/${floor.id}/layout-item`, {
    kind: 1,
    label: 'Sàn tầng',
    x: 0.2,
    y: 0.2,
    width: 16.0,
    height: 12.2,
  });
}

// ---- 4. Room 203: rent, equipment and a photo ---------------------------
const target = rooms.find((room) => room.roomNumber === '203');
if (!target) {
  throw new Error('room 203 was not created');
}

await api(t, 'PUT', `/room/${target.id}/rent`, { monthlyRent: 3500000 });

for (const item of [
  { name: 'Máy lạnh', category: 'Điện lạnh' },
  { name: 'Giường', category: 'Nội thất' },
  { name: 'Tủ quần áo', category: 'Nội thất' },
  { name: 'Bàn học', category: 'Nội thất' },
  { name: 'Bình nóng lạnh', category: 'Thiết bị vệ sinh' },
  { name: 'Nhà vệ sinh riêng', category: 'Thiết bị vệ sinh' },
]) {
  await api(t, 'POST', `/room/${target.id}/equipment`, {
    name: item.name,
    category: item.category,
    quantity: 1,
    condition: 1,
    notes: null,
  });
}

for (let index = 0; index < 3; index += 1) {
  const png = makePng(960, 720, roomPainter);
  await api(t, 'POST', `/room/${target.id}/upload-photo`, {
    base64Content: png.toString('base64'),
    fileName: `phong-a203-${index + 1}.png`,
  });
}

console.log(`room 203 (${target.id}) seeded with rent, 6 equipment rows, 3 photos`);

// ---- 5. Screenshots ------------------------------------------------------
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
    if (message.type() === 'error') console.log(`  [console] ${message.text()}`);
  });

  await page.goto(`${BASE}/login`);
  await page.fill('input[name="username"], input[type="text"]', USER);
  await page.fill('input[type="password"]', PASS);
  const remember = page.getByLabel(/ghi nhớ|remember/i);
  if (await remember.count()) await remember.first().check();
  await page.getByRole('button', { name: /đăng nhập|login/i }).click();
  await page.waitForURL((url) => !url.pathname.includes('/login'), { timeout: 20000 });

  await page.goto(`${BASE}/buildings/${building.id}/floors/${floor2.id}`);
  await page.waitForSelector('svg', { timeout: 20000 });
  // Select room 203 the way an owner would, so the rail shows a real room.
  await page.getByRole('button', { name: /Phòng 203/ }).first().click();
  await page.waitForTimeout(2500);

  await page.screenshot({
    path: `${OUT}/floor-plan-${viewport.name}.png`,
    fullPage: true,
  });
  console.log(`captured floor-plan-${viewport.name}.png`);

  await ctx.close();
}

await browser.close();
console.log(`\nOPEN: ${BASE}/buildings/${building.id}/floors/${floor2.id}`);