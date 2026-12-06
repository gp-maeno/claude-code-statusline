#!/bin/bash
#
# Claude Code Enhanced Status Line
# https://github.com/eris-ths/claude-code-statusline
#
# Output (3 lines):
#   ⏰14:30 my-project | 🌿main 📝5 | 💰$1.05 | 🤖Opus 4.6 [high]
#   ⏱ 5h ▰▰▱▱▱▱▱▱▱▱  22%  Resets 03-06 17:00 (Asia/Tokyo)
#   ⏱ 7d ▱▱▱▱▱▱▱▱▱▱   2%  Resets 03-13 12:00 (Asia/Tokyo)
#
# Setup:
#   1. cp status_line_generator.sh ~/.claude/scripts/
#   2. chmod +x ~/.claude/scripts/status_line_generator.sh
#   3. Add to ~/.claude/settings.json:
#      { "statusLine": { "script": "~/.claude/scripts/status_line_generator.sh" } }
#
# Design principle: status line scripts must NEVER fail.
# Partial output beats no output. All operations are guarded.
#
# Env vars:
#   CLAUDE_USAGE_ENABLED    - "0" to disable usage bars (default: "1")
#   CLAUDE_USAGE_CACHE_TTL  - cache TTL in seconds (default: 60)

# ─── Input ───
input=$(cat)
json_val() { echo "$input" | jq -r "$1" 2>/dev/null || echo "${2:-}"; }

# ─── Model & Effort ───
model_name=$(json_val '.model.display_name // ""')
# effortLevel is absent from status line JSON; read from settings.json
# When set to "high" (default), the key is removed — fall back to "high"
effort=$(jq -r '.effortLevel // "high"' "$HOME/.claude/settings.json" 2>/dev/null || echo "high")

# ─── Cost ───
cost_usd=$(json_val '.cost.total_cost_usd // empty')
if [ -n "$cost_usd" ]; then
    cost_str=$(printf '$%.2f' "$cost_usd" 2>/dev/null) || cost_str="N/A"
else
    cost_str="N/A"
fi

# ─── Token overflow ───
token_warn=""
if [ "$(json_val '.exceeds_200k_tokens // false' "false")" = "true" ]; then
    token_warn=" 🔴200k+"
fi

# ─── Git ───
git_str=""
if git rev-parse --git-dir > /dev/null 2>&1; then
    branch=$(git branch --show-current 2>/dev/null) || branch="detached"
    changed=$(git status --porcelain 2>/dev/null | wc -l | tr -d ' ')
    git_str="🌿${branch}"
    [ "${changed:-0}" -gt 0 ] && git_str="${git_str} 📝${changed}"
fi

# ─── Model display ───
model_str=""
if [ -n "$model_name" ]; then
    model_str=" | 🤖${model_name} [${effort}]"
fi

# ─── Line 1: Main status ───
printf '⏰%s %s | %s | 💰%s%s%s' \
    "$(date +%H:%M)" \
    "$(basename "$(pwd)")" \
    "$git_str" \
    "$cost_str" \
    "$token_warn" \
    "$model_str"

# ─── 色とバー（ctx / 5h / 7d 共通） ───
COLOR_GREEN='\033[38;2;151;201;195m'
COLOR_YELLOW='\033[38;2;229;192;123m'
COLOR_RED='\033[38;2;224;108;117m'
COLOR_BLUE='\033[38;2;97;175;239m'
COLOR_DIM='\033[2m'
COLOR_RESET='\033[0m'

usage_color() {
    local pct=$1
    if [ "$pct" -ge 80 ]; then
        echo "$COLOR_RED"
    elif [ "$pct" -ge 50 ]; then
        echo "$COLOR_YELLOW"
    else
        echo "$COLOR_GREEN"
    fi
}

# ctx 行の色: 5h/7d と見分けるため 80% 未満は青、80% 以上（自動圧縮が近い）は赤
context_color() {
    if [ "$1" -ge 80 ]; then
        echo "$COLOR_RED"
    else
        echo "$COLOR_BLUE"
    fi
}

# 使い方: progress_bar <pct> [色]（色を省くと usage_color で決める）
progress_bar() {
    local pct=$1
    local segments=10
    local filled=$(( pct * segments / 100 ))
    # 上限クランプ
    if [ "$filled" -gt "$segments" ]; then
        filled=$segments
    fi
    local empty=$(( segments - filled ))

    local color=${2:-}
    [ -n "$color" ] || color=$(usage_color "$pct")

    local bar="${color}"
    local i
    for (( i = 0; i < filled; i++ )); do
        bar="${bar}▰"
    done
    bar="${bar}${COLOR_DIM}"
    for (( i = 0; i < empty; i++ )); do
        bar="${bar}▱"
    done
    bar="${bar}${COLOR_RESET}"
    echo "$bar"
}

