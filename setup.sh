#!/bin/bash
set -euo pipefail

# ============================================================================
# Stock Ubuntu -> Hyprland Desktop
#
# Target: Ubuntu 26.04 LTS (resolute). Works on any release the Hyprland PPA
# publishes for; the codename is resolved at runtime, never hardcoded.
#
#   ./setup.sh                 full run
#   ./setup.sh --configs-only  redeploy dotfiles + theme, install nothing
#   ./setup.sh --no-nvidia     skip the GPU driver step
#
# Hardware-specific VFIO/Looking-Glass/Windows-VM setup lives in a separate
# script: ./gpu-passthrough.sh
# ============================================================================

BOLD='\033[1m'; GREEN='\033[0;32m'; BLUE='\033[0;34m'; CYAN='\033[0;36m'
YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

info()    { echo -e "${BLUE}[INFO]${NC} $1"; }
success() { echo -e "${GREEN}[  OK]${NC} $1"; }
warn()    { echo -e "${YELLOW}[WARN]${NC} $1"; }
error()   { echo -e "${RED}[FAIL]${NC} $1"; }
step()    { echo -e "\n${CYAN}${BOLD}-- $1 --${NC}"; }

CONFIGS_ONLY=0
SKIP_NVIDIA=0
for arg in "$@"; do
    case "$arg" in
        --configs-only) CONFIGS_ONLY=1 ;;
        --no-nvidia)    SKIP_NVIDIA=1 ;;
        -h|--help) sed -n '3,16p' "$0"; exit 0 ;;
        *) error "Unknown option: $arg"; exit 1 ;;
    esac
done

CODENAME="$(. /etc/os-release && echo "$VERSION_CODENAME")"
RELEASE="$(. /etc/os-release && echo "$VERSION_ID")"

echo -e "${BOLD}${CYAN}"
echo "  H Y P R L A N D"
echo -e "${NC}"
echo -e "${BOLD}  Stock Ubuntu -> Hyprland Desktop${NC}"
echo -e "  Detected: Ubuntu $RELEASE ($CODENAME)\n"

# Does a command's output match a pattern? Use this instead of `cmd | grep -q`.
#
# Under `set -o pipefail` that pipeline is a trap. grep -q exits at the FIRST
# match, the still-running producer takes SIGPIPE, and the pipeline reports 141
# -- so a successful match reads as a failed test. It bites the slow hardware
# enumerators specifically (lspci, lsusb, dmidecode, udevadm, ufw): they are
# still walking the bus when grep has already found what it wanted.
#
# Worse than a clean break, it is a race, so the same line works on one machine
# and silently skips its step on another. That is exactly how a box with two
# NVIDIA cards ended up with no NVIDIA env vars in its Hyprland config, and how
# `elif ! lspci | grep -qi nvidia` could decide an NVIDIA machine had no GPU and
# skip the driver install entirely.
#
# Capturing the output first means no pipe, so nothing can be signalled.
out_matches() {
    local pattern="$1"; shift
    local output
    output="$("$@" 2>/dev/null || true)"
    grep -qiE -- "$pattern" <<<"$output"
}

