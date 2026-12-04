#!/usr/bin/perl
use strict;
use warnings;
use utf8;
use Cwd qw(abs_path);
use File::Basename qw(dirname);
use File::Spec;
use POSIX qw(strftime);
use Time::HiRes qw(time);
use Time::Local qw(timegm);
use lib File::Spec->catdir(dirname(__FILE__), '..', 'lib');
use CgiSite;

binmode STDOUT, ':encoding(UTF-8)';

my $started = time();
my $method  = $ENV{REQUEST_METHOD} || 'GET';

sub method_not_allowed {
    CgiSite::send_response(
        status        => '405 Method Not Allowed',
        cache_control => 'no-store',
        body          => CgiSite::render_page(
            title   => 'Method Not Allowed',
            eyebrow => 'HTTP 405',
            active  => 'blosxom',
            body    => '<div class="alert alert-error">Only <code>GET</code> and <code>HEAD</code> are supported on this endpoint.</div>',
        ),
    );
    exit 0;
}
method_not_allowed() if $method ne 'GET' && $method ne 'HEAD';

sub entries_dir {
    my $abs = abs_path(__FILE__) || __FILE__;
    return File::Spec->catdir(dirname(dirname($abs)), 'blosxom');
}

sub render_markup {
    my ($text) = @_;
    $text =~ s/\r\n/\n/g;
    $text =~ s/\r/\n/g;
    my @html;
    for my $block (split /\n[ \t]*\n/, $text) {
        $block =~ s/\A\n+//;
        $block =~ s/[ \t\n]+\z//;
        next if $block eq '';
        my @lines = split /\n/, $block;
        my $list = 1;
        for my $line (@lines) {
            $list = 0 if $line !~ /\A- (.+)\z/;
        }
        if ($list && @lines) {
            my @items;
            for my $line (@lines) {
                $line =~ /\A- (.+)\z/;
                push @items, '<li>' . CgiSite::escape_html($1) . '</li>';
            }
            push @html, '<ul>' . join('', @items) . '</ul>';
        } elsif ($lines[0] =~ /\A    /) {
            my @code = map { my $line = $_; $line =~ s/\A    //; CgiSite::escape_html($line) } @lines;
            push @html, '<pre><code>' . join("\n", @code) . '</code></pre>';
        } else {
            my @paragraph = map { CgiSite::escape_html(CgiSite::trim($_)) } @lines;
            push @html, '<p>' . join(' ', grep { $_ ne '' } @paragraph) . '</p>';
        }
    }
    return join("\n", @html);
}

sub load_entries {
    my ($dir) = @_;
    return () if !opendir(my $dh, $dir);
    my @entries;
    while (my $name = readdir($dh)) {
        next if $name !~ /\A(\d{4})-(\d{2})-(\d{2})-([a-z0-9][a-z0-9-]{0,80})\.txt\z/;
        my ($year, $month, $day, $slug) = ($1, $2, $3, $4);
        my $path = File::Spec->catfile($dir, $name);
        next if -l $path || !-f $path;
        open(my $fh, '<:encoding(UTF-8)', $path) or next;
        my $title = <$fh>;
        chomp($title) if defined $title;
        my $body = do { local $/; <$fh> };
        close($fh);
        next if !defined($title) || $title eq '';
        $body = '' if !defined $body;
        my $epoch = timegm(0, 0, 12, int($day), int($month) - 1, int($year));
        push @entries, {
            slug      => $slug,
            title     => $title,
            body      => $body,
            year      => $year,
            month     => $month,
            day       => $day,
            epoch     => $epoch,
            date      => sprintf('%04d-%02d-%02d', $year, $month, $day),
            long_date => strftime('%A, %d %B %Y', gmtime($epoch)),
            rfc822    => strftime('%a, %d %b %Y 12:00:00 GMT', gmtime($epoch)),
        };
    }
    closedir($dh);
    return sort { $b->{epoch} <=> $a->{epoch} || $a->{title} cmp $b->{title} } @entries;
}

sub base_url {
    my $host = $ENV{SERVER_NAME} || '127.0.0.1';
    my $port = $ENV{SERVER_PORT} || '80';
    my $suffix = $port eq '80' ? '' : ":$port";
    return "http://$host$suffix/cgi-bin/blosxom.pl";
}

sub xml_escape {
    return CgiSite::escape_html($_[0]);
}

sub render_rss {
    my (@entries) = @_;
    my $base = xml_escape(base_url());
    my $now  = xml_escape(strftime('%a, %d %b %Y %H:%M:%S GMT', gmtime()));
    my @items;
    for my $entry (@entries) {
        my $url  = xml_escape(base_url() . '/' . $entry->{slug});
        my $desc = CgiSite::trim($entry->{body});
        $desc =~ s/\s+/ /g;
        $desc = substr($desc, 0, 280);
        push @items, '    <item><title>' . xml_escape($entry->{title}) . '</title><link>' . $url . '</link><guid>' . $url . '</guid><pubDate>' . xml_escape($entry->{rfc822}) . '</pubDate><description>' . xml_escape($desc) . '</description></item>';
    }
    my $items = join("\n", @items);
    return <<"XML";
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0">
  <channel>
    <title>cgi.zig blosxom</title>
    <link>$base</link>
    <description>The future is a Perl script.</description>
    <lastBuildDate>$now</lastBuildDate>
$items
  </channel>
</rss>
XML
}

sub render_entry_html {
    my ($entry, $perma) = @_;
    my $title = CgiSite::escape_html($entry->{title});
    my $date  = CgiSite::escape_html($entry->{long_date});
    my $slug  = CgiSite::escape_html($entry->{slug});
    my $body  = render_markup($entry->{body});
    my $heading = $perma ? $title : '<a href="/cgi-bin/blosxom.pl/' . $slug . '">' . $title . '</a>';
    return <<"HTML";
      <article class="blox-entry">
        <h2>$heading</h2>
        <p class="blox-date">$date</p>
        <div class="blox-entry-body">
$body
        </div>
        <p class="blox-permalink"><a href="/cgi-bin/blosxom.pl/$slug">#</a></p>
      </article>
HTML
}

sub render_html_page {
    my (%opts) = @_;
    my $title       = CgiSite::escape_html($opts{title});
    my $content     = $opts{content};
    my $entries_nav = $opts{entries_nav} || '';
    my $generated   = sprintf('%.3f', (time() - $started) * 1000);
    my $server_time = CgiSite::escape_html(CgiSite::utc_now());
    my $perl_ver    = CgiSite::escape_html(sprintf('%vd', $^V));
    my $software    = CgiSite::escape_html($ENV{SERVER_SOFTWARE} || 'cgi.zig');
    return <<"HTML";
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>$title — cgi.zig blosxom</title>
  <link rel="icon" type="image/svg+xml" href="/favicon.svg">
  <link rel="stylesheet" href="/style.css">
</head>
<body class="blox-page">
  <div class="blox-shell">
    <header class="blox-banner">
      <p class="blox-kicker">blosxom throwback</p>
      <h1>cgi.zig blosxom</h1>
      <p>a lightweight weblog, rendered one Perl process at a time</p>
    </header>
    <div class="blox-columns">
      <main class="blox-main">
$content
      </main>
      <aside class="blox-side" aria-label="Weblog navigation">
        <h2>Navigation</h2>
        <ul>
          <li><a href="/">cgi.zig home</a></li>
          <li><a href="/cgi-bin/blosxom.pl">weblog index</a></li>
          <li><a href="/cgi-bin/blosxom.pl/index.rss">rss feed</a></li>
        </ul>
        <h2>Entries</h2>
        <ul>
$entries_nav
        </ul>
      </aside>
    </div>
    <footer class="blox-footer">
      <span>generated in ${generated} ms · $server_time · Perl $perl_ver · $software</span>
      <span>cgi.zig | The future is a Perl script.</span>
    </footer>
  </div>
</body>
</html>
HTML
}

sub nav_items {
    my (@entries) = @_;
    return join("\n", map { '          <li><a href="/cgi-bin/blosxom.pl/' . CgiSite::escape_html($_->{slug}) . '">' . CgiSite::escape_html($_->{title}) . '</a></li>' } @entries);
}

my @entries = load_entries(entries_dir());
my $path = $ENV{PATH_INFO} || '';
my (undef, undef, $query) = CgiSite::parse_urlencoded($ENV{QUERY_STRING} || '');
my $flavour = defined($query->{flavour}) ? lc($query->{flavour}) : 'html';
$flavour = 'html' if $flavour ne 'html' && $flavour ne 'rss';

if ($path eq '/index.rss' || ($path eq '' || $path eq '/') && $flavour eq 'rss') {
    CgiSite::send_response(
        content_type  => 'application/rss+xml; charset=utf-8',
        cache_control => 'no-store',
        body          => render_rss(@entries),
    );
    exit 0;
}

if ($path eq '' || $path eq '/') {
    my $content = @entries
        ? join("\n", map { render_entry_html($_, 0) } @entries)
        : '      <p class="blox-date">No entries found.</p>';
    CgiSite::send_response(
        cache_control => 'no-store',
        body          => render_html_page(
            title       => 'weblog index',
            content     => $content,
            entries_nav => nav_items(@entries),
        ),
    );
    exit 0;
}

if ($path =~ /\A\/([a-z0-9][a-z0-9-]{0,80})\z/) {
    my $wanted = $1;
    my ($entry) = grep { $_->{slug} eq $wanted } @entries;
    if ($entry) {
        CgiSite::send_response(
            cache_control => 'no-store',
            body          => render_html_page(
                title       => $entry->{title},
                content     => render_entry_html($entry, 1),
                entries_nav => nav_items(@entries),
            ),
        );
        exit 0;
    }
}

CgiSite::send_response(
    status        => '404 Not Found',
    cache_control => 'no-store',
    body          => render_html_page(
        title       => 'entry not found',
        content     => '      <article class="blox-entry"><h2>Entry not found</h2><p>The requested permalink does not exist.</p></article>',
        entries_nav => nav_items(@entries),
    ),
);
