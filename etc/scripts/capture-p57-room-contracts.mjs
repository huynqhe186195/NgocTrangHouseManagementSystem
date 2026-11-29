// P57 capture — the room detail Contracts tab, end to end.
//
// The tab used to be a 403 gate notice. It now reads GET /room/{id}/contracts,
// so this script seeds a room with two contracts (one Active, one Draft) and
// asserts the server really returns them before any pixel is trusted, then
// shoots the tab at four viewports. It also checks the empty state on a second
// room that has no contract at all.
//
// The admin password arrives through LANE_ADMIN_PASSWORD, never written down.

import { chromium } from 'file:///C:/Users/Huynq/AppData/Local/npm-cache/_npx/e41f203b7505f1fb/node_modules/playwright/index.mjs';
import { mkdirSync } from 'node:fs';
import { execFileSync } from 'node:child_process';

const BASE = process.env.LANE_BASE ?? 'http://localhost:5273';
const API = `${BASE}/api/building-management`;
const OUT =
  'D:/Dev/NgocTrangBuilding/Project/NgocTrangHouseManagementSystem/etc/captures/p57';
const PASS = process.env.LANE_ADMIN_PASSWORD;
const USER = 'admin';
// The lane wrapper exports these so this script can reach the throwaway DB.
const DB_CONTAINER = process.env.LANE_DB_CONTAINER ?? 'bm-p21-pg-15432';
const BUILDING_DB = process.env.LANE_BUILDING_DB;
let ROOM_ID = null;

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

// There is no ordinary HTTP route that creates a contract on this lane: the
// staging route additionally requires the BuildingManagement database to be
// named `bm_slicea_staging_buildings_*` (plural), while the lane names it
// `..._building_*`. Rather than change the lane's proven naming, the two rows
// are inserted into the throwaway database the lane created and will drop.
function psql(sql) {
  const out = execFileSync(
    'docker',
    ['exec', '-i', DB_CONTAINER, 'psql', '-U', 'postgres', '-d', BUILDING_DB,
      '-v', 'ON_ERROR_STOP=1', '-t', '-A'],
    { input: sql, encoding: 'utf8' },
  );
  return out.trim();
}

function seedContract(spec) {
  psql(
    `INSERT INTO "BuildingManagementContracts" (
       "Id", "ContractNumber", "RoomId", "StartDate", "EndDate",
       "MonthlyRent", "DepositAmount", "Status", "Notes", "ExtraProperties",
       "ConcurrencyStamp", "CreationTime", "IsDeleted")
     VALUES (
       gen_random_uuid()::uuid, '${spec.contractNumber}', '${ROOM_ID}',
       DATE '${spec.startDate}', ${spec.endDate ? `DATE '${spec.endDate}'` : 'NULL'},
       ${spec.monthlyRent}, ${spec.depositAmount}, ${spec.status}, NULL, '{}',
       gen_random_uuid()::text, now()::timestamp, false);`,
  );
}

// ---- 1. One building, one storey, two rooms ------------------------------
const t = await token();
const building = await api(t, 'POST', '/building', {
  name: 'Ngọc Trang Building',
  address: '12 Nguyễn Trãi, Quận 5',
  description: 'Tòa nhà dùng cho ảnh chụp P57.',
});

const floor = await api(t, 'POST', '/floor', {
  buildingId: building.id,
  floorNumber: 1,
  name: 'Tầng 1',
  description: null,
  status: 1,
});

async function makeRoom(number, x) {
  const room = await api(t, 'POST', '/room', {
    floorId: floor.id,
    roomNumber: number,
    name: `Phòng ${number}`,
    area: 22.5,
    capacity: 2,
    status: 2,
    description: null,
    roomType: 'Phòng tiêu chuẩn',
    locationNote: 'Gần cầu thang, view nội khu',
    direction: 4,
  });
  await api(t, 'PUT', `/room/${room.id}/layout`, {
    x,
    y: 0.2,
    width: 5,
    height: 4.5,
    shape: 1,
    rotationDegrees: 0,
    points: null,
  });
  await api(t, 'PUT', `/room/${room.id}/rent`, { monthlyRent: 3500000 });
  return room;
}

const withContracts = await makeRoom('101', 0.2);
const withoutContracts = await makeRoom('102', 5.4);
ROOM_ID = withContracts.id;

const SEEDED = [
  {
    contractNumber: 'HD-2026-001',
    startDate: '2026-01-01',
    endDate: '2026-12-31',
    monthlyRent: 3500000,
    depositAmount: 7000000,
    status: 2,
  },
  {
    contractNumber: 'HD-2027-002',
    startDate: '2027-01-01',
    endDate: null,
    monthlyRent: 3700000,
    depositAmount: 7400000,
    status: 1,
  },
];
if (!BUILDING_DB) throw new Error('LANE_BUILDING_DB is not set');
for (const spec of SEEDED) seedContract(spec);

