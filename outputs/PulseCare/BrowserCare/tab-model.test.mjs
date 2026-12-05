import test from 'node:test';
import assert from 'node:assert/strict';
import {duplicateGroups, eligibleForDiscard} from './tab-model.mjs';
test('duplicate detection keeps query strings and fragments distinct', () => {
  const tabs = [{id:1,url:'https://example.com/a?q=1'}, {id:2,url:'https://example.com/a?q=1'}, {id:3,url:'https://example.com/a?q=2'}, {id:4,url:'https://example.com/a?q=1#section'}, {id:5}];
  assert.deepEqual(duplicateGroups(tabs), [[1,2]]);
  assert.equal(tabs.length, 5);
});
test('discard protects active and pinned tabs', () => {
  assert.equal(eligibleForDiscard({id:1}), true);
  for (const key of ['active','pinned','discarded']) assert.equal(eligibleForDiscard({id:1,[key]:true}), false);
  assert.equal(eligibleForDiscard({}), false);
});
