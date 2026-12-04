#!/usr/bin/perl
use strict;
use warnings;
use File::Basename qw(dirname);
use File::Spec;
use lib File::Spec->catdir(dirname(__FILE__), '..', 'lib');
use CgiSite;

my $MAX_ENTRIES = 100;
my %TAGS = (
    ''      => 'None',
    'perl'  => 'Perl Fan',
    'zig'   => 'Zig Hacker',
    'retro' => '90s Web',
    'hello' => 'Just Saying Hi',
);
my @TAG_ORDER = ('', 'perl', 'zig', 'retro', 'hello');

sub escape_field {
    my ($s) = @_;
    $s =~ s/\\/\\\\/g;
    $s =~ s/\t/\\t/g;
    $s =~ s/\n/\\n/g;
    return $s;
}

sub unescape_field {
    my ($s) = @_;
    return '' if !defined $s;
    $s =~ s/\\([\\tn])/$1 eq 'n' ? "\n" : $1 eq 't' ? "\t" : "\\"/eg;
    return $s;
}

sub read_entries {
    my ($fh) = @_;
    seek($fh, 0, 0);
    my @entries;
    while (my $line = <$fh>) {
        chomp $line;
        next if $line eq '';
        my @cols = split /\t/, $line, 5;
        next if @cols < 5;
        my ($id, $ts, $name, $tag, $msg) = @cols;
        next if $id !~ /\A\d+\z/;
        push @entries, {
            id      => int($id),
            ts      => $ts,
            name    => unescape_field($name),
            tag     => unescape_field($tag),
            message => unescape_field($msg),
        };
    }
    return \@entries;
}

sub write_entries {
    my ($fh, $entries) = @_;
    seek($fh, 0, 0);
    truncate($fh, 0);
    for my $e (@$entries) {
        print $fh join("\t",
            $e->{id},
            $e->{ts},
            escape_field($e->{name}),
            escape_field($e->{tag}),
            escape_field($e->{message}),
        ) . "\n";
    }
    $fh->flush() if $fh->can('flush');
}

sub render_guestbook {
    my ($entries, $form_vals, $errors, $posted) = @_;

    my $alert = '';
    if ($posted) {
        $alert = '<div class="alert alert-success"><strong>Signed!</strong> Your entry was saved and you were redirected via <code>303 See Other</code> (Post/Redirect/Get).</div>';
    } elsif ($errors && @$errors) {
        my $items = join('', map { '<li>' . CgiSite::escape_html($_) . '</li>' } @$errors);
        $alert = "<div class=\"alert alert-error\"><strong>Could not save entry:</strong><ul>$items</ul></div>";
    }

    my $esc_name = CgiSite::escape_html($form_vals->{name}    || '');
    my $esc_msg  = CgiSite::escape_html($form_vals->{message} || '');
    my $cur_tag  = defined($form_vals->{tag}) ? $form_vals->{tag} : '';

    my $tag_opts = join('', map {
        my $sel = ($_ eq $cur_tag) ? ' selected' : '';
        '<option value="' . $_ . '"' . $sel . '>' . CgiSite::escape_html($TAGS{$_}) . '</option>';
    } @TAG_ORDER);

    my $count = scalar(@$entries);
    my $entries_html;
    if ($count == 0) {
        $entries_html = '<div class="card empty-state"><p>No entries yet. Be the first to sign the cgi.zig guestbook.</p></div>';
    } else {
        my @cards;
        for my $e (reverse @$entries) {
            my $e_id   = $e->{id};
            my $e_name = CgiSite::escape_html($e->{name});
            my $e_ts   = CgiSite::escape_html($e->{ts});
            my $e_msg  = CgiSite::escape_html($e->{message});
            $e_msg =~ s/\n/<br>/g;
            my $badge = (defined($e->{tag}) && $e->{tag} ne '' && exists $TAGS{$e->{tag}})
                ? ' <span class="pill">' . CgiSite::escape_html($TAGS{$e->{tag}}) . '</span>'
                : '';
            push @cards, <<"CARD";
      <article class="card entry-card">
        <header class="entry-head">
          <div>
            <strong>$e_name</strong>$badge
          </div>
          <div class="entry-meta">
            <span>#$e_id</span> &middot; <time>$e_ts</time>
          </div>
        </header>
        <p class="entry-body">$e_msg</p>
      </article>
CARD
        }
        $entries_html = join("\n", @cards);
    }

    return <<"HTML";
    $alert
    <section class="card">
      <h2>Sign the Guestbook</h2>
      <form method="post" action="/cgi-bin/guestbook.pl" class="stack-form">
        <div class="two-col">
          <label>
            <span>Name <em class="req">*</em></span>
            <input type="text" name="name" maxlength="50" required value="$esc_name" placeholder="Larry Wall">
          </label>
          <label>
            <span>Badge (optional)</span>
            <select name="tag">$tag_opts</select>
          </label>
        </div>
        <label>
          <span>Message <em class="req">*</em></span>
          <textarea name="message" rows="3" maxlength="400" required placeholder="Leave a note for future visitors...">$esc_msg</textarea>
        </label>
        <div class="form-actions">
          <button type="submit" class="btn">Post Entry</button>
        </div>
      </form>
    </section>

    <section class="entries-section">
      <div class="section-bar">
        <h2>Entries ($count)</h2>
        <span class="muted">Newest first &middot; retains latest $MAX_ENTRIES entries</span>
      </div>
      $entries_html
    </section>
HTML
}

