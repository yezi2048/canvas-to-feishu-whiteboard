#!/usr/bin/env python3
"""Convert an Obsidian/JSON Canvas .canvas file into a simple SVG."""

from __future__ import annotations

import html
import json
import math
import re
import sys
import unicodedata
from pathlib import Path

PRESET = {
    "1": {"fill": "#FEE2E2", "stroke": "#EF4444"},
    "2": {"fill": "#FFEDD5", "stroke": "#F97316"},
    "3": {"fill": "#FEF9C3", "stroke": "#EAB308"},
    "4": {"fill": "#DCFCE7", "stroke": "#22C55E"},
    "5": {"fill": "#CFFAFE", "stroke": "#06B6D4"},
    "6": {"fill": "#EDE9FE", "stroke": "#8B5CF6"},
}

TYPE_COLOR = {
    "text": {"fill": "#FEFCE8", "stroke": "#EAB308"},
    "file": {"fill": "#F0FDF4", "stroke": "#22C55E"},
    "link": {"fill": "#EFF6FF", "stroke": "#3B82F6"},
    "group": {"fill": "#F9FAFB", "stroke": "#9CA3AF"},
}


def esc(value: object) -> str:
    return html.escape(str(value), quote=True)


def fmt(value: object) -> str:
    n = float(value)
    return str(int(n)) if abs(n - int(n)) < 1e-9 else f"{n:.2f}"


def char_width(ch: str) -> int:
    return 2 if unicodedata.east_asian_width(ch) in ("W", "F") else 1


def wrap_line(text: str, max_cols: int) -> list[str]:
    out: list[str] = []
    cur = ""
    width = 0
    for ch in text:
        w = char_width(ch)
        if cur and width + w > max_cols:
            out.append(cur)
            cur = ch
            width = w
        else:
            cur += ch
            width += w
    if cur:
        out.append(cur)
    return out


def strip_markdown(text: str) -> str:
    text = re.sub(r"!\[([^\]]*)\]\([^)]+\)", r"\1", text)
    text = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", text)
    text = re.sub(r"^#{1,6}\s*", "", text, flags=re.MULTILINE)
    text = text.replace("**", "").replace("__", "").replace("`", "")
    text = text.replace("<br>", "\n").replace("<br/>", "\n").replace("<br />", "\n")
    return text


def wrap_text(text: object, max_cols: int, max_lines: int) -> list[str]:
    normalized = strip_markdown(str(text)).replace("\r\n", "\n").replace("\r", "\n")
    result: list[str] = []
    for raw in normalized.split("\n"):
        raw = raw.strip()
        if not raw:
            result.append("")
        else:
            result.extend(wrap_line(raw, max_cols))
        if len(result) >= max_lines:
            return result[:max_lines]
    return result[:max_lines]


def node_colors(node: dict) -> tuple[str, str]:
    color = str(node.get("color", ""))
    if color in PRESET:
        return PRESET[color]["fill"], PRESET[color]["stroke"]
    if color.startswith("#") and len(color) in (4, 7):
        return "#FFFFFF", color
    kind = node.get("type", "text")
    c = TYPE_COLOR.get(kind, TYPE_COLOR["text"])
    return c["fill"], c["stroke"]


def side_point(node: dict, side: str | None) -> tuple[float, float]:
    x = float(node["x"])
    y = float(node["y"])
    w = float(node["width"])
    h = float(node["height"])
    if side == "top":
        return x + w / 2, y
    if side == "right":
        return x + w, y + h / 2
    if side == "bottom":
        return x + w / 2, y + h
    if side == "left":
        return x, y + h / 2
    return x + w / 2, y + h / 2


def edge_polyline(a: tuple[float, float], b: tuple[float, float]) -> list[tuple[float, float]]:
    x1, y1 = a
    x2, y2 = b
    if abs(x1 - x2) < 1 or abs(y1 - y2) < 1:
        return [(x1, y1), (x2, y2)]
    mid_x = (x1 + x2) / 2
    return [(x1, y1), (mid_x, y1), (mid_x, y2), (x2, y2)]


def arrow_polygon(points: list[tuple[float, float]], at_end: bool = True, size: int = 12) -> str:
    if len(points) < 2:
        return ""
    tip = points[-1] if at_end else points[0]
    base = points[-2] if at_end else points[1]
    dx = tip[0] - base[0]
    dy = tip[1] - base[1]
    length = math.hypot(dx, dy)
    if length == 0:
        return ""
    ux = dx / length
    uy = dy / length
    px = -uy
    py = ux
    bx = tip[0] - ux * size
    by = tip[1] - uy * size
    p1 = tip
    p2 = (bx + px * size * 0.45, by + py * size * 0.45)
    p3 = (bx - px * size * 0.45, by - py * size * 0.45)
    return " ".join(f"{fmt(x)},{fmt(y)}" for x, y in (p1, p2, p3))


def node_title(node: dict) -> str:
    kind = node.get("type", "text")
    if kind == "text":
        return str(node.get("text", ""))
    if kind == "file":
        value = str(node.get("file", ""))
        if node.get("subpath"):
            value += str(node.get("subpath", ""))
        return value
    if kind == "link":
        return str(node.get("url", ""))
    if kind == "group":
        return str(node.get("label", ""))
    return str(kind)


