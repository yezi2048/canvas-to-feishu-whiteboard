#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'USAGE'
用法：
  canvas_to_feishu_whiteboard.sh /path/to/source.canvas <飞书文档链接|画板链接|wbcn画板token> [--append|--overwrite] [--out-dir DIR]

默认模式：
  --append      追加写入，不清空目标画板。

风险模式：
  --overwrite   清空目标画板现有内容后写入。

示例：
  canvas_to_feishu_whiteboard.sh ~/Downloads/source.canvas 'https://xxx.feishu.cn/docx/...' --append
  canvas_to_feishu_whiteboard.sh ~/Downloads/source.canvas wbcnxxxxxxxx --overwrite
USAGE
}

die() {
  echo "错误：$*" >&2
  exit 1
}

mask_token() {
  local value="$1"
  if [[ ${#value} -le 12 ]]; then
    echo "<REDACTED>"
  else
    echo "${value:0:6}<REDACTED>${value: -4}"
  fi
}

extract_board_token_from_text() {
  python3 - "$1" <<'PY'
import re
import sys
text = sys.argv[1]
matches = re.findall(r"wbcn[0-9A-Za-z_-]+", text)
print(matches[0] if matches else "")
PY
}

if [[ $# -eq 1 && ( "$1" == "-h" || "$1" == "--help" ) ]]; then
  usage
  exit 0
fi

if [[ $# -lt 2 ]]; then
  usage
  exit 2
fi

CANVAS_FILE="$1"
TARGET="$2"
MODE="--append"
OUT_DIR=""
shift 2

while [[ $# -gt 0 ]]; do
  case "$1" in
    --append|--overwrite)
      MODE="$1"
      shift
      ;;
    --out-dir)
      [[ $# -ge 2 ]] || die "--out-dir 缺少目录参数"
      OUT_DIR="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "未知参数：$1"
      ;;
  esac
done

[[ -f "$CANVAS_FILE" ]] || die "找不到 .canvas 文件：$CANVAS_FILE"
[[ "$CANVAS_FILE" == *.canvas ]] || die "输入文件不是 .canvas：$CANVAS_FILE"

command -v python3 >/dev/null 2>&1 || die "未找到 python3。请先安装 Python 3。"
command -v node >/dev/null 2>&1 || die "未找到 node。请先安装 Node.js。"
command -v npx >/dev/null 2>&1 || die "未找到 npx。请先安装 Node.js/npm。"
command -v lark-cli >/dev/null 2>&1 || die "未找到 lark-cli。请先执行：npx @larksuite/cli@latest install"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -z "$OUT_DIR" ]]; then
  OUT_DIR="$(pwd)/work/canvas-to-feishu-whiteboard/output"
fi
mkdir -p "$OUT_DIR"

BOARD_TOKEN="$(extract_board_token_from_text "$TARGET")"
TARGET_KIND="whiteboard-token-or-link"
APPEND_TO_DOC="0"

if [[ -z "$BOARD_TOKEN" ]]; then
  TARGET_KIND="feishu-doc-link"
  FETCHED="$(mktemp "${TMPDIR:-/tmp}/canvas-to-feishu-doc.XXXXXX")"
  echo "目标中未直接发现 wbcn 画板 token，尝试从飞书文档中提取内嵌画板 token。"
  if lark-cli docs +fetch --api-version v2 --doc "$TARGET" --as user > "$FETCHED"; then
    BOARD_TOKEN="$(grep -Eo 'wbcn[0-9A-Za-z_-]+' "$FETCHED" | head -n 1 || true)"
    rm -f "$FETCHED"
  else
    rm -f "$FETCHED"
    die "无法读取飞书文档。请确认 lark-cli 已登录，且当前账号有文档访问权限。"
  fi
fi

if [[ -z "$BOARD_TOKEN" ]]; then
  APPEND_TO_DOC="1"
  TARGET_KIND="feishu-doc-link-new-whiteboard"
  echo "文档中未找到既有画板 token，将在文档末尾追加一个新的 SVG 画板块。"
fi

if ! lark-cli auth status >/dev/null 2>&1; then
  die "lark-cli 当前未登录。请先执行 lark-cli auth login，并确认当前账号对目标画板有编辑权限。"
fi

BASENAME="$(basename "$CANVAS_FILE")"
BASENAME="${BASENAME%.*}"
SAFE_BASENAME="$(python3 - "$BASENAME" <<'PY'
import re
import sys
name = re.sub(r"[^0-9A-Za-z_.-]+", "_", sys.argv[1]).strip("._-")
print(name)
PY
)"
[[ -n "$SAFE_BASENAME" ]] || SAFE_BASENAME="canvas"
TS="$(date +%Y%m%d-%H%M%S)"

SVG_FILE="$OUT_DIR/${SAFE_BASENAME}-${TS}.svg"
LOCAL_PREVIEW="$OUT_DIR/${SAFE_BASENAME}-${TS}-local-preview.png"
FEISHU_PREVIEW="$OUT_DIR/${SAFE_BASENAME}-${TS}-feishu-preview.png"
IDEMPOTENT_TOKEN="${TS}-${SAFE_BASENAME}-svg"
APPEND_XML="$OUT_DIR/${SAFE_BASENAME}-${TS}-append-whiteboard.xml"

echo "步骤 1/5：转换 .canvas 为 SVG"
python3 "$SCRIPT_DIR/canvas_to_svg.py" "$CANVAS_FILE" "$SVG_FILE"

echo
echo "步骤 2/5：生成本地 PNG 预览"
npx -y @larksuite/whiteboard-cli@^0.2.12 \
  -i "$SVG_FILE" \
  -o "$LOCAL_PREVIEW" \
  -f svg

echo
echo "步骤 3/5：运行 SVG 检查"
npx -y @larksuite/whiteboard-cli@^0.2.12 \
  -i "$SVG_FILE" \
  -f svg \
  --check

if [[ "$APPEND_TO_DOC" == "1" ]]; then
  if [[ "$MODE" == "--overwrite" ]]; then
    echo "提示：目标是没有既有画板的飞书文档，--overwrite 不会用于覆盖整篇文档；本次改为追加新画板块。"
  fi

  python3 - "$SVG_FILE" "$APPEND_XML" "$BASENAME" <<'PY'
from pathlib import Path
import html
import sys

svg_path = Path(sys.argv[1])
out_path = Path(sys.argv[2])
title = html.escape(sys.argv[3], quote=True)
svg = svg_path.read_text(encoding="utf-8")
content = (
    f"<h1>{title}</h1>\n"
    '<callout emoji="ℹ️" background-color="light-blue" border-color="blue" text-color="blue">'
    "<p>由本地 Obsidian Canvas 文件转换为 SVG 后导入。该画板保留视觉布局，不保留 Canvas 原生节点语义、评论或本地图片嵌入。</p>"
    "</callout>\n"
    '<whiteboard type="svg">\n'
    + svg
    + "\n</whiteboard>\n"
)
out_path.write_text(content, encoding="utf-8")
PY

  DRY_RUN_JSON="$(mktemp "${TMPDIR:-/tmp}/canvas-to-feishu-doc-dry-run.XXXXXX")"
  echo
  echo "步骤 4/5：dry-run 预检查"
  echo "目标类型：$TARGET_KIND"
  echo "写入模式：追加新画板块"
  echo "SVG 文件：$SVG_FILE"
  if lark-cli docs +update --api-version v2 --doc "$TARGET" --command append --content - --as user --dry-run > "$DRY_RUN_JSON" < "$APPEND_XML"; then
    rm -f "$DRY_RUN_JSON"
  else
    rm -f "$DRY_RUN_JSON"
    die "docs +update dry-run 失败，已停止，未写入飞书文档。"
  fi

  UPDATE_JSON="$(mktemp "${TMPDIR:-/tmp}/canvas-to-feishu-doc-update.XXXXXX")"
  echo
  echo "dry-run 已通过，开始正式追加新画板块到飞书文档。"
  if ! lark-cli docs +update --api-version v2 --doc "$TARGET" --command append --content - --as user > "$UPDATE_JSON" < "$APPEND_XML"; then
    rm -f "$UPDATE_JSON"
    die "docs +update 写入失败。"
  fi

  NEW_BOARD_TOKEN="$(python3 - "$UPDATE_JSON" <<'PY'
import json
import sys

try:
    data = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    print("")
    raise SystemExit

blocks = data.get("data", {}).get("document", {}).get("new_blocks") or []
for block in blocks:
    if block.get("block_type") == "whiteboard" and block.get("block_token"):
        print(block["block_token"])
        break
PY
)"
  rm -f "$UPDATE_JSON"

  echo
  echo "步骤 5/5：导出飞书画板预览图"
  if [[ -n "$NEW_BOARD_TOKEN" ]] && lark-cli docs +media-download --type whiteboard --token "$NEW_BOARD_TOKEN" --output "$FEISHU_PREVIEW" --as user; then
    echo "飞书预览：$FEISHU_PREVIEW"
  else
    echo "已写入文档画板，但导出飞书预览图失败。请直接打开飞书文档检查。"
  fi

  echo
  echo "完成。"
  echo "源 Canvas：$CANVAS_FILE"
  echo "写入模式：追加新画板块"
  echo "SVG 文件：$SVG_FILE"
  echo "本地预览：$LOCAL_PREVIEW"
  echo "飞书预览：$FEISHU_PREVIEW"
  exit 0
fi

UPDATE_CMD=(
  lark-cli whiteboard +update
  --whiteboard-token "$BOARD_TOKEN"
  --source "@$SVG_FILE"
  --input_format svg
  --idempotent-token "$IDEMPOTENT_TOKEN"
  --as user
)

if [[ "$MODE" == "--overwrite" ]]; then
  UPDATE_CMD+=(--overwrite)
fi

echo
echo "步骤 4/5：dry-run 预检查"
echo "目标类型：$TARGET_KIND"
echo "画板 token：$(mask_token "$BOARD_TOKEN")"
echo "写入模式：$MODE"
echo "SVG 文件：$SVG_FILE"
"${UPDATE_CMD[@]}" --dry-run

echo
if [[ "$MODE" == "--overwrite" ]]; then
  echo "警告：当前是 --overwrite，会清空目标画板现有内容。"
fi
echo "dry-run 已通过，开始正式写入飞书画板。"
"${UPDATE_CMD[@]}"

echo
echo "步骤 5/5：导出飞书画板预览图"
if lark-cli whiteboard +query \
  --whiteboard-token "$BOARD_TOKEN" \
  --output_as image \
  --output "$FEISHU_PREVIEW" \
  --overwrite \
  --as user; then
  echo "飞书预览：$FEISHU_PREVIEW"
else
  echo "已写入画板，但导出飞书预览图失败。请直接打开飞书画板检查。"
fi

echo
echo "完成。"
echo "源 Canvas：$CANVAS_FILE"
echo "写入模式：$MODE"
echo "SVG 文件：$SVG_FILE"
echo "本地预览：$LOCAL_PREVIEW"
echo "飞书预览：$FEISHU_PREVIEW"
