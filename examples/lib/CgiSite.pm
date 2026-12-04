package CgiSite;

use strict;
use warnings;
use Cwd qw(abs_path);
use Fcntl qw(:flock O_RDWR O_CREAT);
use File::Basename qw(dirname);
use File::Spec;
use IO::Handle;
use POSIX qw(strftime);

my @NAV_ITEMS = (
    { id => 'home',      href => '/',                       label => 'Home' },
    { id => 'dynamic',   href => '/cgi-bin/dynamic.pl',     label => 'Dynamic HTML' },
    { id => 'echo',      href => '/cgi-bin/echo.pl',        label => 'Query Echo' },
    { id => 'form',      href => '/cgi-bin/form.pl',        label => 'Form' },
    { id => 'env',       href => '/cgi-bin/env.pl',         label => 'Environment' },
    { id => 'counter',   href => '/cgi-bin/counter.pl',     label => 'Counter' },
    { id => 'guestbook', href => '/cgi-bin/guestbook.pl',   label => 'Guestbook' },
    { id => 'blosxom',   href => '/cgi-bin/blosxom.pl',     label => 'Blosxom' },
    { id => 'hello',     href => '/cgi-bin/hello.pl',       label => 'hello.pl' },
);

sub escape_html {
    my ($text) = @_;
    return '' if !defined $text;
    $text =~ s/&/&amp;/g;
    $text =~ s/</&lt;/g;
    $text =~ s/>/&gt;/g;
    $text =~ s/"/&quot;/g;
    $text =~ s/'/&#39;/g;
    return $text;
}

sub url_decode {
    my ($str) = @_;
    return '' if !defined $str;
    $str =~ tr/+/ /;
    $str =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/eg;
    return $str;
}

sub clean_text {
    my ($str, $allow_newlines) = @_;
    return '' if !defined $str;
    $str =~ s/\r\n/\n/g;
    $str =~ s/\r/\n/g;
    if ($allow_newlines) {
        $str =~ s/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]//g;
    } else {
        $str =~ s/[\x00-\x1F\x7F]/ /g;
    }
    return $str;
}

sub trim {
    my ($str) = @_;
    return '' if !defined $str;
    $str =~ s/^\s+//;
    $str =~ s/\s+$//;
    return $str;
}

sub parse_urlencoded {
    my ($raw, $max_pairs) = @_;
    $max_pairs ||= 256;
    my @pairs;
    my %multi;
    my %first;
    return (\@pairs, \%multi, \%first) if !defined $raw || $raw eq '';

    for my $segment (split /&/, $raw) {
        next if $segment eq '';
        last if @pairs >= $max_pairs;
        my ($k, $v) = split /=/, $segment, 2;
        $k = url_decode($k);
        $v = defined($v) ? url_decode($v) : '';
        push @pairs, [ $k, $v ];
        push @{ $multi{$k} }, $v;
        $first{$k} = $v if !exists $first{$k};
    }
    return (\@pairs, \%multi, \%first);
}

sub is_form_urlencoded {
    my ($ct) = @_;
    return 0 if !defined $ct || $ct eq '';
    my ($media) = split /;/, $ct, 2;
    $media = trim($media);
    return lc($media) eq 'application/x-www-form-urlencoded' ? 1 : 0;
}

sub read_post_body {
    my ($max_bytes) = @_;
    $max_bytes ||= 65536;
    my $len_str = $ENV{CONTENT_LENGTH};
    if (!defined $len_str || $len_str !~ /\A\d+\z/) {
        return (0, '400 Bad Request', 'Missing or invalid Content-Length header.');
    }
    my $len = int($len_str);
    if ($len > $max_bytes) {
        return (0, '413 Content Too Large', "Request body exceeds the $max_bytes-byte limit for this endpoint.");
    }
    my $body = '';
    while (length($body) < $len) {
        my $chunk = '';
        my $n = read(STDIN, $chunk, $len - length($body));
        if (!defined $n || $n == 0) {
            return (0, '400 Bad Request', 'Request body was truncated before Content-Length bytes were received.');
        }
        $body .= $chunk;
    }
    return (1, '', $body);
}

sub utc_now {
    return strftime('%Y-%m-%d %H:%M:%S UTC', gmtime());
}

