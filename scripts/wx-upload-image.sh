#!/usr/bin/env bash
# wx-upload-image.sh — 上传图片素材到微信公众号
# 用法: bash scripts/wx-upload-image.sh <image_path> [type]
#   type: image (默认，正文图片) 或 thumb (封面图)
# 输出: media_id (stdout)

set -euo pipefail


# 加载 proxy 支持（共享 wx-proxy.sh）
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

source "$SCRIPT_DIR/wx-proxy.sh" 2>/dev/null || true
: "${CURL_EXTRA_ARGS:=}"
if [ "$#" -gt 0 ]; then wx_proxy_resolve "$@"; fi
: "${CURL_EXTRA_ARGS:=}"

IMAGE_PATH="${1:-}"
TYPE="${2:-image}"

if [ -z "$IMAGE_PATH" ]; then
  echo "用法: bash scripts/wx-upload-image.sh <图片路径> [image|thumb]" >&2
  exit 1
fi

if [ ! -f "$IMAGE_PATH" ]; then
  echo "❌ 文件不存在: $IMAGE_PATH" >&2
  exit 1
fi

# 检查文件大小（微信限制 10MB）
FILE_SIZE=$(wc -c < "$IMAGE_PATH" | tr -d ' ')
if [ "$FILE_SIZE" -gt 10485760 ]; then
  echo "❌ 图片文件超过 10MB 限制: ${FILE_SIZE} bytes" >&2
  exit 1
fi

# 获取 access_token
ACCESS_TOKEN=$(bash "$SCRIPT_DIR/wx-auth.sh")

# 上传素材
RESPONSE=$(curl -s $CURL_EXTRA_ARGS \
  -X POST \
  "https://api.weixin.qq.com/cgi-bin/material/add_material?access_token=${ACCESS_TOKEN}&type=${TYPE}" \
  -F "media=@${IMAGE_PATH}")

if [ -z "$RESPONSE" ]; then
  echo "❌ 上传失败: 服务器无响应" >&2
  exit 1
fi

# 检查错误
ERRCODE=$(echo "$RESPONSE" | jq -r '.errcode // empty')
if [ -n "$ERRCODE" ]; then
  ERRMSG=$(echo "$RESPONSE" | jq -r '.errmsg // "unknown error"')
  echo "❌ 上传失败: [$ERRCODE] $ERRMSG" >&2
  exit 1
fi

MEDIA_ID=$(echo "$RESPONSE" | jq -r '.media_id')
if [ -z "$MEDIA_ID" ] || [ "$MEDIA_ID" = "null" ]; then
  echo "❌ 响应中未包含 media_id" >&2
  echo "$RESPONSE" >&2
  exit 1
fi

# 如果是正文图片，同时输出 url
if [ "$TYPE" = "image" ]; then
  URL=$(echo "$RESPONSE" | jq -r '.url // empty')
  if [ -n "$URL" ]; then
    echo "📎 图片已上传: $URL" >&2
  fi
fi

echo "$MEDIA_ID"
