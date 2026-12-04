#!/usr/bin/perl
use strict;
use warnings;
use File::Basename qw(dirname);
use File::Spec;
use lib File::Spec->catdir(dirname(__FILE__), '..', 'lib');
use CgiSite;

my %ROLES = (
    'zig-server'  => 'Zig HTTP/CGI Server',
    'perl-cgi'    => 'Perl CGI Scripts',
    'static-html' => 'Static HTML & CSS',
    'unix-pipes'  => 'POSIX Pipes & Process Isolation',
);
my @ROLE_ORDER = qw(zig-server perl-cgi static-html unix-pipes);

my %TOPICS = (
    http     => 'HTTP/1.1 Parsing',
    cgi      => 'RFC 3875 CGI',
    security => 'Path & Header Hardening',
    perl     => 'Core Perl Scripting',
    zig      => 'Zig Systems Programming',
);
my @TOPIC_ORDER = qw(http cgi security perl zig);

my %PRIORITIES = (
    low    => 'Low',
    normal => 'Normal',
    high   => 'High',
);
my @PRIORITY_ORDER = qw(low normal high);

sub render_form_html {
    my ($vals, $selected_topics, $errors) = @_;

    my $alert_html = '';
    if ($errors && @$errors) {
        my $items = join('', map { '<li>' . CgiSite::escape_html($_) . '</li>' } @$errors);
        $alert_html = "<div class=\"alert alert-error\"><strong>Please fix the following:</strong><ul>$items</ul></div>";
    }

    my $esc_name  = CgiSite::escape_html($vals->{name}  || '');
    my $esc_email = CgiSite::escape_html($vals->{email} || '');
    my $esc_notes = CgiSite::escape_html($vals->{notes} || '');
    my $cur_role  = $vals->{role}     || 'perl-cgi';
    my $cur_prio  = $vals->{priority} || 'normal';

    my $role_opts = join('', map {
        my $sel = ($_ eq $cur_role) ? ' selected' : '';
        '<option value="' . $_ . '"' . $sel . '>' . CgiSite::escape_html($ROLES{$_}) . '</option>';
    } @ROLE_ORDER);

    my %topic_set = map { $_ => 1 } @{ $selected_topics || [] };
    my $topic_boxes = join('', map {
        my $chk = $topic_set{$_} ? ' checked' : '';
        '<label class="check-item"><input type="checkbox" name="topic" value="' . $_ . '"' . $chk . '> <span>' . CgiSite::escape_html($TOPICS{$_}) . '</span></label>';
    } @TOPIC_ORDER);

    my $prio_radios = join('', map {
        my $chk = ($_ eq $cur_prio) ? ' checked' : '';
        '<label class="check-item"><input type="radio" name="priority" value="' . $_ . '"' . $chk . '> <span>' . CgiSite::escape_html($PRIORITIES{$_}) . '</span></label>';
    } @PRIORITY_ORDER);

    return <<"HTML";
    $alert_html
    <section class="card">
      <h2>Submit a Form (POST)</h2>
      <p class="muted">Submits <code>application/x-www-form-urlencoded</code> over <code>STDIN</code> using <code>CONTENT_LENGTH</code>, validates inputs server-side, and escapes every echoed value.</p>
      <form method="post" action="/cgi-bin/form.pl" class="stack-form">
        <div class="two-col">
          <label>
            <span>Name <em class="req">*</em></span>
            <input type="text" name="name" maxlength="60" required value="$esc_name" placeholder="Grace Hopper">
          </label>
          <label>
            <span>Email or handle (optional)</span>
            <input type="text" name="email" maxlength="80" value="$esc_email" placeholder="grace\@example.test">
          </label>
        </div>

        <label>
          <span>Favorite stack layer</span>
          <select name="role">$role_opts</select>
        </label>

        <fieldset class="choice-group">
          <legend>Topics of interest (multi-value checkboxes)</legend>
          <div class="check-grid">$topic_boxes</div>
        </fieldset>

        <fieldset class="choice-group">
          <legend>Priority</legend>
          <div class="check-row">$prio_radios</div>
        </fieldset>

        <label>
          <span>Notes <em class="req">*</em></span>
          <textarea name="notes" rows="4" maxlength="500" required placeholder="Share a note or test HTML escaping with <script>alert(1)</script>">$esc_notes</textarea>
        </label>

        <div class="form-actions">
          <button type="submit" class="btn">Submit Form</button>
          <a href="/cgi-bin/form.pl" class="btn btn-secondary">Reset</a>
        </div>
      </form>
    </section>
HTML
}

