#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use feature 'unicode_strings';

use Encode qw(decode encode);
use JSON::PP;
use HTTP::Tiny;
use File::Spec;

binmode STDOUT, ':encoding(UTF-8)';
binmode STDERR, ':encoding(UTF-8)';

@ARGV = map { decode('UTF-8', $_, Encode::FB_CROAK) } @ARGV;

my $API_URL = 'http://localhost:11434/api/chat';
my $MODEL   = 'gemma4:e4b-mlx';

my $PROMPT_TEMPLATE = <<'PROMPT';
请阅读以下文章内容，为这篇文章生成一段超过 200 字的中文摘要。

要求：
1. 摘要必须以“本文介绍了”或“本文描述了”开头
2. 中文、英文、数字之间要用空格隔开，例如：我使用 Hexo 搭建了 1 个博客网站。
3. 摘要长度约 200 字，简洁准确地概括文章核心内容。
4. 只输出摘要文本，不要输出其他任何内容。
5. 不要有 Markdown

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


sub splitFrontmatter {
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


sub extractArticleBody {
  my ($content) = @_;
  my ($frontmatterBody, $articleBody) = splitFrontmatter($content);
  return trim($articleBody);
}


sub buildPrompt {
  my ($articleBody) = @_;
  return $PROMPT_TEMPLATE . $articleBody;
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


sub insertDescriptionToFrontmatter {
  my ($content, $description) = @_;
  my ($frontmatterBody, $articleBody) = splitFrontmatter($content);

  if (index($frontmatterBody, 'description:') >= 0) {
    print "File already has description, skipping\n";
    return undef;
  }

  return '---' . $frontmatterBody . 'description: "' . $description . "\"\n---" . $articleBody;
}


sub main {
  if (@ARGV < 1) {
    print "Usage: perl auto-description.pl <markdown_file_path>\n";
    exit 1;
  }

  my $filePath = absolutePath($ARGV[0]);
  if (!-e $filePath) {
    print "File not found: $filePath\n";
    exit 1;
  }

  my $content = readFile($filePath);
  my $articleBody = extractArticleBody($content);

  if (!length($articleBody)) {
    print "Error: article body is empty\n";
    exit 1;
  }

  print "Generating description for: $filePath\n";
  my $response = callApi(buildPrompt($articleBody));
  print "API response: $response\n";

  my $newContent = insertDescriptionToFrontmatter($content, $response);
  exit 0 if !defined $newContent;

  writeFile($filePath, $newContent);
  print "Description inserted into: $filePath\n";
}


main();
