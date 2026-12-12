#!/usr/bin/env bash
#
# SoftAndoWetto Config-Files installer (Debian / Kali / Ubuntu)
#
#   Default:      curl -sSfL https://raw.githubusercontent.com/SoftAndoWetto/Config-Files/refs/heads/main/installation.sh | bash
#   With CTF:     curl -sSfL https://raw.githubusercontent.com/SoftAndoWetto/Config-Files/refs/heads/main/installation.sh | bash -s -- --ctf
#
# Run it as yourself (it will ask for your sudo password) or with sudo.
# Either way, everything personal (dotfiles, pipx/go tools, tmux, fonts,
# NetExec config) is set up for the user who launched it, never for root,
# unless root really is the one who launched it.

set -uo pipefail

REPO_RAW="https://raw.githubusercontent.com/SoftAndoWetto/Config-Files/refs/heads/main"
RAW="$REPO_RAW/Base"
# Script that --ctf runs. Change this if your CTF Stuff entry point is named differently.
CTF_SCRIPT_URL="$REPO_RAW/CTF%20Stuff/ctf_installation.sh"

# Everything lives inside main() so bash parses the whole script before running
# anything. Required for `curl | bash`: otherwise a child process could read the
# remaining script text from stdin.
main() {

FAILED=()
STAMP="$(date +%Y%m%d-%H%M%S)"
export DEBIAN_FRONTEND=noninteractive

usage() {
    echo "Usage: installation.sh [--ctf]"
    echo "  --ctf   also install the CTF extras"
}

WITH_CTF=0
for arg in "$@"; do
    case "$arg" in
        --ctf)     WITH_CTF=1 ;;
        -h|--help) usage; exit 0 ;;
        *)         echo "[!] Unknown option: $arg" >&2; usage >&2; exit 2 ;;
    esac
done

command -v apt-get >/dev/null 2>&1 || { echo "[!] This installer needs a Debian-based system (apt-get)." >&2; exit 1; }

#######################################################################
############################ WHO IS RUNNING ###########################
#######################################################################

if [ "$(id -u)" -eq 0 ]; then
    SUDO=""
    TARGET_USER="${SUDO_USER:-}"
    if [ -z "$TARGET_USER" ] && [ -n "${PKEXEC_UID:-}" ]; then
        TARGET_USER="$(id -nu "$PKEXEC_UID" 2>/dev/null || true)"
    fi
    if [ -z "$TARGET_USER" ]; then
        TARGET_USER="root"
        echo "[~] Running directly as root: configuring root's home."
    fi
else
    command -v sudo >/dev/null 2>&1 || { echo "[!] sudo is required (or run as root)." >&2; exit 1; }
    SUDO="sudo"
    TARGET_USER="$(id -un)"
    echo "[*] sudo is needed for system packages; you may be prompted for your password."
    sudo -v || { echo "[!] Could not get sudo access." >&2; exit 1; }
    # Keep the sudo timestamp fresh during long installs.
    ( while true; do sudo -n true 2>/dev/null; sleep 50; kill -0 "$$" 2>/dev/null || exit; done ) &
    KEEPALIVE_PID=$!
    trap 'kill "$KEEPALIVE_PID" 2>/dev/null' EXIT
fi

TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
TARGET_UID="$(id -u "$TARGET_USER")"
[ -n "$TARGET_HOME" ] && [ -d "$TARGET_HOME" ] || { echo "[!] Cannot find home directory for '$TARGET_USER'." >&2; exit 1; }
USER_PATH="$TARGET_HOME/.local/bin:$TARGET_HOME/go/bin:/usr/local/go/bin:$PATH"
cd "$TARGET_HOME" || exit 1

echo "[*] Installing for user: $TARGET_USER ($TARGET_HOME)"

#######################################################################
############################## HELPERS ################################
#######################################################################

# Run a command as the target user (no-op wrapper when we already are them).
as_user() {
    if [ "$(id -u)" -eq 0 ]; then
        runuser -u "$TARGET_USER" -- env HOME="$TARGET_HOME" PATH="$USER_PATH" GOTOOLCHAIN=auto "$@"
    else
        env PATH="$USER_PATH" GOTOOLCHAIN=auto "$@"
    fi
}

