#!/usr/bin/env bash
# wx-comments.sh — 微信公众号留言管理
# 用法:
#   bash scripts/wx-comments.sh list   --msg-data-id ID [--index N] [--type 0|1|2] [--begin 0] [--count 50]
#   bash scripts/wx-comments.sh open   --msg-data-id ID [--index N]
#   bash scripts/wx-comments.sh close  --msg-data-id ID [--index N]
#   bash scripts/wx-comments.sh reply  --msg-data-id ID --comment-id ID --content TEXT
#   bash scripts/wx-comments.sh --help
#
# 子命令:
#   list    拉取文章的全部评论（默认 type=0 混合，可选 1 普通 2 精选）
#   open    打开评论
#   close   关闭评论
#   reply   回复某条评论
#
# 参数:
#   --msg-data-id    文章标识（必填，来自 wx-articles.sh 或已发布文章的 msgid）
#   --index          文章在群发中的索引（默认 0，单发文章传 0）
#   --type           评论类型 0混合/1普通/2精选（仅 list，默认 0）
#   --begin          分页起点（仅 list，默认 0）
#   --count          拉取条数（仅 list，默认 50，上限 50）
#   --comment-id     评论 ID（仅 reply）
#   --content        回复内容（仅 reply）
#
# 注意:
#   - 仅「已认证的订阅号/服务号」可用。未认证账号会报 88000，请去公众号后台手工管理
#   - errcode 45009 频率限制：每分钟最多 50 次调用
#   - errcode 40001 token 失效：脚本会自动调用 wx-auth.sh 刷新一次再重试
#   - 评论列表 count 上限为 50；超过会强制为 50 并 stderr 警告

set -euo pipefail


# 加载 proxy 支持（共享 wx-proxy.sh）
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

source "$SCRIPT_DIR/wx-proxy.sh" 2>/dev/null || true
: "${CURL_EXTRA_ARGS:=}"
if [ "$#" -gt 0 ]; then wx_proxy_resolve "$@"; fi
: "${CURL_EXTRA_ARGS:=}"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"

show_help() {
  sed -n '2,/^set -euo pipefail/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
  exit 0
}

# 配置文件查找：当前目录优先，skill 目录兜底
if [ -f "$PWD/config/wxmp.json" ]; then
  CONFIG_FILE="$PWD/config/wxmp.json"
else
  CONFIG_FILE="$PROJECT_DIR/config/wxmp.json"
fi

# 解析子命令
SUBCMD="${1:-}"
if [ -z "$SUBCMD" ] || [ "$SUBCMD" = "--help" ] || [ "$SUBCMD" = "-h" ]; then
  show_help
fi
shift

case "$SUBCMD" in
  list|open|close|reply) ;;
  *)
    echo "❌ 未知子命令: ${SUBCMD}（应为 list|open|close|reply 之一）" >&2
    echo "运行 --help 查看用法" >&2
    exit 1
    ;;
esac

# 参数
MSG_DATA_ID=""
INDEX="0"
TYPE_FILTER="0"
BEGIN="0"
COUNT="50"
COMMENT_ID=""
CONTENT_TEXT=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --proxy) curl_proxy_arg="$2"; shift 2 ;;
    --proxy=*) curl_proxy_arg="${1#--proxy=}"; shift ;;
    --no-proxy) curl_no_proxy=1; shift ;;
    --msg-data-id) MSG_DATA_ID="$2"; shift 2 ;;
    --index)       INDEX="$2"; shift 2 ;;
    --type)        TYPE_FILTER="$2"; shift 2 ;;
    --begin)       BEGIN="$2"; shift 2 ;;
    --count)       COUNT="$2"; shift 2 ;;
    --comment-id)  COMMENT_ID="$2"; shift 2 ;;
    --content)     CONTENT_TEXT="$2"; shift 2 ;;
    *)
      echo "未知参数: $1" >&2
      exit 1
      ;;
  esac
done

