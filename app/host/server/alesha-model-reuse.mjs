import { existsSync, mkdirSync, readFileSync, realpathSync, statSync, writeFileSync } from 'node:fs';
import { dirname, isAbsolute, join, relative, resolve, sep } from 'node:path';

export const ALESHA_GSQ_MODEL = 'qwen4-35b-a3b-gsq-rco-iq3_xxs';
const CONFIG_NAME = `strata-${ALESHA_GSQ_MODEL}.json`;
const readJson = path => JSON.parse(readFileSync(path, 'utf8').replace(/^\uFEFF/, ''));
const inside = (root, path) => { const rel = relative(root, path); return rel === '' || (!isAbsolute(rel) && rel !== '..' && !rel.startsWith(`..${sep}`)); };

/** Read Control's shape-local selection. This is read-only; the selected engine is verified again by Control when loaded. */
export function pinnedAleshaEngineDirectory(components) {
  if (typeof components !== 'string' || !isAbsolute(components)) return null;
  try {
    const shape = join(components, 'shapes', 'q4_lite');
    const pinned = readJson(join(shape, '.updates', 'state.json')).engine?.pinned;
    if (typeof pinned !== 'string' || !/^[A-Za-z0-9_][A-Za-z0-9_.+-]*$/.test(pinned)) return null;
    const store = realpathSync(join(shape, 'engine')), directory = realpathSync(join(store, pinned));
    if (!inside(store, directory) || !statSync(join(directory, 'strata.exe')).isFile()) return null;
    return directory;
  } catch { return null; }
}

/** Import only the model configuration into the fork's isolated profile. All weights stay in place.
 * The caller supplies installation paths; this module never starts a model or edits the source profile.
 */
