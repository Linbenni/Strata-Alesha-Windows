import test from 'node:test';
import assert from 'node:assert/strict';
import { ALESHA_REUSED_MODEL as model, preferredAleshaSelection } from '../src/lib/alesha-preferred-model.ts';

const fresh = () => ({ family: '', size: '', instances: [], installed: [{ model, ready: true }],
  families: [{ family: 'qwen4-35b-a3b', sizes: [{ id: 'compact' }, { id: model }] }] });

test('an unloaded imported GSQ is selected without autoloading or changing the general default', () => {
  assert.deepEqual(preferredAleshaSelection(model, fresh()), { family: 'qwen4-35b-a3b', size: model });
  assert.equal(preferredAleshaSelection('qwen4-35b-a3b-compact', fresh()), null);
  assert.equal(preferredAleshaSelection(model, { ...fresh(), installed: [] }), null);
  assert.equal(preferredAleshaSelection(model, { ...fresh(), families: [] }), null);
});

test('a delayed lookup cannot replace a newer selection or a running model', () => {
  assert.equal(preferredAleshaSelection(model, { ...fresh(), family: 'qwen' }), null);
  assert.equal(preferredAleshaSelection(model, { ...fresh(), size: 'compact' }), null);
  for (const status of ['ready', 'loading', 'unloading'])
    assert.equal(preferredAleshaSelection(model, { ...fresh(), instances: [{ status }] }), null);
});
