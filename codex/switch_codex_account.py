#!/usr/bin/env python3

import argparse
import base64
import fcntl
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import time
import tomllib
from typing import NamedTuple


ACCOUNTS = {
    "yj": "yuhanjin1005@gmail.com",
    "wc": "woehlertlilchris@gmail.com",
}
WINDOWS_HOME = Path("/mnt/d/Software/Codex/Data")
WSL_HOME = Path("/home/yuhanjin/.local/share/codex-wsl")
WSL_CLI = Path("/home/yuhanjin/.local/share/codex/desktop-cli/public/current/codex")
POWERSHELL = "/mnt/c/WINDOWS/System32/WindowsPowerShell/v1.0/powershell.exe"

# Windows interop may not inherit the desktop user's CODEX_HOME.
WINDOWS_SETUP = r"""
$homePath = [Environment]::GetEnvironmentVariable('CODEX_HOME', 'User')
if ($homePath -ne 'D:\Software\Codex\Data') { throw 'Unexpected Codex home.' }
$env:CODEX_HOME = $homePath
$package = Get-AppxPackage -Name OpenAI.Codex
if ($package.PackageFamilyName -ne 'OpenAI.Codex_2p2nqsd0c76g0') { throw 'Unknown app.' }
$cli = Join-Path $package.InstallLocation 'app\resources\codex.exe'
if (!(Test-Path -LiteralPath $cli -PathType Leaf)) { throw 'Missing Codex CLI.' }
"""
WINDOWS_PROCESSES = WINDOWS_SETUP + r"""
$session = (Get-Process -Id $PID).SessionId
$apps = Split-Path -Parent $package.InstallLocation
$app = "$apps\OpenAI.Codex_*__2p2nqsd0c76g0\app"
$desktop = $false
$backend = $false
foreach ($process in Get-Process) {
    if ($process.SessionId -ne $session -or $process.ProcessName -notin @('ChatGPT', 'codex')) { continue }
    $path = $process.Path
    if (!$path) {
        if ($process.HasExited) { continue }
        throw 'Cannot identify running Codex process.'
    }
    if ($path -like "$app\ChatGPT.exe") { $desktop = $true }
    if ($path -like "$app\resources\codex.exe") { $backend = $true }
}
@{ desktop = $desktop; backend = $backend } | ConvertTo-Json -Compress
"""
WINDOWS_LOGIN = WINDOWS_SETUP + r"""
Set-Location -LiteralPath $env:USERPROFILE
& $cli login
exit $LASTEXITCODE
"""
WINDOWS_OPEN = WINDOWS_SETUP + r"""
Start-Process -FilePath "$env:WINDIR\explorer.exe" -ArgumentList 'shell:AppsFolder\OpenAI.Codex_2p2nqsd0c76g0!App'
"""


class SwitchError(Exception):
    pass


class Account(NamedTuple):
    name: str
    workspace: str


class Processes(NamedTuple):
    desktop: bool
    windows: bool
    wsl: bool


def color(text: str, code: int, stream) -> str:
    if stream.isatty() and "NO_COLOR" not in os.environ:
        return f"\033[{code}m{text}\033[0m"
    return text


def status(label: str, message: str):
    codes = {"OK": 32, "WARN": 33, "SKIP": 33, "ERROR": 31, "WAIT": 36, "DRY-RUN": 36}
    stream = sys.stderr if label == "ERROR" else sys.stdout
    print(f"[{color(label, codes[label], stream)}] {message}", file=stream, flush=True)


def account_label(name: str) -> str:
    return f"{name} ({ACCOUNTS[name].split('@')[0]})"


class SwitchParser(argparse.ArgumentParser):
    def error(self, message):
        self.print_usage(sys.stderr)
        status("ERROR", message)
        self.exit(2)


