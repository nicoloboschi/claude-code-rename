import assert from 'node:assert/strict';
import { conversation, cleanTitle } from '../scripts/rename.mjs';

const rows = [
  { type: 'custom-title', customTitle: 'x' },
  { type: 'user', message: { content: 'Fix the login bug' } },
  { type: 'user', isMeta: true, message: { content: 'hidden' } },
  { type: 'user', message: { content: '<command-name>/clear</command-name>' } },
  { type: 'assistant', isSidechain: true, message: { content: [{ type: 'text', text: 'side' }] } },
  { type: 'assistant', message: { content: [{ type: 'thinking', thinking: 'hmm' }, { type: 'text', text: 'Found it in auth.ts' }] } },
].map(r => JSON.stringify(r));
assert.equal(conversation([...rows, 'not json']), 'User: Fix the login bug\nAssistant: Found it in auth.ts');

assert.equal(cleanTitle('"Fix login bug in auth."\n'), 'Fix login bug in auth');
assert.equal(cleanTitle('Title: Refactor the parser'), 'Refactor the parser');
assert.equal(cleanTitle('\n\n'), null);
assert.ok(cleanTitle('word '.repeat(40)).length <= 60);
console.log('ok');