try()   { "$@" </dev/null || FAILED+=("$*"); }
apt_i() { local p; for p in "$@"; do try $SUDO apt-get install -y "$p"; done; }

# put_file <url> <dest> <user|system> [nobackup]
# Downloads, backs up a differing existing file, installs with correct ownership.
put_file() {
    local url="$1" dest="$2" scope="$3" nobackup="${4:-}" tmp
    tmp="$(mktemp)"
    if ! curl -sSfL "$url" -o "$tmp" || [ ! -s "$tmp" ]; then
        FAILED+=("download $url"); rm -f "$tmp"; return
    fi
    chmod 644 "$tmp"
    if [ "$scope" = system ]; then
        $SUDO mkdir -p "$(dirname "$dest")"
        if [ -z "$nobackup" ] && [ -f "$dest" ] && ! cmp -s "$tmp" "$dest"; then
            $SUDO cp -a "$dest" "$dest.bak.$STAMP" && echo "[~] backed up $dest"
        fi
        $SUDO tee "$dest" < "$tmp" >/dev/null || FAILED+=("write $dest")
        $SUDO chmod 644 "$dest"
    else
        as_user mkdir -p "$(dirname "$dest")"
        if [ -z "$nobackup" ] && as_user test -f "$dest" && ! as_user cmp -s "$tmp" "$dest"; then
            as_user cp -a "$dest" "$dest.bak.$STAMP" && echo "[~] backed up $dest"
        fi
        as_user tee "$dest" < "$tmp" >/dev/null || FAILED+=("write $dest")
    fi
    rm -f "$tmp"
}

# sappend_once <file> <marker> <text>   (root-owned file)
sappend_once() {
    if $SUDO grep -qF -- "$2" "$1" 2>/dev/null; then
        echo "[=] $1: '$2' already present, skipping"
    else
        printf '%s\n' "$3" | $SUDO tee -a "$1" > /dev/null
    fi
}

# append_block_once <file> <blockfile> <begin-marker> <end-marker>
# Skips if the markers exist OR every non-blank line of the block is already in
# the file (covers manual / older installs that had no markers).
append_block_once() {
    local f="$1" blk="$2" begin="$3" end="$4"
    if grep -qF -- "$begin" "$f" 2>/dev/null; then
        echo "[=] $f: block already present ($begin), skipping"
    elif [ -z "$(grep -v '^[[:space:]]*$' "$blk" | grep -vxFf "$f" 2>/dev/null)" ]; then
        echo "[=] $f: content already present, skipping"
    else
        { echo "$begin"; cat "$blk"; echo "$end"; } >> "$f"
        echo "[+] $f: block appended"
    fi
}

# True when this session came in over SSH (checks env and the process ancestry,
# since sudo strips SSH_* variables).
is_ssh() {
    [ -n "${SSH_CONNECTION:-}${SSH_CLIENT:-}${SSH_TTY:-}" ] && return 0
    local pid=$$ comm
    while [ -n "$pid" ] && [ "$pid" -gt 1 ]; do
        comm="$(cat "/proc/$pid/comm" 2>/dev/null)" || break
        case "$comm" in sshd*) return 0 ;; esac
        pid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
    done
    return 1
}

# Sets DISP to a usable X display, or returns 1.
detect_display() {
    DISP="${DISPLAY:-}"
    if [ -z "$DISP" ]; then
        local s
        for s in /tmp/.X11-unix/X*; do
            [ -S "$s" ] && { DISP=":${s##*/X}"; break; }
        done
    fi
    [ -n "$DISP" ]
}

#######################################################################
######################## SYSTEM PREPARATION ###########################
#######################################################################

echo "[*] System preparation"

# Enable deb-src entries if they are commented out in the classic sources.list
[ -f /etc/apt/sources.list ] && try $SUDO sed -i -E 's/^#[[:space:]]*(deb-src[[:space:]])/\1/' /etc/apt/sources.list

APT_OPTS=(-o Dpkg::Options::=--force-confold -o Dpkg::Options::=--force-confdef)
try $SUDO apt-get update
try $SUDO apt-get "${APT_OPTS[@]}" upgrade -y
try $SUDO apt-get "${APT_OPTS[@]}" dist-upgrade -y

