// Local stand-ins for the services an app talks to: an HTTP echo, S3 (checks SigV4 on its own),
// an OAuth provider (checks PKCE), SMTP (STARTTLS, AUTH) and Redis. Used by the tests.
//   node test/stand-ins.js <dir for cert.pem and key.pem>   prints {"http":port,"smtp":port,"redis":port}
// Ends when its stdin closes.
const http = require('node:http'), net = require('node:net'), tls = require('node:tls');
const crypto = require('node:crypto'), fs = require('node:fs'), path = require('node:path');

const dir = process.argv[2];
const pem = n => fs.readFileSync(path.join(dir, n));
const sha = b => crypto.createHash('sha256').update(b).digest('hex');
const hmac = (k, d) => crypto.createHmac('sha256', k).update(d).digest();
const enc = s => encodeURIComponent(s).replace(/[!'()*]/g, c => '%' + c.charCodeAt(0).toString(16).toUpperCase());
const mails = [], objects = new Map(), seen = [], codes = new Map(), profiles = new Map();
const S3 = { key: 'AKIDTEST', secret: 'stand-in-secret', region: 'eu-west-1' };

function s3Allowed(req, url, body) {
  const q = url.searchParams, auth = req.headers.authorization || '';
  let signed, sig, amz, payload, scope;
  if (q.has('X-Amz-Signature')) {
    sig = q.get('X-Amz-Signature'); signed = q.get('X-Amz-SignedHeaders'); amz = q.get('X-Amz-Date');
    scope = q.get('X-Amz-Credential'); payload = 'UNSIGNED-PAYLOAD'; q.delete('X-Amz-Signature');
  } else {
    const m = /^AWS4-HMAC-SHA256 Credential=([^,]+), ?SignedHeaders=([^,]+), ?Signature=([0-9a-f]{64})$/.exec(auth);
    if (!m) return 'no signature';
    [, scope, signed, sig] = m; amz = req.headers['x-amz-date']; payload = req.headers['x-amz-content-sha256'];
    if (payload !== sha(body)) return 'body hash differs';
  }
  const [key, day, region] = scope.split('/');
  if (key !== S3.key || region !== S3.region) return 'unknown key or region';
  const canonical = [req.method, url.pathname.split('/').map(s => enc(decodeURIComponent(s))).join('/'),
    [...q.entries()].map(([k, v]) => enc(k) + '=' + enc(v)).sort().join('&'),
    signed.split(';').map(h => h + ':' + String(req.headers[h]).trim() + '\n').join(''), signed, payload].join('\n');
  const toSign = ['AWS4-HMAC-SHA256', amz, `${day}/${region}/s3/aws4_request`, sha(canonical)].join('\n');
  const k = hmac(hmac(hmac(hmac('AWS4' + S3.secret, day), region), 's3'), 'aws4_request');
  return hmac(k, toSign).toString('hex') === sig ? '' : 'signature differs for\n' + canonical;
}

const web = http.createServer((req, res) => {
  const parts = [];
  req.on('data', d => parts.push(d));
  req.on('end', () => {
    const body = Buffer.concat(parts), url = new URL(req.url, 'http://x');
    const json = (o, status = 200, h = {}) => { res.writeHead(status, { 'Content-Type': 'application/json', ...h }); res.end(JSON.stringify(o)); };
    const p = url.pathname;
    if (p === '/echo') { seen.push(1); return json({ method: req.method, url: req.url, headers: req.headers, body: body.toString('utf8'), hex: body.toString('hex') }); }
    if (p === '/seen') return json({ count: seen.length });
    if (p === '/latin') { res.writeHead(200, { 'Content-Type': 'text/plain; charset=iso-8859-1' }); return res.end(Buffer.from('caf\u00e9', 'latin1')); }
    if (p === '/redirect') return json({}, 302, { Location: '/echo' });
    if (p === '/slow') return setTimeout(() => json({}), 1500);
    if (p === '/mails') return json(mails);
    if (p.startsWith('/s3/')) {
      const why = s3Allowed(req, url, body);
      if (why) { res.writeHead(403); return res.end('<Error>' + why + '</Error>'); }
      if (req.method === 'PUT') { objects.set(p, { body, type: req.headers['content-type'] }); res.writeHead(200); return res.end(); }
      if (req.method === 'DELETE') { objects.delete(p); res.writeHead(204); return res.end(); }
      const o = objects.get(p);
      if (!o) { res.writeHead(404); return res.end('<Error><Code>NoSuchKey</Code></Error>'); }
      res.writeHead(200, { 'Content-Type': o.type || 'application/octet-stream', 'Content-Length': o.body.length });
      return res.end(req.method === 'HEAD' ? undefined : o.body);
    }
    if (p === '/oauth/agree') { // the visitor says yes: remembers the challenge, hands out a code
      const code = crypto.randomBytes(8).toString('hex');
      codes.set(code, Object.fromEntries(url.searchParams));
      return json({ code });
    }
    if (p === '/oauth/token') {
      const f = new URLSearchParams(body.toString()), grant = codes.get(f.get('code'));
      codes.delete(f.get('code'));
      if (!grant || f.get('grant_type') !== 'authorization_code' || f.get('client_id') !== grant.client_id || f.get('client_secret') !== 'client-secret' ||
          f.get('redirect_uri') !== grant.redirect_uri ||
          crypto.createHash('sha256').update(f.get('code_verifier') || '').digest('base64url') !== grant.code_challenge) return json({ error: 'invalid_grant' }, 400);
      const token = crypto.randomBytes(8).toString('hex');
      profiles.set(token, JSON.parse(grant.profile));
      return json({ access_token: token, token_type: 'Bearer' });
    }
    if (p === '/oauth/me' || p === '/oauth/me/emails') {
      const who = profiles.get((req.headers.authorization || '').replace(/^Bearer /, ''));
      if (!who) return json({ error: 'invalid_token' }, 401);
      return json(p.endsWith('emails') ? (who.emails || []) : who);
    }
    json({ error: 'not here' }, 404);
  });
});

const smtp = net.createServer(sock => {
  let mail = { rcpt: [] }, mode = '', buf = '', secure = false, want = '';
  const talk = s => {
    const say = t => s.write(t + '\r\n');
    s.on('error', () => {});
    s.on('data', d => {
      buf += d.toString('latin1');
      for (;;) {
        if (mode === 'data') {
          const end = buf.indexOf('\r\n.\r\n');
          if (end < 0) return;
          mail.data = Buffer.from(buf.slice(0, end + 2).replace(/(^|\r\n)\.\./g, '$1.'), 'latin1').toString('utf8');
          buf = buf.slice(end + 5); mode = ''; mails.push({ ...mail, secure }); mail = { rcpt: [], user: mail.user }; say('250 kept'); continue;
        }
        const nl = buf.indexOf('\r\n');
        if (nl < 0) return;
        const line = buf.slice(0, nl); buf = buf.slice(nl + 2);
        if (want === 'plain') { want = ''; login(line); continue; }
        if (/^EHLO/i.test(line)) say('250-stand-in\r\n' + (secure ? '' : '250-STARTTLS\r\n') + '250-AUTH PLAIN\r\n250 8BITMIME');
        else if (/^STARTTLS/i.test(line)) {
          say('220 go'); s.removeAllListeners('data'); secure = true; buf = '';
          return talk(new tls.TLSSocket(s, { isServer: true, key: pem('key.pem'), cert: pem('cert.pem') }));
        }
        else if (/^AUTH PLAIN$/i.test(line)) { want = 'plain'; say('334 '); }
        else if (/^AUTH PLAIN /i.test(line)) login(line.slice(11));
        else if (/^MAIL FROM:/i.test(line)) { mail.from = line.slice(10); say('250 ok'); }
        else if (/^RCPT TO:/i.test(line)) { if (/refused@/.test(line)) say('550 no such user'); else { mail.rcpt.push(line.slice(8)); say('250 ok'); } }
        else if (/^DATA/i.test(line)) { mode = 'data'; say('354 go on'); }
        else if (/^QUIT/i.test(line)) { say('221 bye'); s.end(); return; }
        else say('250 ok');
      }
      function login(b64) {
        const [, user, pass] = Buffer.from(b64, 'base64').toString().split('\0');
        if (pass === 'mail "pass" \\word') { mail.user = user; say('235 ok'); } else say('535 wrong password');
      }
    });
  };
  sock.write('220 stand-in\r\n');
  talk(sock);
});

const store = new Map();
const redis = net.createServer(s => {
  let buf = Buffer.alloc(0), authed = false;
  s.on('error', () => {});
  s.on('data', d => {
    buf = Buffer.concat([buf, d]);
    for (;;) {
      const r = read(buf);
      if (!r) return;
      buf = buf.subarray(r.used);
      s.write(answer(r.args));
    }
  });
  const read = b => {
    let at = 0;
    const line = () => { const e = b.indexOf('\r\n', at); if (e < 0) return null; const t = b.toString('latin1', at, e); at = e + 2; return t; };
    const head = line(); if (head === null) return null;
    const args = [];
    for (let n = Number(head.slice(1)); n > 0; n--) {
      const h = line(); if (h === null) return null;
      const len = Number(h.slice(1)); if (b.length < at + len + 2) return null;
      args.push(b.subarray(at, at + len)); at += len + 2;
    }
    return { args, used: at };
  };
  const bulk = v => v === undefined ? Buffer.from('$-1\r\n') : Buffer.concat([Buffer.from(`$${v.length}\r\n`), v, Buffer.from('\r\n')]);
  const alive = k => { const e = store.get(k); if (e && e.until && e.until < Date.now()) { store.delete(k); return undefined; } return e; };
  const answer = a => {
    // (keys are bytes: latin1 keeps each)
    const [cmd, k, ...rest] = [a[0].toString().toUpperCase(), a[1] && a[1].toString('latin1'), ...a.slice(2)];
    if (cmd === 'AUTH') { const pass = a[a.length - 1].toString(); authed = pass === 'redis pass'; return authed ? '+OK\r\n' : '-WRONGPASS invalid password\r\n'; }
    if (!authed) return '-NOAUTH Authentication required.\r\n';
    switch (cmd) {
      case 'PING': return '+PONG\r\n';
      case 'SELECT': return '+OK\r\n';
      case 'SET': { const px = rest.length > 2 ? Number(rest[2]) * (/^EX$/i.test(rest[1]) ? 1000 : 1) : 0; store.set(k, { v: rest[0], until: px ? Date.now() + px : 0 }); return '+OK\r\n'; }
      case 'STRLEN': { const e = alive(k); return `:${e ? e.v.length : 0}\r\n`; }
      case 'TTL': { const e = alive(k); return `:${!e ? -2 : e.until ? Math.ceil((e.until - Date.now()) / 1000) : -1}\r\n`; }
      case 'SCAN': { // two pages, the pattern is a prefix and *
        const all = [...store.keys()].filter(x => alive(x) && x.startsWith(rest[1].toString('latin1').replace(/\*$/, '').replace(/\\(.)/g, '$1')));
        const half = Math.ceil(all.length / 2), page = k === '0' ? all.slice(0, half) : all.slice(half);
        return Buffer.concat([Buffer.from('*2\r\n'), bulk(Buffer.from(k === '0' && all.length > 1 ? '7' : '0')), Buffer.from(`*${page.length}\r\n`), ...page.map(x => bulk(Buffer.from(x, 'latin1')))]);
      }
      case 'GET': { const e = alive(k); return bulk(e && e.v); }
      case 'DEL': { let n = 0; for (const x of a.slice(1)) n += store.delete(x.toString('latin1')) ? 1 : 0; return `:${n}\r\n`; }
      case 'SADD': { const e = alive(k) || { v: new Set(), until: 0 }; rest.forEach(x => e.v.add(x.toString('latin1'))); store.set(k, e); return `:${rest.length}\r\n`; }
      case 'SMEMBERS': { const e = alive(k), l = e ? [...e.v] : []; return Buffer.concat([Buffer.from(`*${l.length}\r\n`), ...l.map(x => bulk(Buffer.from(x, 'latin1')))]); }
      case 'EXPIRE': { const e = alive(k); if (e) e.until = Date.now() + Number(rest[0]) * 1000; return `:${e ? 1 : 0}\r\n`; }
      default: return `-ERR unknown command '${cmd}'\r\n`;
    }
  };
});

const up = s => new Promise(r => s.listen(0, '127.0.0.1', () => r(s.address().port)));
Promise.all([up(web), up(smtp), up(redis)]).then(([h, m, r]) => console.log(JSON.stringify({ http: h, smtp: m, redis: r })));
process.stdin.resume();
process.stdin.on('end', () => process.exit(0));
