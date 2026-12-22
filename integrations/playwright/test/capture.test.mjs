import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { capture, parseArgs } from '../capture.mjs';

const fixture = new URL('./fixture.html', import.meta.url).href;

test('rejects bad arguments', () => {
  assert.throws(() => parseArgs(['--out', '/tmp/x.png']), /--url/);
  assert.throws(() => parseArgs(['--url', 'javascript:alert(1)', '--out', '/tmp/x.png']), /http/);
  assert.throws(() => parseArgs(['--url', fixture, '--out', 'rel.png']), /absolute/);
  assert.throws(() => parseArgs(['--url', fixture, '--out', '/tmp/x.png', '--dpr', '9']), /dpr/);
});

test('captures screenshot, scroll, DPR and visible element boxes without secrets', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'arrakis-cap-'));
  const out = join(dir, 'shot.png');
  const r = await capture(parseArgs(['--url', fixture, '--out', out, '--dpr', '2', '--scroll-y', '600']));
  assert.ok(existsSync(out));
  const png = readFileSync(out);
  assert.equal(png.readUInt32BE(16), 2560); // IHDR width = 1280 × 2
  const doc = JSON.parse(readFileSync(r.capturePath, 'utf8'));
  assert.equal(doc.capture.dpr, 2);
  assert.deepEqual(doc.capture.scroll, [0, 600]);
  const save = doc.elements.find((e) => e.testId === 'save');
  assert.ok(save, 'save button captured');
  assert.equal(save.rect.y, 900); // page coordinates, independent of scroll
  assert.equal(save.label, 'Save');
  assert.ok(!doc.elements.some((e) => e.testId === 'hidden'), 'hidden element skipped');
  const text = JSON.stringify(doc);
  assert.ok(!text.includes('hunter2'), 'no field values');
  assert.ok(!text.includes('secret-placeholder'), 'no password placeholders');
});