apt_i curl wget git unzip ca-certificates
apt_i docker.io docker-compose golang open-iscsi rustc seclists rlwrap tmux tmuxp fzf
# pipx plus the build deps NetExec / sccmhunter need when installed from git
apt_i pipx build-essential python3-dev python3-venv libffi-dev libssl-dev libkrb5-dev

as_user mkdir -p "$TARGET_HOME/.local/bin" "$TARGET_HOME/go/bin"

try as_user bash -c 'curl -sSfL https://raw.githubusercontent.com/ajeetdsouza/zoxide/main/install.sh | sh'

#######################################################################
############################ GO (>= 1.21) #############################
#######################################################################
# Go 1.21+ can fetch whatever newer toolchain a module asks for
# (GOTOOLCHAIN=auto, set in as_user). If the apt version is older or missing,
# install the official tarball.

echo "[*] Go toolchain"
go_minor() { go version 2>/dev/null | sed -nE 's/.*go1\.([0-9]+).*/\1/p'; }
GO_MINOR="$(go_minor)"
if [ -z "$GO_MINOR" ] || [ "$GO_MINOR" -lt 21 ]; then
    echo "[~] Go missing or too old (${GO_MINOR:-none}); installing the official release"
    case "$(dpkg --print-architecture)" in
        amd64) GO_ARCH=amd64 ;;
        arm64) GO_ARCH=arm64 ;;
        *)     GO_ARCH="" ;;
    esac
    GO_VER="$(curl -sSfL 'https://go.dev/VERSION?m=text' | head -n1)"
    if [ -n "$GO_ARCH" ] && [ -n "$GO_VER" ]; then
        GO_TAR="$(mktemp --suffix=.tar.gz)"
        if curl -sSfL "https://go.dev/dl/${GO_VER}.linux-${GO_ARCH}.tar.gz" -o "$GO_TAR"; then
            $SUDO rm -rf /usr/local/go
            $SUDO tar -C /usr/local -xzf "$GO_TAR" || FAILED+=("extract go")
            $SUDO ln -sf /usr/local/go/bin/go /usr/local/bin/go
            $SUDO ln -sf /usr/local/go/bin/gofmt /usr/local/bin/gofmt
        else
            FAILED+=("download go")
        fi
        rm -f "$GO_TAR"
    else
        FAILED+=("install go (unsupported arch or version lookup failed)")
    fi
fi

#######################################################################
############################ SHELL CONFIG #############################
#######################################################################

echo "[*] Shell config"

as_user touch "$TARGET_HOME/.bashrc" "$TARGET_HOME/.zshrc"

# PATH block first, so ~/.local/bin (pipx, zoxide) is on PATH before the
# shellrc block tries to run zoxide. ~/go/bin is already added by shellrc_stuff.
PATH_BEGIN="# >>> SoftAndoWetto local-bin >>>"
PATH_END="# <<< SoftAndoWetto local-bin <<<"
TMP_PATH="$(mktemp)"; chmod 644 "$TMP_PATH"
cat > "$TMP_PATH" <<'EOF'
case ":$PATH:" in
    *":$HOME/.local/bin:"*) ;;
    *) export PATH="$HOME/.local/bin:$PATH" ;;
esac
EOF

BLOCK_BEGIN="# >>> SoftAndoWetto shellrc_stuff >>>"
BLOCK_END="# <<< SoftAndoWetto shellrc_stuff <<<"
TMP_RC="$(mktemp)"; chmod 644 "$TMP_RC"

if curl -sSfL "$RAW/shellrc_stuff" -o "$TMP_RC" && [ -s "$TMP_RC" ]; then
    for rc in "$TARGET_HOME/.bashrc" "$TARGET_HOME/.zshrc"; do
        append_block_once "$rc" "$TMP_PATH" "$PATH_BEGIN" "$PATH_END"
        append_block_once "$rc" "$TMP_RC" "$BLOCK_BEGIN" "$BLOCK_END"
    done
else
    FAILED+=("download shellrc_stuff")
fi
rm -f "$TMP_PATH" "$TMP_RC"

#######################################################################
##################### MODERN CLI REPLACEMENTS #########################
#######################################################################

