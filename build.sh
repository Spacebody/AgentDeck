#!/bin/bash
# AgentDeck 构建 / 安装 / 打包脚本
#   ./build.sh             构建自包含 dist/AgentDeck.app
#   ./build.sh install     构建并安装到 /Applications（自动迁移旧版自启方式）
#   ./build.sh dmg         构建并产出 dist/AgentDeck-<版本>.dmg
#   ./build.sh uninstall   完整卸载（App + 登录项 + 数据目录可选保留）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIST="$ROOT/dist"
APP="$DIST/AgentDeck.app"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
BUNDLE_ID="com.agentdeck.app"

MIN_MACOS="13.0"   # 部署目标：不显式指定时 swiftc 会按构建机系统版本打 minos，
                   # 在更低系统上直接拒绝启动（实测 macOS 26 上构建会要求 26）。

# ── 签名 / 公证（本地 install 可回退 ad-hoc；dmg 分发必须完整通过）──────────
# SIGN_ID：Developer ID Application 证书指纹或名称；自动探测使用指纹避免同名证书歧义。缺证书时
#   回退 ad-hoc 签名（本机可跑，但他人下载会被 Gatekeeper 拦）。
# NOTARY_PROFILE：notarytool 钥匙串凭证 profile 名，一次性配好后 dmg 目标自动公证：
#   xcrun notarytool store-credentials AgentDeck \
#     --apple-id <AppleID> --team-id <TeamID> --password <App专用密码>
# 末尾 || true：无证书时 grep 不匹配会以 1 退出，叠加 set -euo pipefail 会让整脚本
# 在此处静默夭折（实测 exit 1、零输出）。兜底为空串即可正常回退 ad-hoc。
SIGN_ID="${SIGN_ID:-$(security find-identity -v -p codesigning 2>/dev/null \
  | awk '/Developer ID Application/ && !found {print $2; found=1}' || true)}"
NOTARY_PROFILE="${NOTARY_PROFILE:-AgentDeck}"

# 签名 .app：有 Developer ID 则带「硬化运行时 + 安全时间戳」（公证前置条件），
# 否则回退 ad-hoc。无内嵌 framework/helper，故不需 --deep。
sign_app() {
  if [ -n "$SIGN_ID" ]; then
    echo "▸ Developer ID 签名（硬化运行时）: $SIGN_ID"
    codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$APP"
  else
    echo "  ⚠️ 未找到 Developer ID Application 证书 → ad-hoc 签名（不可公证分发）"
    codesign --force --deep -s - "$APP"
  fi
}

# 公证并装订票据（仅对 DMG 调用；Apple 公证 DMG 时会一并覆盖内部 .app）。
# 分发产物必须 fail closed：自动更新器会做 Gatekeeper assessment，未公证 DMG 不可发布。
notarize() {
  local target="$1"
  if [ -z "$SIGN_ID" ]; then
    echo "✗ DMG 分发需要 Developer ID Application 证书" >&2; return 1
  fi
  if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
    echo "✗ notarytool 凭证或服务检查失败，profile「${NOTARY_PROFILE}」" >&2
    echo "     一次性配置: xcrun notarytool store-credentials $NOTARY_PROFILE \\"
    echo "                   --apple-id <AppleID> --team-id <TeamID> --password <App专用密码>"
    return 1
  fi
  echo "▸ Developer ID 签名 DMG 容器: $SIGN_ID"
  codesign --force --timestamp --sign "$SIGN_ID" "$target"
  codesign --verify --strict --verbose=2 "$target"
  echo "▸ 提交公证（--wait，可能数分钟）: $(basename "$target")"
  if ! xcrun notarytool submit "$target" --keychain-profile "$NOTARY_PROFILE" --wait; then
    echo "✗ 公证未确认 Accepted，拒绝把未验证 DMG 当作发布产物" >&2
    echo "     若提交仍在 Apple 端处理，确认 Accepted 后手动装订："
    echo "       xcrun notarytool history --keychain-profile $NOTARY_PROFILE   # 查最近提交状态"
    echo "       xcrun stapler staple \"$target\""
    return 1
  fi
  echo "▸ 装订票据（stapler）: $(basename "$target")"
  xcrun stapler staple "$target"
  xcrun stapler validate "$target"
  echo "▸ Gatekeeper 验证: $(basename "$target")"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$target"
}