# apt-get, not apt: stable CLI, no "unstable interface" warnings in scripts.
APT_GET=(sudo DEBIAN_FRONTEND=noninteractive apt-get -y
         -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

# Install only what is missing, so re-runs are fast and quiet.
apt_need() {
    local missing=()
    for p in "$@"; do
        dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q '^install ok installed$' \
            || missing+=("$p")
    done
    # A package this release's archive lacks (rofimoji on 25.10) is skipped
    # with a warning instead of failing the whole install; whatever calls it
    # already says so when it is missing.
    local available=() skipped=()
    for p in "${missing[@]}"; do
        if out_matches '^ *Candidate: [^(]' apt-cache policy "$p"; then
            available+=("$p")
        else
            skipped+=("$p")
        fi
    done
    [ ${#skipped[@]} -eq 0 ] || warn "not in this release's archive, skipped: ${skipped[*]}"
    missing=("${available[@]}")
    if [ ${#missing[@]} -eq 0 ]; then
        [ ${#skipped[@]} -gt 0 ] || info "already installed: $*"
    else
        info "installing: ${missing[*]}"
        "${APT_GET[@]}" install "${missing[@]}"
    fi
}

if [ "$CONFIGS_ONLY" = 1 ]; then
    warn "--configs-only: skipping every install step"
fi

# ---------------------------------------------------------------------------
if [ "$CONFIGS_ONLY" = 0 ]; then
step "1/10 - Repositories"
# ---------------------------------------------------------------------------
# The archive carries Hyprland, but a release or two behind. The PPA tracks
# upstream, which matters because the config in this repo uses syntax
# (windowrule v2 `match:`, the `gesture =` form) that older builds reject.
# Drop PPA entries left pointing at a PREVIOUS release. do-release-upgrade
# rewrites the archive sources but leaves a third-party .sources file naming
# the old codename, and that series no longer resolves -- so Hyprland is simply
# not available at upgrade time and the upgrade REMOVES it. That is not
# hypothetical: a 25.10 -> 26.04 upgrade here dropped hyprland outright because
# its PPA still said `questing`, which would have booted the machine to a
# display manager with no compositor behind it.
for stale in /etc/apt/sources.list.d/cppiber-ubuntu-hyprland-*.sources; do
    [ -e "$stale" ] || continue
    case "$stale" in
        *"-$CODENAME.sources") ;;
        *) sudo rm -f "$stale"
           warn "Removed stale Hyprland PPA entry: $(basename "$stale")" ;;
    esac
done

if [ -f "/etc/apt/sources.list.d/cppiber-ubuntu-hyprland-$CODENAME.sources" ]; then
    info "Hyprland PPA already configured for $CODENAME"
elif sudo add-apt-repository -y ppa:cppiber/hyprland 2>/dev/null; then
    success "Hyprland PPA added for $CODENAME"
else
    warn "Hyprland PPA has no $CODENAME series — falling back to the archive"
    warn "hyprland.lua needs Hyprland 0.57 or newer: check Hyprland --version afterwards"
fi

# Claude desktop app (Linux beta) comes from Anthropic's own apt repository, so
# it updates with the rest of the system -- the app does not update itself on
# Linux. The key is checked against the fingerprint Anthropic publishes before
# the repository is trusted: a wrong key would otherwise only surface later as
# NO_PUBKEY BAA929FF1A7ECACE, breaking `apt-get update` for everything.
# https://code.claude.com/docs/en/desktop-linux
CLAUDE_KEYRING=/usr/share/keyrings/claude-desktop-archive-keyring.asc
CLAUDE_KEY_FPR=31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE
CLAUDE_REPO_OK=0
if [ -f /etc/apt/sources.list.d/claude-desktop.list ] && [ -f "$CLAUDE_KEYRING" ]; then
    info "Claude desktop repository already configured"
    CLAUDE_REPO_OK=1
elif sudo curl -fsSLo "$CLAUDE_KEYRING" https://downloads.claude.ai/claude-desktop/key.asc \
     && out_matches "$CLAUDE_KEY_FPR" gpg --show-keys --with-colons "$CLAUDE_KEYRING"; then
    echo "deb [arch=amd64,arm64 signed-by=$CLAUDE_KEYRING] https://downloads.claude.ai/claude-desktop/apt/stable stable main" \
        | sudo tee /etc/apt/sources.list.d/claude-desktop.list >/dev/null
    success "Claude desktop repository added"
    CLAUDE_REPO_OK=1
else
    sudo rm -f "$CLAUDE_KEYRING"
    warn "Claude desktop signing key missing or fingerprint mismatch -- skipping the app"
fi

sudo dpkg --configure -a 2>/dev/null || true
sudo apt-get update

step "2/10 - Packages"
# -- Compositor and its immediate surroundings --
apt_need hyprland waybar kitty rofi wlogout gtklock \
         xdg-desktop-portal-hyprland xdg-desktop-portal-gtk \
         sway-notification-center swayosd swayidle \
         grim slurp swappy wl-clipboard cliphist wtype wf-recorder

# -- polkit agent --
# Without one, anything that needs authentication (mounting a disk in Thunar,
# GParted, virt-manager) fails silently with no prompt. Stock GNOME ships an
# agent; a bare Hyprland session does not.
# Preferred: mate-polkit. It is the maintained fork of polkit-gnome's GTK
# dialog (polkit-gnome 0.105 itself segfaults on 26.04), and it draws a far
# nicer prompt than hyprpolkitagent's Qt one. On 26.04 its agent sits at a
# predictable /usr/libexec path.
if apt-cache show mate-polkit >/dev/null 2>&1; then
    apt_need mate-polkit
    POLKIT_AGENT="/usr/libexec/polkit-mate-authentication-agent-1"
elif apt-cache show hyprpolkitagent >/dev/null 2>&1; then
    apt_need hyprpolkitagent
    POLKIT_AGENT="/usr/libexec/hyprpolkitagent"
else
    apt_need lxpolkit
    POLKIT_AGENT="/usr/bin/lxpolkit"
fi

# -- Idle, lock, night light, colour picker (all from the Hyprland PPA) --
# hypridle/hyprlock replace swayidle/gtklock when present; hyprland.lua and
# lock-screen fall back to the old pair, so a release without them still works.
for p in hypridle hyprlock hyprsunset hyprpicker; do
    if apt-cache show "$p" >/dev/null 2>&1; then apt_need "$p"; else warn "$p not available on $CODENAME"; fi
done

# -- What the menu, bar and capture tools call --
#   tesseract-ocr: copy text off the screen   zbar-tools: read QR codes
#   qrencode: share Wi-Fi as a QR code        rofimoji: emoji picker
#   python3-terminaltexteffects: the banner screensaver
#   python3-numpy: builds the mandala screensaver (with mpv, imagemagick below)
#   python3-pil: (with numpy) redraws the dot-hands wallpaper for the lock screen
#   ncal: the bar's calendar
#   power-profiles-daemon: power profiles (bar, menu, laptop AC/battery)
apt_need jq tesseract-ocr zbar-tools qrencode rofimoji ncal \
         python3-terminaltexteffects python3-numpy python3-pil power-profiles-daemon

# -- Desktop services and apps --
apt_need thunar thunar-volman tumbler pavucontrol \
         brightnessctl playerctl pamixer \
         gnome-keyring seahorse network-manager-gnome blueman \
         btop fastfetch mpv imagemagick ffmpeg \
         papirus-icon-theme fonts-jetbrains-mono fonts-font-awesome \
         git git-lfs gh curl wget flatpak timeshift \
         python3-pyatspi

# -- Toolchain (also covers building awww) --
apt_need build-essential pkg-config meson ninja-build cmake \
         python3-dev python3-venv python3-pip \
         libwayland-dev wayland-protocols liblz4-dev scdoc

# -- Claude desktop app (SUPER+C) --
# Its Recommends pull in qemu/ovmf/virtiofsd for the Cowork tab, which runs its
# tasks in a KVM guest. Cowork also opens /dev/vhost-vsock, and unlike /dev/kvm
# that node gets no logind ACL for the seated user -- only the kvm group works.
if [ "$CLAUDE_REPO_OK" = 1 ]; then
    apt_need claude-desktop
    if id -nG "$USER" | grep -qw kvm; then
        info "$USER already in kvm group"
    else
        sudo usermod -aG kvm "$USER"
        info "Added $USER to kvm group (re-login required for Claude's Cowork tab)"
    fi

    # Electron picks its secret store from XDG_CURRENT_DESKTOP and only knows
    # GNOME/KDE-style desktops; under Hyprland it falls back to basic_text, so
    # sign-ins never persist. This wrapper shadows /usr/bin/claude-desktop on
    # PATH, which covers the SUPER+C bind, the rofi entry and claude:// links.
    sudo tee /usr/local/bin/claude-desktop >/dev/null <<'CLAUDEEOF'
#!/bin/sh
# Installed by setup.sh: use GNOME Keyring, not plaintext, for app secrets.
exec /usr/bin/claude-desktop --password-store=gnome-libsecret "$@"
CLAUDEEOF
    sudo chmod 0755 /usr/local/bin/claude-desktop
    info "Claude desktop set to store secrets in GNOME Keyring"
fi

success "Packages installed"

# Backlight control via brightnessctl/swayosd needs video group membership.
if id -nG "$USER" | grep -qw video; then
    info "$USER already in video group"
else
    sudo usermod -aG video "$USER"
    info "Added $USER to video group (re-login required for backlight keys)"
fi

step "3/10 - Razer hardware support"
# This repo's reference machine is a Razer Blade. openrazer drives the
# per-key RGB and fan control; harmless to skip elsewhere.
if out_matches 'Razer' lsusb || out_matches razer sudo dmidecode -s system-manufacturer; then
    apt_need openrazer-meta python3-openrazer
    sudo usermod -aG plugdev "$USER" 2>/dev/null || true
    success "OpenRazer installed"
else
    info "No Razer hardware detected, skipping"
fi

step "4/10 - NVIDIA driver"
if [ "$SKIP_NVIDIA" = 1 ]; then
    info "--no-nvidia given, skipping"
elif ! out_matches 'nvidia' lspci; then
    info "No NVIDIA GPU detected, skipping"
else
    # Prefer the DISTRO-SIGNED prebuilt modules over DKMS. They survive
    # Secure Boot, and they do not need rebuilding on every kernel bump —
    # which is what silently breaks a DKMS setup after an unattended upgrade.
    #
    # We take the `-open` flavour, which is what ubuntu-drivers steers every
    # supported GPU to from driver 560 onward. One caveat worth knowing:
    # NVIDIA's open modules only implement Run Time D3 power gating on
    # Ampere and newer. On a pre-Ampere laptop `-open` therefore costs you
    # dGPU power-down and battery life, and the proprietary flavour (same
    # number, no `-open` suffix) is the better choice.
    # Which flavour: `-open` or proprietary. This is a per-SYSTEM choice, not a
    # per-card one, so one unsupported GPU decides it for the whole machine.
    #
    # The open modules need a GPU System Processor, which exists only on Turing
    # and newer. A Volta card is not merely slower under `-open`, it is GONE:
    #   NVRM: The NVIDIA GPU 0000:42:00.0 (PCI ID: 10de:1d81) installed in this
    #   NVRM: system is not supported by open nvidia.ko because it does not
    #   NVRM: include the required GPU System Processor (GSP).
    # That is a real machine here: installing `-open` silently took a Titan V
    # off the bus while leaving its RTX 4090 working, so nothing looked broken.
    #
    # Turing device ids start at 0x1e00, so anything below that predates GSP.
    # The old check only warned, and only matched 0x1e/0x1f -- which is Turing
    # itself, the first generation that DOES work.
    NV_FLAVOUR="-open"
    NV_IDS="$(lspci -nn 2>/dev/null | grep -iE 'vga|3d controller' \
              | grep -oiP '10de:\K[0-9a-f]{4}' || true)"
    NV_LEGACY=""
    for nv_id in $NV_IDS; do
        if [ "$((16#$nv_id))" -lt "$((16#1e00))" ]; then
            NV_FLAVOUR=""
            NV_LEGACY="$nv_id"
            warn "Pre-Turing NVIDIA GPU present (10de:$nv_id) — it has no GSP, so"
            warn "the open modules cannot drive it. Using the proprietary flavour."
            break
        fi
    done

    # An operator pin always wins. It exists because "newest" and "supports
    # every card in this box" are not the same question, and only a human knows
    # which matters here. Set it in /etc/nvidia-branch-pin (just the number) or
    # pass NVIDIA_BRANCH=580 in the environment.
    NV_PIN="${NVIDIA_BRANCH:-}"
    [ -z "$NV_PIN" ] && [ -r /etc/nvidia-branch-pin ] \
        && NV_PIN="$(tr -cd '0-9' < /etc/nvidia-branch-pin)"

    # `|| true` because this pipeline ends in `head -1`: head exits after the
    # first line, grep takes SIGPIPE, and under `set -o pipefail` the
    # substitution reports 141 -- which `set -e` turns into an abort of the
    # whole script, on a line that actually succeeded. Same trap as the
    # detection helper above, and it is a race, so it fails on some machines
    # and not others. The empty-result path below is the real fallback.
    NV_VER=$(ubuntu-drivers devices 2>/dev/null \
             | awk '/recommended/ {print $3}' | grep -oP 'nvidia-driver-\K[0-9]+' | head -1 || true)

    if [ -n "$NV_PIN" ]; then
        info "Driver branch pinned to $NV_PIN (was recommending ${NV_VER:-none})"
        NV_VER="$NV_PIN"
    elif [ -n "$NV_LEGACY" ]; then
        # ubuntu-drivers recommends for the BEST card in the machine, so on a
        # mixed box it happily suggests a branch that has dropped the oldest
        # one. NVIDIA retires an architecture from new branches entirely, not
        # just from the open modules: a Titan V (10de:1d81) works on 580 and is
        # refused by 595 with "NVRM: ignoring the legacy GPU", proprietary
        # flavour included. Nothing in apt metadata exposes that, so warn
        # rather than guess, and check the result below.
        warn "10de:$NV_LEGACY is legacy hardware. ubuntu-drivers recommends"
        warn "$NV_VER for the newest card in this machine, which may refuse it."
        warn "If the card disappears from nvidia-smi, pin an older branch:"
        warn "  echo 580 | sudo tee /etc/nvidia-branch-pin && ./setup.sh"
    fi
    if [ -z "$NV_VER" ]; then
        NV_VER=$(apt-cache search --names-only '^nvidia-driver-[0-9]+-open$' \
                 | grep -oP 'nvidia-driver-\K[0-9]+' | sort -n | tail -1)
    fi

    if [ -z "$NV_VER" ]; then
        warn "Could not determine an NVIDIA driver version — install manually"
    elif nvidia-smi &>/dev/null && [ "$(nvidia-smi --query-gpu=driver_version --format=csv,noheader | cut -d. -f1)" = "$NV_VER" ]; then
        info "nvidia-driver-$NV_VER already active"
    else
        info "Installing nvidia-driver-$NV_VER$NV_FLAVOUR (signed prebuilt modules)"
        # Not the -edge variant: it tracks the HWE *edge* kernel series, not the
        # linux-generic-hwe kernel that is installed, and sort -V put it last. On
        # pile (2026-09-24) the kernel moved to 7.0.0-34 while the edge metapackage
        # stayed at -31, so the new kernel booted with no nvidia.ko at all: firmware
        # framebuffer resolution and "couldn't communicate with the NVIDIA driver".
        HWE=$(apt-cache search --names-only "^linux-modules-nvidia-$NV_VER$NV_FLAVOUR-generic-hwe-" \
              | awk '{print $1}' | grep -v -- '-edge$' | sort -V | tail -1)
        apt_need "nvidia-driver-$NV_VER$NV_FLAVOUR" ${HWE:+"$HWE"}
        # Pin them manual: if the metapackage is only ever pulled in as a
        # dependency, a later `apt autoremove` will quietly rip the driver out.
        sudo apt-mark manual "nvidia-driver-$NV_VER$NV_FLAVOUR" ${HWE:+"$HWE"} >/dev/null
        success "nvidia-driver-$NV_VER$NV_FLAVOUR installed and pinned"
    fi

    # Machines set up before the -edge fix above still carry that metapackage:
    # swap each one for the kernel series actually installed.
    for EDGE in $(dpkg-query -W -f='${Package} ${Status}\n' 'linux-modules-nvidia-*-generic-hwe-*-edge' 2>/dev/null \
                  | awk '/ install ok installed$/ {print $1}'); do
        info "Replacing $EDGE with ${EDGE%-edge} (the -edge metapackage follows a different kernel series)"
        apt_need "${EDGE%-edge}"
        sudo apt-mark manual "${EDGE%-edge}" >/dev/null
        sudo apt-get remove -y "$EDGE" </dev/null >/dev/null && success "Removed $EDGE"
    done

    # Did every card survive? A driver that has retired an architecture does
    # not fail to install, and does not fail to load -- it brings up the cards
    # it still supports and ignores the rest with one line in dmesg. The result
    # is a machine that looks fine and is quietly missing a GPU. Only compare
    # when the running driver matches the installed one, so this stays silent
    # while a reboot is pending.
    NV_RUNNING="$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1 || true)"
    if [ -n "$NV_RUNNING" ] && [ "${NV_RUNNING%%.*}" = "$NV_VER" ]; then
        NV_ON_BUS="$(printf '%s\n' "$NV_IDS" | grep -c . || true)"
        NV_SEEN="$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | grep -c . || true)"
        if [ "$NV_SEEN" -lt "$NV_ON_BUS" ]; then
            warn "$NV_ON_BUS NVIDIA GPUs on the PCI bus but the driver only sees $NV_SEEN."
            warn "Driver $NV_VER has probably retired one of them. Check:"
            warn "  sudo dmesg | grep -i 'NVRM.*legacy'"
            warn "Then pin a branch that still supports it:"
            warn "  echo <branch> | sudo tee /etc/nvidia-branch-pin && ./setup.sh"
        fi
    fi

    # DRM modeset is mandatory for Wayland on NVIDIA; fbdev gives a working
    # console and avoids a black screen between GRUB and the compositor.
    if [ ! -f /etc/modprobe.d/nvidia-drm.conf ] || ! grep -q 'modeset=1' /etc/modprobe.d/nvidia-drm.conf; then
        echo 'options nvidia-drm modeset=1 fbdev=1' | sudo tee /etc/modprobe.d/nvidia-drm.conf >/dev/null
        sudo update-initramfs -u
        success "nvidia-drm modeset=1 fbdev=1 configured"
    else
        info "nvidia-drm modeset already configured"
    fi
fi

step "5/10 - Node.js 22"
if command -v node &>/dev/null && node -v | grep -q '^v22'; then
    info "Node.js $(node -v) already installed"
else
    curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -
    apt_need nodejs
fi
success "Node.js $(node -v 2>/dev/null || echo pending) ready"

step "6/10 - Fonts"
FONT_DIR="$HOME/.local/share/fonts"
if ls "$FONT_DIR"/JetBrainsMonoNerd* &>/dev/null; then
    info "JetBrainsMono Nerd Font already installed"
else
    mkdir -p "$FONT_DIR"
    NERD_VERSION="v3.4.0"
    curl -fsSL "https://github.com/ryanoasis/nerd-fonts/releases/download/${NERD_VERSION}/JetBrainsMono.tar.xz" \
        -o /tmp/JetBrainsMono.tar.xz
    tar -xf /tmp/JetBrainsMono.tar.xz -C "$FONT_DIR"
    rm -f /tmp/JetBrainsMono.tar.xz
    fc-cache -f
    success "JetBrainsMono Nerd Font installed"
fi

step "7/10 - GTK theme"
if [ -d "$HOME/.themes/Dracula" ]; then
    info "Dracula GTK theme already present"
else
    git clone --depth 1 https://github.com/dracula/gtk.git "$HOME/.themes/Dracula"
    success "Dracula GTK theme installed"
fi
if [ -d "$HOME/.icons/Dracula" ]; then
    info "Dracula icon theme already present"
else
    git clone --depth 1 https://github.com/m4thewz/dracula-icons.git /tmp/dracula-icons
    mkdir -p "$HOME/.icons/Dracula"
    cp -r /tmp/dracula-icons/* "$HOME/.icons/Dracula/"
    rm -rf /tmp/dracula-icons
    success "Dracula icon theme installed"
fi

fi  # end CONFIGS_ONLY guard

# ---------------------------------------------------------------------------
step "8/10 - Configuration files"
# ---------------------------------------------------------------------------
declare -A CONFIG_MAP=(
    ["configs/hypr/hyprland.lua"]="$HOME/.config/hypr/hyprland.lua"
    ["configs/waybar/config.jsonc"]="$HOME/.config/waybar/base.jsonc"
    ["configs/waybar/style.css"]="$HOME/.config/waybar/style.css"
    ["configs/kitty/kitty.conf"]="$HOME/.config/kitty/kitty.conf"
    ["configs/rofi/config.rasi"]="$HOME/.config/rofi/config.rasi"
    ["configs/mako/config"]="$HOME/.config/mako/config"
    ["configs/wlogout/layout"]="$HOME/.config/wlogout/layout"
    ["configs/wlogout/style.css"]="$HOME/.config/wlogout/style.css"
    ["configs/gtklock/style.css"]="$HOME/.config/gtklock/style.css"
    ["configs/swaync/config.json"]="$HOME/.config/swaync/config.json"
    ["configs/swaync/style.css"]="$HOME/.config/swaync/style.css"
    ["configs/hypr/hypridle.conf"]="$HOME/.config/hypr/hypridle.conf"
    ["configs/hypr/hyprlock.conf"]="$HOME/.config/hypr/hyprlock.conf"
    ["configs/desktop-menu/menu.json"]="$HOME/.config/desktop-menu/menu.json"
)
# GTK settings.ini, kitty/rofi/btop/swayosd colours and every palette.css are
# rendered from the theme further down, not copied.

for src in "${!CONFIG_MAP[@]}"; do
    dest="${CONFIG_MAP[$src]}"
    mkdir -p "$(dirname "$dest")"
    cp "$SCRIPT_DIR/$src" "$dest"
    info "-> $dest"
done
# A machine that wants its own lock screen or idle timers keeps them in
# hyprlock-local.conf / hypridle-local.conf: lock-screen and hyprland.lua
# use those instead when present, and this script never writes them.
for f in hyprlock-local.conf hypridle-local.conf; do
    [ -f "$HOME/.config/hypr/$f" ] && info "-> ~/.config/hypr/$f (machine-local, kept; used instead)"
done

# How long before the screensaver, before the lock, and before a locked screen
# goes dark is a machine's own choice: hypridle.conf sources this file for the
# delays. Created once,
# never rewritten.
IDLE_LOCAL="$HOME/.config/hypr/idle-local.conf"
if [ -f "$IDLE_LOCAL" ]; then
    info "-> ~/.config/hypr/idle-local.conf (kept, not overwritten)"
else
    cat > "$IDLE_LOCAL" <<'IDLEEOF'
# This machine's idle delays, in seconds of no input. setup.sh created this
# file once and will not touch it again. hypridle reads it when it starts:
# log out and in, or `pkill -x hypridle; hyprctl dispatch exec hypridle`.

# the screensaver comes on
$screensaver_after = 120
# the screen locks and goes dark
$lock_after = 3600
# a locked screen goes dark again after this long without input
$blank_locked_after = 60
IDLEEOF
    info "-> ~/.config/hypr/idle-local.conf (created: screensaver at 2 min, lock at 60, dark when locked at 1)"
fi

# waybar reads config.jsonc, which here is a machine-local stub that includes
# base.jsonc (the file above). waybar gives the including file precedence and
# merges module by module, so a machine can override one option of one module
# (a narrow laptop panel dropping the SSID and IP from the network module) and
# still take every other change a redeploy brings. Created once, never
# rewritten. A config.jsonc that does not mention base.jsonc is the old
# full copy that this stub replaced; it was always identical to the repo's.
# base.jsonc must stay a single object, not the one-bar `[{ ... }]` array it
# used to be: waybar cannot merge an array into the including object and
# then draws an empty bar.
WAYBAR_LOCAL="$HOME/.config/waybar/config.jsonc"
if [ -f "$WAYBAR_LOCAL" ] && grep -q 'waybar/base.jsonc' "$WAYBAR_LOCAL"; then
    info "-> ~/.config/waybar/config.jsonc (kept, not overwritten)"
else
    cat > "$WAYBAR_LOCAL" <<WBEOF
{
    // Machine-local waybar overrides. setup.sh created this once and will not
    // touch it again; base.jsonc is the one it keeps current. Anything set
    // here wins over base.jsonc, one option at a time, e.g.
    //   "network": { "format-wifi": "\udb81\udda9 {bandwidthDownBytes}" }
    "include": ["$HOME/.config/waybar/base.jsonc"]
}
WBEOF
    info "-> ~/.config/waybar/config.jsonc (created)"
fi

# The bar's model dots (gpu-service) read this machine's servers from a file.
# Seeded when a local model's unit is installed, never rewritten.
GPU_SERVICES="$HOME/.config/gpu-services.conf"
if [ -f "$GPU_SERVICES" ]; then
    info "-> ~/.config/gpu-services.conf (kept, not overwritten)"
else
    MODEL_UNIT=$(sed -n 's/^VOICE_ASSISTANT_LOCAL_UNIT=//p' "$HOME/.config/voice-assistant/env" 2>/dev/null | tail -1 || true)
    MODEL_UNIT="${MODEL_UNIT:-qwen38.service}"
    MODEL_FILE="$HOME/.config/systemd/user/$MODEL_UNIT"
    if [ -f "$MODEL_FILE" ]; then
        MODEL_NAME="${MODEL_UNIT%.service}"
        MODEL_PORT=$(grep -oE -- '--port[ =][0-9]+' "$MODEL_FILE" | grep -oE '[0-9]+' | tail -1 || true)
        MODEL_PORT="${MODEL_PORT:-8081}"   # what voice-llm and llm-serve use
        # The largest card is the one a model is put on.
        MODEL_GPU=""
        if SMI=$(nvidia-smi --query-gpu=memory.total,index,name --format=csv,noheader,nounits 2>/dev/null); then
            MODEL_GPU=$(sort -t, -k1 -nr <<<"$SMI" | awk -F', ' 'NR==1 {gsub(/NVIDIA |GeForce | Laptop GPU/, "", $3); print $2 "|" $3}')
        fi
        {
            echo "# name|systemd user unit|port of its /health|GPU index|label on the bar|GPU's name"
            if [ -n "$MODEL_GPU" ]; then
                echo "$MODEL_NAME|$MODEL_UNIT|$MODEL_PORT|${MODEL_GPU%%|*}|${MODEL_NAME^}|${MODEL_GPU#*|}"
            else
                echo "$MODEL_NAME|$MODEL_UNIT|$MODEL_PORT||${MODEL_NAME^}|GPU"
            fi
        } > "$GPU_SERVICES"
        info "-> ~/.config/gpu-services.conf (created: a dot for $MODEL_NAME on the bar)"
    fi
fi

# Hyprland toggles (hypr-toggle copies one into ~/.local/state to switch it on).
mkdir -p "$HOME/.config/hypr/toggles"
cp "$SCRIPT_DIR"/configs/hypr/toggles/*.lua "$HOME/.config/hypr/toggles/"
info "-> ~/.config/hypr/toggles/ ($(ls "$SCRIPT_DIR"/configs/hypr/toggles | wc -l) toggles)"

# The screensaver's art is meant to be replaced, so it is only seeded.
if [ ! -f "$HOME/.config/screensaver/banner.txt" ]; then
    mkdir -p "$HOME/.config/screensaver"
    cp "$SCRIPT_DIR/configs/screensaver/banner.txt" "$HOME/.config/screensaver/banner.txt"
fi

# A screen with a backlight (a laptop panel) gets a brightness slider in the
# quick-settings panel; desktops would only get an error row.
# Prefer the panel's own controller (raw/platform) over a firmware stand-in
# such as acpi_video0, which on hybrid laptops is listed first and does nothing.
BACKLIGHT_DEV=""
for t in raw platform firmware; do
    for d in /sys/class/backlight/*; do
        [ -e "$d/type" ] && [ "$(cat "$d/type")" = "$t" ] && { BACKLIGHT_DEV=$(basename "$d"); break 2; }
    done
done
if [ -n "$BACKLIGHT_DEV" ]; then
    python3 - "$HOME/.config/swaync/config.json" "$BACKLIGHT_DEV" <<'PYEOF'
import json, sys
p, dev = sys.argv[1], sys.argv[2]
c = json.load(open(p))
w = c["widgets"]
if "backlight" not in w:
    w.insert(w.index("volume") + 1, "backlight")
c["widget-config"]["backlight"] = {"label": "󰃠", "device": dev}
json.dump(c, open(p, "w"), indent=2, ensure_ascii=False)
PYEOF
    info "-> quick settings: brightness slider for $BACKLIGHT_DEV"
fi

mkdir -p "$HOME/.local/share/rofi/themes"
cp "$SCRIPT_DIR/configs/rofi/spotlight-dark.rasi" "$HOME/.local/share/rofi/themes/spotlight-dark.rasi"
info "-> ~/.local/share/rofi/themes/spotlight-dark.rasi"

# wlogout's CSS references icons by absolute path; GTK will not expand ~.
sed -i "s|/HOME_DIR|$HOME|g" "$HOME/.config/wlogout/style.css"

# -- Machine-local Hyprland environment -------------------------------------
# Kept in its own file so a config redeploy never clobbers GPU-specific tuning.
ENV_LOCAL="$HOME/.config/hypr/env-local.lua"
DRM_CARDS=""
for card in /dev/dri/card*; do
    [ -e "$card" ] || continue
    out_matches 'platform-simple-framebuffer' udevadm info "$card" && continue
    DRM_CARDS="${DRM_CARDS:+$DRM_CARDS:}$card"
done

cat > "$ENV_LOCAL" <<EOF
-- Generated by setup.sh from this machine's hardware, on every run. Do not
-- edit: a machine's own settings go in local.lua, which is never rewritten.
-- DRM devices detected: $DRM_CARDS
hl.env("WLR_DRM_DEVICES", "$DRM_CARDS")
EOF

if out_matches 'nvidia' lspci; then
    cat >> "$ENV_LOCAL" <<'ENVEOF'

-- NVIDIA
hl.env("GBM_BACKEND", "nvidia-drm")
hl.env("__GLX_VENDOR_LIBRARY_NAME", "nvidia")
hl.env("LIBVA_DRIVER_NAME", "nvidia")
ENVEOF
    info "NVIDIA env vars written"
elif out_matches 'intel.*graphics' lspci; then
    cat >> "$ENV_LOCAL" <<'ENVEOF'

-- Intel
hl.env("LIBVA_DRIVER_NAME", "iHD")
ENVEOF
    info "Intel env vars written"
fi

cat >> "$ENV_LOCAL" <<'ENVEOF'

-- Wayland-native application hints
hl.env("MOZ_ENABLE_WAYLAND", "1")
hl.env("MOZ_DBUS_REMOTE", "1")
hl.env("GDK_BACKEND", "wayland,x11")
hl.env("SDL_VIDEODRIVER", "wayland")
hl.env("CLUTTER_BACKEND", "wayland")
hl.env("QT_QPA_PLATFORM", "wayland;xcb")
hl.env("ELECTRON_OZONE_PLATFORM_HINT", "auto")
ENVEOF
info "-> ~/.config/hypr/env-local.lua"
success "Config files deployed"

# ---------------------------------------------------------------------------
step "9/10 - Helper scripts and session wiring"
# ---------------------------------------------------------------------------
mkdir -p "$HOME/.local/bin"
for script in "$SCRIPT_DIR"/scripts/*; do
    [ -f "$script" ] || continue
    install -m 0755 "$script" "$HOME/.local/bin/$(basename "$script")"
    info "-> ~/.local/bin/$(basename "$script")"
done
# The lock screen's background, from the current wallpaper (wallpaper-set
# keeps it current from now on).
"$HOME/.local/bin/lock-background" && info "-> ~/.local/state/desktop-theme/lock-background"

# Hyprland, unlike GNOME, is not started through a login shell, so ~/.profile
# never runs and ~/.local/bin is missing from PATH: a terminal answers
# "command not found" for claude and for every script above. ~/.bashrc puts it
# back, appended once; the case guard keeps PATH from growing in nested shells.
if ! grep -qF '*":$HOME/.local/bin:"*)' "$HOME/.bashrc" 2>/dev/null; then
    cat >> "$HOME/.bashrc" <<'BASHRCEOF'

# Hyprland, unlike GNOME, is not started through a login shell, so ~/.profile
# never runs and ~/.local/bin (claude, desktop-theme, ...) is missing from PATH.
case ":$PATH:" in
    *":$HOME/.local/bin:"*) ;;
    *) PATH="$HOME/.local/bin:$PATH" ;;
esac
BASHRCEOF
    info "-> ~/.bashrc puts ~/.local/bin on PATH"
fi

# -- Theme ------------------------------------------------------------------
# Themes are omarchy-format directories (colors.toml + optional backgrounds/).
# This repo ships dracula; `desktop-theme sync` (or the menu) adds omarchy's
# whole collection. Templates are rendered into every app's config here and on
# each theme change, so this is also what puts palette.css, kitty's colours,
# rofi's colours etc. in place on a fresh machine.
THEME_SHARE="$HOME/.local/share/desktop-theme"
mkdir -p "$THEME_SHARE/themes" "$THEME_SHARE/templates"
# A shipped theme is replaced whole, so a wallpaper this repo has dropped
# leaves the machine too.
for t in "$SCRIPT_DIR"/themes/*/; do rm -rf "$THEME_SHARE/themes/$(basename "$t")"; done
cp -r "$SCRIPT_DIR"/themes/. "$THEME_SHARE/themes/"
rm -f "$THEME_SHARE"/templates/*.tpl
cp "$SCRIPT_DIR"/configs/theme/templates/*.tpl "$THEME_SHARE/templates/"
"$HOME/.local/bin/desktop-theme" reapply -q \
    && info "-> theme '$("$HOME/.local/bin/desktop-theme" current)' rendered ($(ls "$THEME_SHARE/templates" | wc -l) templates)" \
    || warn "desktop-theme could not render the theme"
# If the wallpaper on show was one of those, the theme's first takes its place.
WALLPAPER_LINK="${XDG_STATE_HOME:-$HOME/.local/state}/desktop-theme/wallpaper"
if [ -L "$WALLPAPER_LINK" ] && [ ! -e "$WALLPAPER_LINK" ]; then
    FIRST_WALLPAPER=$("$HOME/.local/bin/desktop-theme" wallpapers 2>/dev/null | head -1)
    if [ -n "$FIRST_WALLPAPER" ]; then
        "$HOME/.local/bin/wallpaper-set" "$FIRST_WALLPAPER" >/dev/null 2>&1
        info "-> wallpaper: $(basename "$FIRST_WALLPAPER") (the one on show is no longer shipped)"
    fi
fi

# btop picks its colours from the rendered theme file.
BTOP_CONF="$HOME/.config/btop/btop.conf"
mkdir -p "$(dirname "$BTOP_CONF")"
if [ -f "$BTOP_CONF" ] && grep -q '^color_theme' "$BTOP_CONF"; then
    sed -i 's|^color_theme = .*|color_theme = "desktop"|' "$BTOP_CONF"
else
    echo 'color_theme = "desktop"' >> "$BTOP_CONF"
fi

# Razer per-key RGB: a calm warm-white backlight, and the CapsLock key turns
# red while caps-sudo has passwordless sudo armed. Wired here rather than in
# the Razer step because the unit runs ~/.local/bin/keyboard-ambient, which
# only exists after the install loop above.
#
# keyboard-fire is the same repo's flame effect. Only one process may own the
# key matrix, so the two units Conflict=; ambient is the default because it is
# readable at night without the motion. `systemctl --user enable --now
# keyboard-fire` brings the flames back.
AMBIENT_UNIT="$SCRIPT_DIR/caps-sudo/indicator/razer/keyboard-ambient.service"
if [ "$CONFIGS_ONLY" = 0 ] && [ -f "$AMBIENT_UNIT" ] && \
   { out_matches 'Razer' lsusb || out_matches razer sudo dmidecode -s system-manufacturer; }; then
    mkdir -p "$HOME/.config/systemd/user"
    install -m 0644 "$AMBIENT_UNIT" "$HOME/.config/systemd/user/keyboard-ambient.service"
    systemctl --user daemon-reload 2>/dev/null || true
    systemctl --user disable --now keyboard-fire.service 2>/dev/null || true
    if systemctl --user enable --now keyboard-ambient.service 2>/dev/null; then
        info "-> keyboard-ambient.service (CapsLock lights red while sudo is armed)"
    else
        warn "Could not start keyboard-ambient.service (is openrazer-daemon running?)"
    fi
fi

# Voice assistant. The waybar config ships a custom/voice module, so without
# this unit that module renders permanently empty on a fresh install. The
# project itself is a separate repo (it carries its own venv and a ~300MB ONNX
# model) and is deliberately NOT vendored here -- clone it to ~/voice-assistant
# and this step picks it up. Absent, we skip silently.
# The unit ships WITH that project, not here — keeping a second copy in this
# repo just means the two drift, and the stale one wins whenever setup.sh runs.
VOICE_UNIT="$HOME/voice-assistant/voice-assistant.service"
if [ "$CONFIGS_ONLY" = 0 ] && [ -f "$VOICE_UNIT" ] && [ -x "$HOME/.local/bin/voice-assistant" ]; then
    mkdir -p "$HOME/.config/systemd/user"
    install -m 0644 "$VOICE_UNIT" "$HOME/.config/systemd/user/voice-assistant.service"
    systemctl --user daemon-reload 2>/dev/null || true
    if systemctl --user enable --now voice-assistant.service 2>/dev/null; then
        info "-> voice-assistant.service"
    else
        warn "Could not start voice-assistant.service (check: journalctl --user -u voice-assistant)"
    fi
elif [ -f "$VOICE_UNIT" ] && [ ! -x "$HOME/.local/bin/voice-assistant" ]; then
    info "voice-assistant not installed — skipping its unit (waybar's voice module stays idle)"
fi

# A new screensaver banner every week, drawn by Claude (screensaver-refresh).
# Opt-in: the units are installed but the timer is never enabled here, since
# it spends Claude usage and needs Claude Code signed in. Left as it is when
# already enabled.
mkdir -p "$HOME/.config/systemd/user"
for u in screensaver-refresh.service screensaver-refresh.timer; do
    install -m 0644 "$SCRIPT_DIR/configs/screensaver/$u" "$HOME/.config/systemd/user/$u"
done
systemctl --user daemon-reload 2>/dev/null || true
if systemctl --user is-enabled --quiet screensaver-refresh.timer 2>/dev/null; then
    info "-> screensaver-refresh.timer (enabled: a new banner every week)"
elif [ -x "$HOME/.local/bin/claude" ] || command -v claude >/dev/null; then
    info "Weekly Claude-drawn screensaver banner, off: systemctl --user enable --now screensaver-refresh.timer"
fi

# The screensaver itself: the mandala (mandala/README.md), installed where
# `screensaver` looks for it. Its words are this machine's own, seeded once
# and never rewritten. The shader is built here because the first build takes
# a minute (the lettering's distance field); later ones reuse it. Without
# numpy or ImageMagick nothing is built, and `screensaver` falls back to the
# terminal banner.
MANDALA_DIR="$HOME/.local/share/hypr-mandala"
mkdir -p "$MANDALA_DIR" "$HOME/.config/screensaver"
cp -r "$SCRIPT_DIR"/mandala/. "$MANDALA_DIR/"
WORDS="$HOME/.config/screensaver/words"
if [ ! -f "$WORDS" ]; then
    printf '%s\n' "# The screensaver's words: the great word, then the small line under it." \
        "HYPRLAND" "ON UBUNTU" > "$WORDS"
fi
if python3 -c 'import numpy' 2>/dev/null && command -v magick >/dev/null; then
    info "Building the mandala screensaver (about a minute the first time)..."
    if python3 "$MANDALA_DIR/mandala.py" build >/dev/null 2>&1; then
        info "-> ~/.local/share/hypr-mandala (its words: ~/.config/screensaver/words)"
    else
        warn "The mandala screensaver did not build; the terminal banner is used instead"
    fi
else
    warn "numpy or ImageMagick missing: the mandala is not built; the terminal banner is used instead"
fi

# AppArmor parser concurrency cap. apparmor_parser defaults to -j nproc, and the
# 5.0.x parser shipped with 26.04 corrupts its heap above ~12 parallel jobs: the
# workers SIGABRT and the parent then blocks forever on dead children, at 0% CPU.
# On a 32-thread machine this hung the release upgrade's apparmor.postinst for
# 82 minutes and cascaded into a half-configured system. Cap it before it can
# ever run. Harmless on small machines; jobs=8 parses the full profile set in
# ~2s on a 64-thread box. Ubuntu bug worth filing; this is the workaround.
if ! grep -qE '^jobs=' /etc/apparmor/parser.conf 2>/dev/null; then
    sudo mkdir -p /etc/apparmor
    echo 'jobs=8' | sudo tee -a /etc/apparmor/parser.conf >/dev/null
    info "Capped apparmor_parser to 8 jobs (parallel-parse hang on many-core CPUs)"
fi

# Record which polkit agent to launch, so hyprland.lua can stay generic.
#
# POLKIT_AGENT is only set by the package step, which --configs-only skips, so
# the fallback list below has to be able to find an agent on its own. It has to
# include mate-polkit for that reason: it is the PREFERRED agent, installed
# above, and leaving it out of this list meant a redeploy on a machine that
# already had it wrote an empty file and warned that no agent existed. Order
# matches the install preference.
mkdir -p "$HOME/.config/hypr"
POLKIT_CANDIDATES=(
    "${POLKIT_AGENT:-}"
    /usr/libexec/polkit-mate-authentication-agent-1
    /usr/lib/mate-polkit/polkit-mate-authentication-agent-1
    /usr/libexec/hyprpolkitagent
    /usr/bin/lxpolkit
)
POLKIT_FOUND=""
for agent in "${POLKIT_CANDIDATES[@]}"; do
    [ -n "$agent" ] && [ -x "$agent" ] && { POLKIT_FOUND="$agent"; break; }
done
if [ -n "$POLKIT_FOUND" ]; then
    cat > "$HOME/.config/hypr/polkit-local.lua" <<EOF
-- Generated by setup.sh: the polkit agent this machine has. Do not edit.
hl.on("hyprland.start", function()
    hl.exec_cmd("$POLKIT_FOUND")
end)
EOF
    info "Polkit agent: $POLKIT_FOUND"
else
    echo "-- Generated by setup.sh: no polkit agent was found. Do not edit." \
        > "$HOME/.config/hypr/polkit-local.lua"
    warn "No polkit agent found — authentication prompts will not appear"
fi
info "-> ~/.config/hypr/polkit-local.lua"

# local.lua holds what only a human knows about this machine, so it is created
# once and never rewritten. A config redeploy that silently reverted such a fix
# is what motivated it.
HYPR_LOCAL_LUA="$HOME/.config/hypr/local.lua"
if [ -f "$HYPR_LOCAL_LUA" ]; then
    info "-> ~/.config/hypr/local.lua (kept, not overwritten)"
else
    cat > "$HYPR_LOCAL_LUA" <<'LOCALLUAEOF'
-- Machine-local Hyprland overrides, in Lua. Loaded last, so anything here
-- beats the shared config. setup.sh creates this file once and never
-- overwrites it.
--
-- Example -- needed when the display hangs off one of several GPUs, where
-- hardware cursor planes fail with "Backend requires blit, but cursor blit
-- failed" and the screen appears to freeze:
--
-- hl.config({ cursor = { no_hardware_cursors = true } })
LOCALLUAEOF
    info "-> ~/.config/hypr/local.lua (created)"
fi

# Hyprland reads only Lua since 0.57. Earlier runs of this script left the old
# hyprlang files beside the Lua ones; the three it generated itself go. A
# hand-edited local.conf is left alone and only pointed out.
for f in hyprland.conf env-local.conf polkit-local.conf; do
    if [ -f "$HOME/.config/hypr/$f" ]; then
        rm -f "$HOME/.config/hypr/$f"
        info "Removed ~/.config/hypr/$f (old config format, no longer read)"
    fi
done
[ -f "$HOME/.config/hypr/local.conf" ] && \
    warn "~/.config/hypr/local.conf is no longer read: move anything you still need into local.lua"

if [ "$CONFIGS_ONLY" = 0 ]; then
    # swaync owns org.freedesktop.Notifications. mako arrives as a dependency of
    # some Wayland metapackages and will fight it for the bus name.
    systemctl --user mask mako.service 2>/dev/null \
        && info "Masked mako.service (swaync is the notification daemon)" || true

    # Same problem one layer up: hyprpolkitagent ships an ENABLED user unit and
    # would grab org.freedesktop.PolicyKit1.AuthenticationAgent before
    # polkit-local.lua's start hook runs, so the Qt prompt would win the race
    # even though mate-polkit is the configured agent. Only mask it when
    # mate-polkit is the one we actually picked.
    case "${POLKIT_AGENT:-}" in
        *polkit-mate-authentication-agent-1)
            systemctl --user mask hyprpolkitagent.service 2>/dev/null \
                && info "Masked hyprpolkitagent.service (mate-polkit is the agent)" || true
            ;;
    esac
    systemctl --user daemon-reload 2>/dev/null || true
fi
success "Helper scripts installed"

# ---------------------------------------------------------------------------
if [ "$CONFIGS_ONLY" = 0 ]; then
step "10/10 - Wallpaper daemon, assets, and tuning"
# omarchy's theme collection (~280 MB, mostly wallpapers): sparse git checkout
# into ~/.local/share/desktop-theme/omarchy, updated by `desktop-theme sync`.
"$HOME/.local/bin/desktop-theme" sync \
    && success "omarchy themes available (Super + Ctrl + T)" \
    || warn "Could not fetch omarchy's themes; try later: desktop-theme sync"

# ---------------------------------------------------------------------------
# awww is not packaged anywhere; distro Rust is usually too old to build it.
if command -v rustup &>/dev/null || [ -x "$HOME/.cargo/bin/rustup" ]; then
    export PATH="$HOME/.cargo/bin:$PATH"
    rustup update stable >/dev/null 2>&1 || true
else
    info "Installing Rust via rustup (needed to build awww)"
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
    export PATH="$HOME/.cargo/bin:$PATH"
fi

if command -v awww &>/dev/null || [ -x "$HOME/.local/bin/awww" ]; then
    info "awww already installed"
else
    AWWW_DIR=$(mktemp -d)
    if git clone --depth=1 https://codeberg.org/LGFae/awww.git "$AWWW_DIR" 2>/dev/null \
       && [ -f "$AWWW_DIR/Cargo.toml" ]; then
        ( cd "$AWWW_DIR" && cargo build --release )
        install -m 0755 "$AWWW_DIR/target/release/awww"        "$HOME/.local/bin/"
        install -m 0755 "$AWWW_DIR/target/release/awww-daemon" "$HOME/.local/bin/"
        success "awww built and installed"
    else
        warn "awww clone/build failed — wallpaper will fall back to hyprpaper"
    fi
    rm -rf "$AWWW_DIR"
fi
mkdir -p "$HOME/.cache/awww"

# -- Desktop assets --
ASSETS_DIR=$(mktemp -d)
mkdir -p "$HOME/Pictures/Wallpapers" "$HOME/.config/wlogout/icons"
if git clone --depth 1 https://github.com/fursman/Desktop-Assets.git "$ASSETS_DIR" 2>/dev/null; then
    if [ -d "$ASSETS_DIR/Wallpaper/Donuts" ]; then
        mkdir -p "$HOME/Pictures/Wallpapers/Donuts"
        cp "$ASSETS_DIR/Wallpaper/Donuts"/*.jpg "$HOME/Pictures/Wallpapers/Donuts/" 2>/dev/null || true
        [ -f "$HOME/Pictures/Wallpapers/Donuts/1.jpg" ] && [ ! -f "$HOME/Pictures/Wallpapers/current.jpg" ] \
            && cp "$HOME/Pictures/Wallpapers/Donuts/1.jpg" "$HOME/Pictures/Wallpapers/current.jpg"
        success "Wallpapers installed"
    fi
    cp "$ASSETS_DIR/wlogout"/*.png "$HOME/.config/wlogout/icons/" 2>/dev/null \
        && success "wlogout icons installed" || warn "wlogout icons not found in assets"
else
    warn "Could not clone Desktop-Assets"
fi
rm -rf "$ASSETS_DIR"

# -- Flatpak --
# Every one of these reads stdin from /dev/null, and that is the whole point.
# Flatpak's system-scope operations authenticate through polkit, and with no
# graphical agent running the text agent prompts on the terminal and waits
# forever. `|| true` does not save you: the command never returns to fail. A
# scripted run of this script sat at "Authentication is required to configure
# software repositories" for SEVEN HOURS, having already finished every other
# step. Closing stdin turns that hang into an immediate, visible failure.
if sudo -n flatpak remote-add --if-not-exists flathub \
        https://dl.flathub.org/repo/flathub.flatpakrepo </dev/null 2>/dev/null; then
    for app in org.gnome.World.PikaBackup org.gnome.NetworkDisplays; do
        sudo -n flatpak install -y --noninteractive flathub "$app" </dev/null 2>/dev/null \
            || warn "$app install skipped"
    done
else
    warn "Flathub remote not added — skipping Pika Backup and Network Displays"
    warn "Add it later with: sudo flatpak remote-add --if-not-exists flathub \\"
    warn "  https://dl.flathub.org/repo/flathub.flatpakrepo"
fi

# -- Wireless display (Miracast) firewall --
# Counterintuitive but load-bearing: GNOME Network Displays runs the RTSP
# SERVER and the TV connects IN to port 7236. A default-deny-incoming firewall
# therefore kills mirroring with no useful error.
#
# GND can only auto-open ports through firewalld, which is not installed here;
# it logs "Firewalld does not seem to be installed" and carries on as though
# the ports were open. So the rules have to be added by hand.
# See docs/WIRELESS-DISPLAY.md.
if command -v ufw >/dev/null 2>&1 && out_matches '^Status: active' sudo ufw status; then
    if out_matches '7236' sudo ufw status; then
        info "Miracast firewall rules already present"
    else
        sudo ufw allow 7236/tcp comment 'Miracast RTSP (gnome-network-displays)' >/dev/null
        sudo ufw allow 7236/udp comment 'Miracast RTSP/UDP'                      >/dev/null
        sudo ufw allow 5353/udp comment 'mDNS discovery'                         >/dev/null
        success "Miracast firewall rules added (7236/tcp, 7236/udp, 5353/udp)"
    fi
else
    info "ufw not active — no Miracast firewall rules needed"
fi

# -- GTK settings --
gsettings set org.gnome.desktop.interface gtk-theme     'Dracula'     2>/dev/null || true
gsettings set org.gnome.desktop.interface icon-theme    'Dracula'     2>/dev/null || true
gsettings set org.gnome.desktop.interface color-scheme  'prefer-dark' 2>/dev/null || true
gsettings set org.gnome.desktop.interface cursor-size   48            2>/dev/null || true

# -- Sysctl --
# swappiness=10: 64 GB of RAM, prefer dropping cache over swapping.
# inotify limits: the defaults are far too low for editors and file watchers.
if [ ! -f /etc/sysctl.d/99-desktop-tune.conf ]; then
    sudo tee /etc/sysctl.d/99-desktop-tune.conf >/dev/null <<'SYSEOF'
vm.swappiness = 10
vm.vfs_cache_pressure = 50
fs.inotify.max_user_watches = 524288
fs.inotify.max_user_instances = 512
SYSEOF
    sudo sysctl --system >/dev/null 2>&1
    success "sysctl tuning applied"
else
    info "sysctl tuning already present"
fi

# -- NVMe scheduler --
# NVMe has its own deep queues; an I/O scheduler on top only adds latency.
if [ ! -f /etc/udev/rules.d/60-io-scheduler.rules ]; then
    sudo tee /etc/udev/rules.d/60-io-scheduler.rules >/dev/null <<'UDEVEOF'
ACTION=="add|change", KERNEL=="nvme[0-9]*", ATTR{queue/scheduler}="none"
UDEVEOF
    sudo udevadm control --reload-rules
    success "NVMe I/O scheduler rule installed"
fi

# -- MacBook hardware quirks --
# Five fixes that are right on an Apple laptop and wrong everywhere else, so
# they are gated on the DMI vendor: the sound card must never be suspended
# (closing playback freezes capture), the trackpad's keyboard has to be tagged
# internal before palm rejection will run at all, no sleep mode on this
# hardware resumes, so the lid does a clean shutdown and the sleep targets are
# masked, Bluetooth has to start after Wi-Fi's chip reset, not during it, and
# (temporarily, for a kernel 7.0.0-48 regression) the Wi-Fi card is taken out
# from behind the IOMMU until `macbook-wifi-iommu test` says a kernel is fixed.
# Evidence for each is in macbook/README.md; undo with
# `sudo macbook/install.sh --remove`.
if [ "$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null)" = "Apple Inc." ]; then
    step "MacBook hardware quirks"
    if sudo "$SCRIPT_DIR/macbook/install.sh" --system; then
        success "MacBook quirks applied (reboot for the lid, Bluetooth and Wi-Fi changes to take effect)"
    else
        warn "MacBook quirks failed; run macbook/install.sh by hand"
    fi
fi

fi  # end CONFIGS_ONLY guard

# ---------------------------------------------------------------------------
echo ""
echo -e "${GREEN}${BOLD}========================================${NC}"
echo -e "${GREEN}${BOLD}  Hyprland desktop setup complete       ${NC}"
echo -e "${GREEN}${BOLD}========================================${NC}"
echo ""
echo -e "  Log out and pick ${BOLD}Hyprland${NC} at the display manager."
echo -e "  ${BOLD}Super + Space${NC} shows the keybind cheatsheet."
echo ""
if pgrep -x Hyprland >/dev/null; then
    echo -e "  Already in Hyprland? Apply now without logging out:"
    echo -e "    ${CYAN}hyprctl reload${NC}"
    echo -e "    ${CYAN}pkill -SIGUSR2 waybar${NC}"
    echo ""
fi
