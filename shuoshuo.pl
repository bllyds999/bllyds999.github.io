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
use File::Temp qw(tempfile);
use Time::HiRes ();
use POSIX qw(strftime);
use Cwd qw(getcwd);

binmode STDOUT, ':encoding(UTF-8)';
binmode STDERR, ':encoding(UTF-8)';

my $API_URL = 'http://localhost:11434/api/chat';
my $MODEL   = 'gemma4:e4b-mlx';

my $PROMPT_TEMPLATE = <<'PROMPT';
请阅读以下动态内容，为这条动态生成 3 个社交媒体风格的标签。
要求：
1. 标签要像社交媒体的 hashtag，简洁、有话题感，适合日常分享
2. 只输出标签，用中文逗号分隔，不要输出其他任何内容
3. 格式示例：日常,美食,生活感悟
{existing_tags_section}
动态内容：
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
  my $is_absolute = $absolute =~ m{\A/} ? 1 : 0;
  my @parts = split m{/}, $absolute, -1;
  my @normalized;

  for my $part (@parts) {
    next if $part eq '' || $part eq '.';
    if ($part eq '..') {
      if (@normalized && $normalized[-1] ne '..') {
        pop @normalized;
      } elsif (!$is_absolute) {
        push @normalized, '..';
      }
      next;
    }
    push @normalized, $part;
  }

  my $result = ($is_absolute ? '/' : '') . join('/', @normalized);
  return $result eq '' ? ($is_absolute ? '/' : '.') : $result;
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


sub appendFile {
  my ($path, $content) = @_;
  my $bytes = encode('UTF-8', $content, Encode::FB_CROAK);
  open my $fh, '>>:raw', $path or die "Could not open $path: $!\n";
  print {$fh} $bytes or die "Could not write $path: $!\n";
  close $fh or die "Could not close $path: $!\n";
}


sub buildPrompt {
  my ($essay_content, $existing_tags) = @_;
  my $section = '';
  if (keys %$existing_tags) {
    my $tags_str = join('、', sort keys %$existing_tags);
    $section = "4. 以下是本站已有的标签列表，请优先从中选择合适的标签复用，只有当已有标签无法概括时才生成新标签：\n" . $tags_str;
  }

  my $prompt = $PROMPT_TEMPLATE;
  my $placeholder = '{existing_tags_section}';
  my $position = index($prompt, $placeholder);
  substr($prompt, $position, length($placeholder), $section) if $position >= 0;
  return $prompt . $essay_content;
}