# 验证必填
if [ -z "$MSG_DATA_ID" ]; then
  echo "❌ 缺少必填参数: --msg-data-id" >&2
  echo "msg_data_id 可从 wx-articles.sh 或已发布文章的响应中获取" >&2
  exit 1
fi

case "$SUBCMD" in
  list)
    if [ "$COUNT" -gt 50 ] 2>/dev/null; then
      echo "⚠️ --count 上限 50，当前已强制为 50" >&2
      COUNT=50
    fi
    ;;
  reply)
    if [ -z "$COMMENT_ID" ]; then
      echo "❌ reply 子命令需要 --comment-id" >&2
      exit 1
    fi
    if [ -z "$CONTENT_TEXT" ]; then
      echo "❌ reply 子命令需要 --content" >&2
      exit 1
    fi
    ;;
esac

# 获取 token
ACCESS_TOKEN=$(bash "$SCRIPT_DIR/wx-auth.sh") || {
  rc=$?
  echo "❌ 获取 access_token 失败。请检查 config/wxmp.json 的 appid/secret" >&2
  exit "$rc"
}
if [ -z "$ACCESS_TOKEN" ] || [ "$ACCESS_TOKEN" = "null" ]; then
  echo "❌ access_token 未配置或获取失败" >&2
  exit 1
fi

# 调用评论 API（带 token 失效重试）
call_with_retry() {
  local url="$1" body="$2"
  local response
  response=$(curl -s $CURL_EXTRA_ARGS \
    -X POST \
    "${url}?access_token=${ACCESS_TOKEN}" \
    -H "Content-Type: application/json" \
    -d "$body")

  # 40001 token 失效 → 强制刷新一次再试
  local errcode
  errcode=$(echo "$response" | jq -r '.errcode // empty' 2>/dev/null || echo "")
  if [ "$errcode" = "40001" ]; then
    echo "⚠️ token 失效（40001），清缓存后强制刷新一次再重试" >&2
    rm -f /tmp/wxmp-token.json
    ACCESS_TOKEN=$(bash "$SCRIPT_DIR/wx-auth.sh" 2>/dev/null || echo "")
    if [ -z "$ACCESS_TOKEN" ]; then
      echo "$response"
      return 0
    fi
    response=$(curl -s $CURL_EXTRA_ARGS \
      -X POST \
      "${url}?access_token=${ACCESS_TOKEN}" \
      -H "Content-Type: application/json" \
      -d "$body")
  fi

  echo "$response"
}

handle_errcode() {
  local response="$1" ctx="$2"
  local errcode
  errcode=$(echo "$response" | jq -r '.errcode // empty' 2>/dev/null || echo "")

  if [ -z "$errcode" ] || [ "$errcode" = "0" ]; then
    return 0
  fi

  local errmsg
  errmsg=$(echo "$response" | jq -r '.errmsg // "unknown error"' 2>/dev/null || echo "unknown error")

  case "$errcode" in
    88000)
      echo "❌ [$errcode] $errmsg" >&2
      echo "" >&2
      echo "当前账号未开通留言管理权限。" >&2
      echo "⚠️ 仅「已认证的订阅号/服务号」支持 API 留言管理。" >&2
      echo "请前往 微信公众平台 → 文章管理 → 留言管理 手工处理。" >&2
      ;;
    45009)
      echo "❌ [$errcode] $errmsg (频率超限 - $ctx)" >&2
      echo "⚠️ 评论 API 每分钟最多 50 次调用。请稍后重试。" >&2
      ;;
    40001)
      echo "❌ [$errcode] $errmsg (token 二次失效 - $ctx)" >&2
      echo "请检查 config/wxmp.json 的 appid/secret 是否有效。" >&2
      ;;
    88010)
      echo "❌ [$errcode] $errmsg (count 上限溢出 - $ctx)" >&2
      echo "请把 --count 限制在 50 以内。" >&2
      ;;
    *)
      echo "❌ [$errcode] $errmsg ($ctx)" >&2
      ;;
  esac
  echo "$response"
  exit 1
}

