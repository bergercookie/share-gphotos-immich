// Starts the real server, with imitations of Immich and Google next to it.
const { test: base, expect } = require('@playwright/test');
const { spawn, execFileSync } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');

const root = path.join(__dirname, '..');
const bin = (name) => path.join(root, 'backend', 'bin', name);
const USER = 'nikos';
const PASSWORD = 'correct horse battery';
const HASH = execFileSync(bin('twofold'), ['hash-password'], { input: PASSWORD }).toString().trim();

async function up(url) {
  for (let i = 0; i < 100; i++) {
    try {
      if ((await fetch(url)).status < 500) return;
    } catch {}
    await new Promise((r) => setTimeout(r, 50));
  }
  throw new Error(`${url} did not start`);
}

const stop = (p) =>
  new Promise((r) => {
    if (p.exitCode !== null) return r();
    p.once('exit', r);
    p.kill();
  });

const test = base.extend({
  stack: [
    async ({}, use, info) => {
      const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'twofold-'));
      let log = '';
      const start = (name, args, env) => {
        const p = spawn(bin(name), args, { env: { ...env } });
        p.stdout.on('data', (d) => (log += d));
        p.stderr.on('data', (d) => (log += d));
        return p;
      };
      const clouds = start('fakecloud', []);
      const server = start('twofold', ['serve'], {
        TWOFOLD_LISTEN: '127.0.0.1:8080',
        TWOFOLD_PUBLIC_URL: 'http://localhost:8080',
        TWOFOLD_USERNAME: USER,
        TWOFOLD_PASSWORD_HASH: HASH,
        TWOFOLD_DATA_DIR: dir,
        TWOFOLD_WEB_DIR: path.join(root, 'app', 'build', 'web'),
        TWOFOLD_DEV_GOOGLE_BASE: 'http://127.0.0.1:2284',
      });
      await Promise.all([up('http://127.0.0.1:2283/api/server/version'), up('http://127.0.0.1:8080/api/v1/health')]);
      await use({ dir });
      await Promise.all([stop(server), stop(clouds)]);
      fs.rmSync(dir, { recursive: true, force: true });
      if (info.status !== info.expectedStatus) console.log(log);
    },
    { auto: true },
  ],
  // Fails a test when the page breaks our security policy, loads anything
  // from elsewhere, or throws.
  page: async ({ page }, use) => {
    const problems = [];
    page.on('console', (m) => /Content Security Policy|Refused to/.test(m.text()) && problems.push(m.text()));
    page.on('pageerror', (e) => problems.push(String(e)));
    page.on('request', (r) => {
      const u = new URL(r.url());
      if (/^https?:$/.test(u.protocol) && !['localhost', '127.0.0.1'].includes(u.hostname)) problems.push(`external request: ${u}`);
    });
    await use(page);
    expect(problems).toEqual([]);
  },
});

/** Opens the app and turns on its accessibility tree, which the tests use. */
async function open(page, url = '/') {
  await page.goto(url);
  await page.locator('flt-semantics-placeholder').waitFor({ state: 'attached' });
  await page.locator('flt-semantics-placeholder').evaluate((e) => e.click());
}

async function login(page) {
  await page.locator('#username').fill(USER);
  await page.locator('#password').fill(PASSWORD);
  await page.getByRole('button', { name: 'Log in' }).click();
}

/** Prepares the server through its API, for tests about later screens. */
async function prepare(page, { google = false, pairs = [] } = {}) {
  const api = async (method, url, data) => {
    const r = await page.request.fetch(`/api/v1${url}`, { method, data });
    if (!r.ok()) throw new Error(`${method} ${url}: ${r.status()} ${await r.text()}`);
    return r.headers()['content-type']?.includes('json') ? r.json() : null;
  };
  await api('POST', '/auth/login', { username: USER, password: PASSWORD, client: 'web' });
  await api('PUT', '/immich', { url: 'http://127.0.0.1:2283', api_key: 'fake-immich-key' });
  if (google) {
    await api('PUT', '/google/client', { client_id: 'fake.apps.googleusercontent.com', client_secret: 'fake-google-secret' });
    await fetch((await api('POST', '/google/authorize')).url);
  }
  const albums = Object.fromEntries((await api('GET', '/immich/albums')).map((a) => [a.name, a.id]));
  for (const p of pairs) {
    await api('POST', '/links', { immich: { id: albums[p.immich] }, google: p.google, backfill: p.backfill ?? false });
  }
  return { api, albums };
}

module.exports = { test, expect, open, login, prepare, USER, PASSWORD };
