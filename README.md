# Config-Files

My config files and tooling setup for engagements. One script sets up a fresh Debian / Kali / Ubuntu box.

## Install

Default install:

```bash
curl -sSfL https://raw.githubusercontent.com/SoftAndoWetto/Config-Files/refs/heads/main/installation.sh | bash
```

Default install plus the CTF extras:

```bash
curl -sSfL https://raw.githubusercontent.com/SoftAndoWetto/Config-Files/refs/heads/main/installation.sh | bash -s -- --ctf
```

`--ctf` is the only flag.

### Running as yourself vs. with sudo

Both work, and the result is the same:

- **Run as your normal user:** you'll be asked for your sudo password at the start. The script uses sudo only for system-level steps (apt, systemd, `/etc`).
- **Run with `sudo`** (`curl ... | sudo bash`): the script finds the user who invoked sudo and sets everything up for *them*, not for root.
- **Run as root directly** (no sudo involved): it configures root's home, since root is the one running it.

Personal config (dotfiles, tmux, fonts, pipx/Go tools, NetExec) is always created owned by the target user.

**Restart when it finishes.** The docker group, PATH changes, prompt and aliases only apply to new sessions.

## What it installs

**System**
- apt update / upgrade / dist-upgrade
- docker.io (service enabled and started, user added to the `docker` group), docker-compose
- golang (replaced with the official release if the apt version is older than 1.21), rustc, pipx, build dependencies
- seclists, rlwrap, open-iscsi, fzf, tmux, tmuxp

**Shell and CLI**
- bat, ripgrep, fd-find, eza (Catppuccin Frappe theme), zoxide, starship, FiraCode Nerd Font
- A shared bash/zsh block (aliases, auto-venv, auto-ls, fzf bindings, cheatsheet) appended to `~/.bashrc` and `~/.zshrc`
- Starship config at `/etc/starship/starship.toml`, also wired into root's shells
- tmux config with TPM and plugins, plus a tmuxp `long_scans` session

**Tools**
- NetExec (via pipx, with my `nxc.conf`)
- nuclei (via `go install`)
- sccmhunter (via pipx)

**Desktop settings** (local desktop session only)
- Disables sleep/suspend/hibernate, screen blanking and the lock screen (`systemctl mask`, `xset`, `~/.xprofile`, XFCE settings)

## Things worth knowing

- **NetExec's existing workspace is wiped.** `~/.nxc` is deleted on every run before NetExec is reinstalled, so export anything you want to keep first.
- **Desktop settings are skipped over SSH or when there is no display.** The sleep/lock changes only apply on a local graphical session.
- **Safe to re-run.** Blocks appended to `.bashrc`, `.zshrc`, `.xprofile` and root's rc files are marker-checked and never duplicated.
- **Overwritten files are backed up.** If `tmux.conf`, `starship.toml` and similar files already exist with different content, the old copy is saved as `<file>.bak.<timestamp>` first.
- **It upgrades the whole system** (`dist-upgrade`). Don't run it mid-engagement on a box you can't afford to disturb.
- **Failures don't stop the run.** Each failed step is listed at the end and the script exits non-zero.
- **It's a script piped into a shell.** Read it first if you haven't: [`installation.sh`](installation.sh).

## Layout

```
installation.sh   the installer
Base/             files the installer downloads (shellrc_stuff, starship.toml, tmux.conf, long_scans.yaml, nxc.conf)
CTF Stuff/        extras installed with --ctf
```
