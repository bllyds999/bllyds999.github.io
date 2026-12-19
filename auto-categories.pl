#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use feature 'unicode_strings';

use Encode qw(decode encode);
use JSON::PP;
use HTTP::Tiny;
use File::Spec;
use File::Basename qw(dirname);

binmode STDOUT, ':encoding(UTF-8)';
binmode STDERR, ':encoding(UTF-8)';

@ARGV = map { decode('UTF-8', $_, Encode::FB_CROAK) } @ARGV;

my $API_URL = 'http://localhost:11434/api/chat';
my $MODEL   = 'gemma4:e4b-mlx';

my $CATEGORY_PREFIX = '梁栋烨的';
my $CATEGORY_SUFFIX = '小站';

my @CATEGORY_ORDER = ('杂谈', '纪实', '梦境', '游戏', '编程', '教程');
my %DEFAULT_COVERS = (
  '杂谈' => '/assets/images/cover/other.webp',
  '纪实' => '/assets/images/cover/history.webp',
  '梦境' => '/assets/images/cover/dream.webp',
  '游戏' => '/assets/images/cover/game.webp',
  '编程' => '/assets/images/cover/code.webp',
  '教程' => '/assets/images/cover/hexo.webp',
);

my $PROMPT_TEMPLATE = <<'PROMPT';
请阅读以下文章内容，判断这篇文章应该归入哪一个分类。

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
PROMPT


sub trim {
  my ($value) = @_;
  return '' unless defined $value;
  $value =~ s/\A\s+//u;
  $value =~ s/\s+\z//u;
  return $value;
}


sub absolutePath {
  my ($path) = @_;
  my $absolute = File::Spec->rel2abs($path);
  my $isAbsolute = $absolute =~ m{\A/} ? 1 : 0;
  my @parts = split m{/}, $absolute, -1;
  my @normalized;

  for my $part (@parts) {
    next if $part eq '' || $part eq '.';
    if ($part eq '..') {
      if (@normalized && $normalized[-1] ne '..') {
        pop @normalized;
      } elsif (!$isAbsolute) {
        push @normalized, '..';
      }
      next;
    }
    push @normalized, $part;
  }

  my $result = ($isAbsolute ? '/' : '') . join('/', @normalized);
  return $result eq '' ? ($isAbsolute ? '/' : '.') : $result;
}


sub readFile {
  my ($path) = @_;
  open my $fh, '<:raw', $path or die "Could not open $path: $!\n";
  local $/;
  my $bytes = <$fh>;
  $bytes = '' unless defined $bytes;
  close $fh or die "Could not close $path: $!\n";
  my $content = decode('UTF-8', $bytes, Encode::FB_CROAK);
  $content =~ s/\r\n?/\n/g;
  return $content;
}


sub writeFile {
  my ($path, $content) = @_;
  my $bytes = encode('UTF-8', $content, Encode::FB_CROAK);
  open my $fh, '>:raw', $path or die "Could not open $path: $!\n";
  print {$fh} $bytes or die "Could not write $path: $!\n";
  close $fh or die "Could not close $path: $!\n";
}


sub splitArticle {
  my ($content) = @_;
  my $first = index($content, '---');
  my $second = $first >= 0 ? index($content, '---', $first + 3) : -1;
  if ($first < 0 || $second < 0) {
    print "Error: invalid frontmatter format, cannot find two --- delimiters\n";
    exit 1;
  }
  return (
    substr($content, $first + 3, $second - $first - 3),
    substr($content, $second + 3),
  );
}


sub findFirstImage {
  my ($articleBody) = @_;
  if ($articleBody =~ /!\[[^\]]*\]\(([^)\s]+)/u) {
    return $1;
  }
  return undef;
}


sub buildPrompt {
  my ($articleBody) = @_;
  my $hasImage = findFirstImage($articleBody) ? '是' : '否';
  my $hasCode = index($articleBody, '```') >= 0 ? '是' : '否';
  my $prompt = $PROMPT_TEMPLATE;
  $prompt =~ s/\{hasImage\}/$hasImage/g;
  $prompt =~ s/\{hasCode\}/$hasCode/g;
  return $prompt . $articleBody;
}


