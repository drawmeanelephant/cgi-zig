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
            active  => 'env',
            body    => '<div class="alert alert-error">Environment inspection accepts <code>GET</code> or <code>HEAD</code> requests.</div>',
        ),
    );
    exit 0;
}

my @CGI_ALLOWLIST = qw(
    GATEWAY_INTERFACE
    SERVER_SOFTWARE
    SERVER_PROTOCOL
    SERVER_NAME
    SERVER_PORT
    REQUEST_METHOD
    SCRIPT_NAME
    PATH_INFO
    QUERY_STRING
    CONTENT_TYPE
    CONTENT_LENGTH
    REMOTE_ADDR
);

my @HTTP_ALLOWLIST = qw(
    HTTP_HOST
    HTTP_USER_AGENT
    HTTP_ACCEPT
    HTTP_ACCEPT_LANGUAGE
    HTTP_ACCEPT_ENCODING
    HTTP_REFERER
    HTTP_ORIGIN
    HTTP_DNT
    HTTP_SEC_FETCH_SITE
    HTTP_SEC_FETCH_MODE
    HTTP_SEC_FETCH_DEST
    HTTP_UPGRADE_INSECURE_REQUESTS
);

my %ALLOWED = map { $_ => 1 } (@CGI_ALLOWLIST, @HTTP_ALLOWLIST);

sub render_env_rows {
    my ($keys_ref) = @_;
    my @rows;
    for my $k (@$keys_ref) {
        next if !exists $ENV{$k};
        my $v = $ENV{$k};
        my $val_html = ($v eq '')
            ? '<span class="muted">(empty)</span>'
            : '<code>' . CgiSite::escape_html($v) . '</code>';
        push @rows, '<tr><td><code>' . CgiSite::escape_html($k) . "</code></td><td>$val_html</td></tr>";
    }
    return @rows
        ? join("\n          ", @rows)
        : '<tr><td colspan="2" class="muted">None present on this request.</td></tr>';
}

my $cgi_rows  = render_env_rows(\@CGI_ALLOWLIST);
my $http_rows = render_env_rows(\@HTTP_ALLOWLIST);

my @filtered_keys = sort grep { !$ALLOWED{$_} } keys %ENV;
my $total_env     = scalar(keys %ENV);
my $shown_env     = $total_env - scalar(@filtered_keys);
my $filtered_cnt  = scalar(@filtered_keys);

my $filtered_html;
if ($filtered_cnt == 0) {
    $filtered_html = '<p class="muted">No non-allowlisted variables were present in this CGI process environment.</p>';
} else {
    my @rows;
    for my $k (@filtered_keys) {
        my $reason = ($k eq 'PATH')
            ? 'Host executable search path omitted'
            : ($k =~ /\AHTTP_COOKIE\z/i)
                ? 'Cookie header redacted by allowlist'
                : ($k =~ /\AHTTP_/)
                    ? 'Non-allowlisted request header redacted'
                    : 'Non-allowlisted environment variable redacted';
        push @rows, '<tr><td><code>' . CgiSite::escape_html($k) . '</code></td><td><span class="pill pill-warn">[redacted]</span> <span class="muted">' . $reason . '</span></td></tr>';
    }
    $filtered_html = '<div class="table-wrap"><table><thead><tr><th>Variable</th><th>Status</th></tr></thead><tbody>'
        . join("\n", @rows)
        . '</tbody></table></div>';
}

my $body = <<"HTML";
    <section class="card">
      <h2>Filter Summary</h2>
      <div class="stat-grid">
        <div class="stat"><span class="stat-label">Process %ENV Keys</span><strong><code>$total_env</code></strong></div>
        <div class="stat"><span class="stat-label">Allowlisted &amp; Shown</span><strong><code>$shown_env</code></strong></div>
        <div class="stat"><span class="stat-label">Filtered / Redacted</span><strong><code>$filtered_cnt</code></strong></div>
      </div>
      <p class="muted mt-1">
        Defense in depth: <code>cgid</code> constructs a minimal environment from scratch (never inheriting host shell secrets) and strips <code>Authorization</code>, <code>Proxy-Authorization</code>, and <code>Proxy</code> headers before execution. This script additionally enforces an explicit allowlist and never prints values of non-allowlisted keys such as <code>PATH</code>, <code>HTTP_COOKIE</code>, or custom headers.
      </p>
    </section>

    <section class="card">
      <h2>CGI/1.1 Gateway Variables</h2>
      <div class="table-wrap">
        <table>
          <thead><tr><th>Variable</th><th>Value</th></tr></thead>
          <tbody>
          $cgi_rows
          </tbody>
        </table>
      </div>
    </section>

    <section class="card">
      <h2>Allowlisted HTTP Request Headers</h2>
      <div class="table-wrap">
        <table>
          <thead><tr><th>Variable</th><th>Value</th></tr></thead>
          <tbody>
          $http_rows
          </tbody>
        </table>
      </div>
    </section>

    <section class="card">
      <h2>Filtered &amp; Redacted Variables</h2>
      <p class="muted">Keys present in <code>%ENV</code> outside the allowlist are listed below without their values.</p>
      $filtered_html
    </section>
HTML

CgiSite::send_response(
    cache_control => 'no-store',
    body          => CgiSite::render_page(
        title    => 'Filtered Environment Inspection',
        eyebrow  => 'Allowlisted CGI Metadata',
        subtitle => 'Inspects safe RFC 3875 variables and allowlisted HTTP headers while redacting sensitive values.',
        active   => 'env',
        body     => $body,
    ),
);
