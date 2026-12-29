# Firma Digital en OpenMandriva

Este directorio contiene el paquete oficial de Linux del BCCR para Firma
Digital (`sfd_ClientesLinux_RPM64_rev26_08.zip`) y `install-openmandriva.sh`,
que instala ese paquete en OpenMandriva Lx x86_64.

Los RPM se compilaron para RHEL 9. Este paquete lo instala en OpenMandriva Lx rolling
(ROME). El paquete de Idopte no se puede reubicar, su script de
postinstalación llama a `chkconfig` y `service` de RHEL, y el sistema no
trae cuatro bibliotecas con las que se enlazó el middleware. El script
desempaca los mismos binarios bajo `/opt`, coloca esas bibliotecas a su
lado y deja intacto el resto de `/opt`.

La instalación en esta máquina ya está hecha. Vuelva a ejecutar el script
solo cuando quiera reconstruirla. Una nueva ejecución detiene primero
Agente GAUDI, SCManager e `idocachesrv`, porque reemplaza los archivos que
esos procesos tienen abiertos.

```bash
sudo ./install-openmandriva.sh
```

Ejecútelo desde este directorio, con la cuenta del escritorio. `sudo` debe
registrar esa cuenta (`SUDO_USER`). El script necesita red, `patchelf`
(instala el paquete de la distribución si falta), `pcscd` y
`/usr/bin/xembedsniproxy` de Plasma.

## Qué se instala

| Ruta | Función |
| --- | --- |
| `/opt/lib/SCMiddleware` | Idopte SmartCardMiddleware 6.23.50.5 |
| `/opt/lib/scmiddleware-libs` | Copias privadas de las bibliotecas de RHEL 9 indicadas abajo |
| `/opt/lib64/webkit2gtk-4.0` | Paquete inyectado de WebKitGTK 4.0 |
| `/opt/libexec/webkit2gtk-4.0` | Procesos auxiliares de WebKit |
| `/opt/lib/x64-athena` | Módulos PKCS#11 de Athena `libASEP11.so` y `libaseLaserP11.so` |
| `/opt/share/SCMiddleware` | Perfiles, gráficos y los esquemas XML de `xsd.bin` |
| `/opt/Agente-GAUDI` | Agente GAUDI 29.0 y su Java 17 incluido |
| `/opt/bin/scmanager` | Arranca la caché de la tarjeta si hace falta y luego SCManager |
| `/opt/bin/idocachesrv` | Caché de tarjetas de Idopte |
| `/opt/bin/agente-gaudi` | Arranca la caché de la tarjeta si hace falta y luego Agente GAUDI |
| `/etc/idoss.conf`, `/etc/idoss.lic` | Configuración y licencia del middleware, tomadas del RPM |
| `/etc/pkcs11/modules/idopte.module` | Registra `libidop11.so` en p11-kit |
| `/usr/lib/SCMiddleware` | Enlace simbólico a `/opt/lib/SCMiddleware` |
| `/usr/lib/x64-athena` | Enlace simbólico a `/opt/lib/x64-athena` |

El script no instala los certificados de las autoridades del zip en el
almacén de confianza del sistema. Hágalo solo si una verificación de firma
informa que la cadena está rota. 

Los archivos bajo `/opt` pertenecen al usuario del escritorio. Así el
actualizador de GAUDI puede reemplazar sus propios jar. La configuración
bajo `/etc` y los dos enlaces bajo `/usr/lib` siguen perteneciendo a root.

## Por qué las bibliotecas son privadas

OpenMandriva ya tiene GTK 3, pcsclite, OpenSSL 3, libxml2 y un ICU más
nuevo. No tiene estos SONAME, y las bibliotecas más nuevas de la
distribución no sirven de reemplazo:

- `libwebkit2gtk-4.0.so.37` y `libjavascriptcoregtk-4.0.so.18` (WebKitGTK 4.0; la distribución tiene 4.1 y 6.0)
- `libsoup-2.4.so.1`
- `libicuuc.so.67`, `libicui18n.so.67`, `libicudata.so.67` (la distribución tiene ICU 79)
- `libjpeg.so.62`

