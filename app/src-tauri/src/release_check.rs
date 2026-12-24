use crate::{DownloadProgress, Engine, ExitApproval};
use semver::Version;
use serde::{Deserialize, Serialize};
use std::{
    sync::{atomic::Ordering, Mutex},
    time::{Duration, Instant},
};
use tauri::{async_runtime, ipc::Channel, AppHandle, Manager};
use tauri_plugin_dialog::DialogExt;
use tauri_plugin_updater::{Update, UpdaterExt};

const LATEST: &str =
    "https://api.github.com/repos/CNAG-Biomedical-Informatics/convert-pheno/releases/latest";
const DOWNLOADS: &str =
    "https://github.com/CNAG-Biomedical-Informatics/convert-pheno/releases/download";
const CHECK_TIMEOUT: Duration = Duration::from_secs(20);

#[derive(Default)]
pub struct Updates {
    // Keep the checked URL, signature and key in Rust, never in the webview.
    pending: Mutex<Option<Update>>,
    download: Mutex<Option<tokio::task::AbortHandle>>,
}

#[derive(Deserialize)]
struct Asset {
    name: String,
    state: String,
}

#[derive(Deserialize)]
struct Release {
    tag_name: String,
    draft: bool,
    prerelease: bool,
    assets: Vec<Asset>,
}

#[derive(Serialize)]
pub struct Check {
    latest: String,
    available: bool,
    installable: bool,
}

fn version(tag: &str) -> Result<Version, String> {
    let tag = tag.strip_prefix('v').unwrap_or(tag);
    // Git uses the CPAN spelling (1.00, 1.01); Desktop uses 1.0.0, 1.1.0.
    if let Some((major, minor)) = tag.split_once('.') {
        if let (Ok(major), Ok(minor)) = (major.parse(), minor.parse()) {
            return Ok(Version::new(major, minor, 0));
        }
    }
    Version::parse(tag).map_err(|_| "Unrecognized release version.".to_string())
}

fn package(target: &str) -> Result<String, String> {
    let files: serde_json::Value = serde_json::from_str(include_str!("../update-targets.json"))
        .map_err(|_| "Invalid update configuration.")?;
    files[target]
        .as_str()
        .map(str::to_owned)
        .ok_or_else(|| "No installer is available for this computer.".to_string())
}

fn matches_release(release: &Release, check: &Check, file: &str, version: &str, url: &str) -> bool {
    check.installable && version == check.latest && url == release.url(file)
}

impl Release {
    fn has(&self, name: &str) -> bool {
        self.assets
            .iter()
            .any(|a| a.name == name && a.state == "uploaded")
    }

    fn check(&self, current: &Version, file: &str, can_install: bool) -> Result<Check, String> {
        let latest = version(&self.tag_name)?;
        if self.draft
            || self.prerelease
            || !latest.pre.is_empty()
            || !latest.build.is_empty()
            || !self
                .tag_name
                .trim_start_matches('v')
                .bytes()
                .all(|c| c.is_ascii_digit() || c == b'.')
        {
            return Err("Not a stable Desktop release.".into());
        }
        if !self.has(&file.replace(".app.tar.gz", ".dmg")) {
            return Err("This release has no installer for this computer.".into());
        }
        let available = latest > *current;
        Ok(Check {
            latest: latest.to_string(),
            available,
            installable: available && can_install && self.has(file) && self.has("latest.json"),
        })
    }

    fn url(&self, file: &str) -> String {
        format!("{DOWNLOADS}/{}/{file}", self.tag_name)
    }
}

fn latest_release() -> Result<Release, String> {
    // A Git tag alone can precede publication by several days. This public
    // request uses no local engine credentials, paths or participant data.
    reqwest::blocking::Client::builder()
        .https_only(true)
        .timeout(CHECK_TIMEOUT)
        .user_agent("Convert-Pheno-desktop-release-check")
        .build()
        .map_err(|_| "Could not start the update check.")?
        .get(LATEST)
        .header("Accept", "application/vnd.github+json")
        .send()
        .and_then(|r| r.error_for_status())
        .map_err(|_| "Could not reach GitHub Releases. Try again later.")?
        .json()
        .map_err(|_| "GitHub returned an unreadable release.".into())
}

