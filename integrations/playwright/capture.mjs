#!/usr/bin/env node
// Captures a page for Arrakis: screenshot + <name>.capture.json (provenance and visible DOM boxes).
// Then call the MCP tool: send_to_ipad { path: <png>, capture_path: <json> }.
//
//   node capture.mjs --url http://localhost:3000/settings --out /abs/path/shot.png
//     [--width 1280] [--height 800] [--dpr 2] [--full-page] [--scroll-y 0]
//     [--wait-for "[data-testid=ready]"] [--timeout 15000] [--repo /abs/repo]

import { chromium } from 'playwright';
import { execFileSync } from 'node:child_process';
import { writeFileSync, renameSync } from 'node:fs';
import { dirname, isAbsolute, join, basename } from 'node:path';

export function parseArgs(argv) {
  const opts = { width: 1280, height: 800, dpr: 2, fullPage: false, scrollY: 0, timeout: 15000, repo: process.cwd() };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    const next = () => {
      const v = argv[++i];
      if (v === undefined) throw new Error(`${a} needs a value`);
      return v;
    };
    switch (a) {
      case '--url': opts.url = next(); break;
      case '--out': opts.out = next(); break;
      case '--width': opts.width = positiveInt(a, next()); break;
      case '--height': opts.height = positiveInt(a, next()); break;
      case '--dpr': opts.dpr = positiveNumber(a, next()); break;
      case '--full-page': opts.fullPage = true; break;
      case '--scroll-y': opts.scrollY = nonNegative(a, next()); break;
      case '--wait-for': opts.waitFor = next(); break;
      case '--timeout': opts.timeout = positiveInt(a, next()); break;
      case '--repo': opts.repo = next(); break;
      default: throw new Error(`unknown argument ${a}`);
    }
  }
  if (!opts.url) throw new Error('--url is required');
  if (!/^(https?|file):/.test(opts.url)) throw new Error('--url must be http(s) or file');
  if (!opts.out || !isAbsolute(opts.out) || !opts.out.endsWith('.png')) throw new Error('--out must be an absolute .png path');
  if (opts.width * opts.dpr * opts.height * opts.dpr > 16_000_000 && !opts.fullPage) {
    throw new Error('viewport × dpr exceeds 16 MP; lower --dpr or the viewport');
  }
  return opts;
}

function positiveInt(name, v) {
  const n = Number(v);
  if (!Number.isInteger(n) || n <= 0) throw new Error(`${name} must be a positive integer`);
  return n;
}
function positiveNumber(name, v) {
  const n = Number(v);
  if (!(n > 0) || n > 4) throw new Error(`${name} must be in (0, 4]`);
  return n;
}
function nonNegative(name, v) {
  const n = Number(v);
  if (!(n >= 0)) throw new Error(`${name} must be ≥ 0`);
  return n;
}