export function reuseAleshaModel({ sharedRoot, installDir, controlDir, engineDirectory, dataDirectory, modelsDirectory, settingsFile,
  sourceConfigPath = sharedRoot ? join(sharedRoot, 'install', CONFIG_NAME) : null } = {}) {
  if (![installDir, controlDir, dataDirectory, modelsDirectory, settingsFile].every(p => typeof p === 'string' && isAbsolute(p)))
    return { imported: false, reason: 'isolated-profile-paths-required' };
  const target = join(installDir, CONFIG_NAME);
  if (existsSync(target)) return { imported: false, reason: 'already-configured', model: ALESHA_GSQ_MODEL, configPath: target };
  if (!sharedRoot || !isAbsolute(sharedRoot) || !sourceConfigPath || !isAbsolute(sourceConfigPath) || !existsSync(sourceConfigPath))
    return { imported: false, reason: 'source-not-found' };
  try {
    const root = realpathSync(sharedRoot), source = realpathSync(sourceConfigPath);
    if (!inside(root, source) || resolve(target) === resolve(source) || resolve(installDir) === dirname(source))
      return { imported: false, reason: 'source-profile-must-stay-separate' };
    if (statSync(source).size > 1024 * 1024) return { imported: false, reason: 'invalid-model-config' };
    const config = readJson(source);
    if (config.model_name !== ALESHA_GSQ_MODEL || !Array.isArray(config.args) || !config.args.every(a => typeof a === 'string'))
      return { imported: false, reason: 'unexpected-model-config' };
    const assets = new Set();
    const requireAsset = (value, directory = false) => {
      if (typeof value !== 'string' || !isAbsolute(value)) throw new Error('invalid-asset');
      const path = realpathSync(value), info = statSync(path);
      if (!inside(root, path) || (directory ? !info.isDirectory() : !info.isFile())) throw new Error('invalid-asset');
      assets.add(path);
      return path;
    };
    const args = config.args;
    for (const list of [args, config.user_args ?? []]) {
      for (let i = 0; i < list.length - 1; i++) if (list[i] === '--mtp-draft-vocab') {
        const vocab = join(controlDir, 'data', 'draft_vocab.bin');
        if (!statSync(vocab).isFile() || !inside(realpathSync(controlDir), realpathSync(vocab))) throw new Error('invalid-vocab');
        list[i + 1] = vocab;
      }
    }
    const option = name => { const at = args.indexOf(name); return at < 0 ? null : args[at + 1]; };
    const pack = requireAsset(option('--pack'), true);
    for (const file of ['dense.bin', 'index.txt', 'native_experts.txt']) requireAsset(join(pack, file));
    requireAsset(option('--native'));
    requireAsset(option('--ple-gguf'));
    const tokenizer = requireAsset(config.tokenizer, true);
    requireAsset(join(tokenizer, 'tokenizer.json'));
    requireAsset(join(tokenizer, 'chat_template.jinja'));
    for (const flag of ['--native-dense-gguf', '--expert-profile', '--draft-model', '--loop-adapter']) {
      const value = option(flag); if (value) requireAsset(value);
    }
    for (const list of [args, config.user_args ?? []]) {
      for (let i = 0; i < list.length; i++) {
        if (list[i] === '--control-vector') requireAsset(list[++i]);
        else if (list[i] === '--control-vector-scaled') {
          for (const scaled of String(list[++i]).split(',')) {
            const cut = scaled.lastIndexOf(':');
            if (cut < 0 || !Number.isFinite(Number(scaled.slice(cut + 1)))) throw new Error('invalid-asset');
            requireAsset(scaled.slice(0, cut));
          }
        }
      }
    }
    if (config.qwen4_mtp) requireAsset(config.qwen4_mtp, true);
    if (config.dflash2?.pack) requireAsset(config.dflash2.pack);
    if (config.draft_model) requireAsset(config.draft_model);
    if (config.qwen4_loop) requireAsset(config.qwen4_loop);
    if (config.own_gguf_dir) requireAsset(config.own_gguf_dir, true);
    if (config.own_gguf_files) for (const value of Object.values(config.own_gguf_files)) requireAsset(value);
    if (config.vision) {
      if (typeof config.vision !== 'object') throw new Error('invalid-asset');
      requireAsset(config.vision.mmproj);
      if (config.vision.model) requireAsset(config.vision.model);
      if (!engineDirectory || !isAbsolute(engineDirectory) || !statSync(join(engineDirectory, 'strata-vision.exe')).isFile()) throw new Error('missing-vision-engine');
    }
    // Runtime credentials and DLL locations belong to the new app-managed instance.
    for (const key of ['api_key', 'api_key_env', 'api_key_hash', 'lib_dirs']) delete config[key];
    config.exe = 'component:strata-q4-lite';
    config.cwd = controlDir;
    config.host = '127.0.0.1';
    config.port = 8080; // NativeControl chooses an available private port when loading.
    config.log = join(installDir, `strata-${ALESHA_GSQ_MODEL}.log`);
    if (config.vision) config.vision.exe = join(engineDirectory, 'strata-vision.exe');
    const nativeHost = join(dataDirectory, 'native-host.json');
    const previous = existsSync(nativeHost) ? readJson(nativeHost) : {};
    const preferences = { ...previous, autoLoadLastModel: false, lastLoaded: {
      model: ALESHA_GSQ_MODEL, resourceProfile: config.ui_resource_profile ?? 'work', vision: config.vision ? 'yes' : 'no',
    } };
    mkdirSync(installDir, { recursive: true });
    mkdirSync(dataDirectory, { recursive: true });
    mkdirSync(modelsDirectory, { recursive: true });
    mkdirSync(dirname(settingsFile), { recursive: true });
    if (!existsSync(settingsFile)) writeFileSync(settingsFile, JSON.stringify({ data_dir: modelsDirectory, installs: [installDir] }, null, 2), { flag: 'wx', mode: 0o600 });
    writeFileSync(target, JSON.stringify(config, null, 2), { flag: 'wx', mode: 0o600 });
    writeFileSync(nativeHost, JSON.stringify(preferences, null, 2), { mode: 0o600 });
    return { imported: true, model: ALESHA_GSQ_MODEL, configPath: target, sharedAssets: assets.size, autoLoad: false };
  } catch {
    return { imported: false, reason: 'shared-model-not-ready' };
  }
}