build() {
  echo "▸ 编译 AgentDeck.app ($VERSION) — Swift Package 通用二进制 (arm64+x86_64)，最低 macOS ${MIN_MACOS}…"
  rm -rf "$APP"
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
  # SPM 同时构两架构产出通用二进制；部署目标由 Package.swift 的 platforms 决定（无需 -target）。
  # 系统框架（Cocoa/WebKit/ServiceManagement）随 import 自动链接，无需 -framework。
  # 产物路径用 --show-bin-path 解析，免去硬编码 .build 布局。
  # 只构 AgentDeck 壳产物（不带开发用 PreviewGen）。
  local ARCHS=(--arch arm64 --arch x86_64)
  # --package-path 锁定仓库根：从任意目录调用 build.sh 也对本包构建（不依赖调用方 cwd）。
  local PROD=(--product AgentDeck --package-path "$ROOT")
  # 发布构建使用自己的 scratch，避免仓库搬家后通用 .build 仍引用旧 checkout 绝对路径。
  local SPM=(--scratch-path "$DIST/.swiftpm")
  local SDK_PATH SDK_VERSION
  SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"
  SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
  # SwiftPM 27 的 Swift Build 引擎曾把 LC_BUILD_VERSION.sdk 写成部署目标 13.0。
  # 显式传入真实 SDK，避免新系统错误选择旧 SDK 的兼容行为；不抬高 minos。
  SPM+=(--sdk "$SDK_PATH" -Xlinker -platform_version -Xlinker macos
        -Xlinker "$MIN_MACOS" -Xlinker "$SDK_VERSION")
  # 新 SDK 的交叉编译失败必须可见，不能悄悄发布缺少 Intel 支持的同名安装包。
  swift build -c release "${PROD[@]}" "${ARCHS[@]}" "${SPM[@]}"
  local BIN; BIN="$(swift build -c release "${PROD[@]}" "${ARCHS[@]}" "${SPM[@]}" --show-bin-path)"
  cp "$BIN/AgentDeck" "$APP/Contents/MacOS/AgentDeck"

  # AgentDeckKit 资源包（Claude/Codex 官方品牌字形）：Bundle.module 需在 .app 内找到它，
  # 否则额度卡/徽章会回退到 SF Symbol 占位图。放进 Resources（= 主包 resourceURL，可被解析）。
  if [ -d "$BIN/AgentDeck_AgentDeckKit.bundle" ]; then
    cp -R "$BIN/AgentDeck_AgentDeckKit.bundle" "$APP/Contents/Resources/"
  else
    echo "  ⚠️ 未找到 AgentDeck_AgentDeckKit.bundle（品牌字形将回退占位图）"
  fi

  # 自包含：后端 + UI + 图标全部入包
  cp "$ROOT/agentdeckd.py" "$APP/Contents/Resources/"
  cp "$ROOT/session_performance.py" "$ROOT/antigravity_usage.py" "$ROOT/claude_status_quota.py" "$ROOT/scripts/antigravity-hook.py" "$APP/Contents/Resources/"
  cp "$ROOT/v4_analytics.py" "$ROOT/v4_pricing.py" "$ROOT/usage_claude_codex.py" \
    "$ROOT/qoder_usage_provider.py" "$ROOT/antigravity_generations.py" "$APP/Contents/Resources/"
  cp "$ROOT/VERSION" "$APP/Contents/Resources/"
  cp -R "$ROOT/static" "$APP/Contents/Resources/static"
  [ -f "$ROOT/assets/AgentDeck.icns" ] || {
    swift "$ROOT/scripts/makeicon.swift" "$ROOT/assets"
    iconutil -c icns "$ROOT/assets/AgentDeck.iconset" -o "$ROOT/assets/AgentDeck.icns"
    rm -rf "$ROOT/assets/AgentDeck.iconset"
  }
  cp "$ROOT/assets/AgentDeck.icns" "$APP/Contents/Resources/"

  cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>AgentDeck</string>
  <key>CFBundleDisplayName</key><string>AgentDeck</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleExecutable</key><string>AgentDeck</string>
  <key>CFBundleIconFile</key><string>AgentDeck</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
  <key>LSUIElement</key><true/>
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
EOF
  python3 "$ROOT/scripts/verify-macos-build.py" "$APP" \
    --minimum-os "$MIN_MACOS" --sdk-version "$SDK_VERSION"
  sign_app
  codesign --verify --strict "$APP"
  echo "✓ 构建完成: $APP"
}

stop_running() {
  local app_pattern daemon_pattern pattern n
  app_pattern='/Applications/AgentDeck[.]app/Contents/MacOS/AgentDeck$'
  daemon_pattern='/Applications/AgentDeck[.]app/Contents/Resources/agentdeckd[.]py$'
  osascript -e 'tell application "AgentDeck" to quit' >/dev/null 2>&1 || true
  for pattern in "$app_pattern" "$daemon_pattern"; do
    n=0
    while pgrep -f "$pattern" >/dev/null 2>&1 && [ "$n" -lt 300 ]; do
      sleep 0.1
      n=$((n + 1))
    done
    if pgrep -f "$pattern" >/dev/null 2>&1; then
      echo "✗ AgentDeck 进程未能安全退出，已中止安装" >&2
      return 1
    fi
  done
}

