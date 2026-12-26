import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

const expected = {
  'sessions.mjs': '622709bb7770da8796734f2d3e2eaec09417b9451db309aaad21a29e69276225',
  'dashboard.mjs': '5e7aa75b317adc0101cc338c4bd61cf93526bb63b0bb371e3c4e3b26e2ed98ae',
};

test('tracked pure modules match the verified reference hashes', () => {
  for (const [name, digest] of Object.entries(expected)) {
    const bytes = readFileSync(path.join(root, name));
    assert.equal(createHash('sha256').update(bytes).digest('hex'), digest, name);
  }
});

test('dashboard.mjs still exports readDashboard for a future supervised check', async () => {
  const dashboard = await import('../dashboard.mjs');
  assert.equal(typeof dashboard.readDashboard, 'function');
  assert.equal(typeof dashboard.interpretDashboard, 'function');
});