my $method = $ENV{REQUEST_METHOD} || 'GET';
if ($method ne 'GET' && $method ne 'HEAD' && $method ne 'POST') {
    CgiSite::send_response(
        status        => '405 Method Not Allowed',
        cache_control => 'no-store',
        body          => CgiSite::render_page(
            title   => 'Method Not Allowed',
            eyebrow => 'HTTP 405',
            active  => 'guestbook',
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
            active  => 'guestbook',
            body    => '<div class="alert alert-error">Could not initialize a writable, non-symlink state directory for the guestbook.</div>',
        ),
    );
    exit 0;
}

my $gb_file = File::Spec->catfile($data_dir, 'guestbook.tsv');

if ($method eq 'POST') {
    if (!CgiSite::is_form_urlencoded($ENV{CONTENT_TYPE})) {
        CgiSite::send_response(
            status        => '415 Unsupported Media Type',
            cache_control => 'no-store',
            body          => CgiSite::render_page(
                title   => 'Unsupported Media Type',
                eyebrow => 'HTTP 415',
                active  => 'guestbook',
                body    => '<div class="alert alert-error">Expected <code>application/x-www-form-urlencoded</code>.</div>'
                    . '<p><a href="/cgi-bin/guestbook.pl" class="btn btn-secondary">Back to guestbook</a></p>',
            ),
        );
        exit 0;
    }

    my ($ok, $err_status, $body_or_err) = CgiSite::read_post_body(16384);
    if (!$ok) {
        CgiSite::send_response(
            status        => $err_status,
            cache_control => 'no-store',
            body          => CgiSite::render_page(
                title   => 'Invalid Request',
                eyebrow => "HTTP $err_status",
                active  => 'guestbook',
                body    => '<div class="alert alert-error">' . CgiSite::escape_html($body_or_err) . '</div>'
                    . '<p><a href="/cgi-bin/guestbook.pl" class="btn btn-secondary">Back to guestbook</a></p>',
            ),
        );
        exit 0;
    }

    my (undef, undef, $first) = CgiSite::parse_urlencoded($body_or_err);
    my $name = CgiSite::trim(CgiSite::clean_text($first->{name},    0));
    my $tag  = CgiSite::trim(CgiSite::clean_text($first->{tag},     0));
    my $msg  = CgiSite::trim(CgiSite::clean_text($first->{message}, 1));

    my @errors;
    push @errors, 'Name is required.' if $name eq '';
    push @errors, 'Name must be 50 characters or fewer.' if length($name) > 50;
    if (!exists $TAGS{$tag}) {
        push @errors, 'Selected badge is not recognized.';
        $tag = '';
    }
    push @errors, 'Message is required.' if $msg eq '';
    push @errors, 'Message must be 400 characters or fewer.' if length($msg) > 400;

    my $fh = CgiSite::open_locked_file($gb_file);
    if (!$fh) {
        CgiSite::send_response(
            status        => '500 Internal Server Error',
            cache_control => 'no-store',
            body          => CgiSite::render_page(
                title   => 'Lock Failed',
                eyebrow => 'HTTP 500',
                active  => 'guestbook',
                body    => '<div class="alert alert-error">Could not lock guestbook data file.</div>',
            ),
        );
        exit 0;
    }

    my $entries = read_entries($fh);
    if (@errors) {
        close($fh);
        my $html = render_guestbook(
            $entries,
            { name => $name, tag => $tag, message => $msg },
            \@errors,
            0,
        );
        CgiSite::send_response(
            status        => '400 Bad Request',
            cache_control => 'no-store',
            body          => CgiSite::render_page(
                title    => 'Guestbook',
                eyebrow  => 'Validation Failed (HTTP 400)',
                subtitle => 'Please correct the errors below and submit again.',
                active   => 'guestbook',
                body     => $html,
            ),
        );
        exit 0;
    }

    my $next_id = @$entries ? ($entries->[-1]{id} + 1) : 1;
    push @$entries, {
        id      => $next_id,
        ts      => CgiSite::utc_now(),
        name    => $name,
        tag     => $tag,
        message => $msg,
    };
    if (@$entries > $MAX_ENTRIES) {
        splice(@$entries, 0, @$entries - $MAX_ENTRIES);
    }
    write_entries($fh, $entries);
    close($fh);

    CgiSite::send_response(
        status        => '303 See Other',
        location      => '/cgi-bin/guestbook.pl?posted=1',
        cache_control => 'no-store',
        body          => '<p>Entry saved. <a href="/cgi-bin/guestbook.pl?posted=1">View guestbook</a></p>',
    );
    exit 0;
}

my (undef, undef, $query) = CgiSite::parse_urlencoded($ENV{QUERY_STRING} || '');
my $posted = (defined($query->{posted}) && $query->{posted} eq '1') ? 1 : 0;

my $fh = CgiSite::open_locked_file($gb_file);
if (!$fh) {
    CgiSite::send_response(
        status        => '500 Internal Server Error',
        cache_control => 'no-store',
        body          => CgiSite::render_page(
            title   => 'Lock Failed',
            eyebrow => 'HTTP 500',
            active  => 'guestbook',
            body    => '<div class="alert alert-error">Could not lock guestbook data file.</div>',
        ),
    );
    exit 0;
}
my $entries = read_entries($fh);
close($fh);

my $html = render_guestbook($entries, { name => '', tag => '', message => '' }, [], $posted);
CgiSite::send_response(
    cache_control => 'no-store',
    body          => CgiSite::render_page(
        title    => 'Guestbook',
        eyebrow  => 'Persistent Flat-File CGI App',
        subtitle => 'Leave a message persisted in an flock-locked TSV file outside the web root with Post/Redirect/Get.',
        active   => 'guestbook',
        body     => $html,
    ),
);
