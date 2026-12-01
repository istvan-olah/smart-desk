'use strict';
// Quick end-to-end check of the mock server. Start the server first, then: node smoke_test.js
const BASE = process.env.BASE || 'http://localhost:8080';
const H = { 'X-Desk': '1', 'Content-Type': 'application/x-www-form-urlencoded' };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const get = async (p) => (await fetch(BASE + p)).json();
const post = async (p, body = '', headers = H) => { const r = await fetch(BASE + p, { method: 'POST', headers, body }); return [r.status, await r.text()]; };
let fails = 0;
const check = (name, cond, extra = '') => { console.log(`${cond ? 'PASS' : 'FAIL'} ${name} ${extra}`); if (!cond) fails++; };

(async () => {
  await post('/debug/faults', 'latencyMs=0&dropRate=0&offline=false&bridgeOff=false&boxDisconnected=false&heightUnknown=false&noTime=false&limitsUnknown=false&timeWarp=1', {});
  await post('/debug/action', 'action=reboot', {}); // clears a leftover overheat
  let s = await get('/api/state');
  check('state has height', typeof s.height === 'number', JSON.stringify(s));
  check('state has limits', s.minHeight === 70 && s.maxHeight === 115, `${s.minHeight}-${s.maxHeight}`);

  check('403 without header', (await post('/api/cancel', '', {}))[0] === 403);
  check('405 on GET /api/goto', (await fetch(BASE + '/api/goto')).status === 405);
  check('400 bad height', (await post('/api/goto', 'height=200'))[0] === 400);
  check('404 unknown', (await fetch(BASE + '/api/nope')).status === 404);

  const target = s.height < 90 ? 95.3 : 80.5;
  check('goto ok', (await post('/api/goto', `height=${String(target).replace('.', ',')}`))[0] === 200);
  s = await get('/api/state');
  check('goto moving status', s.goto === `moving to ${target.toFixed(1)}`, s.goto);
  for (let i = 0; i < 30 && s.goto.startsWith('moving'); i++) { await sleep(1000); s = await get('/api/state'); }
  check('goto reached', s.goto === `reached ${target.toFixed(1)}` && s.height === target, `${s.goto} h=${s.height}`);

  let [code, txt] = await post('/api/goto', 'height=120');
  check('goto above top limit 409', code === 409 && txt.includes("desk's top limit is 115.0"), txt);
  [code, txt] = await post('/api/goto', 'height=65');
  check('goto below bottom limit 409', code === 409 && txt.includes("desk's bottom limit is 70.0"), txt);
  check('400 still first', (await post('/api/goto', 'height=140'))[0] === 400);

  // unknown limits: drive into the end stop and learn it (time warp to keep it short)
  await post('/debug/faults', 'limitsUnknown=true&timeWarp=10', {});
  s = await get('/api/state');
  check('limits unknown', s.minHeight === null && s.maxHeight === null);
  check('goto 120 accepted when unknown', (await post('/api/goto', 'height=120'))[0] === 200);
  for (let i = 0; i < 30 && (s.goto.startsWith('moving') || s.goto === '' || !s.goto.includes('limit')); i++) { await sleep(500); s = await get('/api/state'); }
  check('stopped at top limit', s.goto === 'stopped at top limit 115.0' && s.maxHeight === 115 && s.minHeight === null, `${s.goto} max=${s.maxHeight}`);
  await post('/debug/faults', 'limitsUnknown=false&timeWarp=1', {});

  // POST /api/limits
  check('limits 403 without header', (await post('/api/limits', 'reset=1', {}))[0] === 403);
  check('limits nothing', (await post('/api/limits', ''))[0] === 400);
  [code, txt] = await post('/api/limits', 'max=200');
  check('limits max range', code === 400 && txt.includes('max must be 50-130 or -'), txt);
  [code, txt] = await post('/api/limits', 'min=110&max=90');
  check('limits min below max', code === 400 && txt.includes('min must be below max'), txt);
  [code, txt] = await post('/api/limits', 'reset=1');
  check('limits reset', code === 200 && JSON.parse(txt).minHeight === null && JSON.parse(txt).maxHeight === null, txt);
  [code, txt] = await post('/api/limits', 'min=70&max=114.6');
  check('limits set + rounded', code === 200 && JSON.parse(txt).minHeight === 70 && JSON.parse(txt).maxHeight === 115, txt);
  [code, txt] = await post('/api/limits', 'max=-');
  check('limits forget one', code === 200 && JSON.parse(txt).minHeight === 70 && JSON.parse(txt).maxHeight === null, txt);
  await post('/api/limits', 'max=115');

  const [st] = await post('/api/schedule', 'enabled=1&entries=' + encodeURIComponent('1,10:00,31,p2;0,10:45,31,p1'));
  check('schedule set', st === 200);
  const sc = await get('/api/schedule');
  check('schedule roundtrip', sc.entries.length === 2 && sc.entries[1].en === 0, JSON.stringify(sc));
  check('schedule bad entry', (await post('/api/schedule', 'entries=' + encodeURIComponent('1,25:00,31,p2')))[0] === 400);
  check('schedule nothing', (await post('/api/schedule', ''))[0] === 400);

  await post('/debug/faults', 'bridgeOff=true', {});
  check('bridge off 409', (await post('/api/press', 'key=p1'))[0] === 409);
  await post('/debug/faults', 'bridgeOff=false', {});

  await post('/debug/action', 'action=overheat', {});
  s = await get('/api/state');
  check('hot state', s.error === 'Hot', s.display);
  check('hot goto 409', (await post('/api/goto', 'height=100'))[0] === 409);
  await post('/debug/action', 'action=reboot', {});
  s = await get('/api/state');
  check('reboot clears', s.error === '' && s.uptime < 2 && s.goto === '', JSON.stringify(s));

  console.log(fails ? `${fails} FAILED` : 'ALL PASSED');
  process.exit(fails ? 1 : 0);
})();