El script descarga esos cinco paquetes x86_64 de AlmaLinux 9, los
desempaca y conserva solo las bibliotecas que faltan y los programas
auxiliares de WebKit. Los textos de licencia LGPL/BSD se copian a
`/opt/share/licenses/`. `gpgcheck` queda apagado en esa descarga porque
los paquetes se desempacan en `/opt`; no se instalan con `rpm`.

WebKit sigue buscando sus auxiliares en directorios fijos. Esas cadenas
tienen la misma longitud que las rutas bajo `/opt`, así que el script las
reescribe dentro de la biblioteca de WebKit:

- `/usr/lib64/webkit2gtk-4.0` pasa a `/opt/lib64/webkit2gtk-4.0`
- `/usr/libexec/webkit2gtk-4.0` pasa a `/opt/libexec/webkit2gtk-4.0`

El mismo cambio mueve a `/opt` las cadenas propias del middleware
`/usr/lib/SCMiddleware` y `/usr/share/SCMiddleware`, y las de Athena
`/usr/lib/x64-athena` y `/usr/lib/x86-athena`.

Después `patchelf` define `DT_RUNPATH`:

- `SCManager` e `idocachesrv` buscan en `/opt/lib/SCMiddleware` y `/opt/lib/scmiddleware-libs`
- las bibliotecas propias de OpenSSL, PKCS#11, registro, token y PDF del middleware buscan en `/opt/lib/SCMiddleware`, de modo que cargan su `libcrypto.so.3` incluido
- cada biblioteca incluida busca en `$ORIGIN`
- los auxiliares de WebKit buscan en `/opt/lib/scmiddleware-libs`
- `libASEP11.so` busca en `/opt/lib/x64-athena`

Siguen en uso las copias del sistema de fontconfig, freetype, png y bzip2.
Los nombres de archivo que vienen junto al middleware no coinciden con
esos SONAME, así que no se crean enlaces extra para ellos.

## Cómo se lee la tarjeta

1. `pcscd.socket` queda habilitado. El demonio habla con el lector USB por el controlador CCID. En esta máquina el lector es un Bit4id miniLector-s (id USB `25dd:1101`).
2. El servicio de usuario `idocachesrv.service` ejecuta `/opt/lib/SCMiddleware/idocachesrv`. Hace un doble fork, escucha en `/tmp/.idoss_socket` y sale si ese socket ya existe. Por eso la unidad es `Type=forking` y no se arranca una segunda copia mientras el socket está presente.
3. `libidop11.so` es el módulo PKCS#11. p11-kit lo carga desde `/etc/pkcs11/modules/idopte.module` y desde el mismo archivo en `~/.config/pkcs11/modules/`.
4. SCManager es el proceso residente de Idopte. Al iniciar sesión, `~/.config/autostart/SmartCardMiddleware.desktop` ejecuta `/opt/bin/scmanager`. Posee el nombre D-Bus `fr.idopte.scmiddleware` y escucha en localhost. No abre una ventana normal.
5. Agente GAUDI es la aplicación Java del BCCR. `/opt/bin/agente-gaudi` la ejecuta, y `~/.config/autostart/Agente-GAUDI.desktop` hace lo mismo al iniciar sesión.

Liste el lector y los certificados sin PIN:

```bash
pkcs11-tool --module /opt/lib/SCMiddleware/libidop11.so -L
pkcs11-tool --module /opt/lib/SCMiddleware/libidop11.so -O --type cert
```

En esta máquina esos comandos vieron la ranura 0 como el Bit4id miniLector-s, un token con etiqueta BCCR, modelo NXP ChipDoc, y los dos certificados: el de autenticación y el de firma. Firmar e iniciar sesión siguen pidiendo el PIN dentro de la aplicación. No escriba el PIN en la línea de comandos.

`idoss.conf` apunta la licencia a `/etc`, las trazas a `/tmp` y los perfiles a `~/.local/share/SCMiddleware/Profiles`. La interfaz del token es `IAS = libt_ias.so`. `xsd.bin` se desempaca en `/opt/share/SCMiddleware/shema` (esa ortografía es la que usa el middleware).

## Por qué `/usr/lib` conserva dos enlaces