sub handleApiResponse {
  my ($response) = @_;
  my $status = $response->{status};

  if ($status == 599) {
    my $reason = defined $response->{content} && $response->{content} ne ''
      ? trim($response->{content})
      : $response->{reason};
    print "API request failed: $reason\n";
    return undef;
  }
  if ($status < 200 || $status >= 300) {
    my $reason = defined $response->{reason} ? $response->{reason} : '';
    print "API HTTP error: $status $reason\n";
    return undef;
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
  my ($essay_content, $existing_tags) = @_;
  my $payload = {
    model       => $MODEL,
    messages    => [{ role => 'user', content => buildPrompt($essay_content, $existing_tags) }],
    stream      => JSON::PP::false(),
    temperature => 0.3,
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
  return () if !defined $response || $response eq '';

  for my $sep ('，', ',') {
    if (index($response, $sep) >= 0) {
      my @tags = split /\Q$sep\E/u, $response, -1;
      for my $tag (@tags) {
        $tag = trim($tag);
        $tag =~ s/\A"+//;
        $tag =~ s/"+\z//;
        $tag =~ s/\A'+//;
        $tag =~ s/'+\z//;
        $tag =~ s/\A#+//;
        $tag =~ s/#+\z//;
      }
      @tags = grep { length($_) > 0 } @tags;
      return @tags[0 .. ($#tags < 2 ? $#tags : 2)];
    }
  }

  my $tag = trim($response);
  $tag =~ s/\A"+//;
  $tag =~ s/"+\z//;
  $tag =~ s/\A'+//;
  $tag =~ s/'+\z//;
  $tag =~ s/\A#+//;
  $tag =~ s/#+\z//;
  return ($tag);
}


sub loadExistingTags {
  my ($tags_file) = @_;
  if (!-e $tags_file) {
    return {};
  }

  my $content = trim(readFile($tags_file));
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
  my ($tags_file, $new_tags, $existing_tags) = @_;
  my @diff = grep { !exists $existing_tags->{$_} } @$new_tags;
  my %all_tags = (%$existing_tags, map { $_ => 1 } @$new_tags);
  my @sorted_tags = sort keys %all_tags;
  writeFile($tags_file, join("\n", @sorted_tags) . "\n");

  if (@diff) {
    print "New tags added to essay-tags.md: " . join(', ', @diff) . "\n";
  } else {
    print "No new tags to add to essay-tags.md\n";
  }
}


sub gitPublish {
  my ($repo_dir) = @_;
  my $commit_msg = strftime('%Y-%m-%d %H:%M:%S', localtime);
  my @commands = (
    ['git', 'add', '.'],
    ['git', 'commit', '-m', $commit_msg],
    ['git', 'push'],
  );

  my $previous_dir = getcwd();
  chdir $repo_dir or die "Could not change directory to $repo_dir: $!\n";

  my $success = 1;
  for my $cmd (@commands) {
    my $result = system { $cmd->[0] } @$cmd;
    if ($result != 0) {
      print "Git command failed: " . join(' ', @$cmd) . "\n";
      $success = 0;
      last;
    }
  }

  chdir $previous_dir or die "Could not change directory to $previous_dir: $!\n";
  return $success;
}


sub editInVim {
  my ($initial_text) = @_;
  $initial_text = '' unless defined $initial_text;

  my $editor;
  if (defined $ENV{VISUAL} && $ENV{VISUAL} ne '') {
    $editor = $ENV{VISUAL};
  } elsif (defined $ENV{EDITOR} && $ENV{EDITOR} ne '') {
    $editor = $ENV{EDITOR};
  } else {
    $editor = 'vim';
  }

  my ($fh, $tmp_path) = tempfile(
    SUFFIX => '.txt',
    DIR    => '/tmp',
    UNLINK => 0,
  );
  binmode $fh, ':raw';
  print {$fh} encode('UTF-8', $initial_text, Encode::FB_CROAK)
    or die "Could not write $tmp_path: $!\n";
  close $fh or die "Could not close $tmp_path: $!\n";

  my $result;
  my $error;
  eval {
    my @stat_before = Time::HiRes::stat($tmp_path);
    die "Could not stat $tmp_path: $!\n" unless @stat_before;

    my $status = system($editor, $tmp_path);
    if ($status != 0) {
      die "Editor command failed: $editor\n";
    }

    my @stat_after = Time::HiRes::stat($tmp_path);
    die "Could not stat $tmp_path: $!\n" unless @stat_after;
    if ($stat_before[9] != $stat_after[9] || $stat_before[7] != $stat_after[7]) {
      $result = readFile($tmp_path);
    }
    1;
  } or $error = $@;

  unlink $tmp_path;
  if ($error) {
    print STDERR $error;
    exit 1;
  }
  return $result;
}


sub splitLines {
  my ($text) = @_;
  return () if $text eq '';
  my @lines = split /\r\n|[\n\r\x0b\x0c\x1c\x1d\x1e\x85\x{2028}\x{2029}]/u, $text, -1;
  pop @lines if @lines && $lines[-1] eq '';
  return @lines;
}


sub buildShuoshuoYamlEntry {
  my ($timestamp, $raw_text, $tags) = @_;
  my $date_str = strftime('%Y-%m-%d %H:%M:%S', localtime($timestamp));
  my $text_stripped = $raw_text;
  $text_stripped =~ s/\n+\z//;
  my @lines = splitLines($text_stripped);

  my $content_block;
  if (@lines <= 1) {
    $content_block = '  content: ' . $text_stripped;
  } else {
    $content_block = "  content: |-\n" . join("\n", map { '    ' . $_ } @lines);
  }

  my $tag_lines = "  tags:\n";
  for my $tag (@$tags) {
    $tag_lines .= "  - $tag\n";
  }

  return "\n- date: $date_str\n$content_block\n$tag_lines";
}


sub main {
  my $script_dir = dirname(absolutePath(__FILE__));

  my $tags_file = File::Spec->catfile($script_dir, 'essay-tags.md');
  my $shuoshuo_yml = File::Spec->catfile($script_dir, 'source', '_data', 'shuoshuo.yml');

  print "Launch Vim for writing shuoshuo.yml\n";
  my $user_text = editInVim('');
  if (!defined $user_text) {
    print "User cancelled / no content modified, exit.\n";
    exit 0;
  }
  $user_text =~ s/\n+\z//;
  if (!length(trim($user_text))) {
    print "Empty content, exit.\n";
    exit 0;
  }

  my $existing_tags = loadExistingTags($tags_file);
  print "Existing tags count: " . scalar(keys %$existing_tags) . "\n";
  print "Calling LLM to generate 3 tags\n";

  my $api_resp = callApi($user_text, $existing_tags);
  if (!defined $api_resp) {
    print "API call failed, abort adding this shuoshuo entry.\n";
    exit 1;
  }

  print "API response: $api_resp\n";
  my @tags = parseTags($api_resp);

  while (@tags < 3) {
    push @tags, '日常';
  }
  @tags = @tags[0 .. 2];
  print "Generated tags: " . join(', ', @tags) . "\n";

  my $now = time();
  my $new_entry = buildShuoshuoYamlEntry($now, $user_text, \@tags);

  appendFile($shuoshuo_yml, $new_entry);
  print "Success appended entry into $shuoshuo_yml\n";

  my $refreshed_existing = loadExistingTags($tags_file);
  saveTagsDiff($tags_file, \@tags, $refreshed_existing);

  print "Committing and pushing changes\n";
  gitPublish($script_dir);
}


main();
