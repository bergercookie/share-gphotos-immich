// Takes pictures of the main screens for judging the design by eye.
const { test, expect, open, prepare } = require('../stack');
const path = require('path');

const pairs = [
  { immich: 'Crete, September', google: { create: 'Crete 2025' }, backfill: true },
  { immich: 'Family', google: { existing: 'Family 🎂', url: 'https://photos.app.goo.gl/example' }, backfill: true },
  { immich: 'Climbing', google: { create: 'Climbing' }, backfill: true },
];
const sizes = { phone: { width: 390, height: 844 }, desktop: { width: 1360, height: 860 } };

for (const scheme of ['light', 'dark']) {
  for (const [size, viewport] of Object.entries(sizes)) {
    test(`${size} ${scheme}`, async ({ browser, stack }) => {
      const context = await browser.newContext({ viewport, colorScheme: scheme, deviceScaleFactor: process.env.SCALE ? +process.env.SCALE : 1, baseURL: 'http://localhost:8080' });
      const page = await context.newPage();
      const shot = async (name) => {
        await page.waitForTimeout(700);
        await page.screenshot({ path: path.join(__dirname, '..', 'screenshots', `${name}-${size}-${scheme}.png`) });
      };
      await open(page);
      await page.locator('#password').waitFor();
      await shot('login');
      const { api } = await prepare(page);
      await open(page, '/welcome');
      await page.getByText('Pair two albums').first().waitFor();
      await shot('welcome');
      await prepare(page, { google: true, pairs });
      const jpeg = await (await page.request.get('/api/v1/links/1/cover')).body();
      const send = (name, links, data) => page.request.post(`/api/v1/uploads?name=${name}&links=${links}`, { data });
      await send('PXL_20251224_183015.jpg', '1,2', Buffer.concat([jpeg, Buffer.from([1])]));
      await send('trailer.webm', '3', Buffer.from('not really a film'));
      await expect.poll(async () => (await api('GET', '/status')).queue.pending, { timeout: 20_000 }).toBe(0);
      for (const [name, url] of [['pairs', '/pairs'], ['pair', '/pairs/2'], ['new-pair', '/pairs/new'], ['activity', '/activity'], ['settings', '/settings'], ['hand-over', '/pairs/2/hand-over']]) {
        await open(page, url);
        await page.waitForTimeout(600);
        await shot(name);
      }
      await open(page, '/share');
      await shot('share-empty');
      const chooser = page.waitForEvent('filechooser');
      await page.getByRole('button', { name: 'Choose photos' }).click();
      const files = [];
      for (const id of [3, 6, 11, 16]) files.push({ name: `IMG_${id}.jpg`, mimeType: 'image/jpeg', buffer: await (await page.request.get(`/api/v1/items/${id}/thumbnail`)).body() });
      await (await chooser).setFiles([...files, { name: 'waves.mp4', mimeType: 'video/mp4', buffer: Buffer.from('x') }]);
      await shot('share');
      await context.close();
    });
  }
}
