const { test, expect, open, login, USER, PASSWORD } = require('../stack');

// Password managers read the page's HTML. These tests act like Bitwarden's
// browser extension: they look for the form without touching the page first,
// set the values from a script, and fire the events that typing would.
const autofill = (page, username, password) =>
  page.evaluate(
    ([username, password]) => {
      const pass = document.querySelector('input[type=password]');
      const user = pass.form.querySelector('input[autocomplete=username]');
      const set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
      for (const [input, value] of [[user, username], [pass, password]]) {
        input.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true }));
        set.call(input, value);
        for (const type of ['keyup', 'input', 'change']) input.dispatchEvent(new Event(type, { bubbles: true }));
      }
    },
    [username, password],
  );

test('password managers find a real login form without any interaction', async ({ page }) => {
  await page.goto('/');
  await expect(page.locator('input[type=password]')).toBeVisible();
  const form = await page.evaluate(() => {
    const pass = document.querySelectorAll('input[type=password]'); // not reachable inside a shadow root
    const f = pass[0].form;
    const user = f.elements.username;
    return {
      forms: document.querySelectorAll('form#login').length,
      passwords: pass.length,
      user: [user.type, user.autocomplete, user.id, user.labels[0].textContent],
      pass: [pass[0].name, pass[0].autocomplete, pass[0].id, pass[0].labels[0].textContent],
      submit: f.querySelector('button[type=submit]').textContent,
      focus: document.activeElement?.id,
    };
  });
  expect(form).toEqual({
    forms: 1,
    passwords: 1,
    user: ['text', 'username', 'username', 'Username'],
    pass: ['password', 'current-password', 'password', 'Password'],
    submit: 'Log in',
    focus: expect.not.stringMatching(/username|password/),
  });
});

test('a filled-in login works, also when the manager submits the form', async ({ page }) => {
  await page.goto('/');
  await page.locator('#password').waitFor();
  await autofill(page, USER, PASSWORD);
  await page.evaluate(() => document.querySelector('#login').requestSubmit());
  await expect(page).toHaveURL(/\/welcome$/);
  await expect(page.locator('#login')).toHaveCount(0); // tells managers that the login worked
});

test('a wrong password says so, keeps the form, and filling again works', async ({ page }) => {
  await open(page);
  await autofill(page, USER, 'not my password');
  await page.locator('#login button').click();
  await expect(page.getByText('That username and password do not match').first()).toBeVisible();
  await expect(page.locator('#username')).toHaveValue(USER);
  await autofill(page, USER, PASSWORD);
  await page.locator('#password').press('Enter');
  await expect(page).toHaveURL(/\/welcome$/);
});

test('the login screen shows the version', async ({ page }) => {
  await open(page);
  await expect(page.getByText(/^Version \S+/)).toBeVisible();
});

test('logging in returns to the page that was asked for, and logging out ends the session', async ({ page }) => {
  await open(page, '/settings');
  await expect(page).toHaveURL(/\/login$/);
  await login(page);
  await expect(page).toHaveURL(/\/welcome$/); // nothing is connected yet
  await page.getByRole('button', { name: 'Log out' }).click();
  await expect(page).toHaveURL(/\/login$/);
  expect((await page.request.get('/api/v1/status')).status()).toBe(401);
});
