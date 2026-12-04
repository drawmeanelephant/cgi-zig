# Security policy

## Trust model

cgi.zig is a local-development and experimentation server. CGI programs run with the user's operating-system privileges and are not sandboxed. Do not expose the server to untrusted networks, place secrets in served document roots, or execute CGI scripts you do not trust.

The default bind address is `127.0.0.1`. Binding another address is supported for controlled experiments but is not a production-hardening claim.

## Reporting a vulnerability

Please report suspected vulnerabilities privately through the repository's GitHub Security Advisories page instead of opening a public issue. Include:

- the affected commit or release
- the macOS and Zig versions used
- steps to reproduce the issue
- the security impact and any relevant logs

Reports are triaged on a best-effort basis. This is a small independent project without a formal service-level agreement.

## Scope

Security reports are especially welcome for issues in the HTTP parser, path resolution, CGI process execution, environment construction, launchd integration, or examples that unexpectedly expose secrets or execute untrusted input.

Issues that require an attacker already able to write to the configured CGI root, execute arbitrary local commands as the user, or modify server configuration are generally outside the project's threat model unless the documentation says otherwise.
