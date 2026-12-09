import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, existsSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { ALESHA_GSQ_MODEL, reuseAleshaModel } from '../server/alesha-model-reuse.mjs';

function fixture() {
  const root = mkdtempSync(join(tmpdir(), 'strata-alesha-reuse-'));
  const sharedRoot = join(root, 'shared'), own = join(root, 'fork');
  const assets = join(sharedRoot, 'assets'), pack = join(assets, 'pack'), tokenizer = join(pack, 'tokenizer');
  for (const dir of [tokenizer, join(assets, 'mtp'), join(sharedRoot, 'install')]) mkdirSync(dir, { recursive: true });
  for (const file of ['dense.bin', 'index.txt', 'native_experts.txt']) writeFileSync(join(pack, file), 'fixture');
  for (const file of ['tokenizer.json', 'chat_template.jinja']) writeFileSync(join(tokenizer, file), 'fixture');
  for (const file of ['trunk.gguf', 'ple.gguf', 'vector.gguf']) writeFileSync(join(assets, file), 'fixture');
  const sourceConfigPath = join(sharedRoot, 'install', `strata-${ALESHA_GSQ_MODEL}.json`);
  const config = { model_name: ALESHA_GSQ_MODEL, arch: 'qwen4exp_q4_lite', api_key: 'source-secret',
    cwd: 'source-control', exe: 'source-engine', lib_dirs: ['source-dlls'], port: 12345,
    tokenizer, qwen4_mtp: join(assets, 'mtp'), sampling: { experimental_speed_projection: true },
    args: ['--pack', pack, '--native', join(assets, 'trunk.gguf'), '--ple-gguf', join(assets, 'ple.gguf'),
      '--max-context', '131072', '--control-vector-scaled', `${join(assets, 'vector.gguf')}:1.0`, '--cvec-mode', 'project'] };
  writeFileSync(sourceConfigPath, JSON.stringify(config));
  return { root, config, sourceConfigPath, options: { sharedRoot, sourceConfigPath, installDir: join(own, 'install'),
    controlDir: join(own, 'control'), dataDirectory: join(own, 'state', 'desktop', 'data'),
    modelsDirectory: join(own, 'models'), settingsFile: join(own, 'app-settings.json') } };
}

test('reuse imports one sanitized native config, retains weights and explicit choices, and never autostarts', () => {
  const f = fixture();
  try {
    const sourceBefore = readFileSync(f.sourceConfigPath, 'utf8');
    const result = reuseAleshaModel(f.options);
    assert.equal(result.imported, true);
    const copy = JSON.parse(readFileSync(result.configPath, 'utf8'));
    assert.deepEqual(copy.args, f.config.args);
    assert.deepEqual(copy.sampling, f.config.sampling);
    assert.equal(copy.tokenizer, f.config.tokenizer);
    assert.equal(copy.qwen4_mtp, f.config.qwen4_mtp);
    assert.equal(copy.api_key, undefined);
    assert.equal(copy.lib_dirs, undefined);
    assert.equal(copy.exe, 'component:strata-q4-lite');
    assert.equal(copy.cwd, f.options.controlDir);
    assert.equal(copy.host, '127.0.0.1');
    assert.equal(readFileSync(f.sourceConfigPath, 'utf8'), sourceBefore);
    const prefs = JSON.parse(readFileSync(join(f.options.dataDirectory, 'native-host.json'), 'utf8'));
    assert.equal(prefs.autoLoadLastModel, false);
    assert.equal(prefs.lastLoaded.model, ALESHA_GSQ_MODEL);
    assert.deepEqual(JSON.parse(readFileSync(f.options.settingsFile, 'utf8')),
      { data_dir: f.options.modelsDirectory, installs: [f.options.installDir] });
    // A second launch must not overwrite any choices, even if the source went away.
    writeFileSync(f.options.settingsFile, '{"custom":true}');
    rmSync(f.sourceConfigPath);
    assert.equal(reuseAleshaModel(f.options).reason, 'already-configured');
    assert.equal(readFileSync(f.options.settingsFile, 'utf8'), '{"custom":true}');
  } finally { rmSync(f.root, { recursive: true, force: true }); }
});

test('missing or out-of-root assets leave the new installation untouched', () => {
  for (const outside of [false, true]) {
    const f = fixture();
    try {
      const file = join(f.root, 'outside.gguf');
      if (outside) writeFileSync(file, 'fixture');
      f.config.args[f.config.args.indexOf('--native') + 1] = file;
      writeFileSync(f.sourceConfigPath, JSON.stringify(f.config));
      assert.equal(reuseAleshaModel(f.options).reason, 'shared-model-not-ready');
      assert.equal(existsSync(f.options.installDir), false);
      assert.equal(existsSync(f.options.settingsFile), false);
    } finally { rmSync(f.root, { recursive: true, force: true }); }
  }
});

test('optional vision uses the pinned fork engine and draft vocabulary is rebased to bundled Control', () => {
  const f = fixture();
  try {
    const engineDirectory = join(f.root, 'fork', 'engine');
    mkdirSync(engineDirectory, { recursive: true });
    writeFileSync(join(engineDirectory, 'strata-vision.exe'), 'fixture');
    mkdirSync(join(f.options.controlDir, 'data'), { recursive: true });
    const vocab = join(f.options.controlDir, 'data', 'draft_vocab.bin');
    writeFileSync(vocab, 'fixture');
    const ple = f.config.args[f.config.args.indexOf('--ple-gguf') + 1];
    f.config.vision = { exe: 'old-reader', mmproj: ple, model: f.config.args[f.config.args.indexOf('--native') + 1], gpu: false };
    f.config.dflash2 = { pack: ple };
    f.config.draft_model = ple;
    f.config.args.push('--mtp-draft-vocab', join(f.root, 'unavailable-old-control', 'draft_vocab.bin'));
    f.config.user_args = ['--mtp-draft-vocab', join(f.root, 'unavailable-old-control', 'draft_vocab.bin')];
    writeFileSync(f.sourceConfigPath, JSON.stringify(f.config));
    const result = reuseAleshaModel({ ...f.options, engineDirectory });
    assert.equal(result.imported, true);
    const copy = JSON.parse(readFileSync(result.configPath, 'utf8'));
    assert.equal(copy.vision.exe, join(engineDirectory, 'strata-vision.exe'));
    assert.equal(copy.args[copy.args.indexOf('--mtp-draft-vocab') + 1], vocab);
    assert.deepEqual(copy.user_args, ['--mtp-draft-vocab', vocab]);
  } finally { rmSync(f.root, { recursive: true, force: true }); }
});
