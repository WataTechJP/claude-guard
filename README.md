# Claude Guard 🛡️

**Claude Code の Bash コマンドを実行前に確認・許可/拒否できる macOS メニューバーアプリ**

Ollama（ローカル LLM）が各コマンドを日本語で解説するので、知らないコマンドが来ても安心して判断できます。

[![macOS](https://img.shields.io/badge/macOS-13%2B-blue)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B-orange)](https://swift.org/)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

---

## 概要

Claude Code は AI がコードを書く際に Bash コマンドを自動実行します。
Claude Guard はその実行の直前に割り込み、**何をするコマンドなのかを LLM が解説したうえで、あなたが許可/拒否を選択**できるようにします。

```
Claude Code → Bash 実行しようとする
                ↓
        Claude Guard が割り込む
                ↓
     ┌──────────────────────────────────────┐
     │  Bash コマンドの実行を許可しますか？  │
     │                                      │
     │  コマンド: rm -rf ./dist             │
     │  実行ディレクトリ: ~/myproject       │
     │                                      │
     │  📖 解説:                            │
     │  rm -rf は指定ディレクトリを再帰的   │
     │  かつ強制的に削除するコマンドです。  │
     │  ./dist フォルダが完全に削除されます │
     │  。元に戻すことはできません。        │
     │                                      │
     │              [ 拒否 ] [ 許可 ]       │
     └──────────────────────────────────────┘
                ↓
  許可 → Claude Code がコマンドを実行（Claude Code の確認ダイアログもスキップ）
  拒否 → Claude Code にブロック通知、実行されない
```

---

## 必要環境

| 項目 | バージョン |
|------|-----------|
| macOS | 13 Ventura 以上 |
| Swift | 5.9 以上（Xcode 15 以上） |
| Claude Code | 最新版 |
| Homebrew | 任意（install.sh が自動インストール） |

---

## インストール

```bash
git clone https://github.com/WataTechJP/claude-guard.git ~/claude-guard
cd ~/claude-guard
bash install.sh
```

`install.sh` が以下を自動で行います:

| ステップ | 内容 |
|---------|------|
| 1 | Homebrew の確認 |
| 2 | Ollama のインストール（`brew install ollama`） |
| 3 | `llama3.2` モデルの取得（初回のみ・約 2GB） |
| 4 | Swift でリリースビルド |
| 5 | `~/.claude/hooks/pre_tool_use.py` のインストール |
| 6 | `~/.claude/settings.json` に PreToolUse フックを追加 |
| 7 | LaunchAgent 登録（ログイン時自動起動・クラッシュ時自動再起動） |

インストール完了後、メニューバーに **🛡️** が表示されれば起動成功です。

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
| `🛡️⏳` | Ollama 解説取得中 / ダイアログ表示中 |
| `🛡️⏸` | 一時停止中（全コマンドを自動承認） |

---

## Claude Guard をオフにする方法

### 方法 A: 一時停止（推奨）

メニューバーの `🛡️` をクリック → **「一時停止する」** を選択。

- ダイアログなしで全コマンドが自動承認されます
- アプリは起動したままなので、**再開が即座**です
- 再開: 同じメニューから **「監視を再開する」**

### 方法 B: アプリを終了する

メニューバーの `🛡️` → **「終了」**

- Claude Guard が起動していない間はフックがフェイルオープン（コマンドを素通り）
- 次回ログイン時に LaunchAgent が自動再起動
- 手動で再起動する場合:

```bash
~/claude-guard/.build/release/ClaudeGuard &
```

### 方法 C: LaunchAgent を無効化する（恒久的に停止）

```bash
# 停止
launchctl unload ~/Library/LaunchAgents/com.claudeguard.app.plist

# 再開
launchctl load ~/Library/LaunchAgents/com.claudeguard.app.plist
```

### 方法 D: フック自体を無効化する（Claude Code から完全に切り離す）

```bash
python3 - ~/.claude/settings.json <<'EOF'
import json
path = '/'.join([__import__('os').path.expanduser('~'), '.claude', 'settings.json'])
with open(path) as f: s = json.load(f)
s['hooks'].pop('PreToolUse', None)
with open(path, 'w') as f: json.dump(s, f, indent=2)
print("PreToolUse フックを削除しました")
EOF
```

再度有効化するには `install.sh` を再実行してください。

---

## ログの確認

```bash
tail -f ~/Library/Logs/ClaudeGuard/guard.log
```

---

## トラブルシューティング

### ダイアログが出ない

```bash
# 1. アプリが起動しているか
launchctl list | grep claudeguard

# 2. ポートが開いているか
netstat -an | grep 7765

# 3. 手動テスト（ダイアログが出るはず）
curl -X POST http://localhost:7765/approve \
  -H "Content-Type: application/json" \
  -d '{"tool_name":"Bash","command":"echo test","cwd":"/tmp"}'
```

一時停止中（`🛡️⏸`）でないかも確認してください。

### Ollama の解説が出ない

```bash
# Ollama の状態確認
brew services info ollama

# 起動していなければ
brew services start ollama

# モデルが入っているか確認
ollama list

# モデルが無ければ取得
ollama pull llama3.2

# 動作確認
curl -s http://localhost:11434/api/tags
```

### Claude Code の確認ダイアログが二重に出る

フックスクリプトが古い可能性があります:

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
python3 - <<'EOF'
import json, os
path = os.path.expanduser('~/.claude/settings.json')
with open(path) as f: s = json.load(f)
s['hooks'].pop('PreToolUse', None)
with open(path, 'w') as f: json.dump(s, f, indent=2)
print("完了")
EOF

# 3. ファイルを削除
rm -f ~/.claude/hooks/pre_tool_use.py ~/.claude/.guard_token
rm -rf ~/claude-guard ~/Library/Logs/ClaudeGuard
```

---

## アーキテクチャ

```
Claude Code (Bash tool call)
  → PreToolUse hook
  → ~/.claude/hooks/pre_tool_use.py
  → HTTP POST http://127.0.0.1:7765/approve
  → Claude Guard (Swift / POSIX TCP socket)
      ├─ serverQueue:  接続受付・HTTP 解析
      ├─ requestQueue: 直列化（ダイアログ重複防止）
      ├─ OllamaService (actor): URLSession, 60s タイムアウト
      └─ @MainActor: NSAlert.runModal() でダイアログ表示
  → HTTP Response: {"approved": true/false}
  → Python hook:
      approved → {"decision":"approve"} + exit(0)   ← Claude Code の確認もスキップ
      denied   → {"decision":"block",...} + exit(2)  ← ブロック通知
```

### スレッドモデル

| スレッド | 役割 |
|---------|------|
| Main Thread (`@MainActor`) | NSStatusBar, NSAlert, 履歴配列 |
| `serverQueue` (background) | TCP 接続受付・HTTP パース |
| `requestQueue` (serial) | 同時リクエストを逐次化 |
| `OllamaService` (actor) | URLSession 呼び出し |

### エッジケース対応

| ケース | 挙動 |
|--------|------|
| Claude Guard 未起動 | フェイルオープン（Claude Code 通常動作） |
| Ollama タイムアウト (>60s) | フォールバックメッセージでダイアログ継続 |
| 同時リクエスト | serial queue で逐次化、ダイアログは 1 つずつ |
| クラッシュ | LaunchAgent が自動再起動 |
| ポート競合 | 起動時エラーダイアログ + ログ出力 |

---

## ファイル構成

```
claude-guard/
├── Package.swift                        # Swift 5.9 パッケージ定義
├── Sources/ClaudeGuard/
│   ├── main.swift                       # エントリーポイント
│   ├── AppDelegate.swift                # メニューバー・ダイアログ・履歴
│   ├── HTTPServer.swift                 # POSIX ソケット HTTP サーバー
│   ├── OllamaService.swift              # Ollama API クライアント
│   └── Models.swift                     # 共有データ型
├── hooks/
│   └── pre_tool_use.py                  # Claude Code PreToolUse フック
├── install.sh                           # ワンコマンドインストーラー
└── README.md
```

---

## ライセンス

[MIT License](LICENSE)
