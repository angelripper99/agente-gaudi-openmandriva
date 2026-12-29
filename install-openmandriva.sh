#!/bin/bash
# Instala Firma Digital del BCCR de Costa Rica (Idopte SCMiddleware + Agente GAUDI)
# en OpenMandriva, a partir del paquete oficial de RPM para RHEL 9 que está
# en este directorio.
#
# Los RPM no se recompilan. Los binarios quedan bajo /opt, las pocas
# bibliotecas que este sistema no trae se copian a su lado, y dos enlaces
# de compatibilidad bajo /usr/lib apuntan de vuelta a /opt para que el
# actualizador de GAUDI conserve sus rutas originales.
#
# Ejecútelo desde la cuenta del escritorio:
#   sudo ./install-openmandriva.sh
#
# Volver a ejecutarlo reemplaza solo los árboles de Firma Digital indicados
# abajo. No toca /opt/brave.com, /opt/lib/printdriver ni /opt/share/ppd.

set -euo pipefail

if [[ "$(id -u)" -ne 0 ]]; then
    echo "Ejecute esto desde su cuenta del escritorio con sudo:" >&2
    echo "  sudo $0" >&2
    exit 1
fi

TARGET_USER="${SUDO_USER:-}"
if [[ -z "$TARGET_USER" || "$TARGET_USER" == root ]]; then
    echo "sudo no registró al usuario del escritorio. Ejecute: sudo $0" >&2
    exit 1
fi
if [[ "$(uname -m)" != "x86_64" ]]; then
    echo "Este paquete es solo para x86_64. Esta máquina es $(uname -m)." >&2
    exit 1
fi

TARGET_UID="$(id -u "$TARGET_USER")"
TARGET_GROUP="$(id -gn "$TARGET_USER")"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ZIP="$(find "$SCRIPT_DIR" -maxdepth 1 -name 'sfd_ClientesLinux_RPM64_*.zip' | head -n 1 || true)"
if [[ -z "$ZIP" ]]; then
    echo "Coloque sfd_ClientesLinux_RPM64_*.zip junto a este script." >&2
    exit 1
fi

WORKDIR="${FIRMA_WORKDIR:-/tmp/firma-digital-build}"
rm -rf "$WORKDIR"
mkdir -p "$WORKDIR"
trap 'rm -rf "$WORKDIR"' EXIT

log() { printf '\n== %s\n' "$*"; }

log "Paquetes del sistema"
if ! command -v patchelf >/dev/null 2>&1; then
    dnf install -y patchelf
fi
for cmd in python3 rpm2cpio cpio unzip curl dnf patchelf; do
    if ! command -v "$cmd" >/dev/null; then
        echo "Falta el comando: $cmd" >&2
        exit 1
    fi
done
if ! systemctl cat pcscd.socket >/dev/null 2>&1; then
    echo "pcscd.socket no está instalado. Instale pcsc-lite y el controlador CCID, y vuelva a ejecutar." >&2
    exit 1
fi
if [[ ! -x /usr/bin/xembedsniproxy ]]; then
    echo "Falta /usr/bin/xembedsniproxy de plasma-workspace. El icono de la bandeja lo necesita." >&2
    exit 1
fi

log "Extraer $ZIP"
unzip -q "$ZIP" -d "$WORKDIR/zip"
IDOPTE_RPM="$(find "$WORKDIR/zip" -name 'scmiddleware-costa-rica-user_idopte_*_amd64.rpm' -print -quit)"
GAUDI_RPM="$(find "$WORKDIR/zip" -name 'agente-gaudi_*_amd64.rpm' -print -quit)"
ASE="$(find "$WORKDIR/zip" -name 'libASEP11.so' -print -quit)"
LASER="$(find "$WORKDIR/zip" -name 'libaseLaserP11.so' -print -quit)"
if [[ -z "$IDOPTE_RPM" || -z "$GAUDI_RPM" || -z "$ASE" || -z "$LASER" ]]; then
    echo "Al zip le falta el RPM de Idopte, el RPM de Agente GAUDI o las bibliotecas PKCS#11 de Athena." >&2
    exit 1
fi

# --no-absolute-filenames es obligatorio. Como root, cpio sin esa opción
# escribiría el contenido de Idopte directo en /usr.
log "Extraer el contenido de Idopte"
mkdir -p "$WORKDIR/idopte"
(
    cd "$WORKDIR/idopte"
    rpm2cpio "$IDOPTE_RPM" | cpio -idm --quiet --no-absolute-filenames
)

