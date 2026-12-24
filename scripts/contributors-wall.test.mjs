import assert from 'node:assert/strict';
import test from 'node:test';
import { layouts, renderWall } from './contributors-wall.mjs';

const avatars = Array.from({ length: 28 }, (_, i) => ({
  login: `user-${i}`,
  src: 'data:image/png;base64,AA==',
}));

for (const [name, columns] of layouts) {
  test(`${name} keeps contributor order and centers incomplete rows`, () => {
    for (const size of [1, columns, columns + 1, 27, 28]) {
      const list = avatars.slice(0, size);
      const svg = renderWall(list, columns);
      const [, width, height] = svg
        .match(/viewBox="0 0 (\d+) (\d+)"/)
        .map(Number);
      const cells = [
        ...svg.matchAll(/translate\((\d+) (\d+)\)"><title>([^<]+)/g),
      ];
      assert.deepEqual(
        cells.map((c) => c[3]),
        list.map((a) => a.login),
      );
      const rows = new Map();
      for (const [, x, y] of cells) {
        if (!rows.has(y)) rows.set(y, []);
        rows.get(y).push(Number(x));
        assert.ok(Number(y) >= 32 && Number(y) <= height - 32);
      }
      assert.equal(rows.size, Math.ceil(size / columns));
      for (const xs of rows.values()) {
        assert.equal(xs[0] + xs.at(-1), width);
        xs.slice(1).forEach((x, i) => assert.ok(x - xs[i] > 64));
      }
    }
  });
}

test('an empty history cannot overwrite the current wall', () => {
  assert.throws(() => renderWall([], 6), /empty/);
});