case "$SUBCMD" in
  list)
    echo "💬 查询评论: msg_data_id=${MSG_DATA_ID} index=${INDEX} type=${TYPE_FILTER} begin=${BEGIN} count=${COUNT}" >&2

    BODY=$(jq -n \
      --arg msgid "$MSG_DATA_ID" \
      --argjson index "$INDEX" \
      --argjson begin "$BEGIN" \
      --argjson count "$COUNT" \
      --argjson type "$TYPE_FILTER" \
      '{msg_data_id: ($msgid|tonumber), index: $index, begin: $begin, count: $count, type: $type}')

    RESPONSE=$(call_with_retry "https://api.weixin.qq.com/cgi-bin/comment/list" "$BODY")
    ERR=$(handle_errcode "$RESPONSE" "list" || true)
    [ -n "$ERR" ] && exit 1

    TOTAL=$(echo "$RESPONSE" | jq -r '.total // 0')
    echo "📊 共 $TOTAL 条评论" >&2
    echo "" >&2

    # 输出 JSON + 格式化预览
    echo "$RESPONSE" | jq .

    CNT=$(echo "$RESPONSE" | jq -r '.comment | length // 0')
    if [ "$CNT" -gt 0 ]; then
      echo "────────────────────────" >&2
      echo "💬 评论预览" >&2
      echo "────────────────────────" >&2
      echo "$RESPONSE" | jq -r '
        .comment[] |
        "────────────────────────
        评论ID: \(.id)
        用户: \(.nick_name)
        时间: \(.create_time)
        内容: \(.content)
        类型: \(if .comment_type == 1 then "普通" elif .comment_type == 2 then "精选" else "未知(\(.comment_type))" end)
        回复: \(.reply.content // "（无）")
        "'
    fi
    ;;

  open)
    echo "💬 打开评论: msg_data_id=${MSG_DATA_ID} index=${INDEX}" >&2

    BODY=$(jq -n \
      --arg msgid "$MSG_DATA_ID" \
      --argjson index "$INDEX" \
      '{msg_data_id: ($msgid|tonumber), index: $index}')

    RESPONSE=$(call_with_retry "https://api.weixin.qq.com/cgi-bin/comment/open" "$BODY")
    ERR=$(handle_errcode "$RESPONSE" "open" || true)
    [ -n "$ERR" ] && exit 1

    echo "✅ 评论已打开" >&2
    echo "$RESPONSE" | jq .
    ;;

  close)
    echo "💬 关闭评论: msg_data_id=${MSG_DATA_ID} index=${INDEX}" >&2

    BODY=$(jq -n \
      --arg msgid "$MSG_DATA_ID" \
      --argjson index "$INDEX" \
      '{msg_data_id: ($msgid|tonumber), index: $index}')

    RESPONSE=$(call_with_retry "https://api.weixin.qq.com/cgi-bin/comment/close" "$BODY")
    ERR=$(handle_errcode "$RESPONSE" "close" || true)
    [ -n "$ERR" ] && exit 1

    echo "✅ 评论已关闭" >&2
    echo "$RESPONSE" | jq .
    ;;

  reply)
    echo "💬 回复评论: msg_data_id=${MSG_DATA_ID} index=${INDEX} comment_id=${COMMENT_ID}" >&2

    BODY=$(jq -n \
      --arg msgid "$MSG_DATA_ID" \
      --argjson index "$INDEX" \
      --argjson cid "$COMMENT_ID" \
      --arg text "$CONTENT_TEXT" \
      '{msg_data_id: ($msgid|tonumber), index: $index, user_comment_id: $cid, content: $text}')

    RESPONSE=$(call_with_retry "https://api.weixin.qq.com/cgi-bin/comment/reply/add" "$BODY")
    ERR=$(handle_errcode "$RESPONSE" "reply" || true)
    [ -n "$ERR" ] && exit 1

    echo "✅ 回复已发送" >&2
    echo "$RESPONSE" | jq .
    ;;

  *)
    show_help
    ;;
esac
