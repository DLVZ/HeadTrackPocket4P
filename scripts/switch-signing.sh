#!/bin/bash
# 切换工程的 entitlements，在「免费 Apple ID」与「付费账号 + 热点自动加入」之间切换。
#
# 用法（在 Mac 上，工程根目录执行）：
#   bash scripts/switch-signing.sh free    # 免费 Personal Team / Sideloadly 侧载（推荐起步）
#   bash scripts/switch-signing.sh full    # 已获 Apple 批准 HotspotConfiguration 授权的付费账号
#   bash scripts/switch-signing.sh status  # 查看当前指向
#
# 只改 project.pbxproj 里两处 CODE_SIGN_ENTITLEMENTS，不动其他构建设置。
set -euo pipefail

cd "$(dirname "$0")/.."
PBX="AirPodsHeadTrack.xcodeproj/project.pbxproj"
FULL="AirPodsHeadTrack/App/AirPodsHeadTrack.entitlements"
FREE="AirPodsHeadTrack/App/AirPodsHeadTrack.free.entitlements"

# 不用 `sed -i`（macOS BSD sed 与 GNU sed 的 -i 语法不同），
# 统一走临时文件 + mv，Mac / Git Bash / CI 都能跑。
replace_entitlements() {
  local from="$1" to="$2"
  sed "s|CODE_SIGN_ENTITLEMENTS = ${from};|CODE_SIGN_ENTITLEMENTS = ${to};|g" "$PBX" > "${PBX}.tmp"
  mv "${PBX}.tmp" "$PBX"
}

case "${1:-}" in
  free)
    replace_entitlements "$FULL" "$FREE"
    echo "已切换到免费签名 entitlements：${FREE}"
    echo "提醒：相机热点须在 系统设置 → Wi-Fi 手动加入，再用 App 内「手动直连」。"
    ;;
  full)
    replace_entitlements "$FREE" "$FULL"
    echo "已切换到完整 entitlements：${FULL}"
    echo "提醒：需 Apple 批准 com.apple.developer.networking.HotspotConfiguration，否则签名失败。"
    ;;
  status)
    grep -n "CODE_SIGN_ENTITLEMENTS" "$PBX" || true
    ;;
  *)
    echo "用法: bash scripts/switch-signing.sh {free|full|status}" >&2
    exit 1
    ;;
esac
