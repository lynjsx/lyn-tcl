'use strict';

// node drive.js < spec: opens pages of a running app in the fake browser and clicks through them. The server's answers
// are real ones: pages, and the functions that handlers call. Prints what each page shows after each step.
// A step is a selector to press, "=Text" for the button that says so, [selector, value] to type, or "@live" to ask for
// news of live values now. With "signIn" a function is called first, and its session is used for the pages. "source"
// is the text of a page that was opened earlier, perhaps before the server restarted.
//   { "origin": "http://127.0.0.1:1234", "runtime": ".../lyn.js", "pages": [{ "uri": "/a", "steps": ["#inc", ["#name", "Bo"]], "headers": {...} }] }

const fs = require('node:fs');
const { installBrowser, settle, serialize } = require('./fake-browser.js');

const spec = JSON.parse(fs.readFileSync(0, 'utf8'));
const realFetch = global.fetch;

async function drive(page) {
  const res = page.source
    ? { status: 200, headers: new Map(), text: async () => page.source }
    : await realFetch(spec.origin + page.uri, { headers: page.headers || {} });
  const body = await res.text();
  const b = installBrowser({ [page.uri]: { status: res.status, headers: Object.fromEntries(res.headers), body } }, page.uri, spec.origin);
  let calls = 0;
  const asked = [];
  global.fetch = async (url, init) => {
    calls++;
    asked.push(new URL(url, spec.origin).pathname);
    try {
      const r = await realFetch(String(new URL(url, spec.origin)), { ...init, headers: { ...init.headers, ...page.headers, Origin: spec.origin } });
      const text = await r.text();
      return { ok: r.ok, status: r.status, url: r.url, headers: r.headers, text: async () => text, json: async () => JSON.parse(text) };
    } finally {
      calls--;
    }
  };
  b.start(spec.runtime);
  const rest = async () => {
    do await settle(5); while (calls > 0);
    await settle(5);
  };
  await rest();
  const see = () => {
    const text = (id) => { const el = b.$('[id="' + id + '"]'); return el ? el.textContent : null; };
    return { label: text('label'), title: b.document.title || '', html: serialize(b.document.documentElement || b.document.body) };
  };
  const seen = [see()];
  for (const step of page.steps || []) {
    const [sel, value] = Array.isArray(step) ? step : [step];
    if (sel === '@live') {
      await global.__lyn.live.refresh();
      await settle(200); // calls for new values wait up to 150 ms
      await rest();
      seen.push(see());
      continue;
    }
    const el = sel[0] === '='
      ? b.$$('button').concat(b.$$('a')).find((e) => e.textContent.trim() === sel.slice(1))
      : b.$(sel[0] === '#' ? '[id="' + sel.slice(1) + '"]' : sel);
    if (!el) throw new Error(page.uri + ': nothing matches ' + sel);
    if (el && value !== undefined) {
      el.value = value;
      el.dispatchEvent({ type: 'input', bubbles: true, target: el });
    } else if (el) {
      const ev = { type: 'click', bubbles: true, target: el };
      el.dispatchEvent(ev);
      // A button submits its form, unless it says otherwise
      const form = el.tagName.toLowerCase() === 'button' && (el.getAttribute('type') || 'submit') === 'submit' && el.closest('form');
      if (form && !ev.defaultPrevented) form.dispatchEvent({ type: 'submit', bubbles: true, target: form });
    }
    await rest();
    seen.push(see());
  }
  return { uri: page.uri, status: res.status, source: body, seen, asked, errors: b.errors.map((e) => String((e && e.error) || e)) };
}

(async () => {
  const out = [];
  if (spec.signIn) {
    const r = await realFetch(spec.origin + '/_lyn/rpc', {
      method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Lyn-Rpc': '1', Origin: spec.origin }, body: JSON.stringify(spec.signIn),
    });
    if (!r.ok) throw new Error('signIn: ' + r.status + ' ' + (await r.text()));
    const Cookie = r.headers.getSetCookie().map((c) => c.split(';')[0]).join('; ');
    for (const page of spec.pages) page.headers = { ...page.headers, Cookie };
  }
  for (const page of spec.pages) out.push(await drive(page));
  process.stdout.write(JSON.stringify(out), () => process.exit(0));
})().catch((e) => {
  // (what stopped a fetch is only in its cause)
  process.stderr.write(String(e.stack || e) + (e.cause ? ` (${e.cause.code || e.cause})` : ''));
  process.exit(1);
});