echo "[*] Modern CLI replacements"

apt_i bat ripgrep fd-find eza

# Debian names: batcat / fdfind
command -v batcat >/dev/null && [ ! -e "$TARGET_HOME/.local/bin/bat" ] && as_user ln -s "$(command -v batcat)" "$TARGET_HOME/.local/bin/bat"
command -v fdfind >/dev/null && [ ! -e "$TARGET_HOME/.local/bin/fd" ]  && as_user ln -s "$(command -v fdfind)"  "$TARGET_HOME/.local/bin/fd"

put_file "https://raw.githubusercontent.com/eza-community/eza-themes/refs/heads/main/themes/catppuccin-frappe.yml" \
         "$TARGET_HOME/.config/eza/theme.yaml" user

printf '%s\n' '#command' 'j forw-line' 'k back-line' 'h left-scroll' 'l right-scroll' \
    | as_user tee "$TARGET_HOME/.lesskey" >/dev/null

#######################################################################
######################## STARSHIP CONFIG ##############################
#######################################################################

echo "[*] Starship"

try bash -c "curl -sSfL https://starship.rs/install.sh | $SUDO sh -s -- -y -b /usr/bin"

FONT_DIR="$TARGET_HOME/.local/share/fonts"
if [ -d "$FONT_DIR/FiraCode" ]; then
    echo "[=] FiraCode Nerd Font already installed, skipping"
else
    as_user bash -c '
        set -e
        mkdir -p ~/.local/share/fonts && cd ~/.local/share/fonts
        wget -q https://github.com/ryanoasis/nerd-fonts/releases/latest/download/FiraCode.zip -O FiraCode.zip
        unzip -oq FiraCode.zip -d FiraCode
        rm -f FiraCode.zip
        fc-cache -f
    ' </dev/null || FAILED+=("FiraCode nerd font")
fi

put_file "$RAW/starship.toml" /etc/starship/starship.toml system

# Root shells (for sudo -i / su)
$SUDO touch /root/.bashrc /root/.zshrc
for rcfile in /root/.bashrc /root/.zshrc; do
    sh_name="bash"; [ "$rcfile" = /root/.zshrc ] && sh_name="zsh"
    sappend_once "$rcfile" 'STARSHIP_CONFIG'            'export STARSHIP_CONFIG=/etc/starship/starship.toml'
    sappend_once "$rcfile" "starship init $sh_name"     "eval \"\$(starship init $sh_name)\""
    sappend_once "$rcfile" 'SHELL_DEPTH'                'export SHELL_DEPTH=$(( ${SHELL_DEPTH:-0} + 1 ))'
done

#######################################################################
########################### TMUX CONFIG ###############################
#######################################################################

echo "[*] tmux / tmuxp"

as_user test -d "$TARGET_HOME/.tmux/plugins/tpm" || try as_user git clone https://github.com/tmux-plugins/tpm "$TARGET_HOME/.tmux/plugins/tpm"
put_file "$RAW/tmux.conf"        "$TARGET_HOME/.tmux.conf"              user
put_file "$RAW/long_scans.yaml"  "$TARGET_HOME/.tmuxp/long_scans.yaml"  user
if [ -x "$TARGET_HOME/.tmux/plugins/tpm/bin/install_plugins" ]; then
    as_user "$TARGET_HOME/.tmux/plugins/tpm/bin/install_plugins" >/dev/null 2>&1 </dev/null || true
fi

#######################################################################
################## DISPLAY / LOCKSCREEN SETTINGS ######################
#######################################################################
# Only on a local desktop session: skipped over SSH or with no display.

echo "[*] Display / lockscreen settings"

if is_ssh; then
    echo "[~] SSH session detected, skipping sleep/screen-lock settings"
elif ! detect_display; then
    echo "[~] No display found, skipping sleep/screen-lock settings"
