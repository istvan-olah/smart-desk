'use strict';
// Simulated QMOBILI desk + ESP32 bridge, as specified in docs/README.md section 7
// (values measured on the real desk, firmware API addendum 2026-12-01).

const MIN_H = 70.0; // physical end stops
const MAX_H = 115.0;
const SPEED = 2.4; // cm/s
const ACCEL = SPEED / 0.4; // full speed after 0.4 s
const RUN_ON_MS = 440;
const MIN_MOVE = 0.2; // + up to 0.1 random
const DISPLAY_SLEEP_MS = 10000;
const MOVING_WINDOW_MS = 1000;
const HOT_WINDOW_MS = 20 * 60 * 1000;
const HOT_LIMIT_S = 120;
const HOT_COOLDOWN_MS = 20 * 60 * 1000;
const CORRECTION_MIN_MS = 2000; // exact-hit correction taps take 2-5 s
const CORRECTION_MAX_MS = 4500;
const END_STOP_MS = 600; // pushing against an end stop this long = limit reached
const STUCK_ABORT_MS = 3000;
const PRESETS = { p1: 70.0, p2: 110.0, p3: 90.0, p4: 100.0 };
const KEYS = ['m', 'p1', 'p2', 'p3', 'p4', 'up', 'down'];
const DAY_NAMES = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

class Conflict extends Error { constructor(m) { super(m); this.status = 409; } }
class BadRequest extends Error { constructor(m) { super(m); this.status = 400; } }

const HOT_MSG = "desk shows 'Hot' - overheat protection, wait about 20 min";

function fmt1(h) { return (Math.round(h * 10) / 10).toFixed(1); }
/** What the 7-segment display shows for a height. */
function displayText(h) { return h < 100 ? fmt1(h) : String(Math.trunc(h + 1e-6)); }
/** The numeric value a client sees (parsed display). */
function displayValue(h) { return h < 100 ? Math.round(h * 10) / 10 : Math.trunc(h + 1e-6); }
/** Rounding rule for go-to targets (README 5.2). */
function roundTarget(h) { return h < 100 ? Math.round(h * 10) / 10 : Math.round(h); }
function pad(n) { return String(n).padStart(2, '0'); }

class DeskSim {
  constructor() {
    this.faults = {
      latencyMs: 80,
      dropRate: 0, // percent
      offline: false,
      bridgeOff: false,
      boxDisconnected: false,
      heightUnknown: false,
      noTime: false,
      keypadOverride: false, // one-shot: ends the next/current go-to
      giveUp: false, // one-shot: next go-to gives up
      limitsUnknown: false, // minHeight/maxHeight = null until learned at an end stop
      timeWarp: 1,
    };
    this.limits = { min: MIN_H, max: MAX_H }; // kept in flash: survives reboot
    this.schedule = { enabled: true, entries: [
      { en: 1, t: '10:00', days: 31, key: 'p2' },
      { en: 1, t: '10:45', days: 31, key: 'p1' },
    ] };
    this.realStart = Date.now();
    this.simNow = 0; // ms of simulated time since process start
    this._boot();
    this.h = 70.0;
    this._timer = setInterval(() => this._tick(100), 100);
  }

  _boot() {
    this.bootAt = this.simNow;
    this.speed = 0; // signed cm/s
    this.hold = null; // {dir, until, moved, needsMin}
    this.runOnUntil = 0;
    this.drive = null; // {kind:'preset'|'goto', target, phase, phaseAt, stuckSince, lastH}
    this.lastActivity = -Infinity; // display dark after reboot
    this.lastChange = -Infinity;
    this.gotoStatus = '';
    this.error = '';
    this.motorLog = []; // [simTime, seconds]
    this.hotUntil = 0;
    this.lastFiredKey = null;
    this.bootMinuteKey = this._minuteKey(this._clock());
  }

  // ---------- clock ----------
  _clock() { return new Date(this.realStart + this.simNow); }
  _minuteKey(d) { return `${d.getFullYear()}-${d.getMonth()}-${d.getDate()} ${d.getHours()}:${d.getMinutes()}`; }
  get timeValid() { return !this.faults.noTime; }

  // ---------- derived ----------
  get displayOn() { return this.simNow - this.lastActivity < DISPLAY_SLEEP_MS; }
  get hot() { return this.simNow < this.hotUntil; }
  get moving() { return this.simNow - this.lastChange < MOVING_WINDOW_MS; }
  get knownHeight() { return this.faults.heightUnknown ? null : displayValue(this.h); }

