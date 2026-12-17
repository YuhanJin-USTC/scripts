# Codex Account Switching

- Keep `switch_codex_account.py` and the `switch_codex` Nushell alias in sync.
  Status and default previews are read-only. Only `--run` may start login.
- Wait for the user to quit the desktop app and Codex processes. Never kill them.
  Use independent Windows and WSL logins. Never copy or print credentials.
- Verify the target email and matching workspace before reporting success
  or reopening a previously running desktop app. Report partial failures.
- Validate with static checks and synthetic data only. Never run a real
  login, logout, account switch or app restart to test the script.
