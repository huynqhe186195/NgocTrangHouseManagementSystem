// P58 capture — the admin Contracts list and contract detail, end to end.
//
// Neither screen had a Figma mockup, so the acceptance evidence is: the server
// really returns the rows this script seeded, the screen prints them, and the
// four viewports render without a sideways scrollbar or a broken card.
//
// The admin password arrives through LANE_ADMIN_PASSWORD, never written down.

import { chromium } from 'file:///C:/Users/Huynq/AppData/Local/npm-cache/_npx/e41f203b7505f1fb/node_modules/playwright/index.mjs';
import { mkdirSync } from 'node:fs';
import { execFileSync } from 'node:child_process';

const BASE = process.env.LANE_BASE ?? 'http://localhost:5273';
const API = `${BASE}/api/building-management`;
const OUT =
  'D:/Dev/NgocTrangBuilding/Project/NgocTrangHouseManagementSystem/etc/captures/p58';
const PASS = process.env.LANE_ADMIN_PASSWORD;
const USER = 'admin';
const DB_CONTAINER = process.env.LANE_DB_CONTAINER ?? 'bm-p21-pg-15432';
const BUILDING_DB = process.env.LANE_BUILDING_DB;

mkdirSync(OUT, { recursive: true });
if (!PASS) {
  console.error('LANE_ADMIN_PASSWORD is not set');
  process.exit(1);
}
if (!BUILDING_DB) {
  console.error('LANE_BUILDING_DB is not set');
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

// No HTTP route creates a contract on this lane (the staging route requires
// the plural `_buildings_` database name the lane does not use), so the rows go
// straight into the throwaway database the lane created and will drop.
function psql(sql) {
  const out = execFileSync(
    'docker',
    ['exec', '-i', DB_CONTAINER, 'psql', '-U', 'postgres', '-d', BUILDING_DB,
      '-v', 'ON_ERROR_STOP=1', '-t', '-A'],
    { input: sql, encoding: 'utf8' },
  );
  // `-t -A` still prints the command tag for an INSERT, so a RETURNING read
  // comes back as "<uuid>\nINSERT 0 1". Take the value, not the tag.
  return out.split(/\r?\n/).map((line) => line.trim()).filter(Boolean)[0] ?? '';
}

// ---- 1. One building (the bootstrap route issues the admin's grant) ------
const t = await token();
const building = await api(t, 'POST', '/building', {
  name: 'Ngọc Trang Building',
  address: '12 Nguyễn Trãi, Quận 5',
  description: 'Tòa nhà dùng cho ảnh chụp P58.',
});

const floor = await api(t, 'POST', '/floor', {
  buildingId: building.id,
  floorNumber: 1,
  name: 'Tầng 1',
  description: null,
  status: 1,
});

async function makeRoom(number, status) {
  const room = await api(t, 'POST', '/room', {
    floorId: floor.id,
    roomNumber: number,
    name: `Phòng ${number}`,
    area: 22.5,
    capacity: 2,
    status,
    description: null,
    roomType: 'Phòng tiêu chuẩn',
    locationNote: 'Gần cầu thang, view nội khu',
    direction: 4,
  });
  await api(t, 'PUT', `/room/${room.id}/rent`, { monthlyRent: 3500000 });
  return room;
}

const room101 = await makeRoom('101', 2);
const room102 = await makeRoom('102', 2);
const room103 = await makeRoom('103', 1);
const room104 = await makeRoom('104', 3);

const TENANTS = [
  { id: '6f1c2b5e-1111-4a01-9a01-000000000001', name: 'Nguyễn Văn An', phone: '0901234501', idn: '079201001001' },
  { id: '6f1c2b5e-1111-4a01-9a01-000000000002', name: 'Trần Thị Bình', phone: '0901234502', idn: '079201001002' },
  { id: '6f1c2b5e-1111-4a01-9a01-000000000003', name: 'Lê Hoàng Cường', phone: '0901234503', idn: '079201001003' },
  { id: '6f1c2b5e-1111-4a01-9a01-000000000004', name: 'Phạm Thu Dung', phone: '0901234504', idn: '079201001004' },
];

for (const tenant of TENANTS) {
  psql(
    `INSERT INTO "BuildingManagementTenants" (
       "Id", "FullName", "PhoneNumber", "Email", "DateOfBirth", "Gender",
       "IdentityType", "IdentityNumber", "PermanentAddress",
       "EmergencyContactName", "EmergencyContactPhone", "Notes",
       "ExtraProperties", "ConcurrencyStamp", "CreationTime", "IsDeleted")
     VALUES (
       '${tenant.id}'::uuid, '${tenant.name}', '${tenant.phone}', NULL, NULL, NULL,
       1, '${tenant.idn}', NULL, NULL, NULL, NULL,
       '{}', gen_random_uuid()::text, now()::timestamp, false);`,
  );
}

// status: 1 Draft, 2 Active, 3 Ended, 4 Cancelled, 5 Signed
const CONTRACTS = [
  {
    number: 'HD-2026-001', room: room101, start: '2026-01-01', end: '2026-12-31',
    rent: 3500000, deposit: 7000000, status: 2, tenant: TENANTS[0], member: TENANTS[1],
    notes: null,
  },
  {
    number: 'HD-2026-002', room: room102, start: '2026-03-01', end: '2027-02-28',
    rent: 4200000, deposit: 8400000, status: 5, tenant: TENANTS[2], member: null,
    notes: null,
  },
  {
    number: 'HD-2025-014', room: room103, start: '2025-01-01', end: '2025-12-31',
    rent: 3100000, deposit: 6200000, status: 3, tenant: TENANTS[3], member: null,
    actualEnd: '2025-11-30', endReason: 2,
    notes: 'Khách chuyển công tác về tỉnh, đã bàn giao lại phòng và tất toán tiền cọc.',
  },
  {
    number: 'HD-2026-003', room: room104, start: '2026-02-01', end: '2026-08-31',
    rent: 3900000, deposit: 7800000, status: 4, tenant: TENANTS[1], member: null,
    actualEnd: '2026-04-15', endReason: 2,
    notes: null,
  },
  {
    number: 'HD-2026-004', room: room101, start: '2027-01-01', end: null,
    rent: 3700000, deposit: 7400000, status: 1, tenant: TENANTS[0], member: null,
    notes: 'Bản nháp gia hạn, chờ hai bên ký.',
  },
];

const contractIds = {};
for (const spec of CONTRACTS) {
  contractIds[spec.number] = psql(
    `INSERT INTO "BuildingManagementContracts" (
       "Id", "ContractNumber", "RoomId", "StartDate", "EndDate",
       "ActualEndedAt", "EndReason", "MonthlyRent", "DepositAmount",
       "Status", "Notes", "ExtraProperties", "ConcurrencyStamp",
       "CreationTime", "IsDeleted")
     VALUES (
       gen_random_uuid()::uuid, '${spec.number}', '${spec.room.id}',
       DATE '${spec.start}', ${spec.end ? `DATE '${spec.end}'` : 'NULL'},
       ${spec.actualEnd ? `DATE '${spec.actualEnd}'` : 'NULL'},
       ${spec.endReason ?? 'NULL'},
       ${spec.rent}, ${spec.deposit}, ${spec.status},
       ${spec.notes ? `'${spec.notes.replace(/'/g, "''")}'` : 'NULL'}, '{}',
       gen_random_uuid()::text, now()::timestamp, false)
     RETURNING "Id"::text;`,
  );
}
for (const spec of CONTRACTS) {
  psql(
    `INSERT INTO "BuildingManagementContractTenants"
       ("Id", "ContractId", "TenantId", "Role", "CreationTime", "IsDeleted")
     VALUES (gen_random_uuid()::uuid, '${contractIds[spec.number]}',
       '${spec.tenant.id}', 1, now()::timestamp, false);`,
  );
  if (spec.member) {
    psql(
      `INSERT INTO "BuildingManagementContractTenants"
         ("Id", "ContractId", "TenantId", "Role", "CreationTime", "IsDeleted")
       VALUES (gen_random_uuid()::uuid, '${contractIds[spec.number]}',
         '${spec.member.id}', 2, now()::timestamp, false);`,
    );
  }
}

// ---- 2. The read itself must answer before any pixel is trusted ---------
const listed = await api(t, 'GET', '/contracts');
if (!Array.isArray(listed)) throw new Error('GET /contracts did not return an array');
if (listed.length !== CONTRACTS.length) {
  throw new Error(
    `GET /contracts returned ${listed.length}, expected ${CONTRACTS.length}`,
  );
}
for (const spec of CONTRACTS) {
  const row = listed.find((c) => c.contractNumber === spec.number);
  if (!row) throw new Error(`contract ${spec.number} was not read back`);
  if (row.monthlyRent !== spec.rent) {
    throw new Error(`${spec.number} rent ${row.monthlyRent}, expected ${spec.rent}`);
  }
  if (row.roomNumber !== spec.room.roomNumber) {
    throw new Error(`${spec.number} room ${row.roomNumber}, expected ${spec.room.roomNumber}`);
  }
  if (row.buildingName !== building.name) {
    throw new Error(`${spec.number} building ${row.buildingName}, expected ${building.name}`);
  }
  const primary = row.tenants.find((x) => x.role === 1);
  if (!primary || primary.fullName !== spec.tenant.name) {
    throw new Error(`${spec.number} primary tenant is ${primary?.fullName}, expected ${spec.tenant.name}`);
  }
  console.log(
    `  ${spec.number}: phòng ${row.roomNumber} | ${row.tenants.map((x) => x.fullName).join(', ')}` +
      ` | ${row.monthlyRent} đ | status ${row.status}`,
  );
}
console.log(`GET /contracts lists ${listed.length} contracts across one building`);

const detail = await api(t, 'GET', `/contracts/${contractIds['HD-2025-014']}`);
if (detail.actualEndedAt === null || detail.endReason !== 2) {
  throw new Error(`HD-2025-014 detail lacks its end date/reason: ${JSON.stringify(detail)}`);
}
console.log(
  `detail HD-2025-014: ended ${detail.actualEndedAt} | reason ${detail.endReason} | deposit ${detail.depositAmount}`,
);

// ---- 3. Screenshots -----------------------------------------------------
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
  page.on('response', (res) => {
    if (res.status() >= 400) console.log(`  [${res.status()}] ${res.url()}`);
  });

  await login(page);

  // (a) The list.
  await page.goto(`${BASE}/contracts`);
  await page.waitForTimeout(1200);

  const listBody = await page.locator('body').innerText();
  const found = CONTRACTS.filter((s) => listBody.includes(s.number));
  if (found.length !== CONTRACTS.length) {
    throw new Error(
      `list is missing contract numbers: ${CONTRACTS.filter((s) => !listBody.includes(s.number)).map((s) => s.number).join(', ')}`,
    );
  }
  const checks = {
    money: listBody.includes('3.500.000 đ'),
    dates: listBody.includes('01/01/2026 – 31/12/2026'),
    statuses: ['Đang hiệu lực', 'Đã ký', 'Đã kết thúc', 'Đã huỷ', 'Nháp'].every((label) =>
      listBody.includes(label),
    ),
    tenant: listBody.includes('Nguyễn Văn An') && listBody.includes('Trần Thị Bình'),
    building: listBody.includes('Ngọc Trang Building'),
    kpi: /Tổng số hợp đồng/.test(listBody),
    notUnavailable: !listBody.includes('chưa được xây dựng trên hệ thống'),
  };
  const failed = Object.entries(checks).filter(([, ok]) => !ok).map(([key]) => key);
  console.log(`  ${viewport.name} list: ${CONTRACTS.length} numbers on screen | ${JSON.stringify(checks)}`);
  if (failed.length) throw new Error(`list checks failed at ${viewport.name}: ${failed.join(', ')}`);

  const listOverflow = await page.evaluate(() => {
    const doc = document.documentElement;
    const scroller = document.querySelector('table')?.parentElement ?? null;
    return {
      pageScrollsSideways: doc.scrollWidth > doc.clientWidth + 1,
      pageWidth: doc.scrollWidth,
      viewport: doc.clientWidth,
      tableWidth: scroller ? Math.round(scroller.getBoundingClientRect().width) : 0,
      tableScrolls: scroller ? scroller.scrollWidth > scroller.clientWidth + 1 : false,
    };
  });
  console.log(
    `  ${viewport.name} list layout: page ${listOverflow.pageWidth}/${listOverflow.viewport}` +
      `${listOverflow.pageScrollsSideways ? ' PAGE SCROLLS SIDEWAYS' : ''}` +
      ` | table panel ${listOverflow.tableWidth}` +
      `${listOverflow.tableScrolls ? ' (scrolls inside its panel)' : ''}`,
  );
  if (listOverflow.pageScrollsSideways) {
    throw new Error(`the contract list page scrolls sideways at ${viewport.name}`);
  }

  // A table that overflows ITS OWN panel is just as unreadable as a page that
  // scrolls: at 1024 the status column sat past the right edge and only a sliver
  // of the badge showed. The page-level check above cannot see that, so the last
  // column is measured against the panel here.
  if (listOverflow.tableWidth > 0) {
    const lastColumn = await page.evaluate(() => {
      const scroller = document.querySelector('table')?.parentElement ?? null;
      const cells = document.querySelectorAll('table thead th');
      const last = cells[cells.length - 1];
      if (!scroller || !last) return null;
      const panel = scroller.getBoundingClientRect();
      const box = last.getBoundingClientRect();
      return {
        header: (last.textContent ?? '').trim(),
        clippedBy: Math.round(box.right - panel.right),
        width: Math.round(box.width),
      };
    });
    console.log(
      `  ${viewport.name} last column "${lastColumn.header}" ${lastColumn.width} px,` +
        ` overflow ${lastColumn.clippedBy}`,
    );
    if (lastColumn.clippedBy > 1) {
      throw new Error(
        `at ${viewport.name} the "${lastColumn.header}" column is clipped ` +
          `by ${lastColumn.clippedBy} px — the table needs a sideways scroll`,
      );
    }
  }

  const mobileCards = await page.locator('ul.xl\\:hidden > li').count();
  const tableRows = await page.locator('table tbody tr').count();
  const layouts = await page.evaluate(() => {
    const visible = (el) => !!el && el.getBoundingClientRect().width > 0;
    return {
      cards: visible(document.querySelector('ul.xl\\:hidden')),
      table: visible(document.querySelector('table')),
    };
  });
  console.log(
    `  ${viewport.name} list: ${tableRows} table rows + ${mobileCards} mobile cards in the DOM` +
      ` | visible: ${layouts.cards ? 'cards' : ''}${layouts.cards && layouts.table ? '+' : ''}${layouts.table ? 'table' : ''}`,
  );
  if (tableRows !== CONTRACTS.length || mobileCards !== CONTRACTS.length) {
    throw new Error(
      `${viewport.name}: expected ${CONTRACTS.length} rows in both layouts, got ${tableRows}/${mobileCards}`,
    );
  }
  // Exactly one layout must be on screen: two would double-print every
  // contract, none would leave the page blank.
  if (layouts.cards === layouts.table) {
    throw new Error(
      `${viewport.name}: expected one visible layout, got cards=${layouts.cards} table=${layouts.table}`,
    );
  }
  // The table is `xl`-only because seven columns do not fit a 1024 panel; the
  // cards carry every fact below that.
  const expectTable = viewport.width >= 1280;
  if (layouts.table !== expectTable) {
    throw new Error(
      `${viewport.name}: expected the ${expectTable ? 'table' : 'card'} layout, saw ` +
        `${layouts.table ? 'table' : 'cards'}`,
    );
  }

  await page.screenshot({ path: `${OUT}/contracts-list-${viewport.name}.png`, fullPage: true });
  console.log(`captured contracts-list-${viewport.name}.png`);

  // (b) Status filter really narrows the list.
  await page.getByRole('button', { name: 'Đã kết thúc', exact: true }).click();
  await page.waitForTimeout(500);
  const filteredBody = await page.locator('body').innerText();
  if (!filteredBody.includes('HD-2025-014') || filteredBody.includes('HD-2026-001')) {
    throw new Error(`${viewport.name}: the "Đã kết thúc" filter did not narrow the list`);
  }
  console.log(`  ${viewport.name} filter "Đã kết thúc" -> only HD-2025-014`);
  await page.getByRole('button', { name: 'Tất cả', exact: true }).click();
  await page.waitForTimeout(400);

  // (c) Detail of the ended contract, which has every optional field filled.
  await page.goto(`${BASE}/contracts/${contractIds['HD-2025-014']}`);
  await page.waitForTimeout(1100);
  const detailBody = await page.locator('body').innerText();
  const detailChecks = {
    number: detailBody.includes('HD-2025-014'),
    building: detailBody.includes('Ngọc Trang Building'),
    room: detailBody.includes('Phòng 103'),
    endDate: detailBody.includes('30/11/2025'),
    endReason: detailBody.includes('Chấm dứt trước hạn'),
    deposit: detailBody.includes('6.200.000 đ'),
    tenant: detailBody.includes('Phạm Thu Dung'),
    role: detailBody.includes('Khách thuê chính'),
    notes: detailBody.includes('Khách chuyển công tác về tỉnh'),
    locked:
      detailBody.includes('chưa được mở trên máy chủ') &&
      detailBody.includes('Kích hoạt') &&
      detailBody.includes('Kết thúc hợp đồng'),
  };
  const detailFailed = Object.entries(detailChecks)
    .filter(([, ok]) => !ok)
    .map(([key]) => key);
  console.log(`  ${viewport.name} detail: ${JSON.stringify(detailChecks)}`);
  if (detailFailed.length) {
    throw new Error(`detail checks failed at ${viewport.name}: ${detailFailed.join(', ')}`);
  }

  const detailOverflow = await page.evaluate(() => {
    const doc = document.documentElement;
    return {
      pageScrollsSideways: doc.scrollWidth > doc.clientWidth + 1,
      pageWidth: doc.scrollWidth,
      viewport: doc.clientWidth,
    };
  });
  console.log(
    `  ${viewport.name} detail layout: page ${detailOverflow.pageWidth}/${detailOverflow.viewport}` +
      `${detailOverflow.pageScrollsSideways ? ' PAGE SCROLLS SIDEWAYS' : ''}`,
  );
  if (detailOverflow.pageScrollsSideways) {
    throw new Error(`the contract detail page scrolls sideways at ${viewport.name}`);
  }

  const lockedCount = await page.locator('button[disabled]').count();
  console.log(`  ${viewport.name} detail: ${lockedCount} disabled write buttons`);
  if (lockedCount !== 3) {
    throw new Error(`${viewport.name}: expected 3 locked write buttons, found ${lockedCount}`);
  }

  await page.screenshot({ path: `${OUT}/contracts-detail-${viewport.name}.png`, fullPage: true });
  console.log(`captured contracts-detail-${viewport.name}.png`);

  // (d) The active contract, whose panel must NOT claim it has ended.
  await page.goto(`${BASE}/contracts/${contractIds['HD-2026-001']}`);
  await page.waitForTimeout(900);
  const activeBody = await page.locator('body').innerText();
  if (activeBody.includes('Ngày kết thúc thực tế')) {
    throw new Error(`${viewport.name}: an active contract printed an actual end date`);
  }
  if (!activeBody.includes('Nguyễn Văn An') || !activeBody.includes('Trần Thị Bình')) {
    throw new Error(`${viewport.name}: the active contract is missing its two tenants`);
  }
  if (!activeBody.includes('Thành viên')) {
    throw new Error(`${viewport.name}: the member tenant role label is missing`);
  }
  await page.screenshot({ path: `${OUT}/contracts-detail-active-${viewport.name}.png`, fullPage: true });
  console.log(`captured contracts-detail-active-${viewport.name}.png`);

  await ctx.close();
}

await browser.close();
console.log(`\nOPEN: ${BASE}/contracts`);
