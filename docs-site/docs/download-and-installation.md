---
title: Download & Installation
sidebar_label: Download & Installation
slug: /download-and-installation
---

import Tabs from '@theme/Tabs';
import TabItem from '@theme/TabItem';

Use **Desktop** for a graphical interface or the **CLI** for terminal commands
and automated workflows. Both use the same conversion engine.

<Tabs defaultValue="desktop" queryString="interface">
<TabItem value="desktop" label="Desktop">

## Desktop Application

Download the installer for your operating system and processor from
[GitHub Releases](https://github.com/CNAG-Biomedical-Informatics/convert-pheno/releases).
Choose a DMG, Windows setup file or AppImage. Desktop uses `latest.json`
and the `.app.tar.gz` files for updates. You don't need to download them.
The engine and runtime are included.

<Tabs defaultValue="macos" queryString="platform">
<TabItem value="macos" label="macOS">

### macOS

Choose the Apple Silicon or Intel DMG to match **About This Mac**. Drag
**Convert-Pheno** into **Applications**, then launch it there.

:::warning[First launch on macOS]
The macOS build is not Apple-notarized. If macOS blocks its first launch, open
**System Settings > Privacy & Security** and approve the application using
**Open Anyway** after attempting to open it.
:::

</TabItem>
<TabItem value="windows" label="Windows">

### Windows

Download and run `convert-pheno-windows-x86_64-setup.exe`,
then open Convert-Pheno from the Start menu. An unsigned installer may trigger
SmartScreen; check the download source before selecting **More info > Run anyway**.

</TabItem>
<TabItem value="linux" label="Linux">

### Linux

Choose `linux-x86_64` for Intel/AMD or `linux-aarch64` for ARM64. For example:

```bash
chmod +x convert-pheno-linux-x86_64.AppImage
./convert-pheno-linux-x86_64.AppImage
```

:::warning[Older Linux systems]
Build baselines are Ubuntu 22.04 for x86_64 and Ubuntu 24.04 for ARM64.
AppImages still depend on the host's glibc. If an older installation reports
`GLIBC_x.xx not found`, use a compatible OS or the
[containerized CLI](download-and-installation/docker-based).
Do not replace system glibc manually.
:::

</TabItem>
</Tabs>

<details className="alert alert--info">
<summary><strong>Optional checksum verification</strong></summary>

Download `SHA256SUMS` from the same release as the installer. Run the command
for your platform, replacing `FILE` with the installer filename:

| Platform | Command |
|---|---|
| Linux | `sha256sum FILE` |
| macOS | `shasum -a 256 FILE` |
| Windows PowerShell | `Get-FileHash FILE -Algorithm SHA256` |

Compare the result with the matching filename in `SHA256SUMS`. Checksums detect
damaged or changed downloads; they do not replace code signing.

</details>

<details className="alert alert--info">
<summary><strong>Where Desktop stores application data</strong></summary>

Convert-Pheno Desktop stores run history, generated outputs, its engine log,
settings, and the default resource folder separately from the application:

- **Linux:** `~/.local/share/org.cnag.convert-pheno/` (or `$XDG_DATA_HOME/org.cnag.convert-pheno/` when configured)
- **macOS:** `~/Library/Application Support/org.cnag.convert-pheno/`
- **Windows:** `%LOCALAPPDATA%\org.cnag.convert-pheno\`

If you choose another resource folder, `ohdsi.db` is stored there instead.
Saved `.cpheno` projects and their `.cpheno.data` folders stay in the location
you choose. Original input files remain external and are not modified. Quit the
app before manually removing its application-data folder.

</details>

### Update or uninstall Desktop

From Desktop 1.0.0, choose **Help → Check for Updates**. If a newer version is
available, save your project and let all runs finish. Choose **Install and restart**
to download the update. Desktop checks its signature before installing it.

Want a notification when you open Desktop? Enable **Settings → Desktop updates →
Check for updates at startup**. This only checks GitHub for a new release. It
doesn't start a download or send project data.

**Upgrading from 0.36 or earlier?** Install 1.0.0 manually. Quit Convert-Pheno
and [download the installer](https://github.com/CNAG-Biomedical-Informatics/convert-pheno/releases/latest).
Replace the app in **Applications** on macOS, run the setup file on Windows,
or replace the AppImage on Linux. You can also use this method for later updates.

To uninstall, delete the AppImage on Linux, remove Convert-Pheno from
**Applications** on macOS, or run the Convert-Pheno uninstaller from the Windows
Start menu or **Settings > Apps > Installed apps**.

On Windows, the uninstaller asks whether to **Delete app data**. Leave this
unchecked to preserve settings and run history for a later reinstall. Select it
only when you also want to remove generated outputs and resources in
`%LOCALAPPDATA%\org.cnag.convert-pheno\`. The separately selected resource
folder, saved projects, and original inputs are not removed.

On Linux and macOS, uninstalling the application leaves the application-data
folder listed above in place. Delete it manually only when you also want to
reset local settings and history.

:::caution[Save before removing application data]
Deleting application data permanently removes its local run history and
application-managed outputs. Save projects and copy required outputs first.
:::

After installation, [run your first conversion](graphical-interface#first-conversion)
or [watch the Desktop tutorial playlist on YouTube](https://www.youtube.com/playlist?list=PLIMAoZdq9jK0).

</TabItem>
<TabItem value="cli" label="CLI">

## CLI: Non-Containerized {#non-containerized}

Install `convert-pheno` directly on Linux, macOS, or Windows using CPAN,
GitHub, or Conda. See the guide for platform requirements and commands.

[Install the CLI locally](download-and-installation/non-containerized)

## CLI: Docker {#containerized}

Already use Docker? Run the CLI from a prebuilt image without installing its
dependencies on your computer. This does not install Desktop.

[Run the CLI with Docker](download-and-installation/docker-based)

</TabItem>
</Tabs>

**For developers:** see the [HTTP(s) API](use-as-an-api) or
[Perl/Python interfaces](use-as-a-module) to integrate conversions into other software.
