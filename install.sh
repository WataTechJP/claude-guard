#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOKS_DIR="$HOME/.claude/hooks"
SETTINGS_FILE="$HOME/.claude/settings.json"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
PLIST_FILE="$LAUNCH_AGENTS_DIR/com.claudeguard.app.plist"
BINARY_PATH="$SCRIPT_DIR/.build/release/ClaudeGuard"

log() { echo "[install.sh] $*"; }
err() { echo "[install.sh ERROR] $*" >&2; exit 1; }

# ----------------------------------------
# Step 1: Homebrew 確認
# ----------------------------------------
log "Step 1: Homebrew を確認しています..."
if ! command -v brew &>/dev/null; then
    err "Homebrew が見つかりません。https://brew.sh からインストールしてください。"
fi
log "  ✓ Homebrew: $(brew --version | head -1)"

# ----------------------------------------
# Step 2: Ollama インストール
# ----------------------------------------
log "Step 2: Ollama をインストールしています..."
if ! command -v ollama &>/dev/null; then
    brew install ollama
    log "  ✓ Ollama インストール完了"
else
    log "  ✓ Ollama は既にインストール済み: $(ollama --version 2>/dev/null || echo 'unknown')"
fi

# ----------------------------------------
# Step 3: Ollama サーバー起動 + モデル取得
# ----------------------------------------
log "Step 3: Ollama サーバーを起動してモデルを取得しています..."

if ! brew services info ollama 2>/dev/null | grep -q "running"; then
    log "  Ollama をサービスとして起動中..."
    brew services start ollama
    sleep 3
else
    log "  ✓ Ollama サービスは既に起動中"
fi

# llama3.2 が未取得なら取得（初回は3〜5分かかります）
if ! ollama list 2>/dev/null | grep -q "llama3.2"; then
    log "  llama3.2 モデルを取得中（初回は数分かかります）..."
    ollama pull llama3.2
    log "  ✓ llama3.2 取得完了"
else
    log "  ✓ llama3.2 は既に取得済み"
fi

# ----------------------------------------
# Step 4: Swift ビルド
# ----------------------------------------
log "Step 4: ClaudeGuard をビルドしています..."
cd "$SCRIPT_DIR"
swift build -c release
log "  ✓ ビルド完了: $BINARY_PATH"

# ----------------------------------------
# Step 5: フックスクリプトのインストール
# ----------------------------------------
log "Step 5: フックスクリプトをインストールしています..."
mkdir -p "$HOOKS_DIR"
cp "$SCRIPT_DIR/hooks/pre_tool_use.py" "$HOOKS_DIR/pre_tool_use.py"
chmod +x "$HOOKS_DIR/pre_tool_use.py"
log "  ✓ $HOOKS_DIR/pre_tool_use.py をインストール"

# ----------------------------------------
# Step 6: settings.json にフックを追加
# ----------------------------------------
log "Step 6: ~/.claude/settings.json を更新しています..."

if [ ! -f "$SETTINGS_FILE" ]; then
    echo '{}' > "$SETTINGS_FILE"
fi

# バックアップ作成
BACKUP_FILE="${SETTINGS_FILE}.backup.$(date +%Y%m%dT%H%M%S)"
cp "$SETTINGS_FILE" "$BACKUP_FILE"
log "  バックアップ: $BACKUP_FILE"

# Python でマージ（既存フックを保持しつつ PreToolUse を追加）
python3 - "$SETTINGS_FILE" <<'PYEOF'
import json
import sys

path = sys.argv[1]
with open(path, 'r') as f:
    settings = json.load(f)

if 'hooks' not in settings:
    settings['hooks'] = {}

pre_tool_use_hook = {
    "matcher": "",
    "hooks": [{
        "type": "command",
        "command": "python3 ~/.claude/hooks/pre_tool_use.py",
        "timeout": 125
    }]
}

if 'PreToolUse' not in settings['hooks']:
    settings['hooks']['PreToolUse'] = [pre_tool_use_hook]
else:
    # 既に登録済みか確認
    existing = settings['hooks']['PreToolUse']
    already = any(
        any(h.get('command') == "python3 ~/.claude/hooks/pre_tool_use.py"
            for h in entry.get('hooks', []))
        for entry in existing
    )
    if not already:
        settings['hooks']['PreToolUse'].append(pre_tool_use_hook)
    else:
        print("[install.sh]   PreToolUse フックは既に登録済みです")

with open(path, 'w') as f:
    json.dump(settings, f, indent=2, ensure_ascii=False)
    f.write('\n')

print("[install.sh]   settings.json 更新完了")
PYEOF

# ----------------------------------------
# Step 7: LaunchAgent 登録
# ----------------------------------------
log "Step 7: LaunchAgent を登録しています..."
mkdir -p "$LAUNCH_AGENTS_DIR"

cat > "$PLIST_FILE" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.claudeguard.app</string>
    <key>ProgramArguments</key>
    <array>
        <string>${BINARY_PATH}</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>${HOME}/Library/Logs/ClaudeGuard/guard.log</string>
    <key>StandardErrorPath</key>
    <string>${HOME}/Library/Logs/ClaudeGuard/guard.log</string>
</dict>
</plist>
PLIST

# 既にロード済みなら再ロード
if launchctl list | grep -q "com.claudeguard.app"; then
    log "  既存の LaunchAgent をアンロードして再ロード..."
    launchctl unload "$PLIST_FILE" 2>/dev/null || true
fi

launchctl load "$PLIST_FILE"
log "  ✓ LaunchAgent 登録完了"

# ----------------------------------------
# 完了
# ----------------------------------------
echo ""
echo "=========================================="
echo "  Claude Guard のインストールが完了しました！"
echo "=========================================="
echo ""
echo "  メニューバーに 🛡️ が表示されれば起動成功です。"
echo ""
echo "  動作確認:"
echo "    curl -X POST http://localhost:7765/approve \\"
echo "      -H 'Content-Type: application/json' \\"
echo "      -d '{\"tool_name\":\"Bash\",\"command\":\"echo hello\",\"cwd\":\"/tmp\"}'"
echo ""
echo "  ログ:"
echo "    tail -f /tmp/claudeguard.log"
echo "    tail -f /tmp/claudeguard.error.log"
echo ""
echo "  ロールバック:"
echo "    launchctl unload $PLIST_FILE"
echo "    rm $PLIST_FILE"
echo "    rm -rf $SCRIPT_DIR"
