#!/usr/bin/env bash
# wx-draft.sh — 创建或更新微信公众号草稿
# 用法:
#   新建草稿:
#     bash scripts/wx-draft.sh --title "标题" --content article.html --thumb MEDIA_ID
#   更新草稿:
#     bash scripts/wx-draft.sh --media-id DRAFT_MEDIA_ID --title "标题" --content article.html --thumb MEDIA_ID
#
# 参数:
#   --media-id               草稿的 media_id（可选，有则更新，无则新建）
#   --title                  文章标题（必填）
#   --content                HTML 文件路径（必填）
#   --thumb                  封面图 media_id（必填）
#   --author                 作者名（可选，默认读取配置文件）
#   --digest                 摘要，120字以内（可选）
#   --comment                是否开启评论 0|1（可选，默认1）
#   --fans-only              仅粉丝可评论 0|1（可选，默认0）
#   --ai-disclosure TEXT     AI 合规声明文本（可选）
#                            传 "none" 强制不声明（仍发 stderr 警告）
#   --ai-disclosure-mode M   注入方式：header|inline|meta|off（默认 header）
#                            header: <body> 后插入声明 <p>
#                            inline: 把声明拼到正文第一段开头
#                            meta  : 仅写 <meta name="ai-disclosure">，不动正文
#                            off   : 完全不动
#   --dry-run                打印要发送的请求体到 stdout，不真正调用 API
#   --help                   显示帮助
#
# 输出: draft media_id (stdout)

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

# 从配置文件读取默认值
DRAFT_MEDIA_ID=""
TITLE=""
CONTENT_FILE=""
THUMB_MEDIA_ID=""
AUTHOR=""
DIGEST=""
COMMENT=""
FANS_ONLY=""
AI_DISCLOSURE=""
AI_DISCLOSURE_MODE=""
DRY_RUN=""

if [ -f "$CONFIG_FILE" ]; then
  AUTHOR=$(jq -r '.author // ""' "$CONFIG_FILE")
  COMMENT=$(jq -r '.default_comment // 1' "$CONFIG_FILE")
  FANS_ONLY=$(jq -r '.default_fans_only_comment // 0' "$CONFIG_FILE")
fi

while [[ $# -gt 0 ]]; do
  case "$1" in
  --proxy) curl_proxy_arg="$2"; shift 2 ;;
  --proxy=*) curl_proxy_arg="${1#--proxy=}"; shift ;;
  --no-proxy) curl_no_proxy=1; shift ;;
        --help|-h) show_help ;;
    --media-id) DRAFT_MEDIA_ID="$2"; shift 2 ;;
    --title)    TITLE="$2"; shift 2 ;;
    --content)  CONTENT_FILE="$2"; shift 2 ;;
    --thumb)    THUMB_MEDIA_ID="$2"; shift 2 ;;
    --author)   AUTHOR="$2"; shift 2 ;;
    --digest)   DIGEST="$2"; shift 2 ;;
    --comment)  COMMENT="$2"; shift 2 ;;
    --fans-only) FANS_ONLY="$2"; shift 2 ;;
    --ai-disclosure) AI_DISCLOSURE="$2"; shift 2 ;;
    --ai-disclosure-mode) AI_DISCLOSURE_MODE="$2"; shift 2 ;;
    --dry-run) DRY_RUN="1"; shift ;;
    *)
      echo "未知参数: $1" >&2
      exit 1
      ;;
  esac
done

# 兜底默认值
COMMENT="${COMMENT:-1}"
FANS_ONLY="${FANS_ONLY:-0}"
AI_DISCLOSURE_MODE="${AI_DISCLOSURE_MODE:-header}"

# 验证必填参数
if [ -z "$TITLE" ]; then
  echo "❌ 缺少必填参数: --title" >&2
  exit 1
fi
if [ -z "$CONTENT_FILE" ]; then
  echo "❌ 缺少必填参数: --content" >&2
  exit 1
fi
if [ ! -f "$CONTENT_FILE" ]; then
  echo "❌ HTML 文件不存在: $CONTENT_FILE" >&2
  exit 1
fi
if [ -z "$THUMB_MEDIA_ID" ]; then
  echo "❌ 缺少必填参数: --thumb (封面图 media_id)" >&2
  echo "请先用 wx-upload-image.sh 上传封面图获取 media_id" >&2
  exit 1
