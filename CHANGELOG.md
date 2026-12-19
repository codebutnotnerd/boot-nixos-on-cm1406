# Changelog

## 1.15

- Wi-Fi and sound: the ChromeOS kernel cannot load compressed modules, so `tarkin-modules` unpacks them at every boot and the installer unpacks them too.
- `wpa_supplicant-tarkin` no longer fails when `wlan0` appears late.
- Plasma: Akonadi is masked, Baloo indexing is off.
- Swap in compressed RAM (`zramSwap`).
- `gpuapp` is enabled by default, with a "Firefox (GPU)" menu entry and `tarkin.gpu.gpuapp.launchers` for more.
- `install.sh` is a single file that downloads the root filesystem from the release.
- `install-emmc.sh`: experimental copy of the running USB system to the internal eMMC (erases ChromeOS).
- Plasma on the GPU: a watchdog pings KWin over D-Bus; if it stops answering for about 30 s it restarts the session on software rendering and remembers it (`~/.local/state/tarkin/kwin-gpu-hung`). KWin now runs without DRM modifiers like the other Mali sessions, and window animations and blur are off.
- New commands: `tarkin-doctor`, `tarkin-sync`, `tarkin-version`.
- New option `tarkin.extras.templog.enable` (temperature log, off by default).
- `install.sh` checks for 7 GiB of free space before downloading.
- `tarkin-doctor` also checks drive read speed, Bluetooth and the microphone, and lists webcam devices.
- `tarkin-sync` keeps only the three latest backups.
- Plasma: the splash screen is off.
- Bug report and hardware report templates.
- Website in French (`docs/fr`) and a tested hardware page.
- Continuous integration checks scripts and evaluates the system on every push.
