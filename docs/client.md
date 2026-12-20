# PolyDesk client notes

Short help pages the client links to.

## Enable permissions

macOS asks for permissions the first time PolyDesk is used.

1. Open **System Settings → Privacy & Security**.
2. Turn PolyDesk on in **Screen Recording** (to show the screen) and **Accessibility** (to control mouse and keyboard). **Input Monitoring** may also be needed.
3. Quit and start PolyDesk again so the new permissions apply.

If PolyDesk is already in a list but does not work, remove it with the **−** button and add it again.

## X11 required

Screen capture and input control on Linux work best in an X11 (Xorg) session. Wayland support is experimental.

- On the login screen, pick an Xorg session (for example "Ubuntu on Xorg") from the gear menu before signing in.
- Or turn Wayland off for the whole system. With GDM, set `WaylandEnable=false` in `/etc/gdm3/custom.conf` (`/etc/gdm/custom.conf` on some systems) and restart.

## Login screen

A login screen running on Wayland cannot be shared. To reach the login screen remotely, turn Wayland off for the display manager (see [X11 required](#x11-required)) and restart the computer.
