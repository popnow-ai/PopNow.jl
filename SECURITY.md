# Security Policy

## Reporting a Vulnerability

Please do **not** open a public GitHub issue for security vulnerabilities.

- Open a [private security advisory](https://github.com/popnow-ai/PopNow.jl/security/advisories/new) on GitHub, or
- Email **support@popnow.ai** with `Security` in the subject line.

Include the affected package version, a clear description of the issue, and reproduction steps. Never include a live `POPNOW_API_KEY`; revoke exposed keys immediately in the [PopNow API console](https://popnow.ai/api/console/keys).

## Supported Versions

Security fixes are released for the latest minor version of `PopNow.jl`.

## Handling Secrets

- Store `POPNOW_API_KEY` in environment variables or a secret manager rather than committing it to source files or notebooks.
- Do not log `Authorization` headers or temporary presigned asset URLs returned by the API.
- Use HTTPS except for local loopback tests. The default transport disables redirects and automatic retries so task submissions are not replayed.
