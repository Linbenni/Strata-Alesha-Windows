/** Reused GSQ opens selected in the fork, without changing recommendation defaults or loading it. */
export const ALESHA_REUSED_MODEL = 'qwen4-35b-a3b-gsq-rco-iq3_xxs';
export function preferredAleshaSelection(lastModel: string | undefined, state: {
  family: string; size: string;
  instances: readonly { status: string }[];
  installed: readonly { model: string; ready: boolean }[];
  families: readonly { family: string; sizes: readonly { id: string }[] }[];
}): { family: string; size: string } | null {
  if (state.family || state.size || lastModel !== ALESHA_REUSED_MODEL ||
      state.instances.some(i => ['ready', 'loading', 'unloading'].includes(i.status)) ||
      !state.installed.some(i => i.model === ALESHA_REUSED_MODEL && i.ready)) return null;
  const family = state.families.find(f => f.sizes.some(s => s.id === ALESHA_REUSED_MODEL));
  return family ? { family: family.family, size: ALESHA_REUSED_MODEL } : null;
}
