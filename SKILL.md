---
name: canvas-to-feishu-whiteboard
description: Convert local Obsidian/JSON Canvas `.canvas` files into SVG and import them into a specified Feishu/Lark whiteboard using `lark-cli whiteboard +update`. Use when the user provides a local `.canvas` file path or attachment plus a Feishu cloud document link, whiteboard link, or whiteboard token and asks Codex to put, import, sync, write, append, or overwrite the canvas into that Feishu document/whiteboard.
---

# Canvas 到飞书画板

把本地 Obsidian / JSON Canvas `.canvas` 文件转换为 SVG，再通过 `lark-cli whiteboard +update` 写入用户指定的飞书画板。该迁移是视觉转换，不是原生语义迁移；节点语义、连线绑定、评论、本地图片嵌入、表格结构等不保证保留。

## 输入判断

1. 必须取得一个本地 `.canvas` 文件路径或附件。若用户给的是目录，先让用户指定具体 `.canvas` 文件。
2. 必须取得目标飞书信息之一：
   - 白板 token，通常形如 `wbcn...`；
   - 飞书画板链接，链接中通常可提取 `wbcn...`；
   - 飞书云文档链接。先尝试用 `lark-cli docs +fetch --api-version v2 --doc <link> --as user` 查找内嵌画板 token；找不到时在文档末尾追加一个新的 `<whiteboard type="svg">...</whiteboard>` 画板块。
3. 写入模式：
   - 默认使用 `--append`，适合“放进/导入/追加到画板”。
   - 只有用户明确说“覆盖、替换、清空后写入”时才用 `--overwrite`；覆盖会清空目标画板现有内容，必须在执行前明说风险。

## 执行流程

1. 展开 skill 目录路径，优先使用脚本：
   - `scripts/canvas_to_svg.py`
   - `scripts/canvas_to_feishu_whiteboard.sh`
2. 检查环境，不要静默安装依赖：
   - `python3 --version`
   - `node -v` 和 `npx -v`
   - `lark-cli --version`
   - `lark-cli auth status`
3. 如果缺少 `lark-cli`，告诉用户需要安装官方 CLI：`npx @larksuite/cli@latest install`。如果未登录或权限不足，说明缺口；不要记录、展示或写入任何 token、secret、auth JSON、device code。
4. 运行一键脚本。默认追加：

```bash
<skill-dir>/scripts/canvas_to_feishu_whiteboard.sh \
  /path/to/source.canvas \
  '<feishu-doc-or-whiteboard-link-or-wbcn-token>' \
  --append
```

覆盖目标画板时：

```bash
<skill-dir>/scripts/canvas_to_feishu_whiteboard.sh \
  /path/to/source.canvas \
  '<feishu-doc-or-whiteboard-link-or-wbcn-token>' \
  --overwrite
```

5. 脚本会生成 SVG、本地 PNG 预览和 SVG 检查结果。
   - 目标是既有画板 token/画板链接/含内嵌画板的文档时，先执行 `whiteboard +update --dry-run`，再正式写入并导出飞书画板预览图。
   - 目标是没有内嵌画板的飞书文档时，先执行 `docs +update --command append --dry-run`，再追加一个新的 SVG 画板块并尝试导出预览图。
   - 若 dry-run 失败，不要正式写入。
6. 完成后向用户报告：
   - `.canvas` 源文件；
   - 写入模式；
   - 目标类型（画板 token / 画板链接 / 文档内嵌画板）；
   - 生成的 SVG、本地预览、飞书预览路径；
   - 任何未保留的视觉或语义限制。

## 安全规则

- 不把飞书 token、auth 文件、secret、二维码、device code 写入 skill、项目文件或 `MEMORY.md`。
- 回复中如需提到 token，只显示前后少量字符，中间用 `<REDACTED>`。
- `--overwrite` 是破坏性操作；没有明确覆盖指令时使用 `--append`。
- 目标是飞书云端外部状态，先 dry-run，再写入；dry-run 报错时停止并解释。
- 对包含本地图片的 Canvas，只保留文件节点的路径/文件名，不自动上传或嵌入本地图片。

## 常见处理

| 情况 | 处理 |
|---|---|
| 只有飞书文档链接 | 用脚本自动尝试 `docs +fetch --api-version v2` 提取内嵌画板 token；找不到时自动追加一个新的 SVG 画板块。 |
| `npx` 缺失 | 说明需要安装 Node.js。 |
| `lark-cli` 缺失 | 说明安装命令，不静默安装。 |
| 登录失败或权限不足 | 让用户确认当前飞书账号对目标画板有编辑权限，并按 `lark-cli` 提示补齐授权。 |
| SVG 预览正常但飞书效果不一致 | 说明这是 SVG 视觉导入限制，调整 Canvas 布局或 SVG 样式后重试。 |
| 文字溢出 / 节点重叠 | 先调整 Canvas 节点尺寸和布局，或修改转换脚本字号/换行参数后重跑。 |
