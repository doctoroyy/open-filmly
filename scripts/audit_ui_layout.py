#!/usr/bin/env python3
"""
UI 排版与防折行静态审计脚本。
扫描 SwiftUI (OpenFilmlyApp) 与 Jetpack Compose (Android / Desktop) 代码，
检出窄定宽文本、缺失单行/防折行约束的播放器 HUD、时间码、胶囊标签与状态徽标。
"""

from __future__ import annotations

import pathlib
import re
import sys
from dataclasses import dataclass

ROOT = pathlib.Path(__file__).resolve().parent.parent
SWIFT_DIR = ROOT / "native" / "Sources" / "OpenFilmlyApp"
KOTLIN_DIRS = [
    ROOT / "native-android" / "app" / "src" / "main",
    ROOT / "native-android" / "desktop" / "src" / "main",
]

# 允许合法存在的多行文本关键词或显式多行声明
MULTILINE_HINTS = (
    "lineLimit(2)",
    "lineLimit(3)",
    "lineLimit(nil)",
    "maxLines = 2",
    "maxLines = 3",
    "multilineTextAlignment",
)


@dataclass
class Issue:
    file: pathlib.Path
    line: int
    rule: str
    detail: str

    def format(self) -> str:
        rel = self.file.relative_to(ROOT)
        return f"[FAIL] {rel}:{self.line} [{self.rule}] {self.detail}"


def find_matching_paren(text: str, open_idx: int) -> int:
    """从开括号位置起匹配成对圆括号（跳过字符串与注释）。"""
    depth = 0
    i = open_idx
    n = len(text)
    in_str = False
    in_line_comment = False
    in_block_comment = False
    escape = False

    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""

        if in_line_comment:
            if ch == "\n":
                in_line_comment = False
            i += 1
            continue
        if in_block_comment:
            if ch == "*" and nxt == "/":
                in_block_comment = False
                i += 2
                continue
            i += 1
            continue
        if in_str:
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == '"':
                in_str = False
            i += 1
            continue

        if ch == "/" and nxt == "/":
            in_line_comment = True
            i += 2
            continue
        if ch == "/" and nxt == "*":
            in_block_comment = True
            i += 2
            continue
        if ch == '"':
            in_str = True
            i += 1
            continue
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return -1


def line_number(text: str, offset: int) -> int:
    return text.count("\n", 0, offset) + 1


def skip_ws_and_comments(text: str, idx: int) -> int:
    """跳过空白字符与 //、/* */ 注释。"""
    n = len(text)
    while idx < n:
        ch = text[idx]
        nxt = text[idx + 1] if idx + 1 < n else ""
        if ch in " \t\r\n":
            idx += 1
        elif ch == "/" and nxt == "/":
            nl = text.find("\n", idx + 2)
            idx = n if nl == -1 else nl + 1
        elif ch == "/" and nxt == "*":
            end = text.find("*/", idx + 2)
            idx = n if end == -1 else end + 2
        else:
            break
    return idx


def find_matching_brace(text: str, open_idx: int) -> int:
    """从开大括号位置起匹配成对花括号。"""
    depth = 0
    i = open_idx
    n = len(text)
    in_str = False
    escape = False
    while i < n:
        ch = text[i]
        if in_str:
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == '"':
                in_str = False
            i += 1
            continue
        if ch == '"':
            in_str = True
        elif ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return -1