# ─── ctx 行（5h の上） ───
# 値は stdin の JSON から取るため、usage の設定や API の取得結果に依らず出す。
# used_percentage は自動圧縮までの量に対する割合（v2.1.336 以降）。会話の開始直後など null のときは出さない
render_context_row() {
    local pct_raw pct_int tokens token_str="" color
    pct_raw=$(json_val '.context_window.used_percentage // empty')
    pct_int=${pct_raw%.*}
    # 数値（0 以上の整数部）でなければ出さない
    case "$pct_int" in ''|*[!0-9]*) return 0 ;; esac
    tokens=$(json_val '.context_window.total_input_tokens // empty')
    case "$tokens" in ''|*[!0-9]*|0) ;; *) token_str="  $(( (tokens + 500) / 1000 ))k tokens" ;; esac
    color=$(context_color "$pct_int")
    printf '\n%b%s%b %b %b%3d%%%b%s' \
        "$color" "◐ ctx" "$COLOR_RESET" "$(progress_bar "$pct_int" "$color")" "$color" "$pct_int" "$COLOR_RESET" "$token_str"
}
render_context_row || true

# ─── Usage bars (5h / 7d) ───
# 無効化されていたらスキップ
if [ "${CLAUDE_USAGE_ENABLED:-1}" = "0" ]; then
    exit 0
fi

# ─── Usage: OAuth トークン取得 ───
get_oauth_token() {
    case "$(uname -s)" in
        Darwin)
            # macOS: Keychain から取得
            security find-generic-password -s "Claude Code-credentials" -w 2>/dev/null \
                | jq -r '.claudeAiOauth.accessToken // empty' 2>/dev/null
            ;;
        *)
            # Linux / WSL: credentials.json から取得
            local cred_file="$HOME/.claude/.credentials.json"
            if [ -f "$cred_file" ]; then
                jq -r '.claudeAiOauth.accessToken // empty' "$cred_file" 2>/dev/null
            fi
            ;;
    esac
}

# ─── Usage: API 呼び出し + キャッシュ ───
USAGE_CACHE_FILE="/tmp/claude-usage-cache-$(id -u).json"
USAGE_CACHE_TTL="${CLAUDE_USAGE_CACHE_TTL:-60}"

fetch_usage() {
    local now
    now=$(date +%s)

    # キャッシュが有効ならそれを使う
    if [ -f "$USAGE_CACHE_FILE" ]; then
        local cached_at
        cached_at=$(jq -r '.cached_at // 0' "$USAGE_CACHE_FILE" 2>/dev/null) || cached_at=0
        local age=$(( now - cached_at ))
        if [ "$age" -lt "$USAGE_CACHE_TTL" ]; then
            jq -r '.data' "$USAGE_CACHE_FILE" 2>/dev/null
            return 0
        fi
    fi

    # トークン取得
    local token
    token=$(get_oauth_token)
    if [ -z "$token" ]; then
        # トークン取得失敗 → 古いキャッシュがあればフォールバック
        if [ -f "$USAGE_CACHE_FILE" ]; then
            jq -r '.data' "$USAGE_CACHE_FILE" 2>/dev/null
            return 0
        fi
        return 1
    fi

    # API 呼び出し
    local response
    response=$(curl -s --connect-timeout 3 --max-time 5 \
        -H "Authorization: Bearer $token" \
        -H "anthropic-beta: oauth-2025-04-20" \
        -H "Content-Type: application/json" \
        "https://api.anthropic.com/api/oauth/usage" 2>/dev/null) || response=""

    # レスポンス検証（five_hour キーが存在するか）
    if echo "$response" | jq -e '.five_hour' > /dev/null 2>&1; then
        # キャッシュに保存
        jq -n --argjson data "$response" --arg ts "$now" \
            '{cached_at: ($ts | tonumber), data: $data}' \
            > "$USAGE_CACHE_FILE" 2>/dev/null || true
        echo "$response"
        return 0
    fi

    # API 失敗 → 古いキャッシュにフォールバック
    if [ -f "$USAGE_CACHE_FILE" ]; then
        jq -r '.data' "$USAGE_CACHE_FILE" 2>/dev/null
        return 0
    fi
    return 1
}