fi

# 验证 disclosure mode
case "$AI_DISCLOSURE_MODE" in
  header|inline|meta|off) ;;
  *)
    echo "❌ --ai-disclosure-mode 必须是 header|inline|meta|off 之一: $AI_DISCLOSURE_MODE" >&2
    exit 1
    ;;
esac

# 读取 HTML 内容
CONTENT=$(cat "$CONTENT_FILE")

# AI 合规声明注入
inject_ai_disclosure() {
  local html="$1" disclosure="$2" mode="$3"

  # 软警告：仅在用户意图模糊时（disclosure 空 + mode 不是 off）触发
  # 用户明确 --ai-disclosure none 或 --ai-disclosure-mode off：已表态，不警告
  if [ -z "$disclosure" ]; then
    if [ "$mode" != "off" ]; then
      echo "⚠️ 合规警告：未传 --ai-disclosure。" >&2
      echo "   按《人工智能生成合成内容标识办法》要求未声明内容可能限流或限发。" >&2
      echo "   确认不声明请显式传 --ai-disclosure-mode off + --ai-disclosure none。" >&2
    fi
    printf '%s' "$html"
    return 0
  fi
  if [ "$disclosure" = "none" ]; then
    # 用户明确表态「不声明」：不警告，也不注入
    printf '%s' "$html"
    return 0
  fi

  # HTML 转义（5 个特殊字符）
  local escaped
  escaped=$(printf '%s' "$disclosure" \
    | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g; s/'"'"'/\&#39;/g')

  case "$mode" in
    off)
      printf '%s' "$html"
      ;;
    meta)
      # 仅在 <head> 注入 <meta name="ai-disclosure">，不动正文
      printf '%s' "$html" | python3 -c "
import sys, re
h = sys.stdin.read()
m = re.search(r'<head[^>]*>', h, re.IGNORECASE)
tag = '<meta name=\"ai-disclosure\" content=\"' + sys.argv[1].replace('\"', '&quot;') + '\">'
if m:
    print(h[:m.end()] + tag + h[m.end():])
else:
    m2 = re.search(r'<html[^>]*>', h, re.IGNORECASE)
    if m2:
        print(h[:m2.end()] + '<head>' + tag + '</head>' + h[m2.end():])
    else:
        print(tag + h)
" "$escaped"
      ;;
    header)
      # 在 <body> 第一个子元素前插入声明 <p>
      printf '%s' "$html" | python3 -c "
import sys, re
h = sys.stdin.read()
body_match = re.search(r'<body[^>]*>', h, re.IGNORECASE)
para = '<p style=\"font-size:13px;color:#999;padding:1em 0;margin:0;text-align:center;border-bottom:1px dashed #eaeaea;\">' + sys.argv[1] + '</p>'
if body_match:
    print(h[:body_match.end()] + para + h[body_match.end():])
else:
    m2 = re.search(r'<html[^>]*>', h, re.IGNORECASE)
    if m2:
        print(h[:m2.end()] + '<body>' + para + '</body>' + h[m2.end():])
    else:
        print(para + h)
" "$escaped"
      ;;
    inline)
      # 把声明拼到正文第一个段落开头
      printf '%s' "$html" | python3 -c "
import sys, re
h = sys.stdin.read()
m = re.search(r'(<p\\b[^>]*>)', h, re.IGNORECASE)
if m:
    print(h[:m.end()] + sys.argv[1] + h[m.end():])
else:
    body_match = re.search(r'<body[^>]*>', h, re.IGNORECASE)
    para = '<p style=\"font-size:13px;color:#999;padding:0.5em 0;margin:0;\">' + sys.argv[1] + '</p>'
    if body_match:
        print(h[:body_match.end()] + para + h[body_match.end():])
    else:
        print(para + h)
" "$escaped"
      ;;
  esac
}

CONTENT=$(inject_ai_disclosure "$CONTENT" "$AI_DISCLOSURE" "$AI_DISCLOSURE_MODE")

