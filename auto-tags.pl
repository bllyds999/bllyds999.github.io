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

my $PROMPT_TEMPLATE = <<'PROMPT';
请阅读以下文章内容，为这篇文章生成 5 个适合 SEO 的标签。

要求：
1. 标签要精准概括文章主题，有利于搜索引擎优化
2. 只输出标签，用中文逗号分隔，不要输出其他任何内容
3. 格式示例：个人网站,个人经历,宇宙探索

{existing_tags_section}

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


sub buildPrompt {
  my ($articleContent, $existingTags) = @_;
  my $section = '';
  if (keys %$existingTags) {
    my $tagsStr = join('、', sort keys %$existingTags);
    $section = "4. 以下是本站已有的标签列表，请优先从中选择合适的标签复用，只有当已有标签无法概括文章时才生成新标签：\n" . $tagsStr;
  }

  my $prompt = $PROMPT_TEMPLATE;
  my $placeholder = '{existing_tags_section}';
  my $position = index($prompt, $placeholder);
  substr($prompt, $position, length($placeholder), $section) if $position >= 0;
  return $prompt . $articleContent;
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
  my ($articleContent, $existingTags) = @_;
  my $payload = {
    model    => $MODEL,
    messages => [{ role => 'user', content => buildPrompt($articleContent, $existingTags) }],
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


sub parseTags {
  my ($response) = @_;
  for my $sep ('，', ',') {
    if (index($response, $sep) >= 0) {
      my @tags = split /\Q$sep\E/u, $response, -1;
      for my $tag (@tags) {
        $tag = trim($tag);
        $tag =~ s/\A"+//;
        $tag =~ s/"+\z//;
        $tag =~ s/\A'+//;
        $tag =~ s/'+\z//;
      }
      @tags = grep { length($_) > 0 } @tags;
      return @tags[0 .. ($#tags < 4 ? $#tags : 4)];
    }
  }

  my $tag = trim($response);
  $tag =~ s/\A"+//;
  $tag =~ s/"+\z//;
  $tag =~ s/\A'+//;
  $tag =~ s/'+\z//;
  return ($tag);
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


sub insertTagsToFrontmatter {
  my ($content, $tags) = @_;
  my ($frontmatterBody, $articleBody) = splitFrontmatter($content);

  if (index($frontmatterBody, 'tags:') >= 0) {
    print "File already has tags, skipping\n";
    return undef;
  }

  my $tagLines = 'tags:';
  for my $tag (@$tags) {
    $tagLines .= "\n  - " . $tag;
  }
  return '---' . $frontmatterBody . $tagLines . "\n---" . $articleBody;
}


sub loadExistingTags {
  my ($tagsFile) = @_;
  if (!-e $tagsFile) {
    return {};
  }

  my $content = trim(readFile($tagsFile));
  if ($content eq '') {
    return {};
  }

  my %tags;
  for my $line (split /\n/, $content, -1) {
    my $tag = trim($line);
    $tags{$tag} = 1 if length($tag) > 0;
  }
  return \%tags;
}


sub saveTagsDiff {
  my ($tagsFile, $newTags, $existingTags) = @_;
  my @diff = grep { !exists $existingTags->{$_} } @$newTags;
  my %allTags = (%$existingTags, map { $_ => 1 } @$newTags);
  my @sortedTags = sort keys %allTags;
  writeFile($tagsFile, join("\n", @sortedTags) . "\n");

  if (@diff) {
    print "New tags added to tags.md: " . join(', ', @diff) . "\n";
  } else {
    print "No new tags to add to tags.md\n";
  }
}


sub main {
  if (@ARGV < 1) {
    print "Usage: perl auto-tags.pl <markdown_file_path>\n";
    exit 1;
  }

  my $filePath = absolutePath($ARGV[0]);
  if (!-e $filePath) {
    print "File not found: $filePath\n";
    exit 1;
  }

  my $scriptPath = absolutePath(__FILE__);
  my $scriptDir = dirname($scriptPath);
  my $tagsFile = File::Spec->catfile($scriptDir, 'tags.md');

  my $existingTags = loadExistingTags($tagsFile);
  my $content = readFile($filePath);

  print "Generating tags for: $filePath\n";
  print "Existing tags count: " . scalar(keys %$existingTags) . "\n";
  my $response = callApi($content, $existingTags);
  print "API response: $response\n";

  my @tags = parseTags($response);
  print "Generated tags: " . join(', ', @tags) . "\n";

  my $newContent = insertTagsToFrontmatter($content, \@tags);
  exit 0 if !defined $newContent;

  writeFile($filePath, $newContent);
  print "Tags inserted into: $filePath\n";

  $existingTags = loadExistingTags($tagsFile);
  saveTagsDiff($tagsFile, \@tags, $existingTags);
}


main();