log "Descargar bibliotecas de AlmaLinux 9 que OpenMandriva no trae"
# Fijadas por SONAME, sin recompilar en local: WebKitGTK 4.0, libsoup 2.4,
# ICU 67 y libjpeg.so.62. gpgcheck queda apagado porque estos RPM solo se
# desempacan; no se instalan en la base de datos de rpm.
RPMDIR="$WORKDIR/rpms"
mkdir -p "$RPMDIR"
dnf download \
    --repo=alma9-baseos \
    --repo=alma9-appstream \
    --repofrompath=alma9-baseos,https://repo.almalinux.org/almalinux/9/BaseOS/x86_64/os/ \
    --repofrompath=alma9-appstream,https://repo.almalinux.org/almalinux/9/AppStream/x86_64/os/ \
    --setopt=alma9-baseos.gpgcheck=0 \
    --setopt=alma9-appstream.gpgcheck=0 \
    --destdir "$RPMDIR" \
    webkit2gtk3.x86_64 webkit2gtk3-jsc.x86_64 libsoup.x86_64 libicu.x86_64 libjpeg-turbo.x86_64
mkdir -p "$WORKDIR/alma"
for rpm in "$RPMDIR"/*.rpm; do
    (cd "$WORKDIR/alma" && rpm2cpio "$rpm" | cpio -idm --quiet --no-absolute-filenames)
done

log "Preparar el árbol de /opt, ajustar rutas y definir RUNPATH"
export FIRMA_STAGE="$WORKDIR/stage"
export FIRMA_ALMA="$WORKDIR/alma"
export FIRMA_IDOPTE="$WORKDIR/idopte"
export FIRMA_GAUDI_RPM="$GAUDI_RPM"
export FIRMA_ASE="$ASE"
export FIRMA_LASER="$LASER"
export FIRMA_PATCHELF="$(command -v patchelf)"
python3 - << 'PY'
import os
import shutil
import subprocess
from pathlib import Path

STAGE = Path(os.environ["FIRMA_STAGE"])
ALMA = Path(os.environ["FIRMA_ALMA"])
IDOPTE = Path(os.environ["FIRMA_IDOPTE"])
GAUDI_RPM = Path(os.environ["FIRMA_GAUDI_RPM"])
ASE = Path(os.environ["FIRMA_ASE"])
LASER = Path(os.environ["FIRMA_LASER"])
PATCHELF = os.environ["FIRMA_PATCHELF"]

# La misma cantidad de caracteres en ambos lados, para que los bytes
# de los ELF y de los scripts sigan alineados.
PAIRS = [
    (b"/usr/lib/SCMiddleware", b"/opt/lib/SCMiddleware"),
    (b"/usr/share/SCMiddleware", b"/opt/share/SCMiddleware"),
    (b"/usr/lib64/webkit2gtk-4.0", b"/opt/lib64/webkit2gtk-4.0"),
    (b"/usr/libexec/webkit2gtk-4.0", b"/opt/libexec/webkit2gtk-4.0"),
    (b"/usr/lib/x64-athena", b"/opt/lib/x64-athena"),
    (b"/usr/lib/x86-athena", b"/opt/lib/x86-athena"),
]
for old, new in PAIRS:
    if len(old) != len(new):
        raise SystemExit(f"longitudes distintas: {old!r} frente a {new!r}")


def run(cmd):
    print("+", " ".join(cmd))
    subprocess.check_call(cmd)


def copy_tree(src: Path, dst: Path):
    if dst.exists():
        shutil.rmtree(dst)
    shutil.copytree(src, dst, symlinks=True)


def replace_in_file(path: Path, pairs):
    data = path.read_bytes()
    original = data
    counts = {}
    for old, new in pairs:
        n = data.count(old)
        if n:
            data = data.replace(old, new)
            counts[old.decode()] = n
    if data != original:
        path.write_bytes(data)
    return counts


def is_elf(path: Path) -> bool:
    try:
        with path.open("rb") as handle:
            return handle.read(4) == b"\x7fELF"
    except OSError:
        return False


def set_rpath(path: Path, rpath: str):
    if not path.is_file() or path.is_symlink() or not is_elf(path):
        raise SystemExit(f"no es un archivo ELF: {path}")
    run([PATCHELF, "--set-rpath", rpath, str(path)])


def copy_soname(src_dir: Path, dst_dir: Path, prefix: str):
    found = False
    for src in sorted(src_dir.iterdir()):
        name = src.name
        if name != prefix and not name.startswith(prefix + "."):
            continue
        found = True
        dest = dst_dir / name
        if src.is_symlink():
            dest.symlink_to(os.readlink(src))
        else:
            shutil.copy2(src, dest)
    if not found:
        raise SystemExit(f"falta {prefix} en {src_dir}")


def main():
    if STAGE.exists():
        shutil.rmtree(STAGE)
    opt = STAGE / "opt"
    mw = opt / "lib/SCMiddleware"
    libs = opt / "lib/scmiddleware-libs"
    share = opt / "share/SCMiddleware"
    athena = opt / "lib/x64-athena"
    bindir = opt / "bin"

    copy_tree(IDOPTE / "usr/lib/SCMiddleware", mw)
    copy_tree(IDOPTE / "usr/share/SCMiddleware", share)
    athena.mkdir(parents=True)
    shutil.copy2(ASE, athena / "libASEP11.so")
    shutil.copy2(LASER, athena / "libaseLaserP11.so")
    os.chmod(athena / "libASEP11.so", 0o755)
    os.chmod(athena / "libaseLaserP11.so", 0o755)

    libs.mkdir(parents=True)
    alma_lib = ALMA / "usr/lib64"
    for prefix in (
        "libwebkit2gtk-4.0.so.37",
        "libjavascriptcoregtk-4.0.so.18",
        "libsoup-2.4.so.1",
        "libsoup-gnome-2.4.so.1",
        "libicuuc.so.67",
        "libicui18n.so.67",
        "libicudata.so.67",
        "libjpeg.so.62",
    ):
        copy_soname(alma_lib, libs, prefix)

    web_exec = opt / "libexec/webkit2gtk-4.0"
    web_bundle = opt / "lib64/webkit2gtk-4.0/injected-bundle"
    copy_tree(ALMA / "usr/libexec/webkit2gtk-4.0", web_exec)
    web_bundle.mkdir(parents=True)
    shutil.copy2(
        ALMA / "usr/lib64/webkit2gtk-4.0/injected-bundle/libwebkit2gtkinjectedbundle.so",
        web_bundle / "libwebkit2gtkinjectedbundle.so",
    )

    lic = opt / "share/licenses"
    for name in ("webkit2gtk3", "webkit2gtk3-jsc", "libsoup", "libicu", "libjpeg-turbo"):
        src = ALMA / "usr/share/licenses" / name
        if src.is_dir():
            copy_tree(src, lic / name)

    shema = share / "shema"
    shema.mkdir()
    xsd = share / "xsd.bin"
    if not xsd.is_file():
        raise SystemExit(f"falta {xsd}")
    run(["unzip", "-o", "-q", str(xsd), "-d", str(shema)])

    print("+ extraer Agente GAUDI")
    cpio = subprocess.Popen(
        ["cpio", "-idm", "--quiet", "--no-absolute-filenames"],
        cwd=STAGE,
        stdin=subprocess.PIPE,
    )
    rpm = subprocess.Popen(["rpm2cpio", str(GAUDI_RPM)], stdout=cpio.stdin)
    rpm.wait()
    cpio.stdin.close()
    if cpio.wait() != 0 or rpm.returncode != 0:
        raise SystemExit("no se pudo extraer Agente GAUDI")
    if not (opt / "Agente-GAUDI/bin/Agente-GAUDI").is_file():
        raise SystemExit("el paquete de Agente GAUDI no trae el lanzador /opt/Agente-GAUDI")

    # Los archivos nativos conservan el prefijo reubicado. Los jar de Java
    # se dejan firmados y sin cambios: el actualizador los reemplaza, y los
    # enlaces de /usr/lib que se crean después hacen que las rutas
    # originales resuelvan dentro de /opt.
    idopte_pairs = PAIRS[:2] + PAIRS[4:]
    webkit_pairs = PAIRS[2:4]
    print("ajustando archivos de Idopte")
    for path in mw.rglob("*"):
        if path.is_file() and not path.is_symlink():
            counts = replace_in_file(path, idopte_pairs)
            if counts:
                print(f"  {path.relative_to(STAGE)} {counts}")
    for path in share.rglob("*"):
        if path.is_file() and not path.is_symlink() and path.suffix in {".py", ".desktop", ".xml"}:
            counts = replace_in_file(path, idopte_pairs)
            if counts:
                print(f"  {path.relative_to(STAGE)} {counts}")

    webkit_real = [p for p in libs.glob("libwebkit2gtk-4.0.so.37.*") if p.is_file() and not p.is_symlink()]
    if len(webkit_real) != 1:
        raise SystemExit(f"se esperaba una biblioteca de WebKit y se encontró {webkit_real}")
    counts = replace_in_file(webkit_real[0], webkit_pairs)
    print(f"  webkit {counts}")

    print("definiendo RUNPATH")
    both = "/opt/lib/SCMiddleware:/opt/lib/scmiddleware-libs"
    mw_only = "/opt/lib/SCMiddleware"
    for name in ("SCManager", "idocachesrv"):
        set_rpath(mw / name, both)
    for name in ("libidop11.so", "libidolog.so", "libt_ias.so", "legacy.so", "libssl.so.3", "libpodofo.so"):
        set_rpath(mw / name, mw_only)
    for path in libs.iterdir():
        if path.is_file() and not path.is_symlink() and is_elf(path):
            set_rpath(path, "$ORIGIN")
    for helper in web_exec.iterdir():
        if helper.is_file() and not helper.is_symlink() and is_elf(helper):
            set_rpath(helper, "/opt/lib/scmiddleware-libs")
    set_rpath(web_bundle / "libwebkit2gtkinjectedbundle.so", "/opt/lib/scmiddleware-libs")
    set_rpath(athena / "libASEP11.so", "/opt/lib/x64-athena")

    bindir.mkdir()
    (bindir / "scmanager").write_text(
        """#!/bin/sh
if [ ! -S /tmp/.idoss_socket ]; then
    /opt/lib/SCMiddleware/idocachesrv >/tmp/idocachesrv.log 2>&1 &
    sleep 0.4
fi
exec /opt/lib/SCMiddleware/SCManager "$@"
"""
    )
    (bindir / "agente-gaudi").write_text(
        """#!/bin/sh
if [ ! -S /tmp/.idoss_socket ]; then
    /opt/lib/SCMiddleware/idocachesrv >/tmp/idocachesrv.log 2>&1 &
    sleep 0.4
fi
CFG=/opt/Agente-GAUDI/lib/app/Agente-GAUDI.cfg
ensure_cfg() {
    if [ -f "$CFG" ] && ! grep -qxF "$1" "$CFG" 2>/dev/null; then
        printf '\\n%s\\n' "$1" >> "$CFG"
    fi
}
ensure_cfg 'java-options=-javaagent:/opt/Agente-GAUDI/lib/gaudi-tray-agent.jar'
ensure_cfg 'java-options=--add-opens=java.desktop/sun.awt=ALL-UNNAMED'
ensure_cfg 'java-options=--add-opens=java.desktop/sun.awt.X11=ALL-UNNAMED'
exec /opt/Agente-GAUDI/bin/Agente-GAUDI "$@"
"""
    )
    (bindir / "idocachesrv").write_text(
        """#!/bin/sh
exec /opt/lib/SCMiddleware/idocachesrv "$@"
"""
    )
    for exe in bindir.iterdir():
        exe.chmod(0o755)

    etc = STAGE / "etc"
    etc.mkdir()
    shutil.copy2(IDOPTE / "etc/idoss.conf", etc / "idoss.conf")
    shutil.copy2(IDOPTE / "etc/idoss.lic", etc / "idoss.lic")

    apps = STAGE / "usr/share/applications"
    apps.mkdir(parents=True)
    (apps / "SCManager.desktop").write_text(
        """[Desktop Entry]
Name=SCManager
Comment=Administrador de tarjetas inteligentes Idopte
Exec=/opt/bin/scmanager
Icon=/opt/share/SCMiddleware/application.png
Terminal=false
Type=Application
Categories=Utility;
"""
    )
    (apps / "Agente-GAUDI.desktop").write_text(
        """[Desktop Entry]
Version=29.0
Name=Agente-GAUDI
Comment=Agente GAUDI del Banco Central de Costa Rica
Exec=/opt/bin/agente-gaudi
Icon=/opt/Agente-GAUDI/lib/Agente-GAUDI.png
Terminal=false
Type=Application
Categories=Network;Application;
StartupNotify=true
"""
    )
    (apps / "pkcs7.desktop").write_text(
        """[Desktop Entry]
Name=Abrir PKCS#7
Comment=Abrir P7/P7M/P7S con SCManager
Exec=/usr/bin/python3 /opt/share/SCMiddleware/open_pkcs7.py %f
Terminal=false
Type=Application
MimeType=application/pkcs7-mime;application/pkcs7-signature;
NoDisplay=false
"""
    )
    autostart = STAGE / "etc/xdg/autostart"
    autostart.mkdir(parents=True)
    (autostart / "SmartCardMiddleware.desktop").write_text(
        """[Desktop Entry]
Name=SCManager
Exec=/opt/bin/scmanager
Icon=/opt/share/SCMiddleware/application.png
Terminal=false
Type=Application
X-GNOME-Autostart-enabled=true
"""
    )
    mime = STAGE / "usr/share/mime/packages"
    mime.mkdir(parents=True)
    shutil.copy2(IDOPTE / "usr/share/mime/packages/pkcs7-mime.xml", mime / "pkcs7-mime.xml")

    ext_src = IDOPTE / "usr/share/nautilus-python/extensions/CryptoshellExtension.py"
    if ext_src.is_file():
        naut = STAGE / "usr/share/nautilus-python/extensions"
        naut.mkdir(parents=True)
        dest = naut / "CryptoshellExtension.py"
        shutil.copy2(ext_src, dest)
        replace_in_file(dest, idopte_pairs)

    pkcs = STAGE / "etc/pkcs11/modules"
    pkcs.mkdir(parents=True)
    (pkcs / "idopte.module").write_text("module: /opt/lib/SCMiddleware/libidop11.so\n")
    print("preparación lista", STAGE)


if __name__ == "__main__":
    main()
PY

log "Detener las copias que tienen estos archivos abiertos"
if [[ -S "/run/user/$TARGET_UID/bus" ]]; then
    sudo -u "$TARGET_USER" \
        XDG_RUNTIME_DIR="/run/user/$TARGET_UID" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$TARGET_UID/bus" \
        systemctl --user stop idocachesrv.service || true
fi
pkill -u "$TARGET_USER" -x Agente-GAUDI || true
pkill -u "$TARGET_USER" -x SCManager || true
pkill -u "$TARGET_USER" -x idocachesrv || true
sleep 0.5

log "Instalar en /opt"
install -d /opt/lib /opt/share /opt/bin /opt/lib64 /opt/libexec /opt/share/licenses \
    /etc/idoss.licenses /etc/pkcs11/modules /etc/xdg/autostart \
    /usr/share/applications /usr/share/mime/packages \
    /usr/share/nautilus-python/extensions

# Solo nuestros árboles. Nunca los controladores de impresora, Brave
# ni otro software de /opt.
rm -rf \
    /opt/lib/SCMiddleware \
    /opt/lib/scmiddleware-libs \
    /opt/lib/x64-athena \
    /opt/lib64/webkit2gtk-4.0 \
    /opt/libexec/webkit2gtk-4.0 \
    /opt/share/SCMiddleware \
    /opt/Agente-GAUDI \
    /opt/share/licenses/webkit2gtk3 \
    /opt/share/licenses/webkit2gtk3-jsc \
    /opt/share/licenses/libsoup \
    /opt/share/licenses/libicu \
    /opt/share/licenses/libjpeg-turbo
rm -f /opt/bin/scmanager /opt/bin/agente-gaudi /opt/bin/idocachesrv

cp -a "$WORKDIR/stage/opt/lib/SCMiddleware" /opt/lib/
cp -a "$WORKDIR/stage/opt/lib/scmiddleware-libs" /opt/lib/
cp -a "$WORKDIR/stage/opt/lib/x64-athena" /opt/lib/
cp -a "$WORKDIR/stage/opt/lib64/webkit2gtk-4.0" /opt/lib64/
cp -a "$WORKDIR/stage/opt/libexec/webkit2gtk-4.0" /opt/libexec/
cp -a "$WORKDIR/stage/opt/share/SCMiddleware" /opt/share/
cp -a "$WORKDIR/stage/opt/share/licenses/." /opt/share/licenses/
cp -a "$WORKDIR/stage/opt/bin/." /opt/bin/
cp -a "$WORKDIR/stage/opt/Agente-GAUDI" /opt/

owned=(
    /opt/lib/SCMiddleware
    /opt/lib/scmiddleware-libs
    /opt/lib/x64-athena
    /opt/lib64/webkit2gtk-4.0
    /opt/libexec/webkit2gtk-4.0
    /opt/share/SCMiddleware
    /opt/share/licenses/webkit2gtk3
    /opt/share/licenses/webkit2gtk3-jsc
    /opt/share/licenses/libsoup
    /opt/share/licenses/libicu
    /opt/share/licenses/libjpeg-turbo
    /opt/Agente-GAUDI
    /opt/bin/scmanager
    /opt/bin/agente-gaudi
    /opt/bin/idocachesrv
)
for path in "${owned[@]}"; do
    if [[ -e "$path" ]]; then
        chown -R "$TARGET_USER:$TARGET_GROUP" "$path"
    fi
done

# El actualizador restaura jar que todavía dicen /usr/lib/... . Estos
# enlaces dejan las bibliotecas bajo /opt y esa ruta original sigue
# funcionando.
ln -sfn /opt/lib/SCMiddleware /usr/lib/SCMiddleware
ln -sfn /opt/lib/x64-athena /usr/lib/x64-athena

install -m 644 "$WORKDIR/stage/etc/idoss.conf" /etc/idoss.conf
install -m 644 "$WORKDIR/stage/etc/idoss.lic" /etc/idoss.lic
install -m 644 "$WORKDIR/stage/etc/pkcs11/modules/idopte.module" /etc/pkcs11/modules/idopte.module
install -m 644 "$WORKDIR/stage/etc/xdg/autostart/SmartCardMiddleware.desktop" /etc/xdg/autostart/SmartCardMiddleware.desktop
install -m 644 "$WORKDIR/stage/usr/share/applications/SCManager.desktop" /usr/share/applications/SCManager.desktop
install -m 644 "$WORKDIR/stage/usr/share/applications/Agente-GAUDI.desktop" /usr/share/applications/Agente-GAUDI.desktop
install -m 644 "$WORKDIR/stage/usr/share/applications/pkcs7.desktop" /usr/share/applications/pkcs7.desktop
install -m 644 "$WORKDIR/stage/usr/share/mime/packages/pkcs7-mime.xml" /usr/share/mime/packages/pkcs7-mime.xml
if [[ -f "$WORKDIR/stage/usr/share/nautilus-python/extensions/CryptoshellExtension.py" ]]; then
    install -m 644 "$WORKDIR/stage/usr/share/nautilus-python/extensions/CryptoshellExtension.py" \
        /usr/share/nautilus-python/extensions/CryptoshellExtension.py
fi

while IFS= read -r mo; do
    rel="${mo#"$WORKDIR/alma/usr/share/locale/"}"
    install -D -m 644 "$mo" "/usr/share/locale/$rel"
done < <(find "$WORKDIR/alma/usr/share/locale" -name 'WebKitGTK-4.0.mo')

if command -v update-desktop-database >/dev/null; then
    update-desktop-database /usr/share/applications || true
fi
if command -v update-mime-database >/dev/null; then
    update-mime-database /usr/share/mime || true
fi
if ! rpm -q hyphen >/dev/null 2>&1; then
    dnf install -y hyphen || true
fi

log "Puente de la bandeja de Plasma y agente de bandeja de GAUDI"
# Plasma 6 no posee la selección antigua de la bandeja X11. La posee
# xembedsniproxy, pero su archivo .desktop tiene que llamarse
# org.kde.xembedsniproxy.desktop. Si no, el portal rechaza el id de la
# aplicación y la selección nunca se reclama.
cat > /usr/share/applications/org.kde.xembedsniproxy.desktop << 'EOF'
[Desktop Entry]
Type=Application
Name=Proxy SNI de XEmbed
Comment=Pasa los iconos antiguos de la bandeja X11 al notificador de estado de Plasma
Exec=xembedsniproxy
Icon=preferences-desktop-notification
NoDisplay=true
StartupNotify=false
OnlyShowIn=KDE;
X-KDE-Wayland-VirtualKeyboard=none
EOF
update-desktop-database /usr/share/applications || true

install -d "$TARGET_HOME/.local/share/applications" \
    "$TARGET_HOME/.config/autostart" \
    "$TARGET_HOME/.config/pkcs11/modules" \
    "$TARGET_HOME/.config/systemd/user/plasma-xembedsniproxy.service.d"
install -m 644 /usr/share/applications/org.kde.xembedsniproxy.desktop \
    "$TARGET_HOME/.local/share/applications/org.kde.xembedsniproxy.desktop"
install -m 644 /usr/share/applications/Agente-GAUDI.desktop \
    "$TARGET_HOME/.config/autostart/Agente-GAUDI.desktop"
install -m 644 /etc/xdg/autostart/SmartCardMiddleware.desktop \
    "$TARGET_HOME/.config/autostart/SmartCardMiddleware.desktop"
install -m 644 /etc/pkcs11/modules/idopte.module \
    "$TARGET_HOME/.config/pkcs11/modules/idopte.module"
cat > "$TARGET_HOME/.config/systemd/user/plasma-xembedsniproxy.service.d/locale.conf" << 'EOF'
[Service]
Environment=LANG=C.UTF-8
Environment=LC_ALL=C.UTF-8
EOF
cat > "$TARGET_HOME/.config/systemd/user/idocachesrv.service" << 'EOF'
[Unit]
Description=Caché de tarjetas inteligentes de Idopte
After=graphical-session.target

[Service]
Type=forking
ExecStart=/opt/lib/SCMiddleware/idocachesrv
GuessMainPID=yes
Restart=on-failure
RestartSec=2

[Install]
WantedBy=default.target
EOF
chown -R "$TARGET_USER:$TARGET_GROUP" \
    "$TARGET_HOME/.local/share/applications/org.kde.xembedsniproxy.desktop" \
    "$TARGET_HOME/.config/autostart/Agente-GAUDI.desktop" \
    "$TARGET_HOME/.config/autostart/SmartCardMiddleware.desktop" \
    "$TARGET_HOME/.config/pkcs11/modules/idopte.module" \
    "$TARGET_HOME/.config/systemd/user/idocachesrv.service" \
    "$TARGET_HOME/.config/systemd/user/plasma-xembedsniproxy.service.d"

# El agente es una sola clase. No modifica el jar firmado de GAUDI. El
# proxy de la bandeja de Plasma envía el clic a la ventana embebida
# exterior, que no selecciona eventos de botón, así que Java no lo ve.
# Después de que el icono se acopla, el agente selecciona esos eventos.
# Un clic llama entonces a windowDeiconified, que muestra el menú Swing
# de Linux de GAUDI. El marco esconde ese menú al perder el foco, incluso
# durante la propia apertura, así que el agente quita ese escucha mientras
# abre y lo vuelve a poner cuando el menú ya está visible.
cat > "$WORKDIR/GaudiTrayAgent.java" << 'EOF'
import java.awt.AWTException;
import java.awt.Component;
import java.awt.Frame;
import java.awt.Image;
import java.awt.SystemTray;
import java.awt.TrayIcon;
import java.awt.Window;
import java.awt.event.MouseEvent;
import java.awt.event.MouseListener;
import java.awt.event.WindowEvent;
import java.awt.event.WindowListener;
import java.lang.instrument.Instrumentation;
import java.lang.reflect.Method;
import javax.swing.SwingUtilities;

public final class GaudiTrayAgent implements MouseListener {
    private static final long BUTTON_MASK = (1L << 17) | 4L | 8L;
    private static Frame menuFrame;
    private static Window embeddedFrame;
    private static Method showMenu;
    private static TrayIcon trayIcon;
    private static Image lastImage;
    private static long lastOpen;

    public static void premain(String arguments, Instrumentation instrumentation) {
        Thread watcher = new Thread(GaudiTrayAgent::installWhenReady, "gaudi-tray-menu");
        watcher.setDaemon(true);
        watcher.start();
    }

    static void installWhenReady() {
        try {
            for (int attempt = 0; attempt < 120; attempt++) {
                Window frame = findMenuFrame();
                if (frame != null && SystemTray.isSupported()) {
                    install(frame);
                    return;
                }
                Thread.sleep(500);
            }
            System.err.println("GaudiTrayAgent: no apareció la ventana del menú");
        } catch (Throwable failure) {
            failure.printStackTrace();
        }
    }

    static Window findMenuFrame() {
        for (Window window : Window.getWindows()) {
            if ("Tray.q".equals(window.getClass().getName())) {
                return window;
            }
        }
        return null;
    }

    static Window findEmbeddedFrame() {
        for (Window window : Window.getWindows()) {
            if (window.getClass().getName().endsWith("XTrayIconEmbeddedFrame")) {
                return window;
            }
        }
        return null;
    }

    static void install(Window frame) throws Exception {
        menuFrame = (Frame) frame;
        showMenu = frame.getClass().getMethod("windowDeiconified", WindowEvent.class);
        lastImage = menuFrame.getIconImage();
        trayIcon = new TrayIcon(lastImage, "Agente GAUDI");
        trayIcon.setImageAutoSize(true);
        trayIcon.addMouseListener(new GaudiTrayAgent());
        SwingUtilities.invokeAndWait(GaudiTrayAgent::addIcon);
        armEmbeddedFrame();
        Thread iconSync = new Thread(GaudiTrayAgent::syncIcon, "gaudi-tray-icon");
        iconSync.setDaemon(true);
        iconSync.start();
    }

    static void addIcon() {
        try {
            menuFrame.setState(Frame.ICONIFIED);
            SystemTray.getSystemTray().add(trayIcon);
            System.err.println("GaudiTrayAgent: icono de bandeja listo");
        } catch (AWTException failure) {
            failure.printStackTrace();
        }
    }

    static void attachEmbeddedListener() {
        embeddedFrame.addMouseListener(new GaudiTrayAgent());
    }

    static void armEmbeddedFrame() {
        try {
            embeddedFrame = findEmbeddedFrame();
            if (embeddedFrame == null) {
                System.err.println("GaudiTrayAgent: falta el marco embebido");
                return;
            }
            SwingUtilities.invokeAndWait(GaudiTrayAgent::attachEmbeddedListener);
            Class<?> accessor = Class.forName("sun.awt.AWTAccessor");
            Object componentAccessor = accessor.getMethod("getComponentAccessor").invoke(null);
            Class<?> peerAccessor = Class.forName("sun.awt.AWTAccessor$ComponentAccessor");
            Object peer = peerAccessor.getMethod("getPeer", Component.class)
                .invoke(componentAccessor, embeddedFrame);
            long windowId = (Long) peer.getClass().getMethod("getWindow").invoke(peer);
            Class<?> toolkit = Class.forName("sun.awt.X11.XToolkit");
            Class<?> xlib = Class.forName("sun.awt.X11.XlibWrapper");
            Method lock = toolkit.getMethod("awtLock");
            Method unlock = toolkit.getMethod("awtUnlock");
            long display = (Long) toolkit.getMethod("getDisplay").invoke(null);
            Method select = xlib.getDeclaredMethod("XSelectInput", long.class, long.class, long.class);
            select.setAccessible(true);
            lock.invoke(null);
            try {
                select.invoke(null, display, windowId, BUTTON_MASK);
            } finally {
                unlock.invoke(null);
            }
            System.err.println("GaudiTrayAgent: eventos de botón activados");
        } catch (Throwable failure) {
            failure.printStackTrace();
        }
    }

    static void syncIcon() {
        while (true) {
            try {
                Thread.sleep(700);
                Image current = menuFrame.getIconImage();
                if (current != null && current != lastImage) {
                    lastImage = current;
                    trayIcon.setImage(current);
                }
            } catch (InterruptedException interrupted) {
                return;
            }
        }
    }

    static void openMenu() {
        long now = System.currentTimeMillis();
        if (now - lastOpen < 400) {
            return;
        }
        lastOpen = now;
        try {
            for (WindowListener listener : menuFrame.getWindowListeners()) {
                if (listener == menuFrame) {
                    menuFrame.removeWindowListener(listener);
                }
            }
            menuFrame.setVisible(true);
            menuFrame.setState(Frame.NORMAL);
            menuFrame.toFront();
            showMenu.invoke(menuFrame, new WindowEvent(menuFrame, WindowEvent.WINDOW_DEICONIFIED));
            System.err.println("GaudiTrayAgent: menú abierto");
            Thread restore = new Thread(GaudiTrayAgent::restoreDeactivate, "gaudi-tray-dismiss");
            restore.setDaemon(true);
            restore.start();
        } catch (Throwable failure) {
            failure.printStackTrace();
        }
    }

    static void restoreDeactivate() {
        try {
            Thread.sleep(400);
        } catch (InterruptedException interrupted) {
            return;
        }
        SwingUtilities.invokeLater(GaudiTrayAgent::addDeactivateListener);
    }

    static void addDeactivateListener() {
        for (WindowListener listener : menuFrame.getWindowListeners()) {
            if (listener == menuFrame) {
                return;
            }
        }
        menuFrame.addWindowListener((WindowListener) menuFrame);
    }

    @Override
    public void mouseReleased(MouseEvent event) {
        SwingUtilities.invokeLater(GaudiTrayAgent::openMenu);
    }

    @Override
    public void mouseClicked(MouseEvent event) {
    }

    @Override
    public void mousePressed(MouseEvent event) {
        SwingUtilities.invokeLater(GaudiTrayAgent::openMenu);
    }

    @Override
    public void mouseEntered(MouseEvent event) {
    }

    @Override
    public void mouseExited(MouseEvent event) {
    }
}
EOF
curl -fsSL -o "$WORKDIR/ecj.jar" \
    https://repo1.maven.org/maven2/org/eclipse/jdt/ecj/3.38.0/ecj-3.38.0.jar
/opt/Agente-GAUDI/lib/runtime/bin/java -jar "$WORKDIR/ecj.jar" \
    -source 17 -target 17 -d "$WORKDIR" "$WORKDIR/GaudiTrayAgent.java"
python3 - "$WORKDIR/GaudiTrayAgent.class" /opt/Agente-GAUDI/lib/gaudi-tray-agent.jar << 'PY'
import sys
import zipfile
from pathlib import Path
class_path, jar_path = sys.argv[1:]
with zipfile.ZipFile(jar_path, "w") as jar:
    info = zipfile.ZipInfo("META-INF/MANIFEST.MF")
    info.compress_type = zipfile.ZIP_STORED
    jar.writestr(info, "Premain-Class: GaudiTrayAgent\nCan-Redefine-Classes: false\n\n")
    jar.write(class_path, "GaudiTrayAgent.class")
Path(jar_path).chmod(0o644)
PY
chown "$TARGET_USER:$TARGET_GROUP" /opt/Agente-GAUDI/lib/gaudi-tray-agent.jar
CFG=/opt/Agente-GAUDI/lib/app/Agente-GAUDI.cfg
ensure_javaopt() {
    if ! grep -qxF "$1" "$CFG"; then
        printf '\n%s\n' "$1" >> "$CFG"
    fi
}
ensure_javaopt 'java-options=-javaagent:/opt/Agente-GAUDI/lib/gaudi-tray-agent.jar'
ensure_javaopt 'java-options=--add-opens=java.desktop/sun.awt=ALL-UNNAMED'
ensure_javaopt 'java-options=--add-opens=java.desktop/sun.awt.X11=ALL-UNNAMED'
chown "$TARGET_USER:$TARGET_GROUP" "$CFG"

log "Revisar el enlazador dinámico"
missing=0
for bin in /opt/lib/SCMiddleware/SCManager /opt/lib/SCMiddleware/libidop11.so \
           /opt/lib/SCMiddleware/idocachesrv /opt/libexec/webkit2gtk-4.0/WebKitWebProcess \
           /opt/lib/x64-athena/libASEP11.so /opt/Agente-GAUDI/bin/Agente-GAUDI \
           /opt/Agente-GAUDI/lib/runtime/bin/java; do
    if ldd "$bin" | grep -q 'not found'; then
        echo "Bibliotecas sin resolver en $bin" >&2
        ldd "$bin" >&2 || true
        missing=1
    fi
done
if [[ "$missing" -ne 0 ]]; then
    exit 1
fi

log "Servicios"
systemctl enable --now pcscd.socket
systemctl start pcscd.socket

run_user() {
    sudo -u "$TARGET_USER" \
        XDG_RUNTIME_DIR="/run/user/$TARGET_UID" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$TARGET_UID/bus" \
        "$@"
}
if [[ -S "/run/user/$TARGET_UID/bus" ]]; then
    sudo -u "$TARGET_USER" update-desktop-database "$TARGET_HOME/.local/share/applications" || true
    run_user systemctl --user daemon-reload
    run_user systemctl --user enable --now idocachesrv.service || true
    run_user systemctl --user try-restart xdg-desktop-portal.service || true
    run_user systemctl --user try-restart xdg-desktop-portal-kde.service || true
    run_user systemctl --user restart plasma-xembedsniproxy.service || true
else
    echo "No hay bus de usuario en /run/user/$TARGET_UID/bus."
    echo "Entre una vez al escritorio y luego ejecute:"
    echo "  systemctl --user enable --now idocachesrv.service"
    echo "  systemctl --user restart plasma-xembedsniproxy.service"
fi

cat << EOF

Instalado.
  Middleware:       /opt/lib/SCMiddleware
  Bibliotecas:      /opt/lib/scmiddleware-libs
  Agente:           /opt/bin/agente-gaudi
  Caché de tarjeta: systemctl --user status idocachesrv.service
  Lector:           systemctl status pcscd.socket

Arranque el agente (también arranca al iniciar sesión):
  /opt/bin/agente-gaudi

El icono de la bandeja es un marco Java embebido dentro de la bandeja
del sistema de Plasma. Si el panel está lleno, búsquelo bajo la flecha
de iconos ocultos.
EOF
