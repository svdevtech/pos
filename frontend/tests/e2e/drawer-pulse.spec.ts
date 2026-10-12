import { expect, test, type Page, type Route } from '@playwright/test';

/**
 * บ้านบุญเรืองเหนือ, 12 Oct 2026: the drawer button only opened the drawer on the second press,
 * and taking cash on a sale never opened it at all — a sale sends one kick, and the kicker box
 * swallows the first one after it has been idle. Printing the receipt makes it worse: window.print
 * blocks the page, so a kick that is still in flight never reaches the box.
 *
 * A stand-in box records every byte and signal it is given, and window.print blocks the page the
 * way the real one does.
 */

const STORE_ID = '11111111-1111-4111-8111-111111111111';
const USER_ID = '22222222-2222-4222-8222-222222222222';
const PRODUCT_ID = '33333333-3333-4333-8333-333333333333';
const SALE_ID = '55555555-5555-4555-8555-555555555555';
const BARCODE = '8850001234567';

const session = {
  access_token: 'test-access',
  refresh_token: 'test-refresh',
  expires_at: '2099-01-01T00:00:00Z',
  user: { id: USER_ID, store_id: STORE_ID, username: 'cashier1', display_name: 'Cashier One', role: 'cashier', locale: 'th', must_reset_password: false },
  store: { id: STORE_ID, code: 'S1', name: 'ร้านทดสอบ', default_locale: 'th' },
  selected_store: { id: STORE_ID, code: 'S1', name: 'ร้านทดสอบ', default_locale: 'th' },
};

const product = {
  id: PRODUCT_ID,
  sku: 'P001',
  name: 'น้ำดื่ม 600ml',
  sell_price: '25.00',
  stock_on_hand: '120',
  is_serial: false,
  is_active: true,
  is_archived: false,
  unit_name: 'ขวด',
  primary_barcode: BARCODE,
  barcodes: [],
  price_tiers: {},
  stock_level: 'ok',
  scanned_barcode: BARCODE,
  pack_qty: '1',
};

const json = (route: Route, body: unknown, status = 200) => route.fulfill({ status, contentType: 'application/json', body: JSON.stringify(body) });

/** A kicker box on a serial port, plus a printer whose print dialog blocks the page. */
async function fakeDrawerAndPrinter(page: Page) {
  await page.addInitScript(() => {
    const log: string[] = [];
    (window as unknown as { __drawer: string[] }).__drawer = log;
    const port = {
      open: async () => {
        log.push('open');
      },
      close: async () => {
        log.push('close');
      },
      setSignals: async (s: { dataTerminalReady?: boolean; requestToSend?: boolean }) => {
        log.push('signal:' + JSON.stringify(s));
      },
      getInfo: () => ({ usbVendorId: 6790, usbProductId: 29987 }),
      writable: {
        getWriter: () => ({
          write: async (bytes: Uint8Array) => {
            log.push('write:' + Array.from(bytes).join(','));
          },
          releaseLock: () => undefined,
        }),
      },
    };
    Object.defineProperty(navigator, 'serial', {
      configurable: true,
      value: { getPorts: async () => [port], requestPort: async () => port },
    });
    // the real print dialog holds the page still. The receipt prints from its own iframe, so this
    // only covers a direct window.print, but it keeps the page honest if that ever changes.
    window.print = () => {
      log.push('print:start');
      const until = Date.now() + 1200;
      while (Date.now() < until) {
        /* block the page, as printing does */
      }
      log.push('print:end');
    };
  });
}