#[tauri::command]
pub async fn check_for_updates(app: AppHandle) -> Result<Check, String> {
    async_runtime::spawn_blocking(move || {
        let state = app.state::<Updates>();
        let mut pending = state
            .pending
            .try_lock()
            .map_err(|_| "An update is in progress.")?;
        *pending = None;
        let key = option_env!("CONVERT_PHENO_UPDATER_PUBLIC_KEY")
            .unwrap_or("")
            .trim();
        let packaged = !cfg!(debug_assertions) && !key.is_empty();
        #[cfg(target_os = "linux")]
        let packaged = packaged && app.env().appimage.is_some();
        let file = package(&tauri_plugin_updater::target().ok_or("Unsupported platform.")?)?;
        let release = latest_release()?;
        let check = release.check(&app.package_info().version, &file, packaged)?;
        if check.installable {
            let endpoint = release
                .url("latest.json")
                .parse()
                .map_err(|_| "Invalid update URL.")?;
            let updater = app
                .updater_builder()
                .pubkey(key)
                .endpoints(vec![endpoint])
                .map_err(|_| "Invalid updater endpoint.")?
                .timeout(CHECK_TIMEOUT)
                .build()
                .map_err(|_| "Could not initialize the updater.")?;
            let update = async_runtime::block_on(updater.check())
                .map_err(|_| "Could not read the update for this computer.")?
                .ok_or("No matching update was found.")?;
            if !matches_release(
                &release,
                &check,
                &file,
                &update.version,
                update.download_url.as_str(),
            ) {
                return Err(
                    "The update does not match the published release. Nothing was installed."
                        .into(),
                );
            }
            *pending = Some(update);
        }
        Ok(check)
    })
    .await
    .map_err(|_| "The update check stopped unexpectedly.")?
}

impl Updates {
    fn run_download(
        &self,
        request: impl std::future::Future<Output = Result<Vec<u8>, String>> + Send + 'static,
    ) -> Result<Vec<u8>, String> {
        let task = {
            // Register cancellation before the UI can act on the first progress event.
            let mut active = self.download.lock().map_err(|_| "Cannot start update.")?;
            let task = async_runtime::spawn(request);
            *active = Some(task.inner().abort_handle());
            task
        };
        let result = async_runtime::block_on(task);
        let mut active = self.download.lock().map_err(|_| "Cannot finish update.")?;
        if active.take().is_none() {
            return Err("Update cancelled. Nothing was installed.".into());
        }
        result.map_err(|_| "The download stopped unexpectedly.")?
    }

    fn cancel(&self) {
        if let Ok(mut active) = self.download.lock() {
            if let Some(handle) = active.take() {
                handle.abort();
            }
        }
    }
}

#[tauri::command]
pub fn cancel_update(state: tauri::State<Updates>) {
    state.cancel();
}

async fn download(
    mut update: Update,
    progress: Channel<serde_json::Value>,
) -> Result<Vec<u8>, String> {
    update.timeout = Some(Duration::from_secs(600));
    let _ = progress.send(serde_json::json!(DownloadProgress {
        completed_bytes: 0,
        total_bytes: 0,
    }));
    let mut bytes = 0;
    let mut last = Instant::now();
    update
        .download(
            |chunk, total| {
                bytes += chunk as u64;
                if last.elapsed() >= Duration::from_millis(200) || total == Some(bytes) {
                    let _ = progress.send(serde_json::json!(DownloadProgress {
                        completed_bytes: bytes,
                        total_bytes: total.unwrap_or(0),
                    }));
                    last = Instant::now();
                }
            },
            || {},
        )
        .await
        .map_err(|_| "Could not download or verify the update. Nothing was installed.".into())
}