  _wake() { this.lastActivity = this.simNow; }

  // ---------- simulation ----------
  _tick(realMs) {
    const steps = this.faults.timeWarp;
    for (let i = 0; i < steps; i++) this._step(realMs);
  }

  _step(ms) {
    this.simNow += ms;
    const dt = ms / 1000;

    if (this.error === 'Hot' && !this.hot) this.error = '';

    // keypad override fault: a person touches the keypad during a go-to
    if (this.faults.keypadOverride && this.drive && this.drive.kind === 'goto') {
      this.faults.keypadOverride = false;
      this._stopAll();
      this.gotoStatus = `stopped (keypad) at ${fmt1(displayValue(this.h))}`;
    }

    let wantDir = 0;
    if (this.hot) {
      this.hold = null; this.drive = null; this.runOnUntil = 0;
    } else if (this.hold) {
      if (this.simNow <= this.hold.until) wantDir = this.hold.dir;
      else {
        const hold = this.hold; this.hold = null;
        if (this.speed !== 0) this.runOnUntil = this.simNow + RUN_ON_MS;
        else if (hold.needsMin) this._nudge(hold.dir); // tiny tap still moves >= 0.2
      }
    } else if (this.drive) {
      wantDir = this._driveDir(dt);
    }

    // speed
    if (wantDir !== 0) {
      const target = wantDir * SPEED;
      if (Math.sign(this.speed) !== wantDir) this.speed = 0;
      this.speed = Math.abs(this.speed) < SPEED ? this.speed + wantDir * ACCEL * dt : target;
      if (Math.abs(this.speed) > SPEED) this.speed = target;
    } else if (this.speed !== 0 && this.simNow > this.runOnUntil) {
      this.speed = 0;
    }

    if (this.speed !== 0) {
      let step = this.speed * dt;
      // a drive stops exactly on its target
      if (this.drive && this.drive.phase === 'drive') {
        const rem = this.drive.target - this.h;
        if (Math.abs(step) >= Math.abs(rem) && Math.sign(rem) === Math.sign(step)) {
          step = rem;
          this._driveArrived();
        }
      }
      const before = this.h;
      this.h = Math.min(MAX_H, Math.max(MIN_H, this.h + step));
      if (this.h === MIN_H || this.h === MAX_H) {
        if (this.h === before) this.speed = 0;
        if (this.h === MAX_H && this.limits.max === null) this.limits.max = MAX_H;
        if (this.h === MIN_H && this.limits.min === null) this.limits.min = MIN_H;
      }
      if (this.h !== before) {
        this.lastChange = this.simNow; this._wake();
        if (this.hold) this.hold.needsMin = false;
      }
      this.motorLog.push([this.simNow, dt]);
    }

    // overheat accounting
    const cutoff = this.simNow - HOT_WINDOW_MS;
    while (this.motorLog.length && this.motorLog[0][0] < cutoff) this.motorLog.shift();
    if (!this.hot) {
      const secs = this.motorLog.reduce((a, [, s]) => a + s, 0);
      if (secs > HOT_LIMIT_S) this._goHot();
    }

    this._runSchedule();
  }

  _nudge(dir) {
    const before = this.h;
    const step = MIN_MOVE + Math.random() * 0.1;
    this.h = Math.min(MAX_H, Math.max(MIN_H, this.h + dir * step));
    if (this.h !== before) { this.lastChange = this.simNow; this._wake(); }
  }

