'use strict';

// node compare.js < spec: works out expressions of test/expressions.txt with the code that the compiler wrote for the
// browser, and compares them with what the server showed. Prints the differences as JSON.
//   { "prelude": js, "helpers": js, "runtime": ".../lyn.js", "cases": [{ "src", "html", "js" }] }

const fs = require('node:fs');
const { installBrowser, settle } = require('./fake-browser.js');

(async () => {
  const spec = JSON.parse(fs.readFileSync(0, 'utf8'));
  const page = { status: 200, headers: {}, body: '<!doctype html><html><body></body></html>' };
  installBrowser({ '/': page }, '/', 'http://127.0.0.1:8080').start(spec.runtime);
  await settle(20);
  (0, eval)(spec.prelude);
  let php;
  window.__lyn.extend('probe', (x) => { php = x.php; });
  const helpers = Function(spec.helpers + ';return { fmt, fmtMoney, fmtPhp, initials };')();

  const esc = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&#039;');
  const show = (v) => {
    if (v && typeof v === 'object' && 'txt' in v) return esc(php.strval(v.txt));
    if (v === null || v === undefined || typeof v === 'boolean') return '';
    if (Array.isArray(v)) return v.map(show).join('');
    if (typeof v === 'object' && 'tag' in v && 'ctx' in v) {
      if (v.tag === null) return esc(v.text);
      return '<' + v.tag + '>' + v.children.map(show).join('') + '</' + v.tag + '>';
    }
    return esc(php.strval(v));
  };
  const browser = (c) => {
    let comp = null;
    const runtime = window.__lyn;
    window.__lyn = { ...runtime, register: (name, s) => { comp = s; } };
    try { (0, eval)(c.js); } finally { window.__lyn = runtime; }
    const st = php.parseJson(c.html.match(/data-pe-state="[^"]*">(.*?)<\/script>/s)[1]);
    if (comp.blocks) return show(Object.values(comp.blocks)[0](st.state, st.props)).replace(/^<p>|<\/p>$/g, '');
    if (comp.texts) return show({ txt: Object.values(comp.texts)[0](st.state, st.props) });
    // No state in it: the compiler sends no code for such a value, so the expression itself is compared
    const { fmt, fmtMoney, fmtPhp, initials } = helpers;
    return show({ txt: Function('fmt', 'fmtMoney', 'fmtPhp', 'initials', 'return (' + c.src + ')')(fmt, fmtMoney, fmtPhp, initials) });
  };

  const different = [];
  for (const c of spec.cases) {
    const part = c.html.match(/^<div[^>]*>(.*)<\/div><script|^<p[^>]*>(.*)<\/p><script/s);
    const server = (part[1] ?? part[2]).replace(/<!--.*?-->/g, '').replace(/^<p>|<\/p>$/g, '');
    let client;
    try { client = browser(c); } catch (e) { client = 'throws ' + e.message; }
    // (the server and the runtime write an apostrophe in two ways)
    if (client.replaceAll('&#039;', '&#39;') !== server) different.push({ src: c.src, server, browser: client });
  }
  process.stdout.write(JSON.stringify({ compared: spec.cases.length, different }), () => process.exit(0));
})().catch((e) => {
  process.stderr.write(String(e.stack || e));
  process.exit(1);
});
