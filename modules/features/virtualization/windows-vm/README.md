<div align="center">
  <a href="../../../../.github/README.md">
    <img src="../../../../.github/assets/banner.gif" alt="Apostrophe wordmark animated with the ttfx Beams boot effect" width="100%">
  </a>
</div>

<br />

<a id="windows-11-vm"></a>

[![Windows 11 VM](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=WINDOWS%2011%20VM)](#windows-11-vm)

On apostrophe, open **Windows 11 VM** from **Meta+Q** or choose **install**
in the Virtual Machines popup. The first launch uses the single Windows 11
ISO in your XDG Downloads folder and opens the local setup console. It
opens the native Wayland desktop full-screen on workspace 9 when
Remote Desktop is ready. If
the console asks for a login, run `apos-windows-vm credentials` in a
terminal to show the generated Windows account and password. Windows
activation uses your own license.

Closing the Remote Desktop window requests a graceful guest shutdown.
Shutting down from the Windows Start menu closes the Remote Desktop window.
Use `apos-windows-vm launch --keep-alive` for a session that should keep
running after disconnection. The popup shows setup and power state and
can stop the guest. The same actions are available with
`apos-windows-vm status`, `stop`, `console`, and `logs`.

<br />

<a id="host-configuration"></a>

[![Host configuration](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=HOST%20CONFIGURATION)](#host-configuration)

Import `inputs.apostrophe.nixosModules.aposWindowsVm` in an x86-64 NixOS host
and set `apos.windowsVm.enable = true;`. KVM must be accessible to the
desktop user. The module defaults to 8 GiB RAM, 4 vCPUs, and an 80 GiB
sparse disk. Apostrophe sets 16 GiB, 10 vCPUs, and 120 GiB for the i7-12700H.
Linux schedules the virtual CPUs across the hybrid cores. The guest
uses KVM, Hyper-V enlightenments, VirtIO storage, and software graphics.
FreeRDP uses dynamic resolution, monitor scaling, text clipboard,
speaker audio, and microphone redirection.

Set `apos.windowsVm.isoPath` if the ISO lives elsewhere or Downloads has
multiple candidates. Paths may be absolute or relative to the user's
home. Once Dockur boots from the installed disk, subsequent starts can
omit the ISO. The disk and local credential live under `~/.windows`.
Set `apos.windowsVm.storagePath` or point `~/.windows` at an existing
0700 directory owned by your user to place the disk on another drive.

The implementation follows Omarchy's on-demand KVM, local RDP, and
shared-folder workflow. Apostrophe uses an image digest and a rootless Podman
user service with just the KVM device. RDP listens on `127.0.0.1:13389`
and the authenticated console on `127.0.0.1:8006` by default. The guest
can exchange files through `~/Windows`, which appears as **Shared**.
Apostrophe disables Samba symlink traversal and excludes nested host mounts
from the share. Guest networking supports outbound access.

[Omarchy Windows VM manual](https://omarchy.org/manual/windows-vm/) ·
[Dockur Windows 6.06](https://github.com/dockur/windows/releases/tag/v6.06) ·
[Dockur environment variables](https://github.com/dockur/windows/blob/v6.06/docs/environment.md) ·
[FreeRDP SDL client](https://man.archlinux.org/man/extra/freerdp/sdl-freerdp3.1.en)

<br />

<a id="guest-profile"></a>

[![Guest profile](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=GUEST%20PROFILE)](#guest-profile)

Apostrophe enables `apos.windowsVm.trimGuest` and
`apos.windowsVm.disableWindowsUpdate`. Either option attaches a read-only
OEM payload during a new Windows install. Dockur runs it after setup.
Other hosts can opt into either setting independently.

The profile removes selected preinstalled consumer Appx packages from
existing and new user accounts. It disables Widgets and services for
Xbox, fax, offline maps, phone integration, telemetry, retail demos, and
Insider enrollment. The service and package lists live in
[`guest/apply.ps1`](guest/apply.ps1:44). Office dependencies, Edge and
WebView2, Microsoft Store and Winget, printing to PDF, Defender, RDP,
networking, and audio remain available.

Windows Update is controlled through Windows policy. The update profile
disables automatic OS updates, access to the Windows Update controls,
and driver delivery through Windows Update. App and browser updates use
their own mechanisms.

The ISO setup includes Dockur's signed VirtIO drivers for storage,
networking, input, and the software-rendered VirtIO display. The profile
also installs the bundled, signed QEMU firmware configuration INF when
Windows reports the firmware device needs it. This INF registers the ACPI
device without starting a driver service. The profile inventories the
present drivers and reports device problems in
`C:\ProgramData\Apostrophe\windows-vm-profile.json`.

To apply the profile to an existing guest, copy the directory named by
`guest_profile_path` in the host's Windows VM settings to `~/Windows`.
Copy it from **Shared** to a local Windows folder and run `install.bat`
as administrator. Reapplying the same profile is safe. Read the report
for any Windows components that rejected changes.

[Dockur's post-install hook](https://github.com/dockur/windows/blob/v6.06/readme.md#how-do-i-run-a-command-after-installation) ·
[Microsoft Windows Update policy](https://learn.microsoft.com/en-us/windows/deployment/update/waas-wu-settings) ·
[Microsoft's service descriptions](https://learn.microsoft.com/windows/iot/iot-enterprise/optimize/services)
