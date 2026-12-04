#!/usr/bin/perl
use strict;
use warnings;
use File::Basename qw(dirname);
use File::Spec;
use lib File::Spec->catdir(dirname(__FILE__), '..', 'lib');
use CgiSite;

my $method = $ENV{REQUEST_METHOD} || 'GET';
if ($method ne 'GET' && $method ne 'HEAD' && $method ne 'POST') {
    CgiSite::send_response(
        status        => '405 Method Not Allowed',
        cache_control => 'no-store',
        body          => CgiSite::render_page(
            title   => 'Method Not Allowed',
            eyebrow => 'HTTP 405',
            active  => 'counter',
            body    => '<div class="alert alert-error">Only <code>GET</code>, <code>HEAD</code>, and <code>POST</code> are supported.</div>',
        ),
    );
    exit 0;
}

my $data_dir = CgiSite::resolve_data_dir(__FILE__);
if (!defined $data_dir) {
    CgiSite::send_response(
        status        => '500 Internal Server Error',
        cache_control => 'no-store',
        body          => CgiSite::render_page(
            title   => 'Storage Unavailable',
            eyebrow => 'HTTP 500',
            active  => 'counter',
            body    => '<div class="alert alert-error">Could not initialize a writable, non-symlink state directory for the visitor counter.</div>',
        ),
    );
    exit 0;
}

my $counter_file = File::Spec->catfile($data_dir, 'counter.dat');

sub read_counter {
    my ($fh) = @_;
    seek($fh, 0, 0);
    my $line = <$fh>;
    return (0, 'Never') if !defined $line;
    chomp $line;
    my ($count, $ts) = split /\t/, $line, 2;
    $count = (defined($count) && $count =~ /\A\d+\z/) ? int($count) : 0;
    $ts    = (defined($ts) && $ts ne '') ? $ts : 'Unknown';
    return ($count, $ts);
}

sub write_counter {
    my ($fh, $count, $ts) = @_;
    seek($fh, 0, 0);
    truncate($fh, 0);
    print $fh "$count\t$ts\n";
    $fh->flush() if $fh->can('flush');
}

if ($method eq 'POST') {
    if (!CgiSite::is_form_urlencoded($ENV{CONTENT_TYPE})) {
        CgiSite::send_response(
            status        => '415 Unsupported Media Type',
            cache_control => 'no-store',
            body          => CgiSite::render_page(
                title   => 'Unsupported Media Type',
                eyebrow => 'HTTP 415',
                active  => 'counter',
                body    => '<div class="alert alert-error">Expected <code>application/x-www-form-urlencoded</code>.</div>',
            ),
        );
        exit 0;
    }
    my ($ok, $err_status, $body_or_err) = CgiSite::read_post_body(1024);
    if (!$ok) {
        CgiSite::send_response(
            status        => $err_status,
            cache_control => 'no-store',
            body          => CgiSite::render_page(
                title   => 'Invalid Request',
                eyebrow => "HTTP $err_status",
                active  => 'counter',
                body    => '<div class="alert alert-error">' . CgiSite::escape_html($body_or_err) . '</div>',
            ),
        );
        exit 0;
    }
    my (undef, undef, $form) = CgiSite::parse_urlencoded($body_or_err);
    if (!defined($form->{action}) || $form->{action} ne 'reset') {
        CgiSite::send_response(
            status        => '400 Bad Request',
            cache_control => 'no-store',
            body          => CgiSite::render_page(
                title   => 'Invalid Action',
                eyebrow => 'HTTP 400',
                active  => 'counter',
                body    => '<div class="alert alert-error">Expected <code>action=reset</code>.</div>'
                    . '<p><a href="/cgi-bin/counter.pl?mode=peek" class="btn btn-secondary">Back to counter</a></p>',
            ),
        );
        exit 0;
    }

    my $fh = CgiSite::open_locked_file($counter_file);
    if (!$fh) {
        CgiSite::send_response(
            status        => '500 Internal Server Error',
            cache_control => 'no-store',
            body          => CgiSite::render_page(
                title   => 'Lock Failed',
                eyebrow => 'HTTP 500',
                active  => 'counter',
                body    => '<div class="alert alert-error">Could not lock counter state file.</div>',
            ),
        );
        exit 0;
    }
    write_counter($fh, 0, CgiSite::utc_now());
    close($fh);

    CgiSite::send_response(
        status        => '303 See Other',
        location      => '/cgi-bin/counter.pl?mode=peek&reset=1',
        cache_control => 'no-store',
        body          => '<p>Counter reset. <a href="/cgi-bin/counter.pl?mode=peek&amp;reset=1">Continue</a></p>',
    );
    exit 0;
}

