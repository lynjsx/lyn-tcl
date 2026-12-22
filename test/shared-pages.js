// Opens Lyn Studio and the Admin Console of a running app in a small DOM and uses them as a person would: every tab, and what
// their buttons send. The answers are the app's own.
//
//   node test/shared-pages.js http://127.0.0.1:8080     # one JSON line for each case: {name, ok, message}
'use strict';
const http = require('node:http');
const assert = require('node:assert/strict');
const { open } = require('./shared-dom.js');  // lyn-php's tests/js/dom.js

const base = process.argv[2];
let cookie = '';

// A request as a browser at this address makes it: {status, type, body}
async function send(url, { method = 'GET', headers = {}, body } = {}) {
  const all = { Host: new URL(base).host, 'Sec-Fetch-Site': 'same-origin', ...headers };
  let bytes = null;
  if (body !== undefined && body !== null) {
    const r = new Response(body);
    bytes = Buffer.from(await r.arrayBuffer());
    if (body instanceof FormData) all['Content-Type'] = r.headers.get('content-type');
    all['Content-Length'] = bytes.length;
  }
  if (method !== 'GET') all.Origin = base;
  if (cookie) all.Cookie = cookie;
  return await new Promise((done, failed) => {
    const req = http.request(base + url, { method, headers: all, agent: false }, res => {
      const parts = [];
      res.on('data', p => parts.push(p));
      res.on('end', () => {
        for (const c of res.headers['set-cookie'] || []) cookie = c.split(';')[0];
        done({ status: res.statusCode, type: res.headers['content-type'], body: Buffer.concat(parts).toString('utf8') });
      });
    });
    req.on('error', failed);
    if (bytes) req.write(bytes);
    req.end();
  });
}

async function visit(url, options = {}) {
  const res = await send(url);
  assert.equal(res.status, 200, `${url}: ${res.body.slice(0, 200)}`);
  const page = open(res.body, { ...options, fetch: (to, call) => send(to, call) });
  page.seen = [];
  await settle(page);
  return page;
}
// Real answers take longer than one turn of the loop
async function settle(page) {
  for (let quiet = 0; quiet < 4; quiet++) { const n = page.calls.length; await page.idle(); await new Promise(done => setTimeout(done, 5)); if (page.calls.length !== n) quiet = 0; }
}
const go = async (page, tab, sub = null) => { page.run(`switchTab(${JSON.stringify(tab)}, ${JSON.stringify(sub)})`); await settle(page); };
const press = async (page, target) => { await page.click(target); await settle(page); };

const STUDIO_VIEWS = [
  ['overview', 'summary'], ['overview', 'env'], ['overview', 'cache'],
  ['routes', 'pages'], ['routes', 'endpoints'], ['routes', 'rpc'], ['routes', 'services'], ['routes', 'playground'],
  ['graph', null],
  ['auth', 'impersonation'], ['auth', 'matrix'], ['auth', 'global'], ['auth', 'builtin'],
  ['db', 'tables'], ['db', 'table:users'], ['db', 'sql'], ['db', 'migrations'], ['db', 'queue'],
  ['ui', 'catalog'], ['ui', 'crud'], ['ui', 'export'], ['ui', 'install'],
  ['profiler', 'all'], ['diagnostics', null],
];