// The room-scoped read the tab uses, called directly. If this is red, no
// screenshot below can be trusted.
const listed = await api(t, 'GET', `/room/${withContracts.id}/contracts`);
if (!Array.isArray(listed) || listed.length !== SEEDED.length) {
  throw new Error(
    `GET /room/{id}/contracts returned ${listed?.length}, expected ${SEEDED.length}`,
  );
}
for (const spec of SEEDED) {
  const row = listed.find((c) => c.contractNumber === spec.contractNumber);
  if (!row) throw new Error(`contract ${spec.contractNumber} was not read back`);
  if (row.monthlyRent !== spec.monthlyRent) {
    throw new Error(
      `contract ${spec.contractNumber} rent is ${row.monthlyRent}, expected ${spec.monthlyRent}`,
    );
  }
  console.log(
    `  ${spec.contractNumber}: ${row.monthlyRent} đ | ${row.startDate} – ${row.endDate ?? '(chưa định)'} | status ${row.status}`,
  );
}
console.log(`room ${withContracts.roomNumber} lists ${listed.length} contracts`);

const empty = await api(t, 'GET', `/room/${withoutContracts.id}/contracts`);
if (!Array.isArray(empty) || empty.length !== 0) {
  throw new Error(`the second room should list 0 contracts, got ${empty?.length}`);
}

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
  // A 404 here would mean a panel is asking for something that is not there;
  // name it instead of leaving a bare "Failed to load resource" in the log.
  page.on('response', (res) => {
    if (res.status() >= 400) console.log(`  [${res.status()}] ${res.url()}`);
  });

  await login(page);

  // (a) The tab with two real contracts.
  await page.goto(`${BASE}/rooms/${withContracts.id}`);
  await page.waitForTimeout(1200);
  await page.getByRole('tab', { name: /Hợp đồng/ }).click();
  await page.waitForTimeout(900);

  const body = await page.locator('body').innerText();
  const found = SEEDED.filter((s) => body.includes(s.contractNumber));
  console.log(
    `  ${viewport.name} contracts-tab: ${found.length}/${SEEDED.length} contract numbers on screen` +
      (body.includes('01/01/2026 – 31/12/2026') ? ' | dates render dd/mm/yyyy' : ' | DATES MISSING') +
      (body.includes('Đang hiệu lực') || body.includes('Nháp') ? ' | status labels present' : ' | STATUS MISSING'),
  );
  if (found.length !== SEEDED.length) throw new Error('contract rows are missing from the tab');
  if (/chưa có API công khai/.test(body)) throw new Error('the old 403 gate text is still rendered');

  // A table wider than the viewport must scroll inside its own panel; the page
  // itself must never gain a horizontal scrollbar.
  const overflow = await page.evaluate(() => {
    const doc = document.documentElement;
    const panel = document.querySelector('[role="tabpanel"]');
    const table = panel?.querySelector('table');
    const scroller = table?.parentElement;
    return {
      pageScrollsSideways: doc.scrollWidth > doc.clientWidth + 1,
      pageWidth: doc.scrollWidth,
      viewport: doc.clientWidth,
      tableWidth: table ? Math.round(table.getBoundingClientRect().width) : 0,
      scrollerWidth: scroller ? Math.round(scroller.getBoundingClientRect().width) : 0,
      scrollerScrolls: scroller ? scroller.scrollWidth > scroller.clientWidth + 1 : false,
    };
  });
  console.log(
    `  ${viewport.name} layout: page ${overflow.pageWidth}/${overflow.viewport}` +
      `${overflow.pageScrollsSideways ? ' PAGE SCROLLS SIDEWAYS' : ''}` +
      ` | table ${overflow.tableWidth} in ${overflow.scrollerWidth}` +
      `${overflow.scrollerScrolls ? ' (scrolls inside its panel)' : ''}`,
  );
  if (overflow.pageScrollsSideways) {
    throw new Error(`the page scrolls sideways at ${viewport.name}`);
  }

  await page.screenshot({
    path: `${OUT}/contracts-list-${viewport.name}.png`,
    fullPage: true,
  });
  console.log(`captured contracts-list-${viewport.name}.png`);

  // (b) The empty state on the room that has none.
  await page.goto(`${BASE}/rooms/${withoutContracts.id}`);
  await page.waitForTimeout(1000);
  await page.getByRole('tab', { name: /Hợp đồng/ }).click();
  await page.waitForTimeout(700);
  const emptyBody = await page.locator('body').innerText();
  if (!emptyBody.includes('Phòng chưa có hợp đồng nào')) {
    throw new Error('the empty-state sentence is missing');
  }
  await page.screenshot({
    path: `${OUT}/contracts-empty-${viewport.name}.png`,
    fullPage: true,
  });
  console.log(`captured contracts-empty-${viewport.name}.png`);

  await ctx.close();
}

await browser.close();
console.log(`\nOPEN: ${BASE}/rooms/${withContracts.id}`);