my $method = $ENV{REQUEST_METHOD} || 'GET';

if ($method eq 'GET' || $method eq 'HEAD') {
    my $html = render_form_html(
        { name => '', email => '', role => 'perl-cgi', priority => 'normal', notes => '' },
        ['cgi', 'perl'],
        [],
    );
    CgiSite::send_response(
        cache_control => 'no-store',
        body          => CgiSite::render_page(
            title    => 'POST Form Handling',
            eyebrow  => 'Validated application/x-www-form-urlencoded',
            subtitle => 'Demonstrates Content-Length body reading, allowlist validation, multi-value fields, and safe error re-rendering.',
            active   => 'form',
            body     => $html,
        ),
    );
    exit 0;
}

if ($method ne 'POST') {
    CgiSite::send_response(
        status        => '405 Method Not Allowed',
        cache_control => 'no-store',
        body          => CgiSite::render_page(
            title   => 'Method Not Allowed',
            eyebrow => 'HTTP 405',
            active  => 'form',
            body    => '<div class="alert alert-error">Only <code>GET</code>, <code>HEAD</code>, and <code>POST</code> are supported.</div>',
        ),
    );
    exit 0;
}

if (!CgiSite::is_form_urlencoded($ENV{CONTENT_TYPE})) {
    my $esc_ct = CgiSite::escape_html($ENV{CONTENT_TYPE} || '(missing)');
    CgiSite::send_response(
        status        => '415 Unsupported Media Type',
        cache_control => 'no-store',
        body          => CgiSite::render_page(
            title   => 'Unsupported Media Type',
            eyebrow => 'HTTP 415',
            active  => 'form',
            body    => "<div class=\"alert alert-error\">Expected <code>application/x-www-form-urlencoded</code>, received <code>$esc_ct</code>.</div>"
                . '<p><a href="/cgi-bin/form.pl" class="btn btn-secondary">Back to form</a></p>',
        ),
    );
    exit 0;
}

my ($ok, $err_status, $body_or_err) = CgiSite::read_post_body(32768);
if (!$ok) {
    CgiSite::send_response(
        status        => $err_status,
        cache_control => 'no-store',
        body          => CgiSite::render_page(
            title   => 'Invalid Request Body',
            eyebrow => "HTTP $err_status",
            active  => 'form',
            body    => '<div class="alert alert-error">' . CgiSite::escape_html($body_or_err) . '</div>'
                . '<p><a href="/cgi-bin/form.pl" class="btn btn-secondary">Back to form</a></p>',
        ),
    );
    exit 0;
}

my ($pairs, $multi, $first) = CgiSite::parse_urlencoded($body_or_err);

my $name     = CgiSite::trim(CgiSite::clean_text($first->{name},     0));
my $email    = CgiSite::trim(CgiSite::clean_text($first->{email},    0));
my $role     = CgiSite::trim(CgiSite::clean_text($first->{role},     0));
my $priority = CgiSite::trim(CgiSite::clean_text($first->{priority}, 0));
my $notes    = CgiSite::trim(CgiSite::clean_text($first->{notes},    1));
my @raw_topics = @{ $multi->{topic} || [] };