if [ -n "$DRAFT_MEDIA_ID" ]; then
  # ========== 更新已有草稿 ==========
  # draft/update 的 articles 是对象（单个文章），不是数组
  REQUEST_JSON=$(jq -n \
    --arg media_id "$DRAFT_MEDIA_ID" \
    --arg title "$TITLE" \
    --arg author "$AUTHOR" \
    --arg digest "$DIGEST" \
    --arg content "$CONTENT" \
    --arg thumb "$THUMB_MEDIA_ID" \
    --argjson comment "$COMMENT" \
    --argjson fans_only "$FANS_ONLY" \
    '{
      media_id: $media_id,
      index: 0,
      articles: (
        {
          title: $title,
          author: $author,
          content: $content,
          thumb_media_id: $thumb,
          need_open_comment: $comment,
          only_fans_can_comment: $fans_only
        }
        + (if $digest != "" then {digest: $digest} else {} end)
      )
    }')

  if [ -n "$DRY_RUN" ]; then
    echo "$REQUEST_JSON" | jq .
    echo "✅ [dry-run] 更新草稿请求体已打印，未调用 API" >&2
    exit 0
  fi

  # 获取 access_token
  ACCESS_TOKEN=$(bash "$SCRIPT_DIR/wx-auth.sh")

  RESPONSE=$(curl -s $CURL_EXTRA_ARGS \
    -X POST \
    "https://api.weixin.qq.com/cgi-bin/draft/update?access_token=${ACCESS_TOKEN}" \
    -H "Content-Type: application/json" \
    -d "$REQUEST_JSON")

  if [ -z "$RESPONSE" ]; then
    echo "❌ 更新草稿失败: 服务器无响应" >&2
    exit 1
  fi

  ERRCODE=$(echo "$RESPONSE" | jq -r '.errcode // empty')
  if [ -n "$ERRCODE" ] && [ "$ERRCODE" != "0" ]; then
    ERRMSG=$(echo "$RESPONSE" | jq -r '.errmsg // "unknown error"')
    echo "❌ 更新草稿失败: [$ERRCODE] $ERRMSG" >&2
    echo "请求体: $REQUEST_JSON" >&2
    exit 1
  fi

  echo "✅ 草稿已更新" >&2
  echo "$DRAFT_MEDIA_ID"

else
  # ========== 新建草稿 ==========
  REQUEST_JSON=$(jq -n \
    --arg title "$TITLE" \
    --arg author "$AUTHOR" \
    --arg digest "$DIGEST" \
    --arg content "$CONTENT" \
    --arg thumb "$THUMB_MEDIA_ID" \
    --argjson comment "$COMMENT" \
    --argjson fans_only "$FANS_ONLY" \
    '{
      articles: [
        {
          title: $title,
          author: $author,
          content: $content,
          thumb_media_id: $thumb,
          need_open_comment: $comment,
          only_fans_can_comment: $fans_only
        }
        + (if $digest != "" then {digest: $digest} else {} end)
      ]
    }')

  if [ -n "$DRY_RUN" ]; then
    echo "$REQUEST_JSON" | jq .
    echo "✅ [dry-run] 新建草稿请求体已打印，未调用 API" >&2
    exit 0
  fi

  # 获取 access_token
  ACCESS_TOKEN=$(bash "$SCRIPT_DIR/wx-auth.sh")

  RESPONSE=$(curl -s $CURL_EXTRA_ARGS \
    -X POST \
    "https://api.weixin.qq.com/cgi-bin/draft/add?access_token=${ACCESS_TOKEN}" \
    -H "Content-Type: application/json" \
    -d "$REQUEST_JSON")

  if [ -z "$RESPONSE" ]; then
    echo "❌ 创建草稿失败: 服务器无响应" >&2
    exit 1
  fi

  ERRCODE=$(echo "$RESPONSE" | jq -r '.errcode // empty')
  if [ -n "$ERRCODE" ]; then
    ERRMSG=$(echo "$RESPONSE" | jq -r '.errmsg // "unknown error"')
    echo "❌ 创建草稿失败: [$ERRCODE] $ERRMSG" >&2
    exit 1
  fi

  MEDIA_ID=$(echo "$RESPONSE" | jq -r '.media_id')
  if [ -z "$MEDIA_ID" ] || [ "$MEDIA_ID" = "null" ]; then
    echo "❌ 响应中未包含 media_id" >&2
    echo "$RESPONSE" >&2
    exit 1
  fi

  echo "✅ 草稿已创建" >&2
  echo "$MEDIA_ID"
fi
