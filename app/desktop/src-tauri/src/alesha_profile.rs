//! Storage isolation for this independently built Windows fork.
use std::path::{Path, PathBuf};

fn roots(explicit: Option<PathBuf>, shared: &Path, local: PathBuf) -> (PathBuf, Option<PathBuf>) {
    let shared = shared.is_dir().then(|| shared.to_path_buf());
    let home = explicit.unwrap_or_else(|| match &shared {
        Some(base) => base.join("alesha-pro").join("app-data"),
        None => local.join("StrataAlesha"),
    });
    (home, shared)
}

/// Override inherited official-profile variables before any subsystem reads them.
pub fn initialize() {
    let local = std::env::var_os("LOCALAPPDATA").map(PathBuf::from)
        .unwrap_or_else(std::env::temp_dir);
    let shared = std::env::var_os("STRATA_ALESHA_SHARED_ROOT").map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(r"D:\Strata AI"));
    let explicit = std::env::var_os("STRATA_ALESHA_HOME").map(PathBuf::from)
        .filter(|path| path.is_absolute());
    let (root, shared) = roots(explicit, &shared, local);
    let settings = [
        ("STRATA_DATA_DIR", root.clone()),
        ("STRATA_DESKTOP_DATA_DIR", root.clone()),
        ("STRATA_COMPONENTS_DIR", root.join("components")),
        ("STRATA_INSTALL_DIR", root.join("install")),
        ("STRATA_MODELS_DIR", root.join("models")),
        ("STRATA_SETTINGS_FILE", root.join("app-settings.json")),
        ("STRATA_STATE_DIR", root.join("state")),
        ("STRATA_PROFILE_DIR", root.join("state").join("profiles")),
        ("STRATA_RUNTIME_DIR", root.join("state").join("runtime")),
        ("STRATA_HOME", root.join("state").join("desktop")),
        ("STRATA_WORKSPACE", root.join("Workspace")),
    ];
    for (name, value) in settings { std::env::set_var(name, value); }
    std::env::set_var("STRATA_ALESHA_FORK", "1");
    // Upstream's repair scans legacy official-profile locations as well; this fork owns only its new folders.
    std::env::set_var("STRATA_NO_REPAIR_ACCESS", "1");
    std::env::remove_var("STRATA_SHELL_BRIDGE");
    std::env::remove_var("STRATA_SHELL_TOKEN");
    if let Some(shared) = shared { std::env::set_var("STRATA_ALESHA_SHARED_ROOT", shared); }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn inherited_official_root_is_not_a_fallback() {
        let absent = Path::new("/strata-alesha-test-root-that-does-not-exist");
        let (root, shared) = roots(None, absent, PathBuf::from("local-data"));
        assert_eq!(root, PathBuf::from("local-data").join("StrataAlesha"));
        assert_eq!(shared, None);
    }
    #[test]
    fn explicit_fork_home_wins_without_adopting_an_official_profile() {
        let (root, _) = roots(Some(PathBuf::from("fork-only")), Path::new("."), PathBuf::from("local"));
        assert_eq!(root, PathBuf::from("fork-only"));
    }
}