def extract_swift_text_blocks(text: str) -> list[tuple[int, str, str]]:
    """提取每个 Text(...) 及其紧随其后的完整链式修饰符。"""
    results: list[tuple[int, str, str]] = []
    n = len(text)
    for match in re.finditer(r"\bText\s*\(", text):
        start = match.start()
        open_idx = text.find("(", start)
        close_idx = find_matching_paren(text, open_idx)
        if close_idx == -1:
            continue
        args = text[open_idx + 1 : close_idx]

        # 精确消耗后续链式 .modifier(...) / .modifier { ... }
        pos = close_idx + 1
        mod_end = pos
        while pos < n:
            cur = skip_ws_and_comments(text, pos)
            if cur >= n or text[cur] != ".":
                break
            cur += 1
            ident = re.match(r"[A-Za-z_][A-Za-z0-9_]*", text[cur:])
            if not ident:
                break
            cur += ident.end()
            after = skip_ws_and_comments(text, cur)
            if after < n and text[after] == "(":
                p_end = find_matching_paren(text, after)
                if p_end == -1:
                    break
                cur = p_end + 1
                after = skip_ws_and_comments(text, cur)
            if after < n and text[after] == "{":
                b_end = find_matching_brace(text, after)
                if b_end == -1:
                    break
                cur = b_end + 1
            mod_end = cur
            pos = cur

        results.append((line_number(text, start), args, text[close_idx + 1 : mod_end]))
    return results


def audit_swift_file(path: pathlib.Path) -> list[Issue]:
    issues: list[Issue] = []
    text = path.read_text(encoding="utf-8")
    rel_str = str(path.relative_to(ROOT))

    for ln, args, mods in extract_swift_text_blocks(text):
        combined = args + "\n" + mods
        if any(hint in combined for hint in MULTILINE_HINTS):
            continue

        # 规则 1：固定窄宽度 Text(.frame(width: <= 72)) 必须带单行/防压缩约束
        fixed_width_match = re.search(r"\.frame\([^)]*\bwidth:\s*(\d+(?:\.\d+)?)", mods)
        if fixed_width_match:
            width = float(fixed_width_match.group(1))
            if width <= 72 and (".lineLimit(1)" not in mods and ".fixedSize(" not in mods):
                issues.append(
                    Issue(
                        path,
                        ln,
                        "swift-narrow-fixed-text",
                        f"固定宽度 .frame(width: {width:g}) 的 Text 缺少 .lineLimit(1) / .fixedSize 约束",
                    )
                )

        # 规则 2：播放器百分比文本宽度不得低于 44pt 且必须防折行
        if re.search(r'["\']%|percent', args) and "HUD" in text[max(0, text.find(args) - 600) : text.find(args) + 200]:
            pass  # 下方针对 PlayerVerticalHud 专项检查

        # 规则 3：播放器时间码格式 (formatDuration) 检查
        if "formatDuration" in args and (
            "PlayerMobileChrome.swift" in rel_str
            or "PlayerDesktopChrome.swift" in rel_str
            or "PlayerViews.swift" in rel_str
        ):
            w_match = re.search(r"\.frame\([^)]*(?:minWidth|width):\s*(\d+(?:\.\d+)?)", mods)
            if w_match and float(w_match.group(1)) < 58:
                issues.append(
                    Issue(
                        path,
                        ln,
                        "swift-timecode-width",
                        f"播放器时间码宽度 {w_match.group(1)}pt 小于最小阈值 58pt",
                    )
                )
            if ".lineLimit(1)" not in mods:
                issues.append(
                    Issue(
                        path,
                        ln,
                        "swift-timecode-linelimit",
                        "播放器时间码 Text 缺少 .lineLimit(1)",
                    )
                )

    # 规则 4：SwiftUI 播放器 HUD 结构检查
    if path.name == "PlayerMobileChrome.swift":
        vhud = re.search(r"struct PlayerVerticalHud[\s\S]*?\nstruct ", text)
        if vhud:
            block = vhud.group(0)
            block_line = line_number(text, vhud.start())
            outer_w = re.search(r"\.frame\(\s*width:\s*(\d+(?:\.\d+)?)\s*\)", block)
            if not outer_w or float(outer_w.group(1)) < 208:
                issues.append(
                    Issue(
                        path,
                        block_line,
                        "swift-vhud-width",
                        "PlayerVerticalHud 外框宽度必须 >= 208pt，避免百分比标签折行",
                    )
                )
            pct_w = re.search(r'Text\("\\\\?\(.*?\)\s*%"\)[\s\S]{0,300}?minWidth:\s*(\d+(?:\.\d+)?)', block)
            if not pct_w or float(pct_w.group(1)) < 44:
                issues.append(
                    Issue(
                        path,
                        block_line,
                        "swift-vhud-percent-width",
                        "PlayerVerticalHud 百分比标签 minWidth 必须 >= 44pt",
                    )
                )
            if ".lineLimit(1)" not in block or ".fixedSize(" not in block:
                issues.append(
                    Issue(
                        path,
                        block_line,
                        "swift-vhud-singleline",
                        "PlayerVerticalHud 百分比文本必须同时包含 .lineLimit(1) 与 .fixedSize",
                    )
                )

        shud = re.search(r"struct PlayerSeekHud[\s\S]*?\nstruct ", text)
        if shud:
            block = shud.group(0)
            block_line = line_number(text, shud.start())
            if re.search(r"\.frame\([^)]*\bminWidth:\s*\d+(?:\.\d+)?\s*\)", block) and "maxWidth:" not in block:
                issues.append(
                    Issue(
                        path,
                        block_line,
                        "swift-shud-width",
                        "PlayerSeekHud 内部含 fill 进度条，禁止使用无 maxWidth 上界的 .frame(minWidth: ...)",
                    )
                )
            fixed_w = re.search(r"\.frame\(\s*width:\s*(\d+(?:\.\d+)?)\s*\)", block)
            if not fixed_w or not (216 <= float(fixed_w.group(1)) <= 260):
                issues.append(
                    Issue(
                        path,
                        block_line,
                        "swift-shud-width",
                        "PlayerSeekHud 必须使用 216..260pt 紧凑定宽（如 .frame(width: 224)），防止进度条撑满全屏",
                    )
                )
            if ".lineLimit(1)" not in block or ".fixedSize(" not in block:
                issues.append(
                    Issue(
                        path,
                        block_line,
                        "swift-shud-singleline",
                        "PlayerSeekHud 文本必须包含 .lineLimit(1) 与 .fixedSize",
                    )
                )

    return issues