def parse_args(argv=None):
    parser = SwitchParser(
        prog="switch_codex", allow_abbrev=False,
        description="Check or switch the ChatGPT account for Windows and WSL Codex.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="Accounts:\n" + "\n".join(f"  {account_label(k)}" for k in ACCOUNTS) +
        "\n\nExamples:\n  switch_codex --status\n  switch_codex yj\n"
        "  switch_codex woehlertlilchris -n\n  switch_codex wc --run\n\n"
        "Run from a separate WSL terminal. Finish tasks and quit the desktop app\n"
        "when prompted. Complete each requested browser login yourself.",
    )
    parser.add_argument("target", nargs="?", help="Account code or full email prefix")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--status", action="store_true", help="Check local identities (default without a target)")
    modes.add_argument("-n", "--dry-run", action="store_true", help="Preview only (default with a target)")
    modes.add_argument("--run", action="store_true", help="Wait for exit, sign in, verify and reopen if needed")
    args = parser.parse_args(argv)
    if args.target is None:
        if args.run or args.dry_run:
            parser.error("A target is required for --run or --dry-run.")
        return None, "status"
    if args.status:
        parser.error("--status does not accept a target.")
    for name, email in ACCOUNTS.items():
        if args.target.lower() in (name, email.split("@")[0]):
            return name, "run" if args.run else "dry-run"
    parser.error("Unknown account. See switch_codex --help.")


def parse_account(data: dict) -> Account:
    if not isinstance(data, dict) or data.get("auth_mode") not in ("chatgpt", None) or data.get("OPENAI_API_KEY"):
        raise SwitchError("Expected file-based ChatGPT authentication.")
    tokens = data["tokens"]
    if any(not isinstance(tokens[key], str) or not tokens[key].strip()
           for key in ("access_token", "refresh_token", "id_token", "account_id")):
        raise SwitchError("Incomplete ChatGPT credentials. Check the local login.")
    # Use local ID claims only for comparison. Never display the token or IDs.
    header, payload, signature = tokens["id_token"].split(".")
    if not header or not signature:
        raise SwitchError("Incomplete ChatGPT ID token.")
    claims = json.loads(base64.b64decode(payload + "=" * (-len(payload) % 4), altchars=b"-_", validate=True))
    email = claims["email"].strip().lower()
    workspace = tokens["account_id"]
    if workspace != claims["https://api.openai.com/auth"]["chatgpt_account_id"]:
        raise SwitchError("Missing or inconsistent ChatGPT workspace.")
    for name, address in ACCOUNTS.items():
        if address.lower() == email:
            return Account(name, workspace)
    raise SwitchError("Unrecognized account. Sign in manually with a configured account before retrying.")