export function gitInfo(repo) {
  try {
    const commit = execFileSync('git', ['-C', repo, 'rev-parse', 'HEAD'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
    const dirty = execFileSync('git', ['-C', repo, 'status', '--porcelain'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim() !== '';
    return { gitCommit: commit, gitDirty: dirty };
  } catch {
    return {};
  }
}

/** Runs in the page: visible, meaningful elements with page-relative CSS boxes. No values, no hidden or password content. */
export function collectElements() {
  const MAX = 2000;
  const interactive = 'a[href],button,input,select,textarea,summary,[role],[tabindex],[data-testid],[aria-label],h1,h2,h3,h4,h5,h6,label,img[alt],nav,header,footer,main,section,form,li';
  const esc = (s) => (window.CSS && CSS.escape ? CSS.escape(s) : s.replace(/["\\]/g, '\\$&'));
  const selectorFor = (el) => {
    const tid = el.getAttribute('data-testid');
    if (tid) return `[data-testid="${tid.replace(/"/g, '\\"')}"]`;
    if (el.id && document.querySelectorAll(`#${esc(el.id)}`).length === 1) return `#${esc(el.id)}`;
    const parts = [];
    let node = el;
    while (node && node.nodeType === 1 && parts.length < 5) {
      const tag = node.tagName.toLowerCase();
      if (node.getAttribute('data-testid')) { parts.unshift(`[data-testid="${node.getAttribute('data-testid')}"]`); break; }
      if (node.id && document.querySelectorAll(`#${esc(node.id)}`).length === 1) { parts.unshift(`#${esc(node.id)}`); break; }
      const parent = node.parentElement;
      if (!parent) { parts.unshift(tag); break; }
      const same = [...parent.children].filter((c) => c.tagName === node.tagName);
      parts.unshift(same.length > 1 ? `${tag}:nth-of-type(${same.indexOf(node) + 1})` : tag);
      node = parent;
    }
    return parts.join(' > ');
  };
  const labelFor = (el) => {
    const isSecret = el.tagName === 'INPUT' && (el.type === 'password' || el.autocomplete?.includes('password'));
    const aria = el.getAttribute('aria-label');
    if (aria) return aria.trim().slice(0, 80);
    if (el.tagName === 'IMG') return (el.getAttribute('alt') || '').slice(0, 80);
    if (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA' || el.tagName === 'SELECT') {
      // Labels and placeholders only; never field values.
      const lbl = el.labels && el.labels[0] ? el.labels[0].innerText : '';
      return (lbl || (isSecret ? '' : el.getAttribute('placeholder')) || el.getAttribute('name') || '').trim().slice(0, 80);
    }
    const t = (el.innerText || '').replace(/\s+/g, ' ').trim();
    return t.slice(0, 80);
  };
  const out = [];
  for (const el of document.querySelectorAll(interactive)) {
    if (out.length >= MAX) break;
    const r = el.getBoundingClientRect();
    if (r.width < 1 || r.height < 1) continue;
    const st = getComputedStyle(el);
    if (st.visibility === 'hidden' || st.display === 'none' || Number(st.opacity) === 0) continue;
    if (el.closest('[aria-hidden="true"]')) continue;
    out.push({
      selector: selectorFor(el),
      label: labelFor(el) || undefined,
      role: el.getAttribute('role') || el.tagName.toLowerCase(),
      testId: el.getAttribute('data-testid') || undefined,
      rect: { x: r.left + window.scrollX, y: r.top + window.scrollY, width: r.width, height: r.height },
    });
  }
  return out;
}

export async function capture(opts) {
  const browser = await chromium.launch();
  try {
    const context = await browser.newContext({
      viewport: { width: opts.width, height: opts.height },
      deviceScaleFactor: opts.dpr,
    });
    const page = await context.newPage();
    page.setDefaultTimeout(opts.timeout);
    await page.goto(opts.url, { waitUntil: 'networkidle', timeout: opts.timeout });
    if (opts.waitFor) await page.waitForSelector(opts.waitFor, { state: 'visible', timeout: opts.timeout });
    await page.evaluate(() => document.fonts.ready);
    if (opts.scrollY > 0 && !opts.fullPage) {
      await page.evaluate((y) => window.scrollTo(0, y), opts.scrollY);
      await page.waitForTimeout(100);
    }
    const scroll = await page.evaluate(() => [window.scrollX, window.scrollY]);
    const elements = await page.evaluate(collectElements);
    const tmp = join(dirname(opts.out), `.tmp-${process.pid}-${basename(opts.out)}`);
    await page.screenshot({ path: tmp, fullPage: opts.fullPage, animations: 'disabled', caret: 'hide' });
    renameSync(tmp, opts.out);
    const capturePath = opts.out.replace(/\.png$/, '.capture.json');
    const doc = {
      capture: {
        url: page.url(),
        viewport: [opts.width, opts.height],
        dpr: opts.dpr,
        scroll,
        fullPage: opts.fullPage,
        capturedAt: new Date().toISOString(),
        source: 'playwright',
        ...gitInfo(opts.repo),
      },
      elements,
    };
    writeFileSync(capturePath, JSON.stringify(doc, null, 2));
    return { png: opts.out, capturePath, elements: elements.length };
  } finally {
    await browser.close();
  }
}

const invokedDirectly = import.meta.url === `file://${process.argv[1]}`;
if (invokedDirectly) {
  try {
    const result = await capture(parseArgs(process.argv.slice(2)));
    console.log(JSON.stringify(result));
    console.log(`Next: send_to_ipad with path "${result.png}" and capture_path "${result.capturePath}"`);
  } catch (e) {
    console.error(`arrakis-capture: ${e.message}`);
    process.exit(1);
  }
}