def extract_kotlin_text_calls(text: str) -> list[tuple[int, str]]:
    """提取 Jetpack Compose 中 Text(...) 的完整参数列表。"""
    results: list[tuple[int, str]] = []
    for match in re.finditer(r"(?<![A-Za-z0-9_])Text\s*\(", text):
        start = match.start()
        open_idx = text.find("(", start)
        close_idx = find_matching_paren(text, open_idx)
        if close_idx == -1:
            continue
        results.append((line_number(text, start), text[open_idx + 1 : close_idx]))
    return results


def audit_kotlin_file(path: pathlib.Path) -> list[Issue]:
    issues: list[Issue] = []
    text = path.read_text(encoding="utf-8")
    rel_str = str(path.relative_to(ROOT))

    for ln, args in extract_kotlin_text_calls(text):
        if any(hint in args for hint in MULTILINE_HINTS):
            continue

        # 规则 1：带固定窄宽度 Modifier.width(<= 72.dp) 的 Text 必须声明 maxLines = 1 与 softWrap = false
        w_match = re.search(r"\bModifier\b[^,\n]*\.width\(\s*(\d+)\.dp\s*\)", args)
        if w_match:
            width = int(w_match.group(1))
            if width <= 72 and ("maxLines = 1" not in args or "softWrap = false" not in args):
                issues.append(
                    Issue(
                        path,
                        ln,
                        "kt-narrow-fixed-text",
                        f"固定宽度 .width({width}.dp) 的 Text 缺少 maxLines = 1 / softWrap = false",
                    )
                )

        # 规则 2：Android/Desktop 播放器时间码检查
        if "formatDuration" in args and (
            "PlayerMobileChrome.kt" in rel_str or "DesktopPlayerOverlay.kt" in rel_str
        ):
            min_w = re.search(r"widthIn\(\s*min\s*=\s*(\d+)\.dp\s*\)", args)
            if min_w and int(min_w.group(1)) < 58:
                issues.append(
                    Issue(
                        path,
                        ln,
                        "kt-timecode-width",
                        f"播放器时间码最小宽度 {min_w.group(1)}.dp 小于 58.dp",
                    )
                )
            if "maxLines = 1" not in args or "softWrap = false" not in args:
                issues.append(
                    Issue(
                        path,
                        ln,
                        "kt-timecode-singleline",
                        "播放器时间码 Text 缺少 maxLines = 1 与 softWrap = false",
                    )
                )

    # 规则 3：Kotlin PlayerVerticalHud / PlayerSeekHud 结构检查
    if path.name == "PlayerMobileChrome.kt":
        vhud = re.search(r"fun PlayerVerticalHud[\s\S]*?\n@Composable\s*\nprivate fun |\bfun PlayerVerticalHud[\s\S]*?\nprivate fun PlayerSeekHud", text)
        if vhud:
            block = vhud.group(0)
            block_line = line_number(text, vhud.start())
            if ".width(208.dp)" not in block and not re.search(r"\.width\(\s*(20[89]|2[1-9]\d|[3-9]\d\d)\.dp\s*\)", block):
                issues.append(
                    Issue(
                        path,
                        block_line,
                        "kt-vhud-width",
                        "PlayerVerticalHud 外框宽度必须 >= 208.dp",
                    )
                )
            pct_w = re.search(r"widthIn\(\s*min\s*=\s*(\d+)\.dp", block)
            if not pct_w or int(pct_w.group(1)) < 44:
                issues.append(
                    Issue(
                        path,
                        block_line,
                        "kt-vhud-percent-width",
                        "PlayerVerticalHud 百分比文本 widthIn(min = ...) 必须 >= 44.dp",
                    )
                )
            if "maxLines = 1" not in block or "softWrap = false" not in block:
                issues.append(
                    Issue(
                        path,
                        block_line,
                        "kt-vhud-singleline",
                        "PlayerVerticalHud 百分比文本缺少 maxLines = 1 与 softWrap = false",
                    )
                )

        shud = re.search(r"fun PlayerSeekHud[\s\S]*?\n(?:@Composable|private fun|fun )", text)
        if shud:
            block = shud.group(0)
            block_line = line_number(text, shud.start())
            if re.search(r"widthIn\(\s*min\s*=\s*\d+\.dp\s*\)", block):
                issues.append(
                    Issue(
                        path,
                        block_line,
                        "kt-shud-width",
                        "PlayerSeekHud 内部含 fillMaxWidth 进度条，禁止使用无 max 上界的 widthIn(min = ...)",
                    )
                )
            fixed_w = re.search(r"\.width\(\s*(\d+)\.dp\s*\)", block)
            if not fixed_w or not (216 <= int(fixed_w.group(1)) <= 260):
                issues.append(
                    Issue(
                        path,
                        block_line,
                        "kt-shud-width",
                        "PlayerSeekHud 必须使用 216..260dp 紧凑定宽（如 .width(224.dp)）",
                    )
                )
            if "maxLines = 1" not in block or "softWrap = false" not in block:
                issues.append(
                    Issue(
                        path,
                        block_line,
                        "kt-shud-singleline",
                        "PlayerSeekHud 文本缺少 maxLines = 1 与 softWrap = false",
                    )
                )

    return issues


def main() -> int:
    issues: list[Issue] = []

    swift_files = sorted(SWIFT_DIR.rglob("*.swift"))
    for sf in swift_files:
        issues.extend(audit_swift_file(sf))

    kt_files: list[pathlib.Path] = []
    for kdir in KOTLIN_DIRS:
        if kdir.exists():
            kt_files.extend(sorted(kdir.rglob("*.kt")))
    for kf in kt_files:
        issues.extend(audit_kotlin_file(kf))

    print(f"UI 排版审计完成：扫描 Swift {len(swift_files)} 个文件，Kotlin {len(kt_files)} 个文件。")
    if issues:
        for item in issues:
            print(item.format())
        print(f"共发现 {len(issues)} 项排版/折行违规。")
        return 1

    print("PASS: 未发现窄定宽折行或播放器 HUD 约束缺失。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