  _driveDir() {
    const d = this.drive;
    if (d.phase === 'wake') {
      if (this.simNow - d.phaseAt >= 800) { d.phase = 'drive'; d.phaseAt = this.simNow; d.lastH = this.h; d.stuckSince = this.simNow; }
      return 0;
    }
    if (d.phase === 'drive') {
      const dir = Math.sign(d.target - this.h) || 0;
      // driving into an end stop (only possible while the limit is unknown)
      const atStop = (dir > 0 && this.h >= MAX_H) || (dir < 0 && this.h <= MIN_H);
      if (atStop) {
        d.atStopSince ??= this.simNow;
        if (this.simNow - d.atStopSince >= END_STOP_MS) {
          this.drive = null; this.speed = 0;
          if (dir > 0) this.limits.max = MAX_H; else this.limits.min = MIN_H;
          if (d.kind === 'goto') this.gotoStatus = `stopped at ${dir > 0 ? 'top' : 'bottom'} limit ${fmt1(displayValue(this.h))}`;
          return 0;
        }
        return dir;
      }
      if (this.h !== d.lastH) { d.lastH = this.h; d.stuckSince = this.simNow; }
      if (this.simNow - d.stuckSince >= STUCK_ABORT_MS) {
        this.drive = null; this.speed = 0;
        if (d.kind === 'goto') this.gotoStatus = `aborted: desk not moving at ${fmt1(displayValue(this.h))}`;
        return 0;
      }
      return dir;
    }
    if (d.phase === 'correct') {
      this._wake();
      if (this.simNow - d.phaseAt >= d.correctMs) {
        this.drive = null;
        if (d.giveUp) {
          this.h = roundTarget(d.target + (d.target >= 100 ? 1 : 0.1));
          this.gotoStatus = `gave up at ${fmt1(displayValue(this.h))}`;
        } else {
          this.h = d.target;
          this.gotoStatus = `reached ${fmt1(d.target)}`;
        }
        this.lastChange = this.simNow;
      }
      return 0;
    }
    return 0;
  }

  _driveArrived() {
    const d = this.drive;
    this.speed = 0;
    if (d.kind === 'goto') {
      d.phase = 'correct'; d.phaseAt = this.simNow;
      d.correctMs = CORRECTION_MIN_MS + Math.random() * (CORRECTION_MAX_MS - CORRECTION_MIN_MS);
    }
    else this.drive = null; // preset: the box stops exactly by itself
  }

  _stopAll() {
    if (this.hold) { this.hold = null; if (this.speed !== 0) this.runOnUntil = this.simNow + RUN_ON_MS; }
    if (this.drive) {
      const wasGoto = this.drive.kind === 'goto';
      this.drive = null;
      if (this.speed !== 0) this.runOnUntil = this.simNow + RUN_ON_MS;
      return wasGoto;
    }
    return false;
  }

  _goHot() {
    this.hotUntil = this.simNow + HOT_COOLDOWN_MS;
    this.error = 'Hot';
    this.hold = null; this.speed = 0; this.runOnUntil = 0;
    if (this.drive && this.drive.kind === 'goto') this.gotoStatus = "aborted: desk shows 'Hot'";
    this.drive = null;
    this._wake();
  }

  // ---------- schedule ----------
  _runSchedule() {
    if (!this.schedule.enabled || !this.timeValid) return;
    const now = this._clock();
    const key = this._minuteKey(now);
    if (key === this.lastFiredKey || key === this.bootMinuteKey) return;
    const hhmm = `${pad(now.getHours())}:${pad(now.getMinutes())}`;
    const bit = 1 << ((now.getDay() + 6) % 7);
    const e = this.schedule.entries.find((x) => x.en && x.t === hhmm && (x.days & bit));
    if (!e) return;
    this.lastFiredKey = key;
    try {
      const wasDark = !this.displayOn;
      this._pressInternal(e.key, 300);
      if (wasDark) {
        // the firmware repeats a preset press if the first one only woke the display
        setTimeout(() => { try { if (!this.drive) this._pressInternal(e.key, 300); } catch (_) { /* ignore */ } }, 800 / this.faults.timeWarp);
      }
      console.log(`[schedule] ${hhmm} fired ${e.key}`);
    } catch (err) { console.log(`[schedule] ${hhmm} ${e.key} refused: ${err.message}`); }
  }

  nextScheduled() {
    if (!this.schedule.enabled || !this.timeValid) return '';
    const now = this._clock();
    const nowMin = ((now.getDay() + 6) % 7) * 1440 + now.getHours() * 60 + now.getMinutes();
    let best = null;
    for (const e of this.schedule.entries) {
      if (!e.en || !e.days) continue;
      const [hh, mm] = e.t.split(':').map(Number);
      for (let d = 0; d < 7; d++) {
        if (!(e.days & (1 << d))) continue;
        let m = d * 1440 + hh * 60 + mm;
        let delta = m - nowMin;
        if (delta <= 0) delta += 7 * 1440;
        if (!best || delta < best.delta) best = { delta, d, e };
      }
    }
    return best ? `${DAY_NAMES[best.d]} ${best.e.t} -> ${best.e.key}` : '';
  }

