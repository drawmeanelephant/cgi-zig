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
            active  => 'dynamic',
            body    => '<div class="alert alert-error">Only <code>GET</code> and <code>HEAD</code> are supported on this endpoint.</div>',
        ),
    );
    exit 0;
}

my (undef, undef, $params) = CgiSite::parse_urlencoded($ENV{QUERY_STRING} || '');

my $name = CgiSite::trim(CgiSite::clean_text($params->{name}, 0));
$name = 'Traveler' if $name eq '';
$name = substr($name, 0, 48) if length($name) > 48;

my $rows = 6;
if (defined $params->{rows} && $params->{rows} =~ /\A(\d+)\z/) {
    $rows = int($1);
    $rows = 1  if $rows < 1;
    $rows = 12 if $rows > 12;
}

my %allowed_themes = (
    amber   => { label => 'Amber',   class => 'accent-amber' },
    emerald => { label => 'Emerald', class => 'accent-emerald' },
    cobalt  => { label => 'Cobalt',  class => 'accent-cobalt' },
);
my $theme_key = defined($params->{theme}) ? lc(CgiSite::trim($params->{theme})) : 'amber';
$theme_key = 'amber' if !exists $allowed_themes{$theme_key};
my $theme_class = $allowed_themes{$theme_key}{class};

my $utc   = CgiSite::utc_now();
my $local = CgiSite::local_now();
my $epoch = time();
my $perl_ver = sprintf('%vd', $^V);
my $sw    = $ENV{SERVER_SOFTWARE}   || 'cgi.zig';
my $gw    = $ENV{GATEWAY_INTERFACE} || 'CGI/1.1';
my $proto = $ENV{SERVER_PROTOCOL}   || 'HTTP/1.1';

my @table_rows;
for my $n (1 .. $rows) {
    my $sq   = $n * $n;
    my $cube = $n * $n * $n;
    my $pow2 = 1 << $n;
    my $hex  = sprintf('0x%02X', $n);
    push @table_rows, "<tr><td>$n</td><td>$sq</td><td>$cube</td><td>$pow2</td><td><code>$hex</code></td></tr>";
}
my $rows_html = join("\n          ", @table_rows);

my @theme_options;
for my $k (qw(amber emerald cobalt)) {
    my $sel = $k eq $theme_key ? ' selected' : '';
    push @theme_options, '<option value="' . $k . '"' . $sel . '>' . $allowed_themes{$k}{label} . '</option>';
}
my $theme_opts_html = join('', @theme_options);

my $esc_name  = CgiSite::escape_html($name);
my $esc_utc   = CgiSite::escape_html($utc);
my $esc_local = CgiSite::escape_html($local);
my $esc_sw    = CgiSite::escape_html($sw);
my $esc_gw    = CgiSite::escape_html($gw);
my $esc_proto = CgiSite::escape_html($proto);
my $esc_perl  = CgiSite::escape_html($perl_ver);

my $body = <<"HTML";
    <section class="card hero-banner $theme_class">
      <h2>Hello, $esc_name.</h2>
      <p>This HTML document was assembled dynamically on demand by a fresh Perl process spawned by <code>$esc_sw</code>.</p>
      <div class="stat-grid">
        <div class="stat"><span class="stat-label">UTC Clock</span><strong><code>$esc_utc</code></strong></div>
        <div class="stat"><span class="stat-label">Local Clock</span><strong><code>$esc_local</code></strong></div>
        <div class="stat"><span class="stat-label">Unix Epoch</span><strong><code>$epoch</code></strong></div>
        <div class="stat"><span class="stat-label">Worker PID</span><strong><code>$$</code></strong></div>
      </div>
    </section>

    <div class="two-col">
      <section class="card">
        <h2>Customize Dynamic Output</h2>
        <form method="get" action="/cgi-bin/dynamic.pl" class="stack-form">
          <label>
            <span>Greeting name</span>
            <input type="text" name="name" maxlength="48" value="$esc_name" placeholder="Traveler">
          </label>
          <label>
            <span>Table rows (1&ndash;12)</span>
            <input type="number" name="rows" min="1" max="12" value="$rows">
          </label>
          <label>
            <span>Accent theme</span>
            <select name="theme">$theme_opts_html</select>
          </label>
          <div class="form-actions">
            <button type="submit" class="btn">Render Page</button>
            <a href="/cgi-bin/dynamic.pl" class="btn btn-secondary">Reset</a>
          </div>
        </form>
      </section>

      <section class="card">
        <h2>Runtime Snapshot</h2>
        <dl class="meta-list">
          <div><dt>Gateway</dt><dd><code>$esc_gw</code></dd></div>
          <div><dt>Server</dt><dd><code>$esc_sw</code></dd></div>
          <div><dt>Protocol</dt><dd><code>$esc_proto</code> (<code>$method</code>)</dd></div>
          <div><dt>Perl Version</dt><dd><code>$esc_perl</code></dd></div>
          <div><dt>Process ID</dt><dd><code>$$</code> (ephemeral per request)</dd></div>
        </dl>
      </section>
    </div>

    <section class="card">
      <h2>Server-Generated Table ($rows rows)</h2>
      <p class="muted">Generated cleanly in Perl without templates or third-party modules.</p>
      <div class="table-wrap">
        <table>
          <thead>
            <tr><th>n</th><th>n&sup2;</th><th>n&sup3;</th><th>2&#x207F;</th><th>Hex</th></tr>
          </thead>
          <tbody>
          $rows_html
          </tbody>
        </table>
      </div>
    </section>
HTML

CgiSite::send_response(
    cache_control => 'no-store',
    body          => CgiSite::render_page(
        title    => 'Dynamic HTML Generator',
        eyebrow  => 'Server-Rendered Perl CGI',
        subtitle => 'Live server clock, ephemeral CGI process metadata, and parameterized HTML tables.',
        active   => 'dynamic',
        body     => $body,
    ),
);
