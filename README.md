# Claude Guard 🛡️

Claude Code が Bash コマンドを実行する前に、内容を確認・許可/拒否できる macOS メニューバーアプリです。
Ollama（ローカル LLM）がコマンドを日本語で解説するので、知らないコマンドも安心して判断できます。

---

## スクリーンショット

メニューバーに `🛡️` が表示され、Claude Code が Bash を実行しようとするたびにダイアログが出ます。

```
┌─────────────────────────────────────────────────┐
│  Bash コマンドの実行を許可しますか？              │
│                                                  │
│  コマンド: rm -rf ./dist                         │
│  実行ディレクトリ: /Users/you/myproject          │
│                                                  │
│  📖 解説:                                        │
│  `rm -rf` は指定したディレクトリを再帰的かつ    │
│  強制的に削除するコマンドです。`./dist` ディレ  │
│  クトリとその中身が全て削除されます。元に戻す   │
│  ことはできないため、対象が正しいか確認してく   │
│  ださい。                                        │
│                                                  │
│                    [ 拒否 ] [ 許可 ]             │
└─────────────────────────────────────────────────┘
```

---

## インストール

```bash
cd ~/claude-guard
bash install.sh
```

install.sh が以下を自動で行います:
1. Homebrew の確認
2. Ollama のインストール
3. llama3.2 モデルの取得（初回のみ 3〜5 分）
4. Swift でリリースビルド
5. `~/.claude/hooks/pre_tool_use.py` のインストール
6. `~/.claude/settings.json` に PreToolUse フックを追加
7. LaunchAgent 登録（ログイン時自動起動）

---

## 使い方

### 基本操作

| 操作 | 方法 |
|------|------|
| コマンドを許可する | ダイアログで **「許可」** をクリック |
| コマンドを拒否する | ダイアログで **「拒否」** をクリック |
| 履歴を確認する | メニューバーの 🛡️ をクリック |

### メニューバーアイコンの状態

| アイコン | 意味 |
|---------|------|
| `🛡️` | 監視中（通常状態） |
| `🛡️⏳` | ダイアログ表示中・Ollama 解説取得中 |
| `🛡️⏸` | 一時停止中（全コマンドを自動承認） |

---

## Claude Guard をオフにする方法

### 方法 A: 一時停止（推奨）

メニューバーの `🛡️` をクリック → **「一時停止する」** を選択。

- ダイアログが出なくなり、全コマンドが自動承認されます
- アプリは起動したままなので再開が簡単です
- 再開するには同じメニューから **「監視を再開する」** をクリック

### 方法 B: アプリを終了する

メニューバーの `🛡️` → **「終了」** をクリック。

- アプリが終了します
- Claude Guard が起動していない場合、フックはフェイルオープン（コマンドを素通り）します
- 次回ログイン時に LaunchAgent が自動再起動します

再起動したい場合:
```bash
/Users/macow/claude-guard/.build/release/ClaudeGuard &
```

### 方法 C: LaunchAgent を無効化する（恒久的に停止）

```bash
launchctl unload ~/Library/LaunchAgents/com.claudeguard.app.plist
```

再度有効化するには:
```bash
launchctl load ~/Library/LaunchAgents/com.claudeguard.app.plist
```

### 方法 D: フック自体を無効化する（Claude Guard を完全に切り離す）

`~/.claude/settings.json` の `PreToolUse` セクションを削除または空にします:

```bash
python3 - ~/.claude/settings.json <<'EOF'
import json
with open('/Users/macow/.claude/settings.json') as f:
    s = json.load(f)
s['hooks'].pop('PreToolUse', None)
with open('/Users/macow/.claude/settings.json', 'w') as f:
    json.dump(s, f, indent=2)
EOF
```

再度有効化するには `install.sh` を再実行してください。

---

## ログの確認

```bash
# アプリの動作ログ
tail -f /tmp/claudeguard.log

# エラーログ
tail -f /tmp/claudeguard.error.log
```

---

## トラブルシューティング

### ダイアログが出ない

1. メニューバーに `🛡️` が表示されているか確認
2. 一時停止中でないか確認（`🛡️⏸` になっていないか）
3. アプリが起動しているか確認:
   ```bash
   launchctl list | grep claudeguard
   ```
4. ポートが開いているか確認:
   ```bash
   netstat -an | grep 7765
   ```

### Ollama の解説が「取得できませんでした」になる

Ollama が起動していないか、llama3.2 モデルが未取得です:

```bash
# Ollama サーバーを起動
ollama serve &

# モデルを取得（初回のみ）
ollama pull llama3.2

# 動作確認
curl -s http://localhost:11434/api/generate \
  -d '{"model":"llama3.2","prompt":"ls コマンドを説明して","stream":false}' | python3 -m json.tool
```

### Claude Code の確認ダイアログが二重に出る

`~/.claude/hooks/pre_tool_use.py` が古いバージョンの可能性があります:

```bash
cp ~/claude-guard/hooks/pre_tool_use.py ~/.claude/hooks/pre_tool_use.py
```

---

## ロールバック（完全削除）

```bash
# 1. LaunchAgent を停止・削除
launchctl unload ~/Library/LaunchAgents/com.claudeguard.app.plist
rm ~/Library/LaunchAgents/com.claudeguard.app.plist

# 2. settings.json からフックを削除
python3 - ~/.claude/settings.json <<'EOF'
import json
with open('/Users/macow/.claude/settings.json') as f:
    s = json.load(f)
s['hooks'].pop('PreToolUse', None)
with open('/Users/macow/.claude/settings.json', 'w') as f:
    json.dump(s, f, indent=2)
EOF

# 3. ファイルを削除
rm ~/.claude/hooks/pre_tool_use.py
rm -rf ~/claude-guard
```

---

## アーキテクチャ

```
Claude Code (Bash tool call)
  → PreToolUse hook → ~/.claude/hooks/pre_tool_use.py
  → HTTP POST localhost:7765/approve
  → Claude Guard (Swift / POSIX socket)
  → OllamaService.explain() (5秒タイムアウト)
  → NSAlert.runModal() on @MainActor
  → HTTP Response: {"approved": true/false}
  → Python: {"decision":"approve"} → exit(0)  // Claude Code の確認もスキップ
           {"decision":"block",...} → exit(2)  // 拒否
```
