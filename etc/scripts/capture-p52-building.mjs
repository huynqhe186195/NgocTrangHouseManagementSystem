// P52 building-screen capture.
//
// Seeds one building the way Anh_3_nguyen_goc.png draws it — five storeys, a
// cover photograph and a laid-out plan per floor — then screenshots
// /buildings/:id at the four widths the master prompt requires.
//
// The cover is a generated facade, not real photography: it exercises the
// cover slot and the report says so. The password arrives through
// LANE_ADMIN_PASSWORD and is never written down.

import { chromium } from 'file:///C:/Users/Huynq/AppData/Local/npm-cache/_npx/e41f203b7505f1fb/node_modules/playwright/index.mjs';
import { mkdirSync } from 'node:fs';
import { deflateSync } from 'node:zlib';

const BASE = process.env.LANE_BASE ?? 'http://localhost:5273';
const API = `${BASE}/api/building-management`;
const OUT = 'D:/Dev/NgocTrangBuilding/Project/NgocTrangHouseManagementSystem/etc/captures/p52';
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

// ---- Minimal PNG encoder --------------------------------------------------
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

/** A sunlit block of flats with a lawn and a road at the bottom. */
function facadePainter(x, y, w, h) {
  const skyline = h * 0.62;
  if (y < skyline) {
    // Storeys, with a window grid and a slab edge between floors.
    const storeys = 6;
    const sy = y / skyline;
    const band = sy * storeys;
    const floorBand = Math.floor(band);
    const inSlab = band - floorBand < 0.14;
    const columns = 7;
    const inColumn = x > w * 0.12 && x < w * 0.9;
    const bx = (x - w * 0.12) / (w * 0.78);
    const col = Math.floor(bx * columns);
    const within = bx * columns - col;
    const glass = within > 0.16 && within < 0.84;

    if (inSlab) return [232, 236, 240];
    if (inColumn && glass) {
      const sky = 1 - sy;
      return [118 + sky * 26, 150 + sky * 24, 176 + sky * 22];
    }
    return [246, 247, 249];
  }

  // Lawn, road, then pavement.
  const ground = (y - skyline) / (h - skyline);
  if (ground < 0.34) {
    const t = ground / 0.34;
    return [96 + t * 22, 140 + t * 18, 84 + t * 14];
  }
  if (ground < 0.8) {
    return [122, 126, 132];
  }
  const t = (ground - 0.8) / 0.2;
  return [196 - t * 20, 198 - t * 20, 202 - t * 20];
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

// ---- 1. The building ------------------------------------------------------
const t = await token();
const building = await api(t, 'POST', '/building', {
  name: 'Ngọc Trang Building',
  address: '123 Đường ABC, Phường XYZ, Quận 1, TP. Hồ Chí Minh',
  description:
    'Tòa nhà cho thuê phòng trọ cao cấp, đầy đủ tiện nghi, an ninh 24/7, vị trí thuận tiện gần các trường đại học và trung tâm thành phố.',
});
console.log(`building ${building.id}`);

// ---- 2. Five storeys, each with a laid-out plan ---------------------------
// Room counts per storey follow the mockup's 15 / 18 / 16 / 16 / 15.
const FLOOR_ROOMS = [15, 18, 16, 16, 15];
const FLOOR_NOTES = [
  'Khu vực để xe, một số phòng dịch vụ',
  'Khu phòng ở tiêu chuẩn',
  'Khu phòng ở tiêu chuẩn',
  'Khu phòng ở cao cấp',
  'Khu phòng ở cao cấp, sân thượng',
];

async function makeFloor(floorNumber, name, note) {
  return api(t, 'POST', '/floor', {
    buildingId: building.id,
    floorNumber,
    name,
    description: note,
    status: 1,
  });
}

const floors = [];
for (let index = 0; index < FLOOR_ROOMS.length; index += 1) {
  const floorNumber = index + 1;
  floors.push(
    await makeFloor(floorNumber, floorNumber === 1 ? 'Tầng trệt' : `Tầng ${floorNumber}`, FLOOR_NOTES[index]),
  );
}

async function makeRoom(floor, offset, area, status) {
  const number = String(floor.floorNumber * 100 + offset).padStart(3, '0');
  return api(t, 'POST', '/room', {
    floorId: floor.id,
    roomNumber: number,
    name: `Phòng ${number}`,
    area,
    capacity: 2,
    status,
    description: null,
    roomType: floor.floorNumber >= 4 ? 'Phòng cao cấp' : 'Phòng tiêu chuẩn',
    direction: 4,
  });
}

async function placeRoom(room, box) {
  await api(t, 'PUT', `/room/${room.id}/layout`, {
    ...box,
    shape: 1,
    rotationDegrees: 0,
    points: null,
  });
}

// A two-row corridor plan per storey, drawn from saved metre coordinates, so
// every room on the floor is on the drawing — the thumbnail is the whole
// storey, not a sample of it.
//
// The block is deliberately long and shallow (about 33 m by 10 m): a boarding
// house laid out along one corridor, which is what the mockup's flat strip
// thumbnails show. Room width falls out of the room count, so Tầng 2's 18 rooms
// come out narrower than Tầng 1's 15 — the plan is the building's, not a
// fixed grid the rooms are forced into.
const PLAN_LEFT = 0.2;
const PLAN_USABLE = 33;
const PLAN_ROW_DEPTH = 4.2;
const PLAN_CORRIDOR_DEPTH = 1.8;
const PLAN_TOP_Y = 0.2;
const PLAN_CORRIDOR_Y = PLAN_TOP_Y + PLAN_ROW_DEPTH;
const PLAN_BOTTOM_Y = PLAN_CORRIDOR_Y + PLAN_CORRIDOR_DEPTH;
const PLAN_STAIR_WIDTH = 3.2;
const PLAN_GAP = 0.15;

// Which rooms on each storey are not let. Eight across the whole building, so
// the occupancy tile reads 72 of 80 = 90 %, the mockup's figure, computed from
// these rooms rather than typed in.
const ACCENT_ROOMS = [
  [0, 8],
  [1, 7],
  [2, 6],
  [3],
  [4],
];

async function seedPlan(floor, roomCount, roomOffset) {
  const accents = new Set(ACCENT_ROOMS[floor.floorNumber - 1] ?? []);
  const accentStatus = [3, 4, 1];

  const statusFor = (index) =>
    accents.has(index) ? accentStatus[[...accents].indexOf(index) % 3] : 2;

  // Split as evenly as the count allows, the extra room going to the top row.
  const topCount = Math.ceil(roomCount / 2);
  const bottomCount = roomCount - topCount;
  const topWidth = PLAN_USABLE / topCount;
  const bottomWidth = PLAN_USABLE / bottomCount;

  let index = 0;
  for (let slot = 0; slot < topCount; slot += 1) {
    const room = await makeRoom(
      floor,
      roomOffset + index,
      Math.round((topWidth - PLAN_GAP) * PLAN_ROW_DEPTH),
      statusFor(index),
    );
    await placeRoom(room, {
      x: PLAN_LEFT + slot * topWidth,
      y: PLAN_TOP_Y,
      width: topWidth - PLAN_GAP,
      height: PLAN_ROW_DEPTH,
    });
    index += 1;
  }

  for (let slot = 0; slot < bottomCount; slot += 1) {
    const room = await makeRoom(
      floor,
      roomOffset + index,
      Math.round((bottomWidth - PLAN_GAP) * PLAN_ROW_DEPTH),
      statusFor(index),
    );
    await placeRoom(room, {
      x: PLAN_LEFT + slot * bottomWidth,
      y: PLAN_BOTTOM_Y,
      width: bottomWidth - PLAN_GAP,
      height: PLAN_ROW_DEPTH,
    });
    index += 1;
  }

  // The corridor runs between the rows and stops either side of the stair core,
  // which is what gives the thumbnail its two-room-deep, broken-band structure.
  const stairX = PLAN_LEFT + PLAN_USABLE / 2 - PLAN_STAIR_WIDTH / 2;
  await api(t, 'POST', `/floor/${floor.id}/layout-item`, {
    kind: 1,
    label: 'Hành lang chung',
    x: PLAN_LEFT,
    y: PLAN_CORRIDOR_Y,
    width: stairX - PLAN_LEFT,
    height: PLAN_CORRIDOR_DEPTH,
  });
  await api(t, 'POST', `/floor/${floor.id}/layout-item`, {
    kind: 1,
    label: 'Hành lang chung',
    x: stairX + PLAN_STAIR_WIDTH,
    y: PLAN_CORRIDOR_Y,
    width: PLAN_LEFT + PLAN_USABLE - (stairX + PLAN_STAIR_WIDTH),
    height: PLAN_CORRIDOR_DEPTH,
  });
  await api(t, 'POST', `/floor/${floor.id}/layout-item`, {
    kind: 2,
    label: 'Cầu thang',
    x: stairX,
    y: PLAN_CORRIDOR_Y,
    width: PLAN_STAIR_WIDTH,
    height: PLAN_CORRIDOR_DEPTH,
  });

  return index;
}

let roomOffset = 1;
for (const floor of floors) {
  const count = FLOOR_ROOMS[floor.floorNumber - 1];
  const placed = await seedPlan(floor, count, roomOffset);
  roomOffset += count + 1;
  console.log(`floor ${floor.floorNumber}: ${placed} rooms, all with coordinates`);
}

// ---- 3. Cover photograph --------------------------------------------------
const cover = makePng(1280, 960, facadePainter);
await api(t, 'POST', `/building/${building.id}/upload-photo`, {
  base64Content: cover.toString('base64'),
  fileName: 'toa-nha-ngoc-trang.png',
});
console.log('cover uploaded');

// ---- 3b. The published prices and house rules -----------------------------
// The figures Anh_4_nguyen_goc.png prints on the tenant screen.
await api(t, 'PUT', `/building-public-info/${building.id}`, {
  electricityUnitPrice: 3500,
  waterUnitPrice: 100000,
  serviceFee: 150000,
  otherInfo: 'Giá trên đã bao gồm thuế GTGT. Khách thuê thanh toán trước ngày 05 hằng tháng.',
  houseRules: [
    { icon: 1, text: 'Không nuôi động vật trong phòng' },
    { icon: 1, text: 'Không hút thuốc trong phòng và khu vực chung' },
    { icon: 2, text: 'Giờ yên tĩnh từ 22:00 đến 06:00' },
    { icon: 3, text: 'Giữ gìn vệ sinh chung, đổ rác đúng giờ quy định' },
    { icon: 3, text: 'Không tự ý đục tường, sửa kết cấu phòng' },
    { icon: 4, text: 'Khách tới chơi phải đăng ký tại quầy bảo vệ' },
  ],
});
console.log('public info published');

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
  page.on('console', (message) => {
    if (message.type() === 'error') console.log(`  [console] ${message.text()}`);
  });
  page.on('response', (response) => {
    if (response.status() >= 400)
      console.log(`  [${response.status()}] ${response.url()}`);
  });

  await page.goto(`${BASE}/login`);
  await page.fill('input[name="username"], input[type="text"]', USER);
  await page.fill('input[type="password"]', PASS);
  const remember = page.getByLabel(/ghi nhớ|remember/i);
  if (await remember.count()) await remember.first().check();
  await page.getByRole('button', { name: /đăng nhập|login/i }).click();
  await page.waitForURL((url) => !url.pathname.includes('/login'), { timeout: 20000 });

  await page.goto(`${BASE}/buildings/${building.id}`);
  // Above `md` the storeys are a table; below it they are a card list, so the
  // readiness check has to accept either — and to skip whichever one that
  // width hides, since both are in the DOM.
  await page.waitForSelector('table:visible, ul.divide-y li:visible', { timeout: 25000 });
  await page.waitForTimeout(1800);

  await page.screenshot({ path: `${OUT}/building-${viewport.name}.png`, fullPage: true });
  console.log(`captured building-${viewport.name}.png`);

  await ctx.close();
}

await browser.close();
console.log(`\nOPEN: ${BASE}/buildings/${building.id}`);
