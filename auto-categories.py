import sys
import os
import re
import json
import urllib.request
import urllib.error

API_URL = "http://localhost:11434/api/chat"
MODEL = "gemma4:e4b-mlx"

CATEGORY_PREFIX = "梁栋烨的"
CATEGORY_SUFFIX = "小站"

DEFAULT_COVERS = {
  "杂谈": "/assets/images/cover/other.webp",
  "纪实": "/assets/images/cover/history.webp",
  "梦境": "/assets/images/cover/dream.webp",
  "游戏": "/assets/images/cover/game.webp",
  "编程": "/assets/images/cover/code.webp",
  "教程": "/assets/images/cover/hexo.webp",
}

PROMPT_TEMPLATE = """请阅读以下文章内容，判断这篇文章应该归入哪一个分类。

候选分类及判定顺序如下，越靠后越具体，命中后面的分类就覆盖前面的：
1. 杂谈：默认分类。讨论某个话题、发表观点看法、吐槽、见闻，或者不指向具体某件事的内容。
2. 纪实：整篇文章在记录自己亲身经历的一件事，重点是我做了什么、遇到了什么，比如一次出门、一场病、一次购物、一天里发生的事。如果只是在讨论、评价某个话题，就算通篇只写一个话题，也不算纪实。
3. 梦境：文章内容写的是梦。
4. 游戏：文章在聊游戏，并且正文里有图片，属于游玩记录。只是讨论游戏、没有图片的评论或资讯不算。
5. 编程：文章的主体是在写代码、改配置、折腾脚本或主题，代码块是文章的主要内容。如果文章主体是记录经历或讨论话题，只是顺带贴了几行命令、几段示例代码，不算编程。即使是在讲怎么改装主题，只要不是在教别人部署，都算编程。
6. 教程：只有教别人搭建 Hexo 博客、配置 Hexo 主题、部署 Hexo 这类 Hexo 教学文章才算。教其他东西的教学文章算编程。

补充信息：
- 正文是否包含图片：{hasImage}
- 正文是否包含代码块：{hasCode}

硬性规则：
- 正文不包含图片时，绝对不能选「游戏」，哪怕整篇文章都在聊游戏。

要求：
1. 只输出一个分类名，必须是上面六个里的一个：杂谈、纪实、梦境、游戏、编程、教程
2. 不要输出其他任何内容，不要有标点符号和 Markdown

文章内容：
"""


def readFile(path):
  with open(path, "r", encoding="utf-8") as f:
    return f.read()


def writeFile(path, content):
  with open(path, "w", encoding="utf-8") as f:
    f.write(content)


def splitArticle(content):
  parts = content.split("---", 2)
  if len(parts) < 3:
    print("Error: invalid frontmatter format, cannot find two --- delimiters")
    sys.exit(1)
  return parts[1], parts[2]


def findFirstImage(articleBody):
  match = re.search(r"!\[[^\]]*\]\(([^)\s]+)", articleBody)
  if match:
    return match.group(1)
  return None


def buildPrompt(articleBody):
  hasImage = "是" if findFirstImage(articleBody) else "否"
  hasCode = "是" if "```" in articleBody else "否"
  return PROMPT_TEMPLATE.format(hasImage=hasImage, hasCode=hasCode) + articleBody


def callApi(prompt):
  headers = {
    "Content-Type": "application/json",
  }
  payload = {
    "model": MODEL,
    "messages": [{"role": "user", "content": prompt}],
    "stream": False,
    "options": {"temperature": 0.3},
  }
  body = json.dumps(payload).encode("utf-8")
  req = urllib.request.Request(API_URL, data=body, headers=headers, method="POST")
  try:
    with urllib.request.urlopen(req) as resp:
      result = json.loads(resp.read().decode("utf-8"))
      return result["message"]["content"].strip()
  except urllib.error.HTTPError as e:
    print("API HTTP error: {} {}".format(e.code, e.reason))
    sys.exit(1)
  except urllib.error.URLError as e:
    print("API request failed: {}".format(e.reason))
    sys.exit(1)


def parseCategory(response):
  cleaned = re.sub(r"[^\u4e00-\u9fa5]", "", response)
  for name in DEFAULT_COVERS:
    if cleaned == name:
      return name
  for name in DEFAULT_COVERS:
    if name in cleaned:
      return name
  return None


def decideCover(articleBody, category):
  image = findFirstImage(articleBody)
  if image:
    return image
  return DEFAULT_COVERS[category]


def setField(lines, key, value, afterKey):
  prefix = key + ":"
  for i, line in enumerate(lines):
    if line.strip().startswith(prefix):
      lines[i] = key + ": " + value
      return lines

  insertAt = None
  afterPrefix = afterKey + ":"
  for i, line in enumerate(lines):
    if line.strip().startswith(afterPrefix):
      insertAt = i + 1
      break
  if insertAt is None:
    insertAt = len(lines) - 1 if lines and lines[-1] == "" else len(lines)
  lines.insert(insertAt, key + ": " + value)
  return lines


def updateFrontmatter(frontmatterBody, category, cover):
  lines = frontmatterBody.split("\n")
  lines = setField(lines, "categories", CATEGORY_PREFIX + category + CATEGORY_SUFFIX, "date")
  lines = setField(lines, "cover", cover, "categories")
  return "\n".join(lines)


def main():
  if len(sys.argv) < 2:
    print("Usage: python auto-categories.py <markdown_file_path>")
    sys.exit(1)

  filePath = os.path.abspath(sys.argv[1])
  if not os.path.exists(filePath):
    print("File not found: " + filePath)
    sys.exit(1)

  content = readFile(filePath)
  frontmatterBody, articleBody = splitArticle(content)

  if not articleBody.strip():
    print("Error: article body is empty")
    sys.exit(1)

  print("Generating category for: " + filePath)
  response = callApi(buildPrompt(articleBody))
  print("API response: " + response)

  category = parseCategory(response)
  if category is None:
    print("Error: invalid category from API, expected one of: " + "、".join(DEFAULT_COVERS))
    sys.exit(1)

  cover = decideCover(articleBody, category)
  print("Category: " + CATEGORY_PREFIX + category + CATEGORY_SUFFIX)
  print("Cover: " + cover)

  newContent = "---" + updateFrontmatter(frontmatterBody, category, cover) + "---" + articleBody
  writeFile(filePath, newContent)
  print("Category and cover inserted into: " + filePath)


if __name__ == "__main__":
  main()