my (undef, undef, $query) = CgiSite::parse_urlencoded($ENV{QUERY_STRING} || '');
my $peek  = ($method eq 'HEAD' || (defined($query->{mode}) && $query->{mode} eq 'peek')) ? 1 : 0;
my $reset = (defined($query->{reset}) && $query->{reset} eq '1') ? 1 : 0;

my $fh = CgiSite::open_locked_file($counter_file);
if (!$fh) {
    CgiSite::send_response(
        status        => '500 Internal Server Error',
        cache_control => 'no-store',
        body          => CgiSite::render_page(
            title   => 'Lock Failed',
            eyebrow => 'HTTP 500',
            active  => 'counter',
            body    => '<div class="alert alert-error">Could not lock counter state file.</div>',
        ),
    );
    exit 0;
}

my ($count, $updated) = read_counter($fh);
if (!$peek) {
    $count++;
    $updated = CgiSite::utc_now();
    write_counter($fh, $count, $updated);
}
close($fh);

my $padded = sprintf('%06d', $count);
my @digits = map { '<span class="digit">' . $_ . '</span>' } split(//, $padded);
my $odometer_html = join('', @digits);

my $banner = '';
if ($reset) {
    $banner = '<div class="alert alert-success">Counter was reset to <code>0</code>.</div>';
}

my $mode_badge = $peek
    ? '<span class="pill">Peek mode &mdash; read-only</span>'
    : '<span class="pill pill-accent">Incremented on this visit</span>';

my $esc_updated = CgiSite::escape_html($updated);

my $body = <<"HTML";
    $banner
    <section class="card counter-card">
      <p class="counter-caption">Total Recorded Visits</p>
      <div class="odometer" aria-label="Visitor count $count">$odometer_html</div>
      <p class="mt-1">$mode_badge</p>
      <div class="form-actions center-actions mt-1">
        <a href="/cgi-bin/counter.pl" class="btn">Count Another Visit</a>
        <a href="/cgi-bin/counter.pl?mode=peek" class="btn btn-secondary">Peek Without Incrementing</a>
        <form method="post" action="/cgi-bin/counter.pl" class="inline-form">
          <input type="hidden" name="action" value="reset">
          <button type="submit" class="btn btn-danger">Reset Counter</button>
        </form>
      </div>
    </section>

    <section class="card">
      <h2>Persistence &amp; Concurrency Details</h2>
      <dl class="meta-list">
        <div><dt>Current Count</dt><dd><code>$count</code></dd></div>
        <div><dt>Last Updated</dt><dd><code>$esc_updated</code></dd></div>
        <div><dt>Locking</dt><dd>Exclusive <code>flock(LOCK_EX)</code> + <code>O_NOFOLLOW</code> where supported</dd></div>
        <div><dt>Storage Boundary</dt><dd>Stored in sibling <code>data/counter.dat</code> outside both static document root and <code>cgi-bin/</code>.</dd></div>
        <div><dt>Caching</dt><dd><code>Cache-Control: no-store</code>; <code>HEAD</code> requests never increment.</dd></div>
      </dl>
    </section>
HTML

CgiSite::send_response(
    cache_control => 'no-store',
    body          => CgiSite::render_page(
        title    => 'Visitor Counter',
        eyebrow  => 'Persistent File-Backed State',
        subtitle => 'Classic CGI hit counter backed by an flock-locked state file outside the web root.',
        active   => 'counter',
        body     => $body,
    ),
);