sub local_now {
    return strftime('%Y-%m-%d %H:%M:%S %Z', localtime());
}

sub _ensure_safe_dir {
    my ($dir) = @_;
    return 0 if !defined $dir || $dir eq '';
    return 0 if -l $dir;
    if (!-e $dir) {
        mkdir($dir, 0700) or return 0;
    }
    return 0 if -l $dir || !-d $dir || !-w $dir;
    return 1;
}

sub resolve_data_dir {
    my ($script_file) = @_;
    my $abs = abs_path($script_file);
    $abs = $script_file if !defined $abs || $abs eq '';
    my $cgi_dir = dirname($abs);
    my $parent  = dirname($cgi_dir);
    my $sibling = File::Spec->catdir($parent, 'data');

    if (_ensure_safe_dir($sibling)) {
        return $sibling;
    }

    my $fallback = File::Spec->catdir(File::Spec->tmpdir(), "cgi-zig-data-$<");
    if (_ensure_safe_dir($fallback)) {
        my @st = lstat($fallback);
        return $fallback if @st && $st[4] == $<;
    }
    return undef;
}

sub open_locked_file {
    my ($path) = @_;
    return undef if !defined $path || -l $path;
    my $fh;
    my $nofollow = eval { Fcntl::O_NOFOLLOW() } || 0;
    sysopen($fh, $path, O_RDWR | O_CREAT | $nofollow, 0600) or return undef;
    if (!flock($fh, LOCK_EX)) {
        close($fh);
        return undef;
    }
    return $fh;
}

sub send_response {
    my (%opts) = @_;
    my $status        = $opts{status};
    my $location      = $opts{location};
    my $cache_control = $opts{cache_control};
    my $content_type  = exists($opts{content_type}) ? $opts{content_type} : 'text/html; charset=utf-8';
    my $body          = defined($opts{body}) ? $opts{body} : '';

    print "Status: $status\r\n"               if defined $status && $status ne '';
    print "Location: $location\r\n"           if defined $location && $location ne '';
    print "Cache-Control: $cache_control\r\n" if defined $cache_control && $cache_control ne '';
    print "Content-Type: $content_type\r\n"   if defined $content_type && $content_type ne '';
    print "\r\n";
    print $body;
}

sub render_page {
    my (%opts) = @_;
    my $title    = escape_html($opts{title}    || 'cgi.zig');
    my $eyebrow  = escape_html($opts{eyebrow}  || 'Perl CGI Demo');
    my $subtitle = escape_html($opts{subtitle} || '');
    my $active   = $opts{active} || '';
    my $body     = $opts{body}   || '';

    my @nav_links;
    for my $item (@NAV_ITEMS) {
        my $cls = ($item->{id} eq $active) ? ' class="active" aria-current="page"' : '';
        push @nav_links, '<a href="' . escape_html($item->{href}) . '"' . $cls . '>' . escape_html($item->{label}) . '</a>';
    }
    my $nav_html = join("\n        ", @nav_links);
    my $sub_html = $subtitle ne '' ? "<p class=\"subtitle\">$subtitle</p>" : '';
    my $sw       = escape_html($ENV{SERVER_SOFTWARE} || 'cgi.zig');
    my $perl_ver = escape_html(sprintf('%vd', $^V));

    return <<"HTML";
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>$title — cgi.zig</title>
  <link rel="icon" type="image/svg+xml" href="/favicon.svg">
  <link rel="stylesheet" href="/style.css">
</head>
<body>
  <header class="site-header">
    <div class="container header-inner">
      <a class="brand" href="/">
        <span class="brand-mark">cgi.zig</span>
        <span class="brand-tag">Perl CGI</span>
      </a>
      <nav class="site-nav" aria-label="Primary">
        $nav_html
      </nav>
    </div>
  </header>
  <main class="container">
    <section class="page-head">
      <p class="eyebrow">$eyebrow</p>
      <h1>$title</h1>
      $sub_html
    </section>
    $body
  </main>
  <footer class="site-footer">
    <div class="container footer-inner">
      <span>Served by <code>$sw</code> &middot; Perl <code>$perl_ver</code> &middot; Standard library only</span>
      <span>The future is a Perl script.</span>
    </div>
  </footer>
</body>
</html>
HTML
}

1;