El actualizador de Agente GAUDI descarga el jar oficial firmado en
`~/.cache/Agente-GAUDI/` y también puede reemplazar una copia con permiso
de escritura bajo `/opt`. Ese jar pide
`/usr/lib/SCMiddleware/libidop11.so` y la biblioteca Athena en
`/usr/lib/x64-athena`. Reescribir el jar rompe su firma, y marcarlo como
inmutable hace que Java se niegue a abrirlo.

Los enlaces dejan los archivos reales bajo `/opt` y hacen que las rutas de
dentro del jar firmado funcionen, también después de que el actualizador
reemplace el jar:

```text
/usr/lib/SCMiddleware -> /opt/lib/SCMiddleware
/usr/lib/x64-athena  -> /opt/lib/x64-athena
```

## Agente GAUDI en la bandeja del sistema

GAUDI ya trae un icono de `java.awt.SystemTray`. En Linux el programa sin
cambios no lo usa. `Tray/m` mira `os.name` y, si esa cadena no contiene
`windows` ni `os x`, construye un `JFrame` oculto de 1×1. Si
`SystemTray.add` lanza una excepción, ese mismo código llama a
`System.exit`.

Plasma 6 no posee la selección X11 antigua `_NET_SYSTEM_TRAY_S0`. La posee
el programa `xembedsniproxy` de `plasma-workspace`. Solo reclama esa
selección después de registrar el id de aplicación
`org.kde.xembedsniproxy` en el portal del escritorio, y el archivo que
trae Plasma se llama `xembedsniproxy.desktop`, así que el portal lo
rechaza. El script instala `org.kde.xembedsniproxy.desktop` en
`/usr/share/applications` y en `~/.local/share/applications`, y luego
reinicia el proxy.

Con la selección tomada, un icono Java se acopla a la bandeja. El proxy
convierte esa ventana XEmbed en un elemento del notificador de estado de
Plasma. El id del elemento es `JavaEmbeddedFrame`, que es la ventana que
Java crea para el icono. La imagen es el estado de GAUDI (desconectado,
conectado, reconectando o error). Si el panel está lleno, el icono queda
detrás de la flecha de iconos ocultos de la bandeja. El clic izquierdo o
el clic derecho abre el menú.

El clic derecho sí llega al proxy de la bandeja, pero el proxy lo reenvía
a la ventana embebida exterior. Esa ventana solo escucha eventos de
estructura, así que Java descarta el clic y no aparece ningún menú.
Después de que el icono se acopla, el agente de la bandeja selecciona la
pulsación y la suelta del botón en esa ventana. El clic llama entonces a
`windowDeiconified`, que abre el menú Swing de Linux de GAUDI: Conectar,
Desconectar, Configuración, Ayuda y Salir. El marco oculto normalmente
esconde ese menú en cuanto pierde el foco, incluso mientras el menú se
está abriendo, así que el agente quita ese escucha durante la apertura y
lo vuelve a poner cuando el menú ya está visible. Un clic posterior fuera
del menú lo cierra.

El jar firmado no se edita en disco.
`/opt/Agente-GAUDI/lib/gaudi-tray-agent.jar` es un agente de Java cargado
desde `Agente-GAUDI.cfg`. `/opt/bin/agente-gaudi` vuelve a poner la línea
`javaagent` y las dos líneas `--add-opens` si una actualización las borra.
Esas aperturas permiten al agente seleccionar los eventos de botón de X.
El agente escribe `GaudiTrayAgent: icono de bandeja listo` y
`GaudiTrayAgent: eventos de botón activados` al arrancar, y
`GaudiTrayAgent: menú abierto` en cada clic.

Si falta el icono después de reiniciar el equipo, cierre GAUDI y ábralo de
nuevo. El proxy tiene que poseer la selección antes de que arranque el
proceso del agente, porque Java decide al inicio si la bandeja está
disponible. El orden al entrar es primero el proxy (Plasma lo arranca con
la sesión) y después la entrada de inicio automático de GAUDI.

## Qué hace la red

Cada arranque registra `UnknownHostException` para
`API.GAUDI.WAN.SINPE.FI.CR`. Ese nombre está en la red privada del BCCR y
no se resuelve desde internet público. El agente sigue con el concentrador
público `HUB.GAUDI.SINPE.FI.CR` y el actualizador público
`Actualizador.GAUDI.SINPE.FI.CR`. Una sesión que funciona registra
`El estado de la sesion: Conectado`.