def read_account(side: str) -> Account | None:
    home = WINDOWS_HOME if side == "Windows" else WSL_HOME
    try:
        if not home.is_dir() or home.is_symlink():
            raise SwitchError("Codex home is missing or redirected.")
        config = tomllib.loads((home / "config.toml").read_text(encoding="utf-8"))
        if config.get("cli_auth_credentials_store", "file") != "file":
            raise SwitchError("Only file-based credential storage is supported.")
        try:
            fd = os.open(home / "auth.json", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        except FileNotFoundError:
            return None
        with os.fdopen(fd, "r", encoding="utf-8") as source:
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                raise SwitchError("Expected a regular auth.json file.")
            return parse_account(json.load(source))
    except SwitchError as exc:
        raise SwitchError(f"{side}: {exc}") from None
    except (OSError, ValueError, TypeError, KeyError, AttributeError, RecursionError):
        raise SwitchError(f"{side}: Cannot verify config.toml or auth.json. Check the local login.") from None


def powershell(script: str) -> list[str]:
    return [POWERSHELL, "-NoLogo", "-NoProfile", "-NonInteractive", "-Command",
            "Set-StrictMode -Version Latest\n$ErrorActionPreference = 'Stop'\n" + script]


def command_output(command: list[str], action: str) -> str:
    try:
        result = subprocess.run(command, capture_output=True, check=True, timeout=15)
        return result.stdout.decode("utf-8").strip()
    except (OSError, UnicodeError, subprocess.SubprocessError):
        raise SwitchError(f"{action} failed. Check Windows interop and the Codex installation.") from None


def processes() -> Processes:
    raw = command_output(powershell(WINDOWS_PROCESSES), "Windows process check")
    try:
        state = json.loads(raw)
        if type(state["desktop"]) is not bool or type(state["backend"]) is not bool:
            raise ValueError
    except (ValueError, TypeError, KeyError):
        raise SwitchError("Cannot verify Windows process state.") from None
    names = command_output(["/usr/bin/ps", "-u", str(os.getuid()), "-o", "comm="], "WSL process check")
    # Linux comm names can be truncated to 15 characters.
    wsl = any(name in ("codex", "codex-app-serve", "codex-exec-serv") for name in names.splitlines())
    return Processes(state["desktop"], state["backend"], wsl)


def check_environment():
    if os.environ.get("WSL_DISTRO_NAME") != "archlinux" or os.geteuid() == 0:
        raise SwitchError("Use the regular user in the archlinux WSL distribution.")
    if not WSL_CLI.is_file() or not os.access(WSL_CLI, os.X_OK):
        raise SwitchError(f"WSL Codex CLI unavailable: {WSL_CLI}")
    command_output(powershell(WINDOWS_SETUP), "Windows Codex home and CLI check")


def print_accounts(windows: Account | None, wsl: Account | None):
    for side, account in (("Windows", windows), ("WSL", wsl)):
        print(f"{side}: {account_label(account.name) if account else 'no local auth file'}")
    match = "unknown"
    if windows and wsl:
        match = "matched" if windows.workspace == wsl.workspace else "different"
    print(f"Workspace: {match}")


def print_header(target, mode, windows, wsl, running):
    print()
    print(color("Codex account switch" if target else "Codex account status", 36, sys.stdout))
    print(f"Target: {account_label(target) if target else 'Windows + WSL'}")
    print(f"Mode: {mode}")
    print("Rule: same ChatGPT account and workspace on Windows and WSL")
    print()
    print_accounts(windows, wsl)
    for label, active in zip(("Desktop", "Windows backend", "WSL backend"), running):
        print(f"{label}: {'running' if active else 'stopped'}")
    print()


def preview(target, windows, wsl, running):
    status("DRY-RUN", "No credentials or running processes will be changed.")
    print("\nPlanned actions:")
    if any(running):
        print("  Wait for Codex to exit.")
    if windows and windows.name == target:
        print("  Keep the current Windows account.")
    else:
        print(f"  Sign in to Codex on Windows as {target}.")
    if not wsl or wsl.name != target:
        print(f"  Sign in to Codex on WSL as {target}.")
    elif not windows or windows.name != target:
        print("  Check WSL against the new Windows workspace and sign in again if needed.")
    elif windows.workspace != wsl.workspace:
        print("  Sign in to WSL again and select the Windows workspace.")
    else:
        print("  Keep the current WSL account.")
    print("  Verify both accounts and workspaces.")
    if running.desktop:
        print("  Reopen the desktop app and recheck local identities.")


def wait_for_exit():
    running = processes()
    if any(running):
        status("WAIT", "Finish your tasks and quit the desktop app and Codex backends.")
        status("WAIT", "Press Ctrl+C to cancel.")
    while any(running):
        labels = ("desktop app", "Windows backend", "WSL backend")
        status("WAIT", "Running: " + ", ".join(label for label, active in zip(labels, running) if active))
        previous = running
        while running == previous:
            time.sleep(2)
            running = processes()


def login(side: str, target: str):
    if any(processes()):
        raise SwitchError("Codex started again. Close it before retrying.")
    status("WAIT", f"Complete {side} sign-in as {account_label(target)} in your browser.")
    if side == "Windows":
        result = subprocess.run(powershell(WINDOWS_LOGIN))
    else:
        env = dict(os.environ, CODEX_HOME=str(WSL_HOME))
        result = subprocess.run([str(WSL_CLI), "login"], cwd=WSL_HOME.parent, env=env)
    if result.returncode:
        raise SwitchError(f"{side} sign-in failed with code {result.returncode}.")


def ensure_account(side: str, target: str, windows: Account | None = None) -> Account:
    current = read_account(side)
    if current and current.name == target and (windows is None or current == windows):
        status("SKIP", f"{side} already uses the requested account and workspace.")
        return current
    if windows:
        print("  Select the same workspace used on Windows.")
    login(side, target)
    current = read_account(side)
    if not current or current.name != target:
        actual = current.name if current else "no local auth file"
        raise SwitchError(f"{side} account mismatch. Expected {target}, found {actual}.")
    if windows and current != windows:
        raise SwitchError("WSL and Windows use different ChatGPT workspaces.")
    status("OK", f"{side} local account verified.")
    return current


def verify_pair(expected: Account):
    windows, wsl = read_account("Windows"), read_account("WSL")
    if windows != expected or wsl != expected:
        raise SwitchError("Local account or workspace changed during the switch. Check --status.")


def reopen_desktop():
    command_output(powershell(WINDOWS_OPEN), "Desktop launch")
    deadline = time.monotonic() + 30
    while not processes().desktop:
        if time.monotonic() >= deadline:
            raise SwitchError("Desktop launch could not be confirmed. Check the app manually.")
        time.sleep(1)


def switch_account(target: str, reopen: bool):
    print("[1/5] Checking running Codex processes.")
    wait_for_exit()
    status("OK", "No running Codex processes detected.")

    print("\n[2/5] Checking the Windows account.")
    windows = ensure_account("Windows", target)
    print("\n[3/5] Checking the WSL account.")
    wsl = ensure_account("WSL", target, windows)

    print("\n[4/5] Verifying accounts and workspaces.")
    if any(processes()):
        raise SwitchError("Codex started during the switch. Check --status before retrying.")
    verify_pair(windows)
    status("OK", "Both local accounts and workspaces match.")

    print("\n[5/5] Restoring the desktop app state.")
    if reopen:
        reopen_desktop()
        verify_pair(windows)
        status("OK", "Desktop app started. Local identities rechecked.")
    else:
        status("SKIP", "The desktop app was closed before the switch.")
    print()
    print_accounts(windows, wsl)
    status("OK", "Codex account switch completed.")


def main(argv=None) -> int:
    target, mode = parse_args(argv)
    try:
        if mode == "run":
            if os.environ.get("CODEX_THREAD_ID") or os.environ.get("CODEX_SESSION_ID"):
                raise SwitchError("Run from a separate WSL terminal outside Codex.")
            if not all(stream.isatty() for stream in (sys.stdin, sys.stdout, sys.stderr)):
                raise SwitchError("Use an interactive WSL terminal for sign-in.")
        check_environment()
        running = processes()
        windows, wsl = read_account("Windows"), read_account("WSL")
        print_header(target, mode, windows, wsl, running)
        if mode == "status":
            if windows and windows == wsl:
                status("OK", "Both local accounts and workspaces match.")
                return 0
            status("WARN", "Local accounts or workspaces differ, or a login is missing.")
            print("\nAvailable targets:")
            for name in ACCOUNTS:
                print(f"  {account_label(name)}")
            return 1
        if mode == "dry-run":
            preview(target, windows, wsl, running)
            return 0
        # Lock this entry point without creating a lock file.
        with open(__file__, "rb") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise SwitchError("Another account switch is in progress.") from None
            switch_account(target, running.desktop)
        return 0
    except KeyboardInterrupt:
        status("WARN", "Cancelled. Completed logins are kept. Check switch_codex --status.")
        return 130
    except (SwitchError, OSError) as exc:
        status("ERROR", str(exc) if isinstance(exc, SwitchError) else "Cannot access the local Codex tools.")
        if mode == "run":
            status("WARN", "Completed logins are kept. Check switch_codex --status.")
            print(f"  After resolving the error, retry: switch_codex {target} --run")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