swap_apps() {
  # Darwin RENAME_SWAP exchanges two nonempty bundles without a missing-app window.
  python3 - "$1" "$2" <<'PY'
import ctypes, os, sys
swap = ctypes.CDLL(None, use_errno=True).renamex_np
if swap(os.fsencode(sys.argv[1]), os.fsencode(sys.argv[2]), 2):
    sys.exit(os.strerror(ctypes.get_errno()))
PY
}

launch_app() {
  open "$1" || return 1
  # LaunchServices can accept the request even when the executable exits at startup.
  osascript -l JavaScript - "$1" "$BUNDLE_ID" "${2:-keep}" <<'JXA'
ObjC.import('AppKit')
function run([path, id, onTimeout]) {
  function instances() {
    const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(id)
    const matches = []
    for (let i = 0; i < apps.count; i++) {
      const app = apps.objectAtIndex(i)
      if (!app.terminated && ObjC.unwrap(app.bundleURL.path) === path) matches.push(app)
    }
    return matches
  }
  for (let attempt = 0; attempt < 50; attempt++) {
    const ready = instances().find(app => app.finishedLaunching)
    if (ready) return ready.processIdentifier
    delay(0.2)
  }
  if (onTimeout === 'stop') {
    const stuck = instances()
    const pids = stuck.map(app => app.processIdentifier)
    for (const app of stuck) app.forceTerminate
    function stillRunning() { return instances().some(app => pids.includes(app.processIdentifier)) }
    for (let i = 0; i < 50 && stillRunning(); i++) delay(0.1)
    if (stillRunning()) throw Error("New process did not exit: " + path)
  }
  throw Error("App did not finish launching: " + path)
}
JXA
}

fetch_install_health() {
  curl --noproxy '*' -fsS --max-time 2 http://127.0.0.1:7777/api/health
}

install_backend_ready() {
  local script="$1/Contents/Resources/agentdeckd.py" version="$2" app_pid="$3" daemon_pid command
  [[ "$app_pid" =~ ^[1-9][0-9]*$ ]] || return 1
  daemon_pid="$(pgrep -P "$app_pid" -f '/agentdeckd[.]py$')" || return 1
  [[ "$daemon_pid" =~ ^[1-9][0-9]*$ ]] || return 1
  command="$(ps -ww -p "$daemon_pid" -o command=)" || return 1
  [[ "$command" == *" $script" ]] || return 1
  fetch_install_health | python3 -c '
import json, os, sys
version, parent, daemon, script = sys.argv[1:]
data = json.load(sys.stdin)
ok = (data.get("ok") is True and data.get("version") == version
      and data.get("parent_pid") == int(parent) and data.get("pid") == int(daemon)
      and isinstance(data.get("script_path"), str)
      and os.path.realpath(data["script_path"]) == os.path.realpath(script))
sys.exit(0 if ok else 1)
' "$version" "$app_pid" "$daemon_pid" "$script"
}

wait_install_health() {
  local deadline=$((SECONDS + 30))
  while (( SECONDS < deadline )); do
    install_backend_ready "$@" 2>/dev/null && return 0
    sleep 0.25
  done
  echo "✗ /api/health 未匹配安装版本 $2、App PID $3 或目标 daemon" >&2
  return 1
}

install_app() (
  set -e
  # EXIT may run after bash unwinds the function's locals. These variables
  # belong to the transaction subshell and cannot leak into the caller.
  dest="$1" previous="" restart=0 app_pid=""
  work="$(mktemp -d "$(dirname "$dest")/.agentdeck-install.XXXXXXXX")"
  staged="$work/AgentDeck.app"
  finish_install() {
    local status=$? current stopped=1
    trap - EXIT
    trap '' HUP INT TERM
    if [ "$status" -ne 0 ] && [ "$restart" = 1 ]; then
      if [ -e "$dest" ]; then
        current="$(stat -f %i "$dest")" || { echo "✗ 无法确认安装状态，保留 $work" >&2; exit 1; }
      elif [ -n "$previous" ] || [ ! -e "$staged" ]; then
        echo "✗ 无法确认安装状态，保留 $work" >&2; exit 1
      else
        current=""
      fi
      if [ "$current" = "$inode" ]; then
        if [ -n "$app_pid" ]; then stop_running || stopped=0; fi
        if [ -e "$staged" ]; then
          swap_apps "$staged" "$dest" || { echo "✗ 回滚失败，旧版保留在 $staged" >&2; exit 1; }
        else
          mv "$dest" "$staged" || exit 1
        fi
      elif [ "$current" != "$previous" ]; then
        echo "✗ 安装目标已变更，保留 $work" >&2; exit 1
      fi
      if [ -d "$dest" ]; then
        if [ "$stopped" = 1 ]; then
          launch_app "$dest" >/dev/null || echo "✗ 旧版保留在 $dest，但未确认启动" >&2
        else
          echo "✗ 旧版已还原到 $dest，新版进程未退出，请手动重启" >&2
        fi
      fi
    fi
    rm -rf "$work"
    exit "$status"
  }
  trap finish_install EXIT
  trap 'exit 1' HUP INT TERM
  ditto "$APP" "$staged"
  codesign --verify --strict "$staged"
  version="$(plutil -extract CFBundleShortVersionString raw "$staged/Contents/Info.plist")"
  inode="$(stat -f %i "$staged")"
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    [[ -d "$dest" && ! -L "$dest" ]] || exit 1
    previous="$(stat -f %i "$dest")"
    restart=1
    stop_running
    swap_apps "$staged" "$dest"
  else
    restart=1
    mv "$staged" "$dest"
  fi
  app_pid="$(launch_app "$dest" stop)"
  wait_install_health "$dest" "$version" "$app_pid"
)