  // ---------- API ----------
  state() {
    const lit = this.displayOn;
    const t = this._clock();
    let display = '';
    if (lit) display = this.hot ? 'Hot' : (this.faults.heightUnknown ? '' : displayText(this.h));
    return {
      height: this.knownHeight,
      display,
      displayOn: lit,
      moving: this.moving,
      keypadKey: 'none',
      error: this.error,
      goto: this.gotoStatus,
      minHeight: this.limits.min,
      maxHeight: this.limits.max,
      bridge: !this.faults.bridgeOff,
      relay: !this.faults.bridgeOff,
      boxOk: !this.faults.boxDisconnected,
      keypadOk: true,
      scheduleEnabled: !!this.schedule.enabled,
      time: this.timeValid
        ? `${t.getFullYear()}-${pad(t.getMonth() + 1)}-${pad(t.getDate())} ${pad(t.getHours())}:${pad(t.getMinutes())}:${pad(t.getSeconds())}`
        : 'no time yet',
      next: this.nextScheduled(),
      uptime: Math.floor((this.simNow - this.bootAt) / 1000),
      rssi: -41,
      heap: 220000 + Math.floor(Math.random() * 800),
    };
  }

  press(key, ms) {
    if (!KEYS.includes(key)) throw new BadRequest('key must be one of m,p1,p2,p3,p4,up,down');
    if (this.faults.bridgeOff) throw new Conflict('bridge mode is off');
    ms = Number.isFinite(ms) ? Math.min(3000, Math.max(50, Math.round(ms))) : 300;
    this._pressInternal(key, ms);
  }

  _pressInternal(key, ms) {
    if (this.hot) throw new Conflict(HOT_MSG);
    if (this._stopAll()) this.gotoStatus = `stopped at ${fmt1(displayValue(this.h))}`;
    if (this.faults.boxDisconnected) return; // nothing reaches the box
    const wasDark = !this.displayOn;
    this._wake();
    if (this.faults.heightUnknown) this.faults.heightUnknown = false; // display now shows the height
    if (wasDark) return; // first press only wakes the display
    if (key === 'up' || key === 'down') {
      const dir = key === 'up' ? 1 : -1;
      if (this.hold && this.hold.dir === dir) this.hold.until = this.simNow + ms;
      else this.hold = { dir, until: this.simNow + ms, needsMin: true };
      this.runOnUntil = 0;
    } else if (PRESETS[key] !== undefined) {
      this.drive = { kind: 'preset', target: PRESETS[key], phase: 'drive', phaseAt: this.simNow, lastH: this.h, stuckSince: this.simNow };
    }
    // 'm' does nothing visible
  }

  cancel() {
    if (this._stopAll()) this.gotoStatus = `stopped at ${fmt1(displayValue(this.h))}`;
  }

  goTo(raw) {
    if (raw === undefined || raw === '') throw new BadRequest('height missing');
    const h = Number(String(raw).replace(',', '.'));
    if (!Number.isFinite(h) || h < 50 || h > 130) throw new BadRequest('height must be 50-130');
    if (this.faults.bridgeOff) throw new Conflict('bridge mode is off');
    if (this.faults.boxDisconnected) throw new Conflict('no data from box');
    if (this.faults.heightUnknown) throw new Conflict('height unknown - press any button once');
    if (this.hot) throw new Conflict(HOT_MSG);
    const target = roundTarget(h);
    if (this.limits.max !== null && target > this.limits.max) throw new Conflict(`desk's top limit is ${fmt1(this.limits.max)}`);
    if (this.limits.min !== null && target < this.limits.min) throw new Conflict(`desk's bottom limit is ${fmt1(this.limits.min)}`);
    const giveUp = this.faults.giveUp; this.faults.giveUp = false;
    if (this.drive && this.drive.kind === 'goto' && this.drive.phase !== 'wake') {
      // retarget
      Object.assign(this.drive, { target, phase: 'drive', phaseAt: this.simNow, giveUp: giveUp || this.drive.giveUp });
    } else {
      if (this.hold) this.hold = null;
      const dark = !this.displayOn;
      this._wake();
      this.drive = { kind: 'goto', target, phase: dark ? 'wake' : 'drive', phaseAt: this.simNow, lastH: this.h, stuckSince: this.simNow, giveUp };
    }
    this.gotoStatus = `moving to ${fmt1(target)}`;
  }

  getSchedule() { return { enabled: !!this.schedule.enabled, entries: this.schedule.entries.map((e) => ({ ...e })) }; }

