// Unit test for the claude.ai list route script (js_list in src/ui/claudeweb.zig): item mapping and cursor paging.
// Run by hand: node scripts/test_claudeweb_list.mjs   (not part of `zig build test`)
import fs from 'node:fs';
import assert from 'node:assert/strict';

const zig = fs.readFileSync(new URL('../src/ui/claudeweb.zig', import.meta.url), 'utf8');
const block = name => {
  const i = zig.indexOf(`const ${name} =\n`);
  const lines = [];
  for (const l of zig.slice(i).split('\n').slice(1)) {
    if (l.startsWith('    \\\\')) lines.push(l.slice(6)); else break;
  }
  return lines.join('\n');
};
const lib = block('js_lib');
const list = block('js_list').replace('(async()=>{', '');

async function run(pages, known = {}) {
  const posted = [];
  const calls = [];
  const fetch = async url => {
    calls.push(url);
    const u = new URL(url, 'https://claude.ai');
    const body = (status, data) => ({ status, json: async () => data });
    if (u.pathname === '/api/organizations') return body(200, [{ uuid: 'org1', capabilities: ['chat'] }]);
    if (u.pathname.endsWith('/user_artifacts/count')) return body(200, { count: 3, is_capped: false });
    if (u.pathname.endsWith('/user_artifacts')) {
      const c = u.searchParams.get('cursor');
      return body(200, pages[c || ''] || { artifacts: [], next_cursor: null });
    }
    return body(404, { type: 'error' });
  };
  const win = { webkit: { messageHandlers: { mt: { postMessage: s => posted.push(JSON.parse(s)) } } } };
  const loc = { host: 'claude.ai', pathname: '/artifacts', origin: 'https://claude.ai' };
  const perf = { getEntriesByType: () => [{ name: 'https://claude.ai/api/organizations/org1/user_artifacts' }] };
  const src = "(async()=>{const __H='claude.ai';const KNOWN=" + JSON.stringify({ fps: known }) + lib + list;
  await new Function('window', 'location', 'performance', 'fetch', 'AbortController', 'return ' + src)(win, loc, perf, fetch, AbortController);
  return { posted, calls };
}

// Two pages: the cursor is followed, items map to rows keyed by artifact id.
{
  const { posted } = await run({
    '': { artifacts: [{ artifact_identifier: 'a1', title: 'One', artifact_type: 'text/html', chat_conversation_uuid: 'c1', updated_at: 't1' }], next_cursor: 'p2' },
    p2: { artifacts: [{ uuid: 'a2', name: 'Two', content: 'hello', code_language: 'python', version_count: 2 }], next_cursor: null },
  });
  const items = posted.filter(m => m.kind === 'litem').map(m => m.item);
  const done = posted.find(m => m.kind === 'ldone');
  assert.ok(done, 'ldone posted');
  assert.equal(done.pages, 2);
  assert.deepEqual(done.listed.map(l => l.uuid).sort(), ['a1', 'a2']);
  assert.equal(done.complete, true);
  assert.equal(items.find(i => i.id === 'a2').language, 'python');
  assert.equal(items.find(i => i.id === 'a2').versions[0].content, 'hello');
  const diag = JSON.parse(done.diag);
  assert.equal(diag.lists[0].count, 3);
  assert.equal(diag.lists[0].nitems, 1);
  assert.equal(diag.lists[0].next, true);
  assert.ok(diag.lists[0].keys.includes('artifact_identifier'));
  assert.ok(!JSON.stringify(diag).includes('One'), 'no titles in diagnostics');
}

// A cursor that returns the same items again stops the loop and marks the list incomplete.
{
  const same = { artifacts: [{ id: 'x', title: 'X' }], next_cursor: 'again' };
  const { posted } = await run({ '': same, again: same });
  const done = posted.find(m => m.kind === 'ldone');
  assert.equal(done.complete, false);
  assert.equal(done.listed.length, 1);
}

// An unchanged artifact (same updated_at,version) is skipped without a download.
{
  const { posted } = await run({ '': { artifacts: [{ id: 'a', title: 'A', updated_at: 't1', version_count: 1 }], next_cursor: null } }, { a: 't1,1~abcd' });
  assert.equal(posted.filter(m => m.kind === 'litem').length, 0);
  assert.equal(posted.find(m => m.kind === 'ldone').nread, 1);
}
console.log('claudeweb list tests ok');
