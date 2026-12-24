// Regenerate the desktop and mobile avatar walls in the README
// 「贡献者」 section from the checked-out commit's actual history.
//
// Usage: GH_TOKEN=... node scripts/contributors.mjs
// Run it manually when a new contributor shows up, then commit both SVGs.
// Reading an exact revision avoids stale repository contributor statistics.

import { writeFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';

import { layouts, renderWall } from './contributors-wall.mjs';

const OWNER = 'ch6vip';
const REPO = 'novel-sound';
if (!process.env.GH_TOKEN) throw new Error('GH_TOKEN is required');
const headers = {
  'User-Agent': 'novel-sound-contributors-script',
  Authorization: `Bearer ${process.env.GH_TOKEN}`,
  'Content-Type': 'application/json',
};
const revision = execFileSync('git', ['rev-parse', 'HEAD'], {
  cwd: new URL('../', import.meta.url),
  encoding: 'utf8',
}).trim();
const query = `query($owner: String!, $repo: String!, $revision: GitObjectID!, $after: String) {
  repository(owner: $owner, name: $repo) {
    object(oid: $revision) {
      ... on Commit {
        history(first: 100, after: $after) {
          nodes { authors(first: 100) { nodes { user { login databaseId } } } }
          pageInfo { hasNextPage endCursor }
        }
      }
    }
  }
}`;
const contributors = new Map();
let after = null;
while (true) {
  const res = await fetch('https://api.github.com/graphql', {
    method: 'POST',
    headers,
    body: JSON.stringify({
      query,
      variables: { owner: OWNER, repo: REPO, revision, after },
    }),
  });
  if (!res.ok)
    throw new Error(`commit history API: ${res.status} ${await res.text()}`);
  const result = await res.json();
  if (result.errors) throw new Error(JSON.stringify(result.errors));
  const history = result.data?.repository?.object?.history;
  if (!history) throw new Error(`Commit history not found for ${revision}`);
  for (const commit of history.nodes) {
    const counted = new Set();
    for (const author of commit.authors.nodes) {
      const user = author.user;
      if (
        !user?.databaseId ||
        user.login.endsWith('[bot]') ||
        counted.has(user.databaseId)
      )
        continue;
      counted.add(user.databaseId);
      const entry = contributors.get(user.databaseId) ?? {
        id: user.databaseId,
        login: user.login,
        contributions: 0,
      };
      entry.contributions++;
      contributors.set(entry.id, entry);
    }
  }
  if (!history.pageInfo.hasNextPage) break;
  const next = history.pageInfo.endCursor;
  if (!next || next === after)
    throw new Error('Commit history pagination did not advance');
  after = next;
}
const list = [...contributors.values()].sort(
  (a, b) => b.contributions - a.contributions || a.login.localeCompare(b.login),
);

const avatars = [];
for (const c of list) {
  const avatar = await fetch(
    `https://avatars.githubusercontent.com/u/${c.id}?s=128&v=4`,
  );
  if (!avatar.ok) throw new Error(`avatar ${c.login}: ${avatar.status}`);
  const b64 = Buffer.from(await avatar.arrayBuffer()).toString('base64');
  const type = avatar.headers.get('content-type')?.split(';')[0];
  if (!['image/png', 'image/jpeg', 'image/gif', 'image/webp'].includes(type))
    throw new Error(`Unexpected image format for ${c.login}: ${type}`);
  avatars.push({ login: c.login, src: `data:${type};base64,${b64}` });
}

for (const [name, columns] of layouts) {
  const out = new URL(`../.github/${name}`, import.meta.url);
  writeFileSync(out, renderWall(avatars, columns));
  console.log(`wrote ${out.pathname}: ${avatars.length} contributors`);
}
