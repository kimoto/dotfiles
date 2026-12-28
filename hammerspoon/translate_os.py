"""Desktop services for translate.py. Only Windows needs the keyring package."""

import os
import subprocess
import sys
import tempfile
from pathlib import Path

WINDOWS = sys.platform == "win32"
KEYCHAIN_SERVICE = "desktop-translate"
DATA_DIR = (Path(os.environ["LOCALAPPDATA"]) if WINDOWS else Path.home() / ".local/share") / KEYCHAIN_SERVICE


class Failed(Exception):
    """A reason for the user; raised rather than exiting, so a failure on
    Prepared's thread is told only if the main thread gets that far."""


def fail(message: str):
    raise Failed(message)


def key_command(provider: str) -> str:
    if WINDOWS:
        return f"python translate.py --save-key {provider}"
    return f"security add-generic-password -s {KEYCHAIN_SERVICE} -a {provider} -w"


def find_key(provider: str, *flags: str) -> subprocess.CompletedProcess | None:
    # The account names the provider: with only -s, the first of several
    # entries under the service would answer, whichever provider it was for.
    try:
        return subprocess.run(["security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-a", provider, *flags],
                              capture_output=True, text=True, check=False)
    except FileNotFoundError:
        return None


def stored_key(provider: str) -> str:
    if WINDOWS:
        import keyring

        return keyring.get_password(KEYCHAIN_SERVICE, provider) or ""
    found = find_key(provider, "-w")
    return found.stdout.strip() if found and found.returncode == 0 else ""


def has_key(provider: str) -> bool:
    if WINDOWS:
        return bool(stored_key(provider))
    # Without -w or -g, security prints the item's attributes, never the key.
    found = find_key(provider)
    return bool(found and found.returncode == 0)


def store_key(provider: str, key: str) -> None:
    if WINDOWS:
        import keyring

        try:
            keyring.set_password(KEYCHAIN_SERVICE, provider, key)
        except keyring.errors.KeyringError:
            fail("PAT を保存できませんでした。")
        return
    # On stdin, not in argv, where any process listing could read it.
    command = f'add-generic-password -U -s {KEYCHAIN_SERVICE} -a {provider} -w "{key}"\n'
    subprocess.run(["security", "-i"], input=command, capture_output=True, text=True, check=False)
    # security -i exits 0 whether or not its commands worked, and an entry
    # that was there before proves nothing: read the key back.
    if stored_key(provider) != key:
        fail("PAT を Keychain に保存できませんでした。")


def write_private(path: Path, text: str, append: bool = False) -> None:
    """Write a file only the user can read: it holds their own messages."""
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | (os.O_APPEND if append else os.O_TRUNC), 0o600)
    if not WINDOWS:  # Windows inherits the permissions of the user’s LocalAppData directory.
        os.fchmod(fd, 0o600)  # a file that already existed keeps its old mode otherwise
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(text)


def windows_clipboard(command: str, text: str = "") -> str:
    """Use the built-in Windows PowerShell STA thread for Windows Forms clipboard calls."""
    script = ("$ErrorActionPreference = 'Stop'; Add-Type -AssemblyName System.Windows.Forms; "
              "[Console]::InputEncoding = [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); "
              + command)
    return subprocess.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-STA", "-Command", script],
                          input=text, capture_output=True, encoding="utf-8", check=True).stdout


def screenshot() -> Path | None:
    fd, name = tempfile.mkstemp(suffix=".png")
    os.close(fd)
    path = Path(name)
    if WINDOWS:
        # The Windows host handles region selection before invoking the CLI.
        try:
            windows_clipboard("$image = [Windows.Forms.Clipboard]::GetImage(); "
                              "if ($image) { $image.Save([Console]::In.ReadToEnd(), "
                              "[Drawing.Imaging.ImageFormat]::Png) }", str(path))
        except (OSError, subprocess.CalledProcessError):
            path.unlink(missing_ok=True)
            raise
    else:
        # -i: interactive region (Esc cancels), -x: no shutter sound
        subprocess.run(["screencapture", "-i", "-x", str(path)], check=False)
    if path.stat().st_size == 0:
        path.unlink()
        return None
    return path


def paste() -> str:
    if WINDOWS:
        return windows_clipboard("[Console]::Write([Windows.Forms.Clipboard]::GetText())")
    return subprocess.run(["pbpaste"], capture_output=True, text=True, check=False).stdout


def show(text: str, quiet: bool, title: str) -> None:
    """Copy the result, which translate() already wrote to stdout."""
    if WINDOWS:
        windows_clipboard("[Windows.Forms.Clipboard]::SetText([Console]::In.ReadToEnd())", text)
        return
    subprocess.run(["pbcopy"], input=text, text=True, check=False)
    if not quiet:
        # The text goes in as argv, so AppleScript string escaping never applies.
        subprocess.run([
            "osascript",
            "-e", "on run argv",
            "-e", 'display dialog (item 1 of argv) with title (item 2 of argv) buttons {"OK"} default button 1',
            "-e", "end run",
            text, f"{title}（コピー済み）",
        ], capture_output=True, check=False)


def notify(message: str) -> None:
    if WINDOWS:
        return
    subprocess.run(["osascript", "-e", "on run argv", "-e",
                    'display notification (item 1 of argv) with title "翻訳"',
                    "-e", "end run", message], capture_output=True, check=False)
