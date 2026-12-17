#!/usr/bin/env python3
"""Captures Play Store screenshots from a USB-connected Android phone.

Runs integration_test/store_screenshots_test.dart on the device. Each time
the test prints `STRIDE_SHOT <lang>/<name>`, the screen is captured with adb
into screenshots/play-store/<lang>/<name>.png.

While it runs, the phone is temporarily put in a Play-friendly 1080x1920
(9:16) resolution with Android's demo status bar (clean clock, full battery,
no notifications). Both are always restored afterwards, and the test build
of the app is uninstalled so it can't clash with the Play Store install.

Usage: python3 tool/store_screenshots.py [device-serial] [--only 04_live_run]
"""
import os
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "screenshots", "play-store")
PACKAGE = "in.moops.stride"


def adb(serial, *args, check=True, capture=False):
    cmd = ["adb", "-s", serial, *args]
    if capture:
        return subprocess.run(cmd, check=check, capture_output=True).stdout
    subprocess.run(cmd, check=check, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def demo(serial, command, **extras):
    args = ["shell", "am", "broadcast", "-a", "com.android.systemui.demo", "-e", "command", command]
    for k, v in extras.items():
        args += ["-e", k, v]
    adb(serial, *args, check=False)


def stay_on_setting(serial):
    return adb(serial, "shell", "settings", "get", "global", "stay_on_while_plugged_in",
               capture=True).decode().strip() or "0"


def locked(serial):
    out = adb(serial, "shell", "dumpsys", "window", capture=True, check=False).decode()
    return "isKeyguardShowing=true" in out


def enter_store_mode(serial):
    # Keep the screen on while plugged in, and wake it.
    adb(serial, "shell", "svc", "power", "stayon", "usb", check=False)
    adb(serial, "shell", "input", "keyevent", "KEYCODE_WAKEUP", check=False)
    adb(serial, "shell", "wm", "size", "1080x1920")
    adb(serial, "shell", "settings", "put", "global", "sysui_demo_allowed", "1", check=False)
    demo(serial, "enter")
    demo(serial, "clock", hhmm="0941")
    demo(serial, "battery", level="100", plugged="false")
    demo(serial, "network", wifi="show", level="4")
    demo(serial, "network", mobile="show", datatype="none", level="4")
    demo(serial, "notifications", visible="false")


def leave_store_mode(serial, stay_on):
    adb(serial, "shell", "settings", "put", "global", "stay_on_while_plugged_in", stay_on, check=False)
    demo(serial, "exit")
    adb(serial, "shell", "settings", "put", "global", "sysui_demo_allowed", "0", check=False)
    adb(serial, "shell", "wm", "size", "reset", check=False)


def main():
    args = sys.argv[1:]
    only = None
    if "--only" in args:
        i = args.index("--only")
        only = args[i + 1]
        del args[i:i + 2]
    serial = args[0] if args else None
    if serial is None:
        lines = subprocess.run(["adb", "devices"], capture_output=True, text=True).stdout.splitlines()
        devices = [l.split()[0] for l in lines[1:] if l.strip().endswith("device")]
        if len(devices) != 1:
            sys.exit(f"Connect exactly one device (found {len(devices)}), or pass its serial.")
        serial = devices[0]

    installed = adb(serial, "shell", "pm", "list", "packages", PACKAGE, capture=True).decode()
    if f"package:{PACKAGE}\n" in installed or installed.strip() == f"package:{PACKAGE}":
        sys.exit(f"{PACKAGE} is already installed on this device. Installing the test build "
                 "over it could replace the Play Store copy and its data; uninstall it first.")

    shots = 0
    stay_on = stay_on_setting(serial)
    enter_store_mode(serial)
    try:
        if locked(serial):
            print("The phone is locked: unlock it to continue (waiting up to 3 minutes)...", flush=True)
            for _ in range(90):
                time.sleep(2)
                if not locked(serial):
                    break
            else:
                sys.exit("Still locked; giving up.")
        proc = subprocess.Popen(
            ["flutter", "test", "integration_test/store_screenshots_test.dart", "-d", serial]
            + ([f"--dart-define=STRIDE_ONLY={only}"] if only else []),
            cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1,
        )
        for line in proc.stdout:
            sys.stdout.write(line)
            marker = line.find("STRIDE_SHOT ")
            if marker < 0:
                continue
            name = line[marker + len("STRIDE_SHOT "):].strip()
            path = os.path.join(OUT, name + ".png")
            os.makedirs(os.path.dirname(path), exist_ok=True)
            if locked(serial):
                print("  !! phone is locked; this frame would be the lock screen. Skipping "
                      f"{name} (unlock and rerun).", flush=True)
                continue
            png = adb(serial, "exec-out", "screencap", "-p", capture=True)
            with open(path, "wb") as f:
                f.write(png)
            shots += 1
            print(f"  -> saved {os.path.relpath(path, ROOT)}", flush=True)
        code = proc.wait()
    finally:
        leave_store_mode(serial, stay_on)
        adb(serial, "uninstall", PACKAGE, check=False)
    print(f"\n{shots} screenshots in {os.path.relpath(OUT, ROOT)} (test exit code {code})")
    sys.exit(code)


if __name__ == "__main__":
    main()