const cases = {
  async everyStudioView() {
    const page = await visit('/_lyn/studio');
    const says = {
      'overview/env': 'APP_NAME', 'routes/endpoints': '/api/admin/users', 'routes/rpc': 'delete_task', 'auth/impersonation': 'ann@x.io', 'auth/matrix': '/api/admin/users',
      'db/tables': 'users', 'db/table:users': 'Bob', 'db/migrations': '001_users', 'ui/catalog': 'DataTable', 'ui/export': 'TaskHeader',
    };
    for (const [tab, sub] of STUDIO_VIEWS) {
      await go(page, tab, sub);
      const text = page.text('#studio-main');
      assert.ok(text.length > 20 && !page.find('#studio-main [role="alert"]'), `${tab}/${sub} shows an error: ${text.slice(0, 300)}`);
      const word = says[`${tab}/${sub}`];
      if (word) assert.ok(text.includes(word), `${tab}/${sub} shows ${word}: ${text.slice(0, 400)}`);
    }
    await go(page, 'graph');
    assert.ok(page.all('.lg-item').length >= 3, 'components in the graph');
    for (const item of page.all('.lg-item')) { item.click(); assert.match(page.text('.lg-info'), /\.lynt:\d+/); item.click(); }
    assert.deepEqual(page.calls.filter(c => c.url.includes('undefined')), []);
  },

  async studioChangesThings() {
    const page = await visit('/_lyn/studio');
    await go(page, 'ui', 'catalog');
    await press(page, page.all('#studio-main button').find(b => /add|install/i.test(b.textContent) && page.visible(b)));
    assert.match(page.text('#studio-main'), /ui\/components\/|Added|Installed/i);
    await go(page, 'db', 'sql');
    const box = page.find('#studio-main textarea');
    await page.type(box, "SELECT name, role FROM users WHERE id = 2");
    await press(page, page.all('#studio-main button').find(b => /run|execute/i.test(b.textContent)));
    assert.ok(page.text('#studio-main').includes('Bob'), 'the result of a query');
  },

  async everyAdminView() {
    const login = await visit('/_lyn/admin/login');
    await press(login, login.all('.dev-list button')[0]);
    assert.equal(login.window.location.href, '/_lyn/admin');
    const page = await visit('/_lyn/admin');
    const schema = JSON.parse((await send('/_lyn/admin/api/schema', { headers: { 'X-Lyn-Admin': '1' } })).body);
    const docs = JSON.parse((await send('/_lyn/admin/api/docs', { headers: { 'X-Lyn-Admin': '1' } })).body);
    const views = [['overview', null], ...schema.groups.map(g => [g.slug, null]), ['rbac', 'roles'], ['rbac', 'groups'], ['rbac', 'permissions'], ['rbac', 'inspect'], ...docs.sections.map(s => ['docs', s.id])];
    for (const [tab, sub] of views) {
      await go(page, tab, sub);
      const text = page.text('#admin-main');
      assert.ok(text.length > 40 && !page.find('#admin-main [role="alert"]'), `${tab}/${sub}: ${text.slice(0, 300)}`);
      assert.ok(!/\{\{[a-z][\w:-]*\}\}/i.test(text), `${tab}/${sub} has a token that nothing filled in`);
    }
    await go(page, 'users');
    assert.ok(page.text('#admin-main').includes('bob@x.io'), 'the table loads by itself');
    await go(page, 'dashboard');
    assert.ok(/open ?orders/i.test(page.text('#admin-main')), page.text('#admin-main').slice(0, 300));
  },

  async adminChangesThings() {
    const page = await visit('/_lyn/admin');
    await go(page, 'users');
    const form = page.all('#admin-main form').find(f => f.querySelector('[name="email"]'));
    await page.type(form.querySelector('[name="name"]'), 'Eve');
    await page.type(form.querySelector('[name="email"]'), 'not an address');
    await press(page, form.querySelector('button[type="submit"]'));
    assert.match(page.text('#admin-main'), /must be a valid email/, 'the error is at its field');
    const again = page.all('#admin-main form').find(f => f.querySelector('[name="email"]'));
    await page.type(again.querySelector('[name="name"]'), 'Eve "é" </script>');
    await page.type(again.querySelector('[name="email"]'), 'eve@x.io');
    await press(page, again.querySelector('button[type="submit"]'));
    assert.ok(page.text('#admin-main').includes('Eve "é" </script>'), 'the table of the tab loads again');
  },
};

(async () => {
  let failed = false;
  for (const [name, run] of Object.entries(cases)) {
    let message = '';
    try { await run(); } catch (e) { failed = true; message = (e && e.message) || String(e); if (process.env.TRACE) message += '\n' + e.stack; }
    process.stdout.write(JSON.stringify({ name, ok: message === '', message }) + '\n');
  }
  process.exit(failed ? 1 : 0);
})();