async function mockApi(page: Page) {
  await page.route('**/api/v1/**', (route) => json(route, { error: { code: 'NOT_FOUND', message: 'not found' } }, 404));
  await page.route('**/api/v1/store/settings', (route) =>
    json(route, { require_shift: false, paper_width: 58, auto_print_receipt: true, drawer_kick: 'serial', drawer_serial_trigger: 'escpos', drawer_serial_baud: '9600' }),
  );
  await page.route('**/api/v1/store', (route) => json(route, { id: STORE_ID, code: 'S1', name: 'ร้านทดสอบ' }));
  await page.route('**/api/v1/shifts/current', (route) =>
    json(route, { shift: { id: '44444444-4444-4444-8444-444444444444', store_id: STORE_ID, cashier_id: USER_ID, cashier_name: 'Cashier One', terminal: 'POS1', opened_at: '2026-10-12T01:00:00Z', opening_float: '500.00', cash_sales: '0.00', cash_in: '0.00', cash_out: '0.00', status: 'open' } }),
  );
  await page.route('**/api/v1/held-bills', (route) => json(route, []));
  await page.route('**/api/v1/drawer', (route) => json(route, { ok: true }));
  await page.route('**/api/v1/products/by-barcode/*', (route) => json(route, product));
  await page.route('**/api/v1/sales/quote', (route) =>
    json(route, { gross: '25.00', line_discount: '0.00', bill_discount: '0.00', net: '25.00', lines: [{ product_id: PRODUCT_ID, sku: 'P001', description: product.name, qty: 1, unit_price: '25.00', discount: '0.00', line_total: '25.00', is_free: false }] }),
  );
  await page.route('**/api/v1/sales', (route) => {
    if (route.request().method() !== 'POST') return json(route, { items: [], total: 0, page: 1, page_size: 50 });
    const sale = {
      id: SALE_ID,
      doc_no: 'N6910-00042',
      status: 'completed',
      net: '25.00',
      change_amount: '75.00',
      sold_at: new Date().toISOString(),
      lines: [],
      payments: [{ id: 'p1', sale_id: SALE_ID, method: 'cash', amount: '25.00' }],
    };
    void page.route(`**/api/v1/sales/${SALE_ID}/receipt`, (r) => json(r, { sale, store: { name: 'ร้านทดสอบ' }, lines: [] }));
    void page.route(`**/api/v1/sales/${SALE_ID}`, (r) => json(r, sale));
    return json(route, sale, 201);
  });
}

/** How many times the box was told to fire (one ESC/POS kick writes to pin 2 then pin 5). */
const kicks = (log: string[]) => log.filter((l) => l.startsWith('write:27,112,0')).length;

test.beforeEach(async ({ page }) => {
  await page.addInitScript(
    ({ key, value }) => {
      window.localStorage.setItem(key, JSON.stringify(value));
      window.localStorage.setItem('pos.autoPrint', '1');
      window.localStorage.setItem('pos.terminal', 'POS1');
      window.localStorage.setItem('pos.drawerPort', JSON.stringify({ usbVendorId: 6790, usbProductId: 29987 }));
    },
    { key: 'pos.session', value: session },
  );
});

test('taking cash opens the drawer, even while the receipt is printing', async ({ page }) => {
  await fakeDrawerAndPrinter(page);
  await mockApi(page);
  await page.goto('/pos');
  const scan = page.getByTestId('scan-input');
  await scan.waitFor({ timeout: 30_000 });
  await scan.fill(BARCODE);
  await scan.press('Enter');
  await expect(page.getByTestId('cart-line')).toHaveCount(1);
  await page.keyboard.press('F9');
  await page.getByTestId('quick-100').click();
  await page.getByTestId('tender-confirm').click();

  // the receipt only goes up once the drawer is done, so a printer that holds the page cannot
  // swallow a kick that is still in flight
  await page.getByTestId('receipt-dialog').waitFor({ timeout: 25_000 });
  const log = await page.evaluate(() => (window as unknown as { __drawer: string[] }).__drawer);
  expect(kicks(log)).toBeGreaterThanOrEqual(2);
  expect(log[log.length - 1]).toBe('close');
});

test('one press of the drawer button is enough, even on a box that sleeps', async ({ page }) => {
  await fakeDrawerAndPrinter(page);
  await mockApi(page);
  await page.goto('/pos');
  await page.getByTestId('scan-input').waitFor({ timeout: 30_000 });
  await page.keyboard.press('F10');

  await expect.poll(async () => kicks(await page.evaluate(() => (window as unknown as { __drawer: string[] }).__drawer)), { timeout: 20_000 }).toBeGreaterThanOrEqual(2);
});
