import { chromium } from 'file:///C:/Users/Huynq/AppData/Local/npm-cache/_npx/e41f203b7505f1fb/node_modules/playwright/index.mjs';

const browser = await chromium.launch({
  executablePath: 'C:/Program Files/Google/Chrome/Application/chrome.exe',
  args: ['--ignore-certificate-errors'],
});
const context = await browser.newContext({ viewport: { width: 1448, height: 1086 } });
const page = await context.newPage();
await page.goto('http://localhost:5274/__design/invoices?state=data');
await page.waitForTimeout(600);
const initial = await page.locator('body').innerText();
if (!initial.includes('Bản thiết kế UI · Chưa tích hợp API · Dữ liệu minh họa')) throw new Error('preview banner missing');
if (!initial.includes('Danh sách hóa đơn')) throw new Error('invoice listing missing');
await page.getByRole('searchbox', { name: 'Tìm hóa đơn minh họa' }).fill('B301');
if (!((await page.locator('body').innerText()).includes('MẪU-B301-04'))) throw new Error('local search did not filter');
await page.getByRole('button', { name: 'Xem chi tiết' }).first().click();
if (!((await page.locator('body').innerText()).includes('Fixture UI cô lập'))) throw new Error('detail state missing');
await page.screenshot({ path: 'D:/Dev/NgocTrangBuilding/Project/NgocTrangHouseManagementSystem/etc/captures/p61-invoice-preview-1448x1086.png', fullPage: true });
console.log('PREVIEW SMOKE PASS');
await context.close();
await browser.close();