#[tauri::command]
pub async fn install_update(
    app: AppHandle,
    version: String,
    on_progress: Channel<serde_json::Value>,
) -> Result<(), String> {
    async_runtime::spawn_blocking(move || {
        let state = app.state::<Updates>();
        let pending = state.pending.try_lock().map_err(|_| "An update is in progress.")?;
        let update = pending.as_ref().filter(|u| u.version == version)
            .ok_or("Check for updates again before installing.")?;
        let engine = app.state::<Engine>();
        let _resource = engine.resource_install.try_lock()
            .map_err(|_| "Wait for the resource installation to finish.")?;
        let bytes = state.run_download(download(update.clone(), on_progress.clone()))?;

        // Only stop the engine after signature and signed-version checks pass.
        // On Windows install() can exit the process without returning to Tauri.
        let _ = on_progress.send(serde_json::json!("installing"));
        engine.shutdown(true)?;
        if update.install(bytes).is_err() {
            app.dialog().message("Installation failed. Convert-Pheno will restart. Try the installer from GitHub Releases.")
                .title("Convert-Pheno update").blocking_show();
        }
        app.state::<ExitApproval>().0.store(true, Ordering::SeqCst);
        app.request_restart();
        Ok(())
    }).await.map_err(|_| "The update stopped unexpectedly.")?
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn release(tag: &str, names: &[&str]) -> Release {
        Release {
            tag_name: tag.into(),
            draft: false,
            prerelease: false,
            assets: names
                .iter()
                .map(|name| Asset {
                    name: name.to_string(),
                    state: "uploaded".into(),
                })
                .collect(),
        }
    }

    #[test]
    fn stable_tags_use_desktop_version_order() {
        assert_eq!(version("1.00"), version("1.0.0"));
        assert_eq!(version("v1.01"), version("1.1.0"));
        let newer = |current: &str, tag: &str| {
            release(tag, &["setup.exe"])
                .check(&version(current).unwrap(), "setup.exe", true)
                .map(|c| c.available)
        };
        assert_eq!(newer("0.36.0", "1.00"), Ok(true));
        assert_eq!(newer("1.0.0", "1.00"), Ok(false));
        assert_eq!(newer("0.35.0-dev", "v0.34"), Ok(false));
        assert_eq!(newer("0.35.0-dev", "v0.35"), Ok(true));
        assert_eq!(newer("0.9.0", "v0.10"), Ok(true));
        for tag in [
            "unknown",
            "1.01_1",
            "1.1.0-beta.1",
            "desktop-v1.2.0-test.2",
            "../1.01",
        ] {
            assert!(newer("1.0.0", tag).is_err());
        }
    }

    #[test]
    fn requires_a_published_installer_and_a_matching_update_for_this_platform() {
        let current = version("1.00").unwrap();
        let file = package("darwin-aarch64").unwrap();
        let dmg = "convert-pheno-macos-apple-silicon.dmg";
        let mut r = release("1.01", &[dmg, &file, "latest.json"]);
        let check = r.check(&current, &file, true).unwrap();
        assert!(check.installable);
        assert!(!r.check(&current, &file, false).unwrap().installable);
        assert!(
            !r.check(&version("1.02").unwrap(), &file, true)
                .unwrap()
                .installable
        );
        assert!(r
            .check(&current, &package("darwin-x86_64").unwrap(), true)
            .is_err());
        let url = r.url(&file);
        assert!(matches_release(&r, &check, &file, "1.1.0", &url));
        assert!(!matches_release(&r, &check, &file, "1.2.0", &url));
        for wrong in [
            url.replace("github.com", "example.org"),
            url.replace("1.01", "1.02"),
            r.url(dmg),
            r.url(&package("darwin-x86_64").unwrap()),
        ] {
            assert!(!matches_release(&r, &check, &file, "1.1.0", &wrong));
        }
        r.assets.pop();
        assert!(!r.check(&current, &file, true).unwrap().installable);
        r.assets[0].state = "new".into();
        assert!(r.check(&current, &file, true).is_err());
        r.assets[0].state = "uploaded".into();
        r.prerelease = true;
        assert!(r.check(&current, &file, true).is_err());
        r.prerelease = false;
        r.draft = true;
        assert!(r.check(&current, &file, true).is_err());
    }

    #[test]
    fn cancellation_discards_even_completed_bytes_and_allows_retry() {
        let updates = std::sync::Arc::new(Updates::default());
        let ui = updates.clone();
        let result = updates.run_download(async move {
            ui.cancel();
            Ok(vec![1])
        });
        assert_eq!(
            result,
            Err("Update cancelled. Nothing was installed.".into())
        );
        assert_eq!(updates.run_download(async { Ok(vec![2]) }), Ok(vec![2]));
        assert!(updates.download.lock().unwrap().is_none());
    }

    #[test]
    fn verifies_the_signed_version_and_bytes_without_installing() {
        // Disposable public test vector from tauri signer sign --app-version 1.1.0.
        let public = "dW50cnVzdGVkIGNvbW1lbnQ6IG1pbmlzaWduIHB1YmxpYyBrZXk6IDcwNUM5QzIxMDg3QjJBNzUKUldSMUtuc0lJWnhjY0RBME9id3V3di81ZitzM1Y2QnQxNGlSV3MvVTc3ZEZpVVNFcmpzeTRyaHkK";
        let signature = "dW50cnVzdGVkIGNvbW1lbnQ6IHNpZ25hdHVyZSBmcm9tIHRhdXJpIHNlY3JldCBrZXkKUlVSMUtuc0lJWnhjY0s1a09sdjRqOFBuL3RMcDU5SWZ1cmxmdEttVDRaak1nTXdyZk1xNEEyME9rZDZpZWZJOVh4Um1MbU0zNFB1c3VaRFo2RFFLL3pHUWx4UTdENFBrcndFPQp0cnVzdGVkIGNvbW1lbnQ6IHRpbWVzdGFtcDoxNzk4MTA4NDgyCWZpbGU6dGVzdC1wYXlsb2FkCXZlcnNpb246MS4xLjAKcTY4K1c1cExjYzdyUXl1cUlyWlVIZmhLNlhySW0vMlN5WTB6UnR3VmZtRUhKaEhLdUdnTVBETjk2MkFJMEJ5UkVwTG1XN0VWVWtMRS83b1FXek1uRGc9PQo=";
        let bytes = b"Convert-Pheno updater test\n";
        let config: serde_json::Value =
            serde_json::from_str(include_str!("../tauri.conf.json")).unwrap();
        let settings = config["plugins"]["updater"].clone();
        let policy: tauri_plugin_updater::Config =
            serde_json::from_value(settings.clone()).unwrap();
        assert!(policy.require_signed_version);
        assert!(!policy.allow_downgrades && !policy.dangerous_insecure_transport_protocol);
        let mut context = tauri::test::mock_context(tauri::test::noop_assets());
        context
            .config_mut()
            .plugins
            .0
            .insert("updater".into(), settings);
        context.package_info_mut().version = version("1.00").unwrap();
        let app = tauri::test::mock_builder()
            .plugin(tauri_plugin_updater::Builder::new().build())
            .build(context)
            .unwrap();
        let updater = app
            .updater_builder()
            .pubkey(public)
            .endpoints(vec![LATEST.parse().unwrap()])
            .unwrap()
            .build()
            .unwrap();
        let target = tauri_plugin_updater::target().unwrap();
        let restore = |version| {
            updater
                .restore_update(json!({
                    "version": version, "platforms": { (target.clone()): {
                        "signature": signature, "url": "https://example.org/test-payload"
                    }}
                }))
                .unwrap()
        };
        assert!(restore("1.0.0").is_none());
        assert!(restore("0.36.0").is_none());
        let offered = restore("1.1.0").unwrap();
        offered.verify(bytes).unwrap();
        assert!(offered.verify(b"changed").is_err());
        assert!(restore("1.2.0").unwrap().verify(bytes).is_err());
    }
}
