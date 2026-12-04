#!/usr/bin/perl
use strict;
use warnings;
use File::Basename qw(dirname);
use File::Spec;
use lib File::Spec->catdir(dirname(__FILE__), '..', 'lib');
use CgiSite;

my $method = $ENV{REQUEST_METHOD} || 'GET';
if ($method ne 'GET' && $method ne 'HEAD') {
    CgiSite::send_response(
        status        => '405 Method Not Allowed',
        cache_control => 'no-store',
        body          => CgiSite::render_page(
            title   => 'Method Not Allowed',
            eyebrow => 'HTTP 405',
            active  => 'echo',
            body    => '<div class="alert alert-error">Query Echo accepts <code>GET</code> or <code>HEAD</code> requests.</div>',
        ),
    );
    exit 0;
}

my $raw_query = defined($ENV{QUERY_STRING}) ? $ENV{QUERY_STRING} : '';
my ($pairs, $multi, $first) = CgiSite::parse_urlencoded($raw_query);

sub format_visible {
    my ($val) = @_;
    return '<span class="muted">(empty)</span>' if $val eq '';
    my $display = $val;
    $display =~ s/([\x00-\x1F\x7F])/sprintf('\\x%02X', ord($1))/eg;
    return '<code>' . CgiSite::escape_html($display) . '</code>';
}

my $pair_count = scalar(@$pairs);
my $key_count  = scalar(keys %$multi);
my $raw_len    = length($raw_query);
my $esc_raw    = $raw_query eq '' ? '<span class="muted">(empty)</span>' : '<code>' . CgiSite::escape_html($raw_query) . '</code>';

my $table_html;
if ($pair_count == 0) {
    $table_html = '<p class="muted">No query parameters received yet. Try one of the sample links or submit the form below.</p>';
} else {
    my @rows;
    my $idx = 1;
    for my $p (@$pairs) {
        my ($k, $v) = @$p;
        my $k_html = format_visible($k);
        my $v_html = format_visible($v);
        my $bytes  = length($v);
        push @rows, "<tr><td>$idx</td><td>$k_html</td><td>$v_html</td><td>$bytes B</td></tr>";
        $idx++;
    }
    $table_html = "<div class=\"table-wrap\"><table><thead><tr><th>#</th><th>Decoded Key</th><th>Decoded Value</th><th>Bytes</th></tr></thead><tbody>"
        . join("\n", @rows)
        . "</tbody></table></div>";
}

my $grouped_html = '';
my @repeated = grep { @{ $multi->{$_} } > 1 } sort keys %$multi;
if (@repeated) {
    my @items;
    for my $k (@repeated) {
        my $vals = join(', ', map { format_visible($_) } @{ $multi->{$k} });
        push @items, '<li>' . format_visible($k) . ' &rarr; ' . $vals . '</li>';
    }
    $grouped_html = '<section class="card"><h2>Repeated Keys</h2><ul class="clean-list">' . join('', @items) . '</ul></section>';
}

my $prefill_key   = CgiSite::escape_html(defined($first->{greeting}) ? $first->{greeting} : '');
my $prefill_notes = CgiSite::escape_html(defined($first->{note})     ? $first->{note}     : '');

my $body = <<"HTML";
    <section class="card">
      <h2>Raw &amp; Summary</h2>
      <div class="stat-grid">
        <div class="stat"><span class="stat-label">Raw Length</span><strong><code>$raw_len B</code></strong></div>
        <div class="stat"><span class="stat-label">Pairs</span><strong><code>$pair_count</code></strong></div>
        <div class="stat"><span class="stat-label">Distinct Keys</span><strong><code>$key_count</code></strong></div>
      </div>
      <p class="mt-1"><strong>Raw <code>QUERY_STRING</code>:</strong> $esc_raw</p>
    </section>

    <section class="card">
      <h2>Decoded Parameters</h2>
      <p class="muted">Every key and value is URL-decoded, control bytes are rendered visibly, and all HTML metacharacters (<code>&amp; &lt; &gt; &quot; &#39;</code>) are escaped before rendering.</p>
      $table_html
    </section>

    $grouped_html

    <div class="two-col">
      <section class="card">
        <h2>Try Sample Queries</h2>
        <ul class="sample-links">
          <li><a href="/cgi-bin/echo.pl?name=Ada+Lovelace&amp;lang=Perl+5&amp;year=1993">Basic key/value pairs (<code>+</code> spaces)</a></li>
          <li><a href="/cgi-bin/echo.pl?tag=zig&amp;tag=perl&amp;tag=cgi&amp;city=Z%C3%BCrich&amp;ok=%E2%9C%93">Repeated keys &amp; percent-encoded UTF-8</a></li>
          <li><a href="/cgi-bin/echo.pl?xss=%3Cscript%3Ealert(%27hi%27)%3C%2Fscript%3E&amp;attr=%22onmouseover%3Dalert(1)%22">HTML / XSS escaping check</a></li>
          <li><a href="/cgi-bin/echo.pl?flag&amp;empty=&amp;spaces=+++">Empty &amp; valueless keys</a></li>
        </ul>
      </section>

      <section class="card">
        <h2>Send Custom Query (GET)</h2>
        <form method="get" action="/cgi-bin/echo.pl" class="stack-form">
          <label>
            <span>greeting</span>
            <input type="text" name="greeting" value="$prefill_key" placeholder="Hello, Perl &amp; Zig!">
          </label>
          <label>
            <span>note (try HTML tags like &lt;b&gt;test&lt;/b&gt;)</span>
            <input type="text" name="note" value="$prefill_notes" placeholder="&lt;script&gt;alert(1)&lt;/script&gt;">
          </label>
          <div class="form-actions">
            <button type="submit" class="btn">Echo Parameters</button>
            <a href="/cgi-bin/echo.pl" class="btn btn-secondary">Clear</a>
          </div>
        </form>
      </section>
    </div>
HTML

CgiSite::send_response(
    cache_control => 'no-store',
    body          => CgiSite::render_page(
        title    => 'Safe Query Echo',
        eyebrow  => 'QUERY_STRING Decoder',
        subtitle => 'Decodes URL-encoded query parameters, preserves duplicates, and escapes all HTML output.',
        active   => 'echo',
        body     => $body,
    ),
);
