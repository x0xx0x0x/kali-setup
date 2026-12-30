#!/usr/bin/env bash
# kali-setup.sh - Prepara una VM Kali x86_64 (KDE Plasma) limpia para pentesting
# Modulos: user, system, kde, base, web, ad, cloud, mobile, exploit, maldoc, intel, docker, apps, ai, tools, shell, theme, wallpaper, workspace, versions
#
# Uso (como usuario normal con sudo, NO con "sudo ./kali-setup.sh"):
#   ./kali-setup.sh                     # todo
#   ./kali-setup.sh --only web,ad       # solo esos modulos
#   ./kali-setup.sh --skip mobile       # todo menos esos
#   ./kali-setup.sh --no-upgrade        # sin full-upgrade
#   ./kali-setup.sh --keep-kali         # no elimina el usuario kali (solo lo bloquea)
#   ./kali-setup.sh --dry-run           # muestra que haria, sin cambiar nada

set -uo pipefail

ALL_MODULES=(user system kde base web ad cloud mobile exploit maldoc intel docker apps ai tools shell theme wallpaper workspace versions)
ONLY=""
SKIP=""
UPGRADE=1
KEEP_KALI=0
# Identidad de la VM (la clave nunca se guarda en el script)
NEW_USER="${NEW_USER:-jvr}"
NEW_PASS="${NEW_PASS:-}"   # sin valor por defecto: se pide al ejecutar
NEW_HOST="${NEW_HOST:-unanswered}"
ARGS=("$@")
# Fondo: WALLPAPER=/ruta, wallpaper.png/.jpg junto al script, o wallpapers/A-terminal.png
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
WALLPAPER="${WALLPAPER:-}"
for f in "$SCRIPT_DIR/wallpaper.png" "$SCRIPT_DIR/wallpaper.jpg" "$SCRIPT_DIR/wallpapers/A-terminal.png"; do
  [[ -z "$WALLPAPER" && -f "$f" ]] && WALLPAPER="$f"
done
TOOLS="$HOME/tools"
TIMEZONE="${TIMEZONE:-America/Santiago}"
KEYMAP="${KEYMAP:-latam}"
DRY=0
FAILED=()

usage() { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --only) ONLY="${2:?--only requiere una lista}"; shift 2 ;;
    --skip) SKIP="${2:?--skip requiere una lista}"; shift 2 ;;
    --no-upgrade) UPGRADE=0; shift ;;
    --dry-run) DRY=1; shift ;;
    --keep-kali) KEEP_KALI=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Opcion desconocida: $1" >&2; usage; exit 1 ;;
  esac
done

