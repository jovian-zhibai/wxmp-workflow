#!/usr/bin/env bash
# wx-proxy.sh — wx-*.sh 共享的 proxy 支持
# 用法: source "$(dirname "$0")/wx-proxy.sh"
# 之后通过 ${CURL_EXTRA_ARGS} 注入到 curl 调用中
#
# 优先级（高到低）:
#   1. curl_proxy_arg / curl_no_proxy 全局变量（主脚本 case 里设）
#   2. CURL_PROXY / CURL_NO_PROXY 环境变量
#   3. 命令行 --proxy URL / --no-proxy（首次 source 时扫描 $@）
#   4. config/wxmp.json 的 proxy 字段
#   5. 默认: 空（走直连）
#
# 用法示例（在 wx-*.sh 中）:
#   source "$(dirname "$0")/wx-proxy.sh"
#   curl -s $CURL_EXTRA_ARGS -X GET "https://api.weixin.qq.com/..."

set -euo pipefail

WXP_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WXP_PROJECT_DIR="$(dirname "$WXP_SCRIPT_DIR")"

# 配置文件查找
if [ -f "$PWD/config/wxmp.json" ]; then
  WXP_CONFIG_FILE="$PWD/config/wxmp.json"
elif [ -f "$WXP_PROJECT_DIR/../../config/wxmp.json" ]; then
  WXP_CONFIG_FILE="$WXP_PROJECT_DIR/../../config/wxmp.json"
elif [ -f "$WXP_PROJECT_DIR/../config/wxmp.json" ]; then
  WXP_CONFIG_FILE="$WXP_PROJECT_DIR/../config/wxmp.json"
else
  WXP_CONFIG_FILE=""
fi

wx_proxy_resolve() {
  local explicit_proxy=""
  local no_proxy=""

  # 重新扫描参数，支持 --proxy URL 和 --no-proxy 形式
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --proxy)      explicit_proxy="$2"; shift 2 ;;
      --proxy=*)    explicit_proxy="${1#--proxy=}"; shift ;;
      --no-proxy)   no_proxy="1"; shift ;;
      *)            shift ;;
    esac
  done

  CURL_EXTRA_ARGS=""

  # 1. 全局变量（最高优先级，主脚本的 case 设了 curl_proxy_arg / curl_no_proxy）
  if [ -n "${curl_proxy_arg:-}" ]; then
    CURL_EXTRA_ARGS="--proxy $curl_proxy_arg"
    export CURL_EXTRA_ARGS
    return 0
  fi
  if [ -n "${curl_no_proxy:-}" ]; then
    CURL_EXTRA_ARGS=""
    export CURL_EXTRA_ARGS
    return 0
  fi

  # 2. 环境变量
  if [ -n "${CURL_PROXY:-}" ]; then
    CURL_EXTRA_ARGS="--proxy $CURL_PROXY"
    export CURL_EXTRA_ARGS
    return 0
  fi
  if [ -n "${CURL_NO_PROXY:-}" ]; then
    CURL_EXTRA_ARGS=""
    export CURL_EXTRA_ARGS
    return 0
  fi

  # 3. 命令行
  if [ -n "$explicit_proxy" ]; then
    CURL_EXTRA_ARGS="--proxy $explicit_proxy"
    export CURL_EXTRA_ARGS
    return 0
  fi
  if [ -n "$no_proxy" ]; then
    CURL_EXTRA_ARGS=""
    export CURL_EXTRA_ARGS
    return 0
  fi

  # 4. config
  # config 为 opt-in：需显式 proxy_enabled=true，否则默认直连
  if [ -n "$WXP_CONFIG_FILE" ] && [ -f "$WXP_CONFIG_FILE" ]; then
    local proxy_on
    proxy_on=$(jq -r '.proxy_enabled // false' "$WXP_CONFIG_FILE" 2>/dev/null || echo "false")
    if [ "$proxy_on" != "true" ]; then
      CURL_EXTRA_ARGS=""
      export CURL_EXTRA_ARGS
      return 0
    fi
    local cfg_proxy
    cfg_proxy=$(jq -r '.proxy // empty' "$WXP_CONFIG_FILE" 2>/dev/null || echo "")
    if [ -n "$cfg_proxy" ] && [ "$cfg_proxy" != "null" ]; then
      if [[ "$cfg_proxy" == http* ]]; then
        CURL_EXTRA_ARGS="--proxy $cfg_proxy"
      else
        local https_p http_p
        https_p=$(echo "$cfg_proxy" | jq -r '.https // empty' 2>/dev/null || echo "")
        http_p=$(echo "$cfg_proxy" | jq -r '.http // empty' 2>/dev/null || echo "")
        if [ -n "$https_p" ]; then
          CURL_EXTRA_ARGS="--proxy $https_p"
        elif [ -n "$http_p" ]; then
          CURL_EXTRA_ARGS="--proxy $http_p"
        fi
      fi
    fi
  fi

  export CURL_EXTRA_ARGS
}

# 在 source 时如果传了 --proxy URL，立即解析（向后兼容旧用法）
if [ "$#" -gt 0 ]; then wx_proxy_resolve "$@"; fi