  setSchedule(enabled, entries) {
    if (enabled === undefined && entries === undefined) throw new BadRequest('nothing to change');
    let parsed = null;
    if (entries !== undefined) {
      parsed = [];
      const parts = entries.trim() === '' ? [] : entries.split(';').filter((s) => s.trim() !== '');
      if (parts.length > 16) throw new BadRequest('too many entries (max 16)');
      parts.forEach((p, i) => {
        const f = p.split(',').map((s) => s.trim());
        const bad = (why) => new BadRequest(`bad entry ${i + 1} '${p}': ${why}`);
        if (f.length !== 4) throw bad('expected en,HH:MM,days,key');
        if (f[0] !== '0' && f[0] !== '1') throw bad('en must be 0 or 1');
        const m = /^(\d{1,2}):(\d{2})$/.exec(f[1]);
        if (!m || +m[1] > 23 || +m[2] > 59) throw bad('time must be HH:MM');
        const days = Number(f[2]);
        if (!/^\d+$/.test(f[2]) || days < 0 || days > 127) throw bad('days must be 0-127');
        if (!['p1', 'p2', 'p3', 'p4'].includes(f[3])) throw bad('key must be p1-p4');
        parsed.push({ en: +f[0], t: `${pad(+m[1])}:${m[2]}`, days, key: f[3] });
      });
    }
    let en = null;
    if (enabled !== undefined) {
      if (enabled !== '0' && enabled !== '1') throw new BadRequest('enabled must be 0 or 1');
      en = enabled === '1';
    }
    if (parsed) this.schedule.entries = parsed;
    if (en !== null) this.schedule.enabled = en;
  }

  /** POST /api/limits (API addendum §1). Fields: reset=1, min=<cm>|-, max=<cm>|- */
  setLimits(reset, min, max) {
    if (reset === undefined && min === undefined && max === undefined) throw new BadRequest('nothing to change');
    const parse = (v, name) => {
      if (v === undefined) return undefined;
      if (v.trim() === '-') return null;
      const h = Number(v.replace(',', '.'));
      if (v.trim() === '' || !Number.isFinite(h) || h < 50 || h > 130) throw new BadRequest(`${name} must be 50-130 or -`);
      return roundTarget(h); // limits follow the display: whole cm from 100 up
    };
    const newMin = parse(min, 'min');
    const newMax = parse(max, 'max');
    const next = reset === '1' ? { min: null, max: null } : { ...this.limits };
    if (newMin !== undefined) next.min = newMin;
    if (newMax !== undefined) next.max = newMax;
    if (next.min !== null && next.max !== null && next.min >= next.max) throw new BadRequest('min must be below max');
    this.limits = next;
    return { ok: true, minHeight: next.min, maxHeight: next.max };
  }

  // ---------- fault actions ----------
  overheatNow() { this._goHot(); }
  reboot() { const h = this.h; this._boot(); this.h = h; this.error = ''; }
  setFaults(patch) {
    const wasUnknown = this.faults.limitsUnknown;
    for (const [k, v] of Object.entries(patch)) {
      if (!(k in this.faults)) continue;
      if (typeof this.faults[k] === 'boolean') this.faults[k] = v === true || v === 'true' || v === '1' || v === 1;
      else this.faults[k] = Number(v);
    }
    if (![1, 10].includes(this.faults.timeWarp)) this.faults.timeWarp = Math.max(1, Math.min(100, Math.round(this.faults.timeWarp)));
    this.faults.latencyMs = Math.max(0, Math.min(2000, this.faults.latencyMs || 0));
    this.faults.dropRate = Math.max(0, Math.min(100, this.faults.dropRate || 0));
    if (this.faults.limitsUnknown !== wasUnknown) {
      this.limits = this.faults.limitsUnknown ? { min: null, max: null } : { min: MIN_H, max: MAX_H };
    }
  }
  debugInfo() {
    return {
      faults: this.faults,
      exactHeight: Math.round(this.h * 1000) / 1000,
      speed: Math.round(this.speed * 100) / 100,
      limits: this.limits,
      motorSecondsInWindow: Math.round(this.motorLog.reduce((a, [, s]) => a + s, 0) * 10) / 10,
      hotRemainingS: this.hot ? Math.ceil((this.hotUntil - this.simNow) / 1000) : 0,
      drive: this.drive ? { kind: this.drive.kind, target: this.drive.target, phase: this.drive.phase } : null,
    };
  }
}

module.exports = { DeskSim, Conflict, BadRequest };
