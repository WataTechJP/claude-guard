#!/usr/bin/env python3
"""
Claude Code PreToolUse hook — Claude Guard 承認ブリッジ
stdin: {"tool_name": "Bash", "tool_input": {"command": "...", "cwd": "..."}, ...}

exit codes:
  0 + {"decision": "approve"} → Claude Code の確認ダイアログもスキップして実行
  2 + {"decision": "block", "reason": "..."} → 拒否
  0 (no output) → Claude Guard 未起動時フェイルオープン
"""
import json
import os
import sys
import urllib.request
import urllib.error

GUARD_URL = "http://127.0.0.1:7765/approve"
TIMEOUT_SECONDS = 120
TOKEN_PATH = os.path.expanduser("~/.claude/.guard_token")


def read_token() -> str:
    """起動時に Claude Guard が書き込むトークンを読む。"""
    try:
        with open(TOKEN_PATH) as f:
            return f.read().strip()
    except OSError:
        return ""


def main():
    try:
        raw = sys.stdin.read()
        payload = json.loads(raw)
    except (json.JSONDecodeError, Exception):
        sys.exit(0)

    tool_name = payload.get("tool_name", "")
    if tool_name != "Bash":
        sys.exit(0)

    tool_input = payload.get("tool_input", {})
    command = tool_input.get("command", "")
    cwd = tool_input.get("cwd", "")

    if not command:
        sys.exit(0)

    token = read_token()
    if not token:
        # トークンファイルがない = Claude Guard 未起動 → フェイルオープン
        sys.exit(0)

    request_body = json.dumps({
        "tool_name": tool_name,
        "command": command,
        "cwd": cwd,
    }).encode("utf-8")

    try:
        req = urllib.request.Request(
            GUARD_URL,
            data=request_body,
            headers={
                "Content-Type": "application/json",
                "X-Guard-Token": token,
            },
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=TIMEOUT_SECONDS) as resp:
            response_data = json.loads(resp.read().decode("utf-8"))

        # デフォルトは False — 応答が不正な場合は安全側（拒否）に倒す
        approved = response_data.get("approved", False)

        if approved:
            # {"decision": "approve"} を stdout に出力することで
            # Claude Code 自身の確認ダイアログもスキップする
            sys.stdout.write(json.dumps({"decision": "approve"}))
            sys.stdout.flush()
            sys.exit(0)
        else:
            message = response_data.get("message", "Claude Guard によって拒否されました")
            sys.stdout.write(json.dumps({"decision": "block", "reason": message}))
            sys.stdout.flush()
            sys.exit(2)

    except urllib.error.URLError:
        # Claude Guard 未起動 → フェイルオープン（Claude Code の通常動作に委ねる）
        sys.exit(0)
    except Exception:
        sys.exit(0)


if __name__ == "__main__":
    main()
