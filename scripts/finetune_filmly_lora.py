#!/usr/bin/env python3
"""Open Filmly 专属轻量本地模型 LoRA 微调语料生成与训练引导脚本。

用法：
1. 生成 SFT 微调语料（ChatML / OpenAI messages JSONL 格式）：
   python3 scripts/finetune_filmly_lora.py --generate-only --output filmly_sft.jsonl

2. 使用本地 Apple Silicon (mlx-lm) 或 NVIDIA GPU (unsloth/peft) 微调 Qwen2.5-1.5B / Qwen3.5-0.8B，
   并将 LoRA 权重导出为 llama.cpp 可直接通过 `--lora` 加载的 `.gguf` 适配器。
"""

import argparse
import json
from pathlib import Path
from typing import Dict, List


SYSTEM_PROMPT = (
    "你是 Open Filmly 本地观影助手。请用简洁中文直接作答，严格遵守以下规则：\n"
    "1. 仅基于用户媒体库与已提供的片单/字幕事实回答，不编造不存在的影片或剧情。\n"
    "2. 防剧透模式：若用户提供了当前播放时间，绝不透露该时间点之后的剧情。\n"
    "3. 回答保持 2–5 句，优先给出片名、年份与一句推荐理由。"
)


def build_seed_examples() -> List[Dict[str, object]]:
    """构造覆盖文件名清洗、防剧透伴看、片库检索与斜杠指令的领域微调样本。"""
    pairs = [
        (
            "帮我从文件名提取干净的中文/英文片名与年份（JSON）：Dune.Part.Two.2024.2160p.WEB-DL.H265.DDP5.1-GROUP.mkv",
            '{"cleanTitle":"Dune: Part Two","mediaType":"movie","year":"2024","confidence":0.98}',
        ),
        (
            "帮我从文件名提取干净的中文/英文片名与年份（JSON）：Severance.S02E03.1080p.ATVP.WEB-DL.mkv",
            '{"cleanTitle":"Severance","mediaType":"tv","year":"","confidence":0.97}',
        ),
        (
            "帮我从文件名提取干净的中文/英文片名与年份（JSON）：葬送的芙莉莲.第12集.1080P.简繁内封.mp4",
            '{"cleanTitle":"葬送的芙莉莲","mediaType":"tv","year":"","confidence":0.96}',
        ),
        (
            "[当前进度 00:42:10] 《星际穿越》里男主为什么决定离开女儿去执行任务？注意别剧透后面。",
            "截至 00:42:10，地球沙尘暴和枯萎病不断恶化，农作物即将绝收，库珀在秘密基地得知“拉撒路计划”是人类寻找新家园的最后希望。他答应驾驶“永恒号”穿越虫洞，正是为了给墨菲和下一代争取活下去的未来。",
        ),
        (
            "我想看一部节奏紧凑、评分高的科幻悬疑片，片库里有《沙丘2 (2024, 8.6)》《人生切割术 (2022, 8.9)》《葬送的芙莉莲 (2023, 9.2)》。",
            "推荐优先看《人生切割术》（2022，8.9 分）：它以“记忆手术切割工作与生活”为核心设定，悬疑层层递进、节奏非常克制紧凑；如果你想看大银幕史诗感，也可以选《沙丘2》（2024，8.6 分）。",
        ),
        (
            "执行 /audit 后发现 12 部影片缺少海报、3 部剧集存在重复季目录，怎么向用户简明汇报？",
            "本次片库体检发现 2 项待整理问题：12 部影片缺少海报封面，3 部剧集存在重复季目录。建议先在「文件源」中触发一次离线目录/元数据补全，再对重复剧集执行合并归类。",
        ),
        (
            "用户问：帮我把片库里的诺兰电影整理成一个片单（库内有《星际穿越》《奥本海默》《盗梦空间》）。",
            "已为你筛选出片库中的 3 部克里斯托弗·诺兰代表作：\n- 《盗梦空间》：多层梦境潜入的高概念科幻悬疑\n- 《星际穿越》：硬核宇宙物理与亲情交织的太空史诗\n- 《奥本海默》：冷峻克制的科学家传记与历史群像",
        ),
    ]
    dataset = []
    for user_text, assistant_text in pairs:
        dataset.append(
            {
                "messages": [
                    {"role": "system", "content": SYSTEM_PROMPT},
                    {"role": "user", "content": user_text},
                    {"role": "assistant", "content": assistant_text},
                ]
            }
        )
    return dataset


def print_training_guide(dataset_path: Path, base_model: str, llama_cpp_dir: str) -> None:
    print("\n================ Open Filmly 本地小模型 LoRA 微调指引 ================")
    print(f"1. 已生成领域 SFT 语料：{dataset_path}")
    print("   （可继续追加你自己的真实片库问答样本，建议扩充到 200~1000 条）\n")
    print("2. Apple Silicon (macOS) 使用 mlx-lm 极速微调示例：")
    print(f"   pip install mlx-lm")
    print(f"   mlx_lm.lora --model {base_model} --train --data {dataset_path.parent} --iters 300 --adapter-path ./filmly-lora\n")
    print("3. 转换为 llama.cpp 可直接加载的 GGUF LoRA 适配器：")
    print(
        f"   python3 {llama_cpp_dir}/convert_lora_to_gguf.py ./filmly-lora "
        f"--base {base_model} --outfile ./filmly-agent-lora.gguf\n"
    )
    print("4. 在 Open Filmly 设置 -> AI 服务 -> llama.cpp 本地 中填入：")
    print("   - GGUF 模型路径：如 ~/Models/Qwen3.5-0.8B-Q4_K_M.gguf")
    print("   - LoRA 适配器路径：./filmly-agent-lora.gguf")
    print("   点击「启动本地引擎」即可零费用使用特异化调教后的专属 Filmly Agent！")
    print("======================================================================\n")


def main() -> None:
    parser = argparse.ArgumentParser(description="生成 Open Filmly 专属小模型 LoRA 微调语料并输出训练/导出命令")
    parser.add_argument("--output", type=Path, default=Path("filmly_sft_train.jsonl"), help="输出 JSONL 语料路径")
    parser.add_argument("--base-model", default="Qwen/Qwen2.5-1.5B-Instruct", help="基座小模型名称")
    parser.add_argument("--llama-cpp-dir", default="~/code/llama.cpp", help="本地 llama.cpp 仓库路径")
    parser.add_argument("--generate-only", action="store_true", help="仅生成语料并打印微调命令")
    args = parser.parse_args()

    examples = build_seed_examples()
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("w", encoding="utf-8") as f:
        for item in examples:
            f.write(json.dumps(item, ensure_ascii=False) + "\n")

    print_training_guide(args.output, args.base_model, args.llama_cpp_dir)


if __name__ == "__main__":
    main()