# ─── Usage: ISO 8601 → epoch 変換 ───
iso_to_epoch() {
    local iso_time=$1
    if [ -z "$iso_time" ] || [ "$iso_time" = "null" ]; then
        return 1
    fi

    # GNU date: ISO 8601 を直接パース可能
    local gnu_epoch
    gnu_epoch=$(date -d "$iso_time" +%s 2>/dev/null) && { echo "$gnu_epoch"; return 0; }

    # macOS: 手動パース
    local clean_time
    clean_time=$(echo "$iso_time" | sed 's/\.[0-9]*[+-][0-9:]*//' | sed 's/\.[0-9]*Z//')
    local epoch
    epoch=$(TZ=UTC date -j -f "%Y-%m-%dT%H:%M:%S" "$clean_time" +%s 2>/dev/null) || return 1

    # TZオフセット補正
    local offset_sec=0
    local tz_part
    tz_part=$(echo "$iso_time" | grep -oE '[+-][0-9]{2}:[0-9]{2}$') || true
    if [ -n "$tz_part" ]; then
        local sign=${tz_part:0:1}
        local hh=${tz_part:1:2}
        local mm=${tz_part:4:2}
        offset_sec=$(( (10#$hh * 3600) + (10#$mm * 60) ))
        if [ "$sign" = "+" ]; then
            epoch=$(( epoch - offset_sec ))
        else
            epoch=$(( epoch + offset_sec ))
        fi
    fi
    echo "$epoch"
}

# ─── Usage: リセット時刻フォーマット（MM-DD HH:MM 固定幅） ───
format_reset_time() {
    local iso_time=$1
    local reset_epoch
    reset_epoch=$(iso_to_epoch "$iso_time") || return 0

    # epoch → ローカル時刻で MM-DD HH:MM フォーマット
    local formatted
    formatted=$(date -r "$reset_epoch" "+%m-%d %H:%M" 2>/dev/null \
        || date -d "@$reset_epoch" "+%m-%d %H:%M" 2>/dev/null) || return 0
    # タイムゾーン名を取得（IANA形式優先、フォールバックで略称）
    local tz_display
    if [ -L /etc/localtime ]; then
        # macOS / Linux: シンボリックリンクから IANA名を抽出
        tz_display=$(readlink /etc/localtime | sed 's|.*/zoneinfo/||')
    fi
    if [ -z "$tz_display" ] && [ -n "$TZ" ]; then
        tz_display="$TZ"
    fi
    if [ -z "$tz_display" ]; then
        tz_display=$(date +%Z 2>/dev/null) || tz_display=""
    fi

    echo "Resets ${formatted} (${tz_display})"
}

# ─── Usage: メイン処理 ───
render_usage_lines() {
    local usage_json
    usage_json=$(fetch_usage) || return 0

    if [ -z "$usage_json" ]; then
        return 0
    fi

    # 5h / 7d の utilization と reset_at を取得
    local five_hour_pct five_hour_reset seven_day_pct seven_day_reset
    five_hour_pct=$(echo "$usage_json" | jq -r '.five_hour.utilization // empty' 2>/dev/null) || five_hour_pct=""
    five_hour_reset=$(echo "$usage_json" | jq -r '.five_hour.resets_at // empty' 2>/dev/null) || five_hour_reset=""
    seven_day_pct=$(echo "$usage_json" | jq -r '.seven_day.utilization // empty' 2>/dev/null) || seven_day_pct=""
    seven_day_reset=$(echo "$usage_json" | jq -r '.seven_day.resets_at // empty' 2>/dev/null) || seven_day_reset=""

    # 値がなければスキップ
    if [ -z "$five_hour_pct" ] && [ -z "$seven_day_pct" ]; then
        return 0
    fi

    # 共通の行出力関数
    # フォーマット: "⏱ 5h  ▰▰▱▱▱▱▱▱▱▱  22%  Resets 03-06 17:00"（ラベルは ctx 行と同じ幅）
    render_usage_row() {
        local label=$1 pct_raw=$2 reset_iso=$3
        local pct_int=${pct_raw%.*}
        pct_int=${pct_int:-0}
        local bar
        bar=$(progress_bar "$pct_int")
        local reset_str
        reset_str=$(format_reset_time "$reset_iso")
        local color
        color=$(usage_color "$pct_int")
        printf '\n%b%s%b %b %b%3d%%%b  %s' \
            "$color" "$label" "$COLOR_RESET" "$bar" "$color" "$pct_int" "$COLOR_RESET" "$reset_str"
    }

    # 5h 行
    if [ -n "$five_hour_pct" ]; then
        render_usage_row "⏱ 5h " "$five_hour_pct" "$five_hour_reset"
    fi

    # 7d 行
    if [ -n "$seven_day_pct" ]; then
        render_usage_row "⏱ 7d " "$seven_day_pct" "$seven_day_reset"
    fi
}

render_usage_lines || true