sub handleApiResponse {
  my ($response) = @_;
  my $status = $response->{status};

  if ($status == 599) {
    my $reason = defined $response->{content} && $response->{content} ne ''
      ? trim($response->{content})
      : $response->{reason};
    print "API request failed: $reason\n";
    exit 1;
  }
  if ($status < 200 || $status >= 300) {
    my $reason = defined $response->{reason} ? $response->{reason} : '';
    print "API HTTP error: $status $reason\n";
    exit 1;
  }

  my $result = JSON::PP->new->utf8->decode($response->{content});
  if (ref($result) ne 'HASH'
      || ref($result->{message}) ne 'HASH'
      || !exists $result->{message}{content}
      || !defined $result->{message}{content}) {
    die "Invalid API response: missing message.content\n";
  }
  return trim($result->{message}{content});
}


sub callApi {
  my ($prompt) = @_;
  my $payload = {
    model    => $MODEL,
    messages => [{ role => 'user', content => $prompt }],
    stream   => JSON::PP::false(),
    options  => { temperature => 0.3 },
  };
  my $body = JSON::PP->new->utf8->canonical->encode($payload);
  my $http = HTTP::Tiny->new(timeout => 3600);
  my $response = $http->post($API_URL, {
    headers => { 'Content-Type' => 'application/json' },
    content => $body,
  });
  return handleApiResponse($response);
}


sub parseCategory {
  my ($response) = @_;
  my $cleaned = $response;
  $cleaned =~ s/[^\x{4e00}-\x{9fa5}]//g;

  for my $name (@CATEGORY_ORDER) {
    if ($cleaned eq $name) {
      return $name;
    }
  }
  for my $name (@CATEGORY_ORDER) {
    if (index($cleaned, $name) >= 0) {
      return $name;
    }
  }
  return undef;
}


sub decideCover {
  my ($articleBody, $category) = @_;
  my $image = findFirstImage($articleBody);
  if (defined $image) {
    return $image;
  }
  return $DEFAULT_COVERS{$category};
}


sub setField {
  my ($lines, $key, $value, $afterKey) = @_;
  my $prefix = $key . ':';

  for (my $i = 0; $i < @$lines; $i++) {
    my $stripped = trim($lines->[$i]);
    if (index($stripped, $prefix) == 0) {
      $lines->[$i] = $key . ': ' . $value;
      return $lines;
    }
  }

  my $insertAt;
  my $afterPrefix = $afterKey . ':';
  for (my $i = 0; $i < @$lines; $i++) {
    my $stripped = trim($lines->[$i]);
    if (index($stripped, $afterPrefix) == 0) {
      $insertAt = $i + 1;
      last;
    }
  }
  if (!defined $insertAt) {
    $insertAt = @$lines && $lines->[-1] eq '' ? @$lines - 1 : scalar(@$lines);
  }
  splice @$lines, $insertAt, 0, $key . ': ' . $value;
  return $lines;
}


sub updateFrontmatter {
  my ($frontmatterBody, $category, $cover) = @_;
  my @lines = split /\n/, $frontmatterBody, -1;
  setField(\@lines, 'categories', $CATEGORY_PREFIX . $category . $CATEGORY_SUFFIX, 'date');
  setField(\@lines, 'cover', $cover, 'categories');
  return join("\n", @lines);
}


sub main {
  if (@ARGV < 1) {
    print "Usage: perl auto-categories.pl <markdown_file_path>\n";
    exit 1;
  }

  my $filePath = absolutePath($ARGV[0]);
  if (!-e $filePath) {
    print "File not found: $filePath\n";
    exit 1;
  }

  my $content = readFile($filePath);
  my ($frontmatterBody, $articleBody) = splitArticle($content);

  if (!length(trim($articleBody))) {
    print "Error: article body is empty\n";
    exit 1;
  }

  print "Generating category for: $filePath\n";
  my $response = callApi(buildPrompt($articleBody));
  print "API response: $response\n";

  my $category = parseCategory($response);
  if (!defined $category) {
    print "Error: invalid category from API, expected one of: " . join('、', @CATEGORY_ORDER) . "\n";
    exit 1;
  }

  my $cover = decideCover($articleBody, $category);
  print "Category: " . $CATEGORY_PREFIX . $category . $CATEGORY_SUFFIX . "\n";
  print "Cover: $cover\n";

  my $newContent = '---' . updateFrontmatter($frontmatterBody, $category, $cover) . '---' . $articleBody;
  writeFile($filePath, $newContent);
  print "Category and cover inserted into: $filePath\n";
}


main();
