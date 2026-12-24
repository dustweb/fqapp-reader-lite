// GitHub scales an SVG as a single image, so choose the grid before rendering.
const SIZE = 64;
const PITCH = 82;
const RADIUS = SIZE / 2;

export function renderWall(avatars, columns) {
  if (!avatars.length)
    throw new Error('Refusing to render an empty avatar wall');

  const rows = Math.ceil(avatars.length / columns);
  const width = Math.min(columns, avatars.length) * PITCH;
  const height = rows * PITCH;
  const cells = avatars.map(({ login, src }, index) => {
    const row = Math.floor(index / columns);
    const count = Math.min(columns, avatars.length - row * columns);
    const x = (width - count * PITCH) / 2 + ((index % columns) + 0.5) * PITCH;
    const y = (row + 0.5) * PITCH;
    return (
      `<g transform="translate(${x} ${y})"><title>${login}</title>\n` +
      `<circle r="${RADIUS + 3}" fill="none" stroke="#89929e" stroke-opacity=".35" stroke-width="1.5"/>\n` +
      `<image x="-${RADIUS}" y="-${RADIUS}" width="${SIZE}" height="${SIZE}" clip-path="url(#avatar)" xlink:href="${src}"/></g>`
    );
  });
  return (
    `<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="${width}" height="${height}" viewBox="0 0 ${width} ${height}">\n` +
    `<title>什锦铺的 ${avatars.length} 位贡献者</title>\n` +
    `<defs><clipPath id="avatar"><circle r="${RADIUS}"/></clipPath></defs>\n` +
    `${cells.join('\n')}\n</svg>\n`
  );
}

export const layouts = [
  ['contributors.svg', 9],
  ['contributors-mobile.svg', 6],
];
