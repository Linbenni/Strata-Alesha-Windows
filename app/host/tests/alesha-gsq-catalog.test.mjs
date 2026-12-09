import test from 'node:test';
import assert from 'node:assert/strict';
import { QWEN4_GGUF_BUILDS, QWEN4_GGUF_TITLES, qwen4GgufBuildOf, qwen4BuildOfConfig, qwen4KvChoices,
  qwen4MtpReadyFor, qwen4VisionReadyFor } from '../server/qwen4.mjs';

test('the existing GSQ native model id and prepared trunk retain their actual build in the desktop', () => {
  const build = 'GSQ-RCO-IQ3_XXS';
  assert.ok(QWEN4_GGUF_BUILDS.includes(build));
  assert.equal(QWEN4_GGUF_TITLES[build], 'GSQ-RCO-IQ3_XXS (alesha-pro GGUF)');
  const config = { model_name: 'qwen4-35b-a3b-gsq-rco-iq3_xxs', arch: 'qwen4exp_q4_lite', backend: 'cuda' };
  assert.equal(qwen4GgufBuildOf(config.model_name), build);
  assert.equal(qwen4BuildOfConfig(config), build);
  assert.equal(qwen4BuildOfConfig({ args: ['--native', '/models/trunk40-GSQ-RCO-IQ3_XXS.gguf'] }), build);
  assert.ok(qwen4KvChoices(build, 'cuda').includes('int8'));
  assert.equal(qwen4MtpReadyFor(config), true);
  assert.equal(qwen4VisionReadyFor(config), true);
});

test('the screen catalog uses the same GSQ build and title as the native host', async () => {
  const ui = await import('../src/lib/qwen4.ts');
  assert.deepEqual([...ui.QWEN4_GGUF_BUILDS], [...QWEN4_GGUF_BUILDS]);
  assert.equal(ui.QWEN4_GGUF_TITLES['GSQ-RCO-IQ3_XXS'], QWEN4_GGUF_TITLES['GSQ-RCO-IQ3_XXS']);
  assert.equal(ui.qwen4GgufBuildOf('qwen4-35b-a3b-gsq-rco-iq3_xxs'), 'GSQ-RCO-IQ3_XXS');
});