[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0
case "${1:-build}" in
  build)
    build
    ;;
  install)
    build
    echo "▸ 安装到 /Applications…"
    install_app "/Applications/AgentDeck.app"
    echo "✓ 已安装并启动。首次启动会自动注册「登录项」开机自启"
    echo "  （系统设置 → 通用 → 登录项 可见；右键菜单栏图标也可切换）"
    ;;
  dmg)
    build
    echo "▸ 打包 DMG（含 Finder 安装布局）…"
    VOL="AgentDeck"
    RW="$DIST/agentdeck-rw.dmg"
    FINAL="$DIST/AgentDeck-$VERSION.dmg"
    STAGE="$(mktemp -d)"
    cp -R "$APP" "$STAGE/"
    ln -s /Applications "$STAGE/Applications"
    mkdir "$STAGE/.background"
    [ -f "$ROOT/assets/dmg-bg.png" ] || \
      swift "$ROOT/scripts/makedmgbg.swift" "$ROOT/assets/dmg-bg.png"
    cp "$ROOT/assets/dmg-bg.png" "$STAGE/.background/bg.png"

    # 先建可写镜像，挂载后用 Finder 排版（背景图 + 图标定位），再压缩为只读
    rm -f "$RW" "$FINAL"
    hdiutil create -volname "$VOL" -srcfolder "$STAGE" -ov -format UDRW "$RW" >/dev/null
    MOUNT_DIR="/Volumes/$VOL"
    hdiutil attach "$RW" -noautoopen >/dev/null
    # Finder 偶尔会卡在 update AppleEvent；布局是装饰性步骤，限定等待时间后降级为
    # 标准 App + Applications 安装盘，不能因此阻塞签名、公证和整个发版流程。
    LAYOUT_RESULT="$(osascript <<EOF
try
  with timeout of 15 seconds
    tell application "Finder"
      tell disk "$VOL"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 120, 740, 480}
        set vo to the icon view options of container window
        set arrangement of vo to not arranged
        set icon size of vo to 104
        set text size of vo to 12
        set background picture of vo to file ".background:bg.png"
        set position of item "AgentDeck.app" of container window to {140, 185}
        set position of item "Applications" of container window to {400, 185}
        update without registering applications
        delay 1
        close
      end tell
    end tell
  end timeout
  return "ok"
on error errorMessage number errorNumber
  return "error " & errorNumber & ": " & errorMessage
end try
EOF
)"
    if [ "$LAYOUT_RESULT" != "ok" ]; then
      echo "  ⚠️ Finder 布局失败，使用标准安装盘布局（${LAYOUT_RESULT}）"
    fi
    sync
    hdiutil detach "$MOUNT_DIR" >/dev/null
    hdiutil convert "$RW" -format UDZO -o "$FINAL" >/dev/null
    rm -f "$RW"
    rm -rf "$STAGE"
    notarize "$FINAL"   # 签名+公证+装订+Gatekeeper 验证，任一步失败都拒绝发布
    echo "✓ $FINAL"
    ;;
  uninstall)
    stop_running
    # 干净还原我们对 ~/.claude / ~/.codex 的配置改动（只删带标记的那部分）
    python3 "$ROOT/agentdeckd.py" --remove-integration
    rm -rf "/Applications/AgentDeck.app" "$DIST"
    echo "✓ 已卸载 App。数据目录保留在:"
    echo "    ~/Library/Application Support/AgentDeck"
    echo "  如需彻底清理: rm -rf ~/Library/Application\\ Support/AgentDeck ~/Library/Logs/AgentDeck.log"
    ;;
  *)
    echo "用法: ./build.sh [build|install|dmg|uninstall]"; exit 1 ;;
esac
