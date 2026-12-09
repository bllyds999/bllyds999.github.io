---
title: 合理裁剪 LXGW 字体
date: 2026-12-05 22:47:25
updated: 2026-12-09 12:15:26
categories: 梁栋烨的编程小站
cover: /assets/images/cover/code.webp
tags:
  - 网站运营
  - 字体优化
  - 前端技术
  - Python 脚本
  - Web 性能
description: "本文描述了作者在网站字体优化过程中遇到的技术挑战，以及为解决这些问题所采用的创新性字体裁剪方案。最初，作者发现网站更换新字体后，访问速度受到了影响，核心问题在于浏览器采用流式渲染而非完全下载后再渲染，这导致了网站显示效果的潜在崩坏风险。传统的字体裁剪方法受限于汉字缺乏一个固定的“常用 Unicode 集”，使得基于固定子集的裁剪难以实现。为了克服这一限制，作者提出了一个独特的解决方案：利用一个“小而美”的参考字体来定义所有必需的字符集，然后将这个字符集应用到其他需要优化的字体上。这种方法被认为具有更高的易用性、实用性和泛用性。作者利用 Python 语言和 fonttools 库编写了一段代码，实现了这一过程。该代码首先通过 read_codepoints 函数读取参考字体中的所有 Unicode 码位，构建出目标字符集。随后，subset 函数使用这些码位，对源字体文件进行子集化处理，最终生成了更小、更高效的字体文件。这段实现展示了如何通过精确控制字体包含的字符范围，显著减小字体文件的大小，从而优化网站的加载性能和渲染体验。这种基于参考字体的码位提取和子集化技术，为解决复杂多语言字体资源管理提供了实用且可扩展的实践范例。"
---

起因是网站最近换了新的字体，但访问速度也跟着字体大小变慢了。其实访问速度我是一点都不烧心的，我烧心的点是浏览器是流式渲染的，而不是完全下载后再渲染，这意味着我的网站效果会崩。我一开始想着问问 AI，有没有什么跟内置了 Base64 图片一样能让访客浏览器等下载好了再渲染，但 AI 说它就是故意设计成流式的，并没有这个开关。看来最后的办法只剩下裁剪字体了，但我却不知道网站用了什么字，裁剪字体好像也不太行。

AI 告诉我汉字并没有一个所谓的“常用 Unicode 集”，这意味着我不可能按照固定的子集方式拆字体。我突然想到自己以前用的另外一个字体，貌似完整覆盖了本站所有的字体，但却小巧而美观。既然字体都是一个格式的，那能不能扫描上一个小而美字体所覆盖的字体，再以这个为标准来裁剪下一个字体呢？这个是可以的，并且我认为易用性、实用性和泛用性都更好。AI 编写了以下代码，这里就以 ZCOOL 字体为“小而美字体”：

```python
#!/usr/bin/env python3

from pathlib import Path

from fontTools.subset import Options, Subsetter
from fontTools.ttLib import TTFont

ROOT = Path(__file__).resolve().parent
REFERENCE = ROOT / "ZCOOLKuaiLe-Regular.ttf"
SOURCES = [
  ROOT / "LXGWWenKai-Light.woff2",
  ROOT / "LXGWWenKaiMono-Light.woff2",
]
OUTPUT_DIR = ROOT / "source" / "assets" / "fonts"


def read_codepoints(path: Path) -> set[int]:
  """读取字体 Unicode cmap 中所有码位。"""
  with TTFont(path, lazy=True) as font:
    return {
      cp
      for table in font["cmap"].tables
      if table.isUnicode()
      for cp in table.cmap
    }


def subset(src: Path, dst: Path, unicodes: set[int]) -> None:
  font = TTFont(src)
  options = Options()
  options.flavor = "woff2"
  subsetter = Subsetter(options=options)
  subsetter.populate(unicodes=unicodes)
  subsetter.subset(font)
  font.save(dst)
  font.close()


def main() -> None:
  unicodes = read_codepoints(REFERENCE)
  print(f"参考字体 {REFERENCE.name}: {len(unicodes)} 个码位")

  OUTPUT_DIR.mkdir(parents=True, exist_ok=True)
  for src in SOURCES:
    dst = OUTPUT_DIR / src.name
    subset(src, dst, unicodes)
    print(
      f"{src.name}: {src.stat().st_size / 1024:.1f} KB"
      f" -> {dst.stat().st_size / 1024:.1f} KB  ({dst})"
    )


if __name__ == "__main__":
  main()
```

用到的依赖只有 `fonttools` 和 `brotli`，其中代码段的 `ROOT` 开始那部分是路径。您要是不懂这个的话可以让 AI 讲给你，告诉你该怎么改这段代码适配自己的情况。ZCOOL 字体是开源的，但不覆盖部分繁体字，下载的文件来自 GitHub 上 `googlefonts/zcool-kuaile` 仓库的 `/fonts/ttf/ZCOOLKuaiLe-Regular.ttf` 路径。这篇内容涉及到的专业知识比较浅，因为我也才刚接触这些。代码都是 AI 写的，希望这经历能帮到你。