# Un nombre de modulo mal escrito debe fallar, no ignorarse
for m in ${ONLY//,/ } ${SKIP//,/ }; do
  [[ " ${ALL_MODULES[*]} " == *" $m "* ]] || { echo "Modulo desconocido: $m" >&2; exit 1; }
done

log()  { printf '\n\033[1;34m[*] %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m[!] %s\033[0m\n' "$*"; }
fail() { warn "Fallo: $*"; FAILED+=("$*"); }
want() {
  [[ -n "$ONLY" && ",$ONLY," != *",$1,"* ]] && return 1
  [[ ",$SKIP," == *",$1,"* ]] && return 1
  return 0
}
run() {
  if (( DRY )); then echo "  [dry-run] $*"; return 0; fi
  "$@"
}

# ---------- Comprobaciones ----------
if (( ! DRY )); then
  [[ $EUID -ne 0 ]] || { echo "Ejecutalo como usuario normal; el script usa sudo." >&2; exit 1; }
  grep -qi '^ID=kali' /etc/os-release || { echo "Este script es solo para Kali." >&2; exit 1; }
  [[ "$(uname -m)" == "x86_64" ]] || { echo "Se esperaba x86_64." >&2; exit 1; }
  sudo -v || exit 1
fi
export PATH="$HOME/.local/bin:$PATH"

# ---------- Helpers ----------
APT_OPTS=(-y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
apt_do() { run sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get "${APT_OPTS[@]}" "$@"; }

# Instala solo lo que existe en el repo; si el lote falla, reintenta uno a uno
apt_install() {
  local p ok=()
  for p in "$@"; do
    if (( DRY )) || grep -q 'Candidate: [^(]' <<<"$(apt-cache policy "$p" 2>/dev/null)"; then
      ok+=("$p")
    else
      fail "apt: $p no esta en los repositorios"
    fi
  done
  (( ${#ok[@]} )) || return 0
  apt_do install "${ok[@]}" && return 0
  for p in "${ok[@]}"; do apt_do install "$p" || fail "apt: $p"; done
}

pipx_install() {
  local p
  for p in "$@"; do
    if (( ! DRY )) && grep -qi "^$p " <<<"$(pipx list --short 2>/dev/null)"; then continue; fi
    run pipx install "$p" || fail "pipx: $p"
  done
}

go_install() {   # go_install <binario> <modulo@version>
  command -v "$1" >/dev/null 2>&1 && return 0
  run env GOBIN="$HOME/.local/bin" go install "$2" || fail "go: $1"
}

git_tool() {     # git_tool <url> <nombre>
  local dest="$TOOLS/$2"
  if [[ -d "$dest/.git" ]]; then
    run git -C "$dest" pull --ff-only || fail "git pull: $2"
  else
    run git clone --depth 1 "$1" "$dest" || fail "git clone: $2"
  fi
}

clone_or_pull() {  # clone_or_pull <url> <destino>
  if [[ -d "$2/.git" ]]; then
    run git -C "$2" pull --ff-only || fail "git pull: $2"
  else
    run git clone --depth 1 "$1" "$2" || fail "git clone: $1"
  fi
}

# ---------- Usuario y hostname ----------
# /home/kali se borra al reiniciar: el repositorio completo pasa al usuario nuevo
copy_repo_to() {
  local dest=$1 item
  sudo install -d -o "$NEW_USER" -g "$NEW_USER" -m 750 "$dest" || exit 1
  sudo cp "$0" "$dest/kali-setup.sh" || exit 1
  for item in .git .gitignore README.md tor-rotate.py wallpapers wallpaper.png wallpaper.jpg; do
    if [[ -e "$SCRIPT_DIR/$item" ]]; then sudo cp -r "$SCRIPT_DIR/$item" "$dest/" || fail "copiar $item"; fi
  done
  COPIED_WALLPAPER=""
  if [[ -f "$WALLPAPER" ]]; then
    COPIED_WALLPAPER="$dest/wallpaper-elegido.${WALLPAPER##*.}"
    sudo cp "$WALLPAPER" "$COPIED_WALLPAPER" || fail "copiar wallpaper"
  fi
  sudo chown -R "$NEW_USER:$NEW_USER" "$dest"
}

# kali tiene la sesion abierta: se elimina (con /home/kali) en el proximo arranque
schedule_kali_removal() {
  sudo tee /etc/systemd/system/remove-kali.service >/dev/null <<'EOF'
[Unit]
Description=Elimina el usuario por defecto kali
Before=display-manager.service ssh.service getty@tty1.service

[Service]
Type=oneshot
ExecStart=/usr/sbin/userdel -r kali
ExecStartPost=/usr/bin/systemctl disable remove-kali.service

[Install]
WantedBy=multi-user.target
EOF
  sudo systemctl daemon-reload
  sudo systemctl enable remove-kali.service || fail "programar eliminacion de kali"
}

setup_identity() {
  local groups
  if (( DRY )); then
    echo "  [dry-run] hostname $NEW_HOST; crear usuario $NEW_USER; bloquear kali"
    return 0
  fi

  if [[ "$(hostname)" != "$NEW_HOST" ]]; then
    # Primero con ambos nombres, para que sudo resuelva durante el cambio
    local old; old=$(hostname)
    sudo sed -i '/^127\.0\.1\.1/d' /etc/hosts
    printf '127.0.1.1\t%s %s\n' "$NEW_HOST" "$old" | sudo tee -a /etc/hosts >/dev/null
    sudo hostnamectl set-hostname "$NEW_HOST" || fail "hostname"
    sudo sed -i "s/^127\.0\.1\.1.*/127.0.1.1\t$NEW_HOST/" /etc/hosts
  fi

  if ! id "$NEW_USER" >/dev/null 2>&1; then
    # Mismos grupos que el usuario actual (sudo incluido)
    groups=$(id -nG | tr ' ' '\n' | grep -vx "$(id -un)" | paste -sd, -)
    while [[ -z "$NEW_PASS" ]]; do
      local confirm
      read -rsp "Clave para $NEW_USER: " NEW_PASS </dev/tty || exit 1; echo
      read -rsp "Repite la clave: " confirm </dev/tty || exit 1; echo
      [[ "$NEW_PASS" == "$confirm" ]] || { echo "No coinciden."; NEW_PASS=""; }
    done
    sudo useradd -m -s /usr/bin/zsh -G "$groups" "$NEW_USER" || { echo "No se pudo crear $NEW_USER" >&2; exit 1; }
    # Por stdin: la clave no queda en la lista de procesos ni en el log
    printf '%s:%s\n' "$NEW_USER" "$NEW_PASS" | sudo chpasswd || { echo "No se pudo fijar la clave" >&2; exit 1; }
  fi
  # Sin sudo no se puede continuar ni cerrar la cuenta kali
  sudo usermod -aG sudo "$NEW_USER" || { echo "No se pudo dar sudo a $NEW_USER" >&2; exit 1; }

  # El resto de la instalacion se hace como el usuario nuevo
  if [[ "$(id -un)" != "$NEW_USER" ]]; then
    copy_repo_to "/home/$NEW_USER/kali-setup"
    echo "Continuando como $NEW_USER: cuando sudo lo pida, escribe su clave."
    cd / || exit 1   # kali no puede entrar en /home/$NEW_USER
    exec sudo -u "$NEW_USER" -H NEW_USER="$NEW_USER" NEW_HOST="$NEW_HOST" \
      TIMEZONE="$TIMEZONE" KEYMAP="$KEYMAP" WALLPAPER="$COPIED_WALLPAPER" \
      bash "/home/$NEW_USER/kali-setup/kali-setup.sh" "${ARGS[@]}"
  fi

  # Ya validado que $NEW_USER tiene sudo: se cierra la cuenta por defecto
  if id kali >/dev/null 2>&1 && [[ "$NEW_USER" != kali ]]; then
    sudo usermod -L -e 1 kali || fail "bloquear kali"
    (( KEEP_KALI )) || schedule_kali_removal
  fi
}

want user && setup_identity

if (( ! DRY )); then
  # Mantiene vivo el ticket de sudo durante la instalacion
  ( while kill -0 $$ 2>/dev/null; do sudo -n -v; sleep 50; done ) >/dev/null 2>&1 &
  KEEPALIVE=$!
  trap 'kill "$KEEPALIVE" 2>/dev/null' EXIT
  LOG="$HOME/kali-setup-$(date +%Y%m%d-%H%M%S).log"
  exec > >(tee -a "$LOG") 2>&1
fi

# ---------- Modulos ----------
mod_kde() {
  # La VM pre-built trae XFCE: se instala Plasma y se usa SDDM como login
  apt_install kali-desktop-kde sddm
  if (( DRY )); then echo "  [dry-run] SDDM como display manager"; return; fi
  [[ -x /usr/bin/sddm ]] || { fail "sddm no instalado"; return; }
  echo /usr/bin/sddm | sudo tee /etc/X11/default-display-manager >/dev/null
  sudo systemctl enable --force sddm || fail "habilitar sddm"
}

mod_system() {
  apt_install ufw openssh-server
  if (( DRY )); then echo "  [dry-run] zona $TIMEZONE, teclado $KEYMAP, llaves SSH nuevas (ufw sin activar)"; return; fi
  sudo timedatectl set-timezone "$TIMEZONE" || fail "zona horaria"
  sudo sed -i "s/^XKBLAYOUT=.*/XKBLAYOUT=\"$KEYMAP\"/" /etc/default/keyboard || fail "teclado"
  mkdir -p "$HOME/.config"
  [[ -f "$HOME/.config/kxkbrc" ]] || printf '[Layout]\nLayoutList=%s\nUse=true\n' "$KEYMAP" > "$HOME/.config/kxkbrc"

  # Llaves SSH del host: la imagen pre-built no debe compartirlas (solo una vez)
  if [[ ! -f /etc/ssh/.kali-setup-keys ]]; then
    { sudo sh -c 'rm -f /etc/ssh/ssh_host_*' && sudo ssh-keygen -A &&
      sudo touch /etc/ssh/.kali-setup-keys; } || fail "llaves SSH"
  fi

  # ufw queda instalado y SIN activar (sudo ufw enable cuando lo necesites)
}

mod_apps() {
  apt_install curl wget flatpak xdg-desktop-portal-kde
  if (( DRY )); then echo "  [dry-run] Sublime Text (repo oficial) y Notion (Flatpak oficial)"; return; fi

  # Sublime Text
  sudo install -d -m 0755 /etc/apt/keyrings
  if wget -qO - https://download.sublimetext.com/sublimehq-pub.gpg |
       sudo tee /etc/apt/keyrings/sublimehq-pub.asc >/dev/null; then
    printf 'Types: deb\nURIs: https://download.sublimetext.com/\nSuites: apt/stable/\nSigned-By: /etc/apt/keyrings/sublimehq-pub.asc\n' |
      sudo tee /etc/apt/sources.list.d/sublime-text.sources >/dev/null
    apt_do update || fail "apt update (sublime)"
    apt_install sublime-text
  else
    fail "llave de Sublime Text"
  fi

  # Notion
  flatpak --user remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo ||
    fail "repo flathub"
  flatpak --user install -y --noninteractive --or-update \
    --from https://app.linux-packages.notion.com/notion.flatpakref || fail "Notion"
}

mod_ai() {
  local key=/etc/apt/keyrings/claude-code.asc tmp
  local fpr=31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE
  apt_install curl gnupg
  if (( DRY )); then echo "  [dry-run] Claude Code (repo apt firmado) y OpenCode"; return; fi

  # Claude Code: se verifica la huella de la llave antes de confiar en ella
  sudo install -d -m 0755 /etc/apt/keyrings
  if sudo curl -fsSL https://downloads.claude.ai/keys/claude-code.asc -o "$key" &&
     [[ "$(gpg --show-keys --with-colons "$key" 2>/dev/null | awk -F: '$1=="fpr"{print $10; exit}')" == "$fpr" ]]; then
    echo "deb [signed-by=$key] https://downloads.claude.ai/claude-code/apt/stable stable main" |
      sudo tee /etc/apt/sources.list.d/claude-code.list >/dev/null
    apt_do update || fail "apt update (claude-code)"
    apt_install claude-code
  else
    sudo rm -f "$key"
    fail "llave de Claude Code (descarga o huella incorrecta)"
  fi

  # OpenCode: instalador oficial, descargado completo antes de ejecutarlo
  if [[ ! -x "$HOME/.opencode/bin/opencode" ]]; then
    tmp=$(mktemp)
    { curl -fsSL https://opencode.ai/install -o "$tmp" && bash "$tmp"; } || fail "OpenCode"
    rm -f "$tmp"
  fi
}

mod_versions() {
  local out
  out="$HOME/engagements/versiones-$(date +%F).txt"
  if (( DRY )); then echo "  [dry-run] plantillas nuclei y registro de versiones"; return; fi
  if command -v nuclei >/dev/null; then nuclei -update-templates || fail "plantillas nuclei"; fi
  mkdir -p "$HOME/engagements"
  {
    echo "# Generado $(date '+%F %T %Z')"
    dpkg-query -W -f='${Package}\t${Version}\n'
    echo "# pipx"; pipx list --short 2>/dev/null
    echo "# flatpak"; flatpak list --user --columns=application,version 2>/dev/null
  } > "$out"
}

mod_base() {
  apt_install git curl wget jq ripgrep fd-find bat fzf tmux zsh vim htop tree unzip 7zip \
    build-essential python3-venv python3-pip pipx golang-go openvpn wireguard-tools \
    proxychains4 socat netcat-traditional rlwrap flameshot seclists wordlists
  run pipx ensurepath
  if [[ -f /usr/share/wordlists/rockyou.txt.gz && ! -f /usr/share/wordlists/rockyou.txt ]]; then
    run sudo gunzip -k /usr/share/wordlists/rockyou.txt.gz || fail "descomprimir rockyou"
  fi
}

mod_web() {
  apt_install burpsuite zaproxy ffuf feroxbuster gobuster nikto nuclei exploitdb sqlmap wpscan whatweb \
    wafw00f httpx-toolkit subfinder amass dnsrecon sslscan testssl.sh mitmproxy
  pipx_install arjun
  go_install katana github.com/projectdiscovery/katana/cmd/katana@latest
  go_install gau github.com/lc/gau/v2/cmd/gau@latest
  go_install interactsh-client github.com/projectdiscovery/interactsh/cmd/interactsh-client@latest
  git_tool https://github.com/ticarpi/jwt_tool.git web/jwt_tool
}

mod_ad() {
  apt_install nmap netexec impacket-scripts bloodhound bloodhound-ce-python sharphound \
    certipy-ad bloodyad responder mitm6 coercer evil-winrm enum4linux-ng smbmap smbclient \
    ldap-utils ldapdomaindump krb5-user ntpsec-ntpdate hashcat john chisel ligolo-ng \
    peass windows-binaries
  go_install kerbrute github.com/ropnop/kerbrute@latest
}

mod_cloud() {
  apt_install awscli azure-cli azurehound kubernetes-client trivy
  pipx_install prowler scoutsuite pacu
}

mod_mobile() {
  apt_install default-jdk adb apktool jadx dex2jar apksigner zipalign sqlitebrowser \
    libimobiledevice-utils ideviceinstaller
  # frida-server en el dispositivo debe tener la misma version que este cliente
  pipx_install frida-tools objection
}

mod_exploit() {
  apt_install metasploit-framework sliver ghidra default-jdk
  if (( DRY )); then echo "  [dry-run] msfdb init"; return; fi
  if command -v msfdb >/dev/null; then sudo msfdb init || fail "msfdb init"; fi
}

mod_maldoc() {
  apt_install libimage-exiftool-perl pdfid pdf-parser qpdf yara binwalk ssdeep clamav \
    python3-olefile
  pipx_install oletools   # olevba, oleid, rtfobj, mraptor, oleobj
  run mkdir -p "$TOOLS/maldoc"
  # oledump, emldump, zipdump, rtfdump, etc.
  git_tool https://github.com/DidierStevens/DidierStevensSuite.git maldoc/DidierStevensSuite
}

# Enlaza en ~/tools/<categoria>/<paquete> los ejecutables y recursos de un paquete apt
link_pkg() {
  local cat=$1 pkg=$2 dest f
  dpkg -s "$pkg" >/dev/null 2>&1 || return 0
  dest="$TOOLS/$cat/$pkg"
  mkdir -p "$dest"
  while IFS= read -r f; do
    case "$f" in
      /usr/bin/*|/usr/sbin/*) [[ -d "$f" ]] || ln -sfn "$f" "$dest/${f##*/}" ;;
    esac
  done < <(dpkg -L "$pkg")
  if [[ -d "/usr/share/$pkg" ]]; then ln -sfn "/usr/share/$pkg" "$dest/share"; fi
}

# Carpeta unica de herramientas. Son enlaces: apt y pipx siguen actualizando
mod_tools() {
  if (( DRY )); then echo "  [dry-run] enlazar herramientas en $TOOLS/<categoria>"; return; fi
  local cat pkg b
  while read -r cat pkg; do
    link_pkg "$cat" "$pkg"
  done <<'EOF'
web burpsuite
web zaproxy
web ffuf
web feroxbuster
web gobuster
web nikto
web nuclei
web sqlmap
web wpscan
web httpx-toolkit
web subfinder
web amass
web mitmproxy
ad netexec
ad impacket-scripts
ad bloodhound
ad bloodhound-ce-python
ad sharphound
ad certipy-ad
ad bloodyad
ad responder
ad mitm6
ad coercer
ad evil-winrm
ad enum4linux-ng
ad chisel
ad ligolo-ng
ad peass
ad windows-binaries
cloud azurehound
cloud trivy
mobile apktool
mobile jadx
mobile dex2jar
exploit metasploit-framework
exploit sliver
exploit ghidra
exploit exploitdb
maldoc libimage-exiftool-perl
maldoc pdfid
maldoc pdf-parser
maldoc yara
maldoc binwalk
intel tor
intel torbrowser-launcher
EOF
  if [[ -f "$SCRIPT_DIR/tor-rotate.py" ]]; then
    mkdir -p "$TOOLS/intel"
    cp "$SCRIPT_DIR/tor-rotate.py" "$TOOLS/intel/" && chmod +x "$TOOLS/intel/tor-rotate.py"
  fi
  # Ejemplos originales de Impacket
  if [[ -d /usr/share/doc/python3-impacket/examples ]]; then
    mkdir -p "$TOOLS/ad/impacket-scripts"
    ln -sfn /usr/share/doc/python3-impacket/examples "$TOOLS/ad/impacket-scripts/examples"
  fi
  # Instaladas con go y pipx
  for b in web/katana web/gau web/interactsh-client web/arjun ad/kerbrute cloud/prowler \
           cloud/scout cloud/pacu mobile/frida mobile/objection maldoc/olevba maldoc/oleid \
           maldoc/rtfobj maldoc/mraptor maldoc/oleobj; do
    if [[ -x "$HOME/.local/bin/${b#*/}" ]]; then
      mkdir -p "$TOOLS/${b%/*}"
      ln -sfn "$HOME/.local/bin/${b#*/}" "$TOOLS/$b"
    fi
  done
}

mod_intel() {
  # Tor para investigacion (CTI). Tor Browser se descarga y verifica al primer inicio
  apt_install tor torbrowser-launcher proxychains4
}

mod_docker() {
  apt_install docker.io docker-compose
  run sudo systemctl enable --now docker || fail "habilitar docker"
  # Ojo: pertenecer al grupo docker equivale a tener root en la VM
  run sudo usermod -aG docker "$(id -un)" || fail "grupo docker"
  run mkdir -p "$HOME/labs"
  if (( DRY )); then echo "  [dry-run] escribir $HOME/labs/compose.yml"; return; fi
  [[ -f "$HOME/labs/compose.yml" ]] && return
  # Puertos solo en 127.0.0.1: son apps vulnerables. Se evita 8080 (Burp/BloodHound)
  cat > "$HOME/labs/compose.yml" <<'EOF'
services:
  juiceshop:
    image: bkimminich/juice-shop
    ports: ["127.0.0.1:3000:3000"]
  dvwa:
    image: vulnerables/web-dvwa
    ports: ["127.0.0.1:8081:80"]
  webgoat:
    image: webgoat/webgoat
    ports: ["127.0.0.1:8082:8080", "127.0.0.1:9090:9090"]
  mobsf:
    image: opensecurity/mobile-security-framework-mobsf
    ports: ["127.0.0.1:8000:8000"]
EOF
}

# Oh My Zsh + Powerlevel10k + plugins + fuente, sin asistentes interactivos
setup_omz() {
  local omz="$HOME/.oh-my-zsh" fonts="$HOME/.local/share/fonts" style url
  local custom="$omz/custom"
  clone_or_pull https://github.com/ohmyzsh/ohmyzsh.git "$omz"
  clone_or_pull https://github.com/romkatv/powerlevel10k.git "$custom/themes/powerlevel10k"
  clone_or_pull https://github.com/zsh-users/zsh-autosuggestions.git "$custom/plugins/zsh-autosuggestions"
  clone_or_pull https://github.com/zsh-users/zsh-syntax-highlighting.git "$custom/plugins/zsh-syntax-highlighting"

  # Fuente MesloLGS NF (iconos del prompt)
  run mkdir -p "$fonts"
  for style in Regular Bold Italic "Bold Italic"; do
    url="https://github.com/romkatv/powerlevel10k-media/raw/master/MesloLGS%20NF%20${style// /%20}.ttf"
    [[ -s "$fonts/MesloLGS NF $style.ttf" ]] ||
      run curl -fsSL -o "$fonts/MesloLGS NF $style.ttf" "$url" || fail "fuente: $style"
  done
  run fc-cache -f "$fonts" || fail "fc-cache"
}

write_zsh_config() {
  local theme="$HOME/.oh-my-zsh/custom/themes/powerlevel10k"
  # Sin tema instalado no se toca el .zshrc actual
  [[ -f "$HOME/.oh-my-zsh/oh-my-zsh.sh" && -f "$theme/powerlevel10k.zsh-theme" ]] ||
    { fail "Oh My Zsh/Powerlevel10k incompleto; .zshrc sin cambios"; return 1; }

  if [[ -f "$HOME/.zshrc" ]] && ! grep -q 'kali-setup:zshrc' "$HOME/.zshrc"; then
    cp "$HOME/.zshrc" "$HOME/.zshrc.pre-kali-setup.$(date +%s)"
  fi
  if ! grep -qs 'kali-setup:zshrc' "$HOME/.zshrc"; then
    cat > "$HOME/.zshrc" <<'EOF'
# kali-setup:zshrc
if [[ -r "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh" ]]; then
  source "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh"
fi

export ZSH="$HOME/.oh-my-zsh"
ZSH_THEME="powerlevel10k/powerlevel10k"
POWERLEVEL9K_DISABLE_CONFIGURATION_WIZARD=true
zstyle ':omz:update' mode disabled   # que no se actualice en mitad de un engagement
plugins=(git sudo docker docker-compose extract history colored-man-pages
         zsh-autosuggestions zsh-syntax-highlighting)
source "$ZSH/oh-my-zsh.sh"

[[ -f ~/.p10k.zsh ]] && source ~/.p10k.zsh
[[ -f ~/.config/pentest/zshrc ]] && source ~/.config/pentest/zshrc
EOF
  fi

  if ! grep -qs 'kali-setup:lean' "$HOME/.p10k.zsh"; then
    [[ -f "$HOME/.p10k.zsh" ]] && cp "$HOME/.p10k.zsh" "$HOME/.p10k.zsh.bak"
    cp "$theme/config/p10k-lean.zsh" "$HOME/.p10k.zsh"
    cat >> "$HOME/.p10k.zsh" <<'EOF'

# kali-setup:lean - IP de la VPN y fecha/hora en el prompt (util para evidencias)
typeset -g POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS=(status command_execution_time background_jobs virtualenv context vpn_ip time)
typeset -g POWERLEVEL9K_TIME_FORMAT='%D{%F %H:%M:%S}'
typeset -g POWERLEVEL9K_INSTANT_PROMPT=quiet
EOF
  fi

  setup_konsole
}

# Perfil de Konsole (KDE Plasma) con la fuente del prompt
setup_konsole() {
  local dir="$HOME/.local/share/konsole" rc="$HOME/.config/konsolerc" kw
  mkdir -p "$dir" "$HOME/.config"
  # Esquema oscuro y translucido
  cat > "$dir/Pentest.colorscheme" <<'EOF'
[General]
Description=Pentest
Opacity=0.96
Blur=true

[Background]
Color=11,14,20

[BackgroundIntense]
Color=11,14,20

[Foreground]
Color=0,230,255

[ForegroundIntense]
Color=120,250,255

[Color0]
Color=40,44,52

[Color0Intense]
Color=110,118,135

[Color1]
Color=255,35,70

[Color1Intense]
Color=255,80,105

[Color2]
Color=0,255,80

[Color2Intense]
Color=70,255,120

[Color3]
Color=255,225,0

[Color3Intense]
Color=255,250,0

[Color4]
Color=0,140,255

[Color4Intense]
Color=55,175,255

[Color5]
Color=255,40,255

[Color5Intense]
Color=255,110,255

[Color6]
Color=0,240,255

[Color6Intense]
Color=90,255,255

[Color7]
Color=220,225,230

[Color7Intense]
Color=255,255,255
EOF
  cat > "$dir/Pentest.profile" <<'EOF'
[General]
Name=Pentest
Parent=FALLBACK/
Command=/usr/bin/zsh

[Appearance]
ColorScheme=Pentest
Font=MesloLGS NF,11,-1,5,50,0,0,0,0,0

[Scrolling]
HistoryMode=2
EOF
  kw=$(command -v kwriteconfig6 || command -v kwriteconfig5)
  if [[ -n "$kw" ]]; then
    "$kw" --file konsolerc --group "Desktop Entry" --key DefaultProfile Pentest.profile ||
      fail "perfil por defecto de Konsole"
  elif [[ ! -f "$rc" ]]; then
    printf '[Desktop Entry]\nDefaultProfile=Pentest.profile\n' > "$rc"
  elif ! grep -q '^DefaultProfile=Pentest.profile' "$rc"; then
    fail "Konsole: selecciona el perfil Pentest a mano"
  fi

  # Vista limpia (menu: Ctrl+Shift+M). Konsole debe cerrarse para releerlo
  if [[ -n "$kw" ]]; then
    "$kw" --file konsolerc --group SplitView --key SplitViewVisibility AlwaysHideSplitHeader || fail "cabeceras de Konsole"
    local f bar
    for f in konsolerc konsolestaterc; do
      for bar in mainToolBar sessionToolbar; do
        "$kw" --file "$f" --group MainWindow --group "Toolbar $bar" --key Hidden true || fail "barra $bar"
      done
    done
  fi
}

# Kali puede publicar un zsh compilado contra una glibc mas nueva que la instalada: zsh/mathfunc
# no carga y cada pestana muestra "GLIBC_x.y not found". Se silencia solo mientras ocurra.
fix_mathfunc() {
  local rc="$HOME/.zshrc" line content
  [[ -f "$rc" ]] && command -v zsh >/dev/null || return 0
  sed -i '/# fix-mathfunc$/d' "$rc"
  zsh -fc 'zmodload zsh/mathfunc' >/dev/null 2>&1 && return 0
  line='zmodload() { if [[ "$*" == *zsh/mathfunc* ]]; then builtin zmodload "$@" 2>/dev/null; else builtin zmodload "$@"; fi } # fix-mathfunc'
  content=$(<"$rc")
  printf '%s\n%s\n' "$line" "$content" > "$rc"
  warn "zsh/mathfunc no carga (desfase de paquetes de Kali): error silenciado en ~/.zshrc"
}

mod_shell() {
  apt_install libc6 zsh git curl fontconfig tmux konsole
  setup_omz
  if (( DRY )); then echo "  [dry-run] configurar zsh, p10k y tmux"; return; fi
  mkdir -p "$HOME/.config/pentest"
  cat > "$HOME/.config/pentest/zshrc" <<'EOF'
# Generado por kali-setup.sh (se sobrescribe; personaliza en ~/.zshrc)
export PATH="$HOME/.local/bin:$HOME/.opencode/bin:$PATH"
export ENGAGEMENTS="$HOME/engagements"
PROMPT_EOL_MARK=''

# Ruta y hora con los colores del esquema de la terminal
typeset -g POWERLEVEL9K_DIR_FOREGROUND=4
typeset -g POWERLEVEL9K_DIR_SHORTENED_FOREGROUND=4
typeset -g POWERLEVEL9K_DIR_ANCHOR_FOREGROUND=12
typeset -g POWERLEVEL9K_TIME_FOREGROUND=8

HISTFILE="$HOME/.zsh_history"
HISTSIZE=100000
SAVEHIST=100000
unsetopt SHARE_HISTORY
setopt EXTENDED_HISTORY INC_APPEND_HISTORY HIST_IGNORE_SPACE
alias history='fc -il 1'

alias ll='ls -lah'
alias bat='batcat'
alias fd='fdfind'
alias ports='ss -tulpn'
alias serve='python3 -m http.server 8888'
alias jwt='python3 $HOME/tools/web/jwt_tool/jwt_tool.py'
alias labs-up='docker compose -f $HOME/labs/compose.yml up -d'
alias labs-down='docker compose -f $HOME/labs/compose.yml down'

myip() { ip -brief -4 addr | awk '$1!="lo"{print $1, $3}'; }

# newproj <nombre>: crea la estructura de un engagement
newproj() {
  [[ -n "$1" ]] || { echo "uso: newproj <nombre>"; return 1; }
  local d="$ENGAGEMENTS/$(date +%Y-%m)_$1"
  mkdir -p "$d"/{recon,scans,exploit,loot,evidence,logs,report}
  chmod 700 "$d"
  [[ -f "$d/scope.txt" ]] || printf '# Alcance autorizado (IPs, dominios, ventana, contacto)\n' > "$d/scope.txt"
  [[ -f "$d/notes.md" ]] || printf '# %s\n\n## Hallazgos\n\n## Cronologia\n' "$1" > "$d/notes.md"
  cd "$d" && export PROJ="$d"
}

# rec: graba la sesion completa como evidencia (salir con 'exit')
rec() {
  local d="${PROJ:-$HOME}/logs"
  mkdir -p "$d"
  script -af "$d/$(date +%F_%H%M%S).log"
}
EOF
  write_zsh_config &&
    { sudo chsh -s "$(command -v zsh)" "$(id -un)" || fail "chsh"; }
  fix_mathfunc

  if [[ ! -f "$HOME/.tmux.conf" ]]; then
    cat > "$HOME/.tmux.conf" <<'EOF'
set -g mouse on
set -g history-limit 100000
set -g base-index 1
setw -g mode-keys vi
set -g status-right '%F %H:%M %Z'
# prefix + P: activa/desactiva el log del panel
bind P pipe-pane -o 'cat >> $HOME/tmux-#S-#I-#P.log' \; display 'log on/off'
EOF
  fi
}

# Tema Breeze Dark, una sola vez: un cambio manual posterior se respeta
mod_theme() {
  if (( DRY )); then echo "  [dry-run] tema Breeze Dark"; return; fi
  local helper="$HOME/.local/bin/apply-theme"
  mkdir -p "$HOME/.local/bin" "$HOME/.config/autostart"
  cat > "$helper" <<'EOF'
#!/bin/sh
mark="$HOME/.config/.kali-setup-theme"
[ -f "$mark" ] || { plasma-apply-lookandfeel -a org.kde.breezedark.desktop && touch "$mark"; }
EOF
  chmod +x "$helper"
  if [[ "${XDG_CURRENT_DESKTOP:-}" == *KDE* ]]; then
    "$helper" || fail "tema Breeze Dark"
  fi
  cat > "$HOME/.config/autostart/apply-theme.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Aplicar Breeze Dark
Exec=$helper
OnlyShowIn=KDE;
EOF
}

# Plasma aun no esta corriendo: se aplica en el primer inicio de sesion
mod_wallpaper() {
  if [[ ! -f "$WALLPAPER" ]]; then warn "No se encontro ningun wallpaper; se omite"; return; fi
  if (( DRY )); then echo "  [dry-run] fondo de pantalla: $WALLPAPER"; return; fi
  local dir="$HOME/.local/share/wallpapers" img
  # Se aplica una sola vez: un cambio manual posterior se respeta
  if [[ -f "$dir/.kali-setup-applied" ]]; then return; fi
  img="$dir/kali-setup.${WALLPAPER##*.}"
  mkdir -p "$dir" "$HOME/.local/bin" "$HOME/.config/autostart"
  cp "$WALLPAPER" "$img" || { fail "wallpaper"; return; }
  cat > "$HOME/.local/bin/apply-wallpaper" <<EOF
#!/bin/sh
sleep 5
plasma-apply-wallpaperimage "$img" && touch "$dir/.kali-setup-applied" &&
  rm -f "$HOME/.config/autostart/apply-wallpaper.desktop"
EOF
  chmod +x "$HOME/.local/bin/apply-wallpaper"
  cat > "$HOME/.config/autostart/apply-wallpaper.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Aplicar wallpaper
Exec=$HOME/.local/bin/apply-wallpaper
OnlyShowIn=KDE;
EOF
}

mod_workspace() {
  run mkdir -p "$HOME/engagements" "$HOME/tools" "$HOME/labs"
  run chmod 700 "$HOME/engagements"
}

# ---------- Ejecucion ----------
log "Actualizando indices"
apt_do update || { echo "apt update fallo; revisa la red." >&2; exit 1; }
if (( UPGRADE )); then log "full-upgrade"; apt_do full-upgrade || fail "full-upgrade"; fi

run mkdir -p "$HOME/.local/bin" "$HOME/tools"

# Los modulos de herramientas dependen de git, pipx y go
if ! want base && (want web || want ad || want cloud || want mobile || want maldoc); then
  apt_install git pipx golang-go
fi

for m in "${ALL_MODULES[@]}"; do
  [[ "$m" == user ]] && continue   # ya se ejecuto al inicio
  if want "$m"; then log "Modulo: $m"; "mod_$m"; fi
done

# ---------- Resumen ----------
log "Terminado"
if (( ${#FAILED[@]} )); then
  warn "${#FAILED[@]} elemento(s) fallaron:"
  printf '  - %s\n' "${FAILED[@]}"
fi
(( DRY )) || echo "Log: $LOG"
echo "Reinicia la VM y entra como $NEW_USER (sesion Plasma)."
(( ${#FAILED[@]} == 0 ))