## Qué se comprobó en esta máquina

- `ldd` sobre SCManager, `libidop11.so`, `idocachesrv`, `WebKitWebProcess`, `libASEP11.so`, el lanzador de GAUDI y el `java` incluido no reportó bibliotecas faltantes.
- `pcscd.socket` está habilitado. El servicio de usuario `idocachesrv` está habilitado.
- `pkcs11-tool -L` y `pkcs11-tool -O --type cert` funcionaron con el lector y la tarjeta insertados, sin enviar un PIN.
- SCManager siguió en ejecución y poseía `fr.idopte.scmiddleware`.
- Agente GAUDI llegó a `Conectado` en el concentrador público.
- `xembedsniproxy` posee `_NET_SYSTEM_TRAY_S0` y el icono de GAUDI permanece registrado como `JavaEmbeddedFrame`. Un clic derecho entregado por ese proxy abrió el menú Swing encima del icono y lo dejó visible; un clic en otro lugar lo ocultó. Una prueba aparte de JavaFX con `SystemTray` se acopló y se desacopló del mismo modo, y así se evitó la ruta de `System.exit`.

## Uso diario

```bash
/opt/bin/agente-gaudi
/opt/bin/scmanager
systemctl --user status idocachesrv.service
systemctl status pcscd.socket
```

Los registros de los arranques manuales de esta sesión quedaron en
`/tmp/gaudi*.log`. La aplicación también escribe
`~/.cache/Agente-GAUDI/Firmador-BCCR.log`. Esos registros incluyen
material de certificados y tokens de sesión. No los publique.

`~/.idoss.conf` lo escribe SCManager y contiene su clave local de la
interfaz. Deje ese archivo en el directorio personal.

## Quitar la instalación

Detenga los procesos y luego borre solo estas rutas:

```bash
systemctl --user disable --now idocachesrv.service
sudo systemctl disable --now pcscd.socket   # solo si nadie más usa el lector
sudo rm -rf /opt/lib/SCMiddleware /opt/lib/scmiddleware-libs /opt/lib/x64-athena \
    /opt/lib64/webkit2gtk-4.0 /opt/libexec/webkit2gtk-4.0 /opt/share/SCMiddleware \
    /opt/Agente-GAUDI \
    /opt/share/licenses/webkit2gtk3 /opt/share/licenses/webkit2gtk3-jsc \
    /opt/share/licenses/libsoup /opt/share/licenses/libicu \
    /opt/share/licenses/libjpeg-turbo
sudo rm -f /opt/bin/scmanager /opt/bin/agente-gaudi /opt/bin/idocachesrv \
    /usr/lib/SCMiddleware /usr/lib/x64-athena \
    /etc/idoss.conf /etc/idoss.lic /etc/pkcs11/modules/idopte.module \
    /etc/xdg/autostart/SmartCardMiddleware.desktop \
    /usr/share/applications/SCManager.desktop \
    /usr/share/applications/Agente-GAUDI.desktop \
    /usr/share/applications/pkcs7.desktop \
    /usr/share/applications/org.kde.xembedsniproxy.desktop \
    /usr/share/mime/packages/pkcs7-mime.xml \
    /usr/share/nautilus-python/extensions/CryptoshellExtension.py
rm -f ~/.config/autostart/Agente-GAUDI.desktop \
    ~/.config/autostart/SmartCardMiddleware.desktop \
    ~/.config/pkcs11/modules/idopte.module \
    ~/.local/share/applications/org.kde.xembedsniproxy.desktop \
    ~/.config/systemd/user/idocachesrv.service
rm -rf ~/.config/systemd/user/plasma-xembedsniproxy.service.d
```

Deshabilitar `pcscd.socket` afecta a todos los lectores de tarjetas
inteligentes del equipo, así que omita esa línea si otra pila de tarjetas
lo necesita. Las traducciones `WebKitGTK-4.0.mo` de WebKit bajo
`/usr/share/locale` pueden quedarse; solo agregan textos traducidos.
