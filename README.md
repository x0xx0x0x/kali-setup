# kali-setup

Scripts para preparar una VM Kali x86_64 (KDE Plasma) para pruebas de seguridad autorizadas.

> Estado: ejecutado en una VM Kali 2026.4 (VMware). No todas las herramientas se han probado una a una.
> Toma un snapshot antes de ejecutarlo.

## kali-setup.sh

Ejecutar como usuario normal con sudo (no con `sudo ./kali-setup.sh`):

```bash
./kali-setup.sh --dry-run          # muestra que haria
./kali-setup.sh                    # todo
./kali-setup.sh --only web,ad      # solo esos modulos
./kali-setup.sh --skip mobile      # todo menos esos
```

Modulos: user, system, kde, base, web, ad, cloud, mobile, exploit, maldoc, intel,
docker, apps, ai, tools, shell, theme, wallpaper, workspace, versions.

**Atencion:** el modulo `user` crea un usuario nuevo (pide la clave), cambia el
hostname y programa la eliminacion del usuario `kali` y de `/home/kali` en el
siguiente arranque. Usa `--keep-kali` para solo bloquearlo, o `--skip user` para
no tocar usuarios. Se configura con `NEW_USER`, `NEW_HOST`, `TIMEZONE` y `KEYMAP`.

### Fondo de pantalla

Por defecto se usa `wallpapers/A-terminal.png`; hay mas opciones en `wallpapers/`.
Para otra imagen, copiala como `wallpaper.png` (o `.jpg`) junto al script o usa `WALLPAPER=/ruta`.
Se aplica una sola vez, en el primer inicio de sesion en Plasma: los cambios manuales se conservan.

### Actualizar una VM ya instalada

```bash
cd ~/kali-setup && git pull
bash kali-setup.sh --only shell --no-upgrade   # terminal, prompt y colores
```

Cierra todas las ventanas de Konsole despues.

### Problemas conocidos

- `zsh/mathfunc ... GLIBC_x.y not found` al abrir una pestana: el modulo `shell` lo detecta y silencia
  el error en `~/.zshrc`. La linea se retira sola al volver a ejecutar el modulo cuando Kali lo corrija.
- La barra de botones de Konsole sigue visible: clic derecho sobre ella y desmarcarla.
- Cursor invisible en VMware (no lo corrige el script): prueba a subir la compatibilidad de hardware
  de la VM o a definir `KWIN_FORCE_SW_CURSOR=1`.

## tor-rotate.py

Proxy SOCKS5 local que cambia de circuito Tor cada N segundos. Requiere `tor` y `curl`.

```bash
./tor-rotate.py                    # 127.0.0.1:9060, rota cada 5 s
curl --socks5-hostname 127.0.0.1:9060 https://check.torproject.org/api/ip
```

Solo TCP. Las conexiones abiertas conservan su circuito y la IP de salida puede repetirse.