def validate_node(node: dict) -> None:
    for key in ["id", "type", "x", "y", "width", "height"]:
        if key not in node:
            raise ValueError(f"节点缺少字段 {key}: {node!r}")


def render_svg(data: dict) -> str:
    nodes = data.get("nodes", [])
    edges = data.get("edges", [])
    for node in nodes:
        validate_node(node)

    if not nodes:
        return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1200 800"><rect x="0" y="0" width="1200" height="800" fill="#FFFFFF"/></svg>'

    node_map = {node["id"]: node for node in nodes}
    margin = 100
    min_x = min(float(n["x"]) for n in nodes) - margin
    min_y = min(float(n["y"]) for n in nodes) - margin
    max_x = max(float(n["x"]) + float(n["width"]) for n in nodes) + margin
    max_y = max(float(n["y"]) + float(n["height"]) for n in nodes) + margin
    width = max_x - min_x
    height = max_y - min_y

    parts: list[str] = []
    parts.append(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{fmt(min_x)} {fmt(min_y)} {fmt(width)} {fmt(height)}">')
    parts.append(f'<rect x="{fmt(min_x)}" y="{fmt(min_y)}" width="{fmt(width)}" height="{fmt(height)}" fill="#FFFFFF"/>')

    for node in nodes:
        if node.get("type") != "group":
            continue
        x = float(node["x"])
        y = float(node["y"])
        w = float(node["width"])
        h = float(node["height"])
        fill, stroke = node_colors(node)
        parts.append(f'<rect x="{fmt(x)}" y="{fmt(y)}" width="{fmt(w)}" height="{fmt(h)}" rx="18" fill="{fill}" stroke="{stroke}" stroke-width="2"/>')
        label = node.get("label", "")
        if label:
            parts.append(f'<text x="{fmt(x + 18)}" y="{fmt(y + 32)}" font-family="Noto Sans SC, Arial, sans-serif" font-size="18" font-weight="700" fill="#111827">{esc(label)}</text>')

    for edge in edges:
        from_node = node_map.get(edge.get("fromNode"))
        to_node = node_map.get(edge.get("toNode"))
        if not from_node or not to_node:
            continue
        points = edge_polyline(side_point(from_node, edge.get("fromSide")), side_point(to_node, edge.get("toSide")))
        color = edge.get("color")
        stroke = PRESET.get(str(color), {}).get("stroke", "#6B7280") if color else "#6B7280"
        point_str = " ".join(f"{fmt(x)},{fmt(y)}" for x, y in points)
        parts.append(f'<polyline points="{point_str}" fill="none" stroke="{stroke}" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/>')

        if edge.get("toEnd", "arrow") != "none":
            arrow = arrow_polygon(points, True)
            if arrow:
                parts.append(f'<polygon points="{arrow}" fill="{stroke}"/>')
        if edge.get("fromEnd", "none") == "arrow":
            arrow = arrow_polygon(points, False)
            if arrow:
                parts.append(f'<polygon points="{arrow}" fill="{stroke}"/>')
        if edge.get("label"):
            mid = points[len(points) // 2]
            parts.append(f'<text x="{fmt(mid[0] + 8)}" y="{fmt(mid[1] - 8)}" font-family="Noto Sans SC, Arial, sans-serif" font-size="14" fill="#374151">{esc(edge["label"])}</text>')

    for node in nodes:
        if node.get("type") == "group":
            continue
        x = float(node["x"])
        y = float(node["y"])
        w = float(node["width"])
        h = float(node["height"])
        kind = node.get("type", "text")
        fill, stroke = node_colors(node)
        parts.append(f'<rect x="{fmt(x)}" y="{fmt(y)}" width="{fmt(w)}" height="{fmt(h)}" rx="14" fill="{fill}" stroke="{stroke}" stroke-width="2"/>')

        # whiteboard-cli lays out imported SVG text more conservatively than browsers,
        # especially for CJK glyphs. Use a tighter wrap budget to avoid overflow.
        max_cols = max(8, int((w - 28) / 16))
        max_lines = max(1, int((h - 24) / 22))
        for i, line in enumerate(wrap_text(node_title(node), max_cols, max_lines)):
            if line:
                parts.append(f'<text x="{fmt(x + 14)}" y="{fmt(y + 30 + i * 22)}" font-family="Noto Sans SC, Arial, sans-serif" font-size="16" fill="#111827">{esc(line)}</text>')

        if kind in ("file", "link"):
            badge = "FILE" if kind == "file" else "LINK"
            parts.append(f'<text x="{fmt(x + 14)}" y="{fmt(y + h - 14)}" font-family="Arial, sans-serif" font-size="11" fill="#6B7280">{badge}</text>')

    parts.append("</svg>")
    return "\n".join(parts)


def main() -> int:
    if len(sys.argv) != 3:
        print("用法: canvas_to_svg.py input.canvas output.svg", file=sys.stderr)
        return 2
    input_path = Path(sys.argv[1]).expanduser()
    output_path = Path(sys.argv[2]).expanduser()
    data = json.loads(input_path.read_text(encoding="utf-8"))
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(render_svg(data), encoding="utf-8")
    print(f"已生成: {output_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