my @errors;
push @errors, 'Name is required.' if $name eq '';
push @errors, 'Name must be 60 characters or fewer.' if length($name) > 60;
if ($email ne '') {
    push @errors, 'Email or handle must be 80 characters or fewer.' if length($email) > 80;
    push @errors, 'Email or handle cannot contain whitespace.' if $email =~ /\s/;
}
if (!exists $ROLES{$role}) {
    push @errors, 'Selected stack layer is not recognized.';
    $role = 'perl-cgi';
}
if (!exists $PRIORITIES{$priority}) {
    push @errors, 'Selected priority is not recognized.';
    $priority = 'normal';
}
my @valid_topics;
my %seen_topic;
for my $t (@raw_topics) {
    if (!exists $TOPICS{$t}) {
        push @errors, "Unknown topic selection ignored.";
        next;
    }
    next if $seen_topic{$t}++;
    push @valid_topics, $t;
}
push @errors, 'Notes are required.' if $notes eq '';
push @errors, 'Notes must be 500 characters or fewer.' if length($notes) > 500;

if (@errors) {
    my $html = render_form_html(
        { name => $name, email => $email, role => $role, priority => $priority, notes => $notes },
        \@valid_topics,
        \@errors,
    );
    CgiSite::send_response(
        status        => '400 Bad Request',
        cache_control => 'no-store',
        body          => CgiSite::render_page(
            title    => 'POST Form Handling',
            eyebrow  => 'Validation Failed (HTTP 400)',
            subtitle => 'Your submitted values are preserved and HTML-escaped below.',
            active   => 'form',
            body     => $html,
        ),
    );
    exit 0;
}

my $esc_name  = CgiSite::escape_html($name);
my $esc_email = $email ne '' ? '<code>' . CgiSite::escape_html($email) . '</code>' : '<span class="muted">(not provided)</span>';
my $esc_role  = CgiSite::escape_html($ROLES{$role});
my $esc_prio  = CgiSite::escape_html($PRIORITIES{$priority});
my $esc_notes = CgiSite::escape_html($notes);
$esc_notes =~ s/\n/<br>/g;

my $topics_html = @valid_topics
    ? join(' ', map { '<span class="pill">' . CgiSite::escape_html($TOPICS{$_}) . '</span>' } @valid_topics)
    : '<span class="muted">(none selected)</span>';

my $body_bytes = length($body_or_err);
my $field_cnt  = scalar(@$pairs);
my $utc        = CgiSite::escape_html(CgiSite::utc_now());

my $summary_html = <<"HTML";
    <div class="alert alert-success">
      <strong>Submission accepted.</strong> Parsed <code>$field_cnt</code> form field(s) from <code>$body_bytes</code> bytes of POST data at <code>$utc</code>.
    </div>

    <section class="card">
      <h2>Validated Submission</h2>
      <dl class="meta-list">
        <div><dt>Name</dt><dd>$esc_name</dd></div>
        <div><dt>Email / Handle</dt><dd>$esc_email</dd></div>
        <div><dt>Favorite Stack Layer</dt><dd>$esc_role (<code>$role</code>)</dd></div>
        <div><dt>Priority</dt><dd>$esc_prio (<code>$priority</code>)</dd></div>
        <div><dt>Topics</dt><dd>$topics_html</dd></div>
        <div><dt>Notes</dt><dd class="note-block">$esc_notes</dd></div>
      </dl>
      <div class="form-actions mt-1">
        <a href="/cgi-bin/form.pl" class="btn">Submit Another Form</a>
        <a href="/" class="btn btn-secondary">Back Home</a>
      </div>
    </section>
HTML

CgiSite::send_response(
    cache_control => 'no-store',
    body          => CgiSite::render_page(
        title    => 'Form Received',
        eyebrow  => 'POST Verified (HTTP 200)',
        subtitle => 'All fields passed server-side validation and HTML escaping.',
        active   => 'form',
        body     => $summary_html,
    ),
);