else
    apt_i x11-xserver-utils
    try $SUDO systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target

    XENV=(DISPLAY="$DISP" XAUTHORITY="${XAUTHORITY:-$TARGET_HOME/.Xauthority}")
    as_user env "${XENV[@]}" xset s off     2>/dev/null </dev/null || true
    as_user env "${XENV[@]}" xset -dpms     2>/dev/null </dev/null || true
    as_user env "${XENV[@]}" xset s noblank 2>/dev/null </dev/null || true

    XP_BEGIN="# >>> SoftAndoWetto display >>>"
    XP_END="# <<< SoftAndoWetto display <<<"
    TMP_XP="$(mktemp)"; chmod 644 "$TMP_XP"
    printf '%s\n' 'xset s off' 'xset -dpms' 'xset s noblank' > "$TMP_XP"
    as_user touch "$TARGET_HOME/.xprofile"
    append_block_once "$TARGET_HOME/.xprofile" "$TMP_XP" "$XP_BEGIN" "$XP_END"
    rm -f "$TMP_XP"

    if command -v xfconf-query >/dev/null && pgrep -u "$TARGET_UID" -x xfce4-session >/dev/null 2>&1; then
        XFENV=("${XENV[@]}")
        [ -S "/run/user/$TARGET_UID/bus" ] && XFENV+=(DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$TARGET_UID/bus")
        as_user env "${XFENV[@]}" xfconf-query -c xfce4-session -p /general/LockCommand      --create -t string -s ""    </dev/null || FAILED+=("xfce LockCommand")
        as_user env "${XFENV[@]}" xfconf-query -c xfce4-screensaver -p /saver/enabled        --create -t bool   -s false </dev/null || FAILED+=("xfce screensaver")
        as_user env "${XFENV[@]}" xfconf-query -c xfce4-screensaver -p /lock/enabled         --create -t bool   -s false </dev/null || FAILED+=("xfce lock")
    else
        echo "[~] No running XFCE session, skipping xfconf settings"
    fi
fi

#######################################################################
############################ NETEXEC ##################################
#######################################################################

echo "[*] NetExec (existing workspace is wiped)"

$SUDO apt-get remove -y netexec </dev/null >/dev/null 2>&1 || true
as_user rm -rf "$TARGET_HOME/.nxc"
as_user pipx uninstall netexec >/dev/null 2>&1 </dev/null || true
try as_user pipx install --force git+https://github.com/Pennyw0rth/NetExec
as_user nxc smb 127.0.0.1 >/dev/null 2>&1 </dev/null || true   # first run generates ~/.nxc
put_file "$RAW/nxc.conf" "$TARGET_HOME/.nxc/nxc.conf" user nobackup

#######################################################################
########################## CORE TOOLING ###############################
#######################################################################

echo "[*] Core tooling"

try as_user go install -v github.com/projectdiscovery/nuclei/v3/cmd/nuclei@latest
try as_user pipx install --force git+https://github.com/garrettfoster13/sccmhunter

#######################################################################
############################## DOCKER #################################
#######################################################################

echo "[*] Docker"

if [ "$TARGET_USER" != "root" ]; then
    try $SUDO usermod -aG docker "$TARGET_USER"
fi
try $SUDO systemctl enable --now docker
if ! $SUDO systemctl is-active --quiet docker; then
    FAILED+=("docker service is not running")
fi

#######################################################################
############################## CTF EXTRAS #############################
#######################################################################

if [ "$WITH_CTF" -eq 1 ]; then
    echo "[*] CTF extras"
    CTF_TMP="$(mktemp)"
    if curl -sSfL "$CTF_SCRIPT_URL" -o "$CTF_TMP" && [ -s "$CTF_TMP" ]; then
        export TARGET_USER TARGET_HOME SUDO RAW REPO_RAW
        bash "$CTF_TMP" </dev/null || FAILED+=("CTF extras script")
    else
        FAILED+=("download CTF extras script ($CTF_SCRIPT_URL)")
    fi
    rm -f "$CTF_TMP"
fi

#######################################################################
################################ DONE #################################
#######################################################################

echo
if [ "${#FAILED[@]}" -gt 0 ]; then
    echo "[!] Failed steps:"
    printf '  - %s\n' "${FAILED[@]}"
else
    echo "[+] All steps completed."
fi
echo
echo "[*] Please restart (or at minimum log out and back in) so that the docker"
echo "    group, PATH changes, prompt and aliases all take effect."

[ "${#FAILED[@]}" -eq 0 ]
}

main "$@"